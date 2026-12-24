# `packages/parsec` 通用解析器组合子基础包设计

> 状态：current（已实现，Native / JVM / ASan+UBSan+LSan 三端全绿）

## 1. 为什么做 `packages/parsec`

Dawn 生态已有面向固定格式的专用解析器（`packages/json`、`packages/toml`、`packages/regex`、`packages/bpe`），但缺少一套不绑定具体文法、零外部依赖的通用解析器组合子库，用于快速构建领域特定语言（DSL）、表达式求值器、配置文件、协议头与查询语句。

`packages/parsec`（`parsec/parsec`）定位为纯 Dawn 零依赖基础包，核心设计目标如下：

1. **后端无关的 UTF-8 字节偏移模型**：`Input` 持有一份不可变源字符串与预编码 `Bytes`（`bytes.utf8(src)`）及 0-based UTF-8 字节偏移 `offset`。无论在 JVM（内部 UTF-16）还是 Native（内部 UTF-8）后端上，所有 `Span` 偏移、切片与报错位置严格逐字节一致。
2. **明确区分可回溯失败（`Failed`）与已提交硬错（`Fatal`）**：类似 Megaparsec 与 Rust Nom 的 `Err::Error` / `Err::Failure`。普通分支失败允许 `alt` / `choice` 回溯尝试下一候选；一旦前缀关键字或定界符命中后通过 `cut(p)` 提交，后续错误立即升级为 `Fatal` 并穿透所有外层分支，避免把深层语法错误吞成顶层模糊提示。
3. **默认防死循环的重复守卫**：所有循环组合子（`many`、`many1`、`sep_by`、`sep_by1`、`chainl1`、`chainr1`）均强制检查单步迭代是否推进了 `offset`。若内层解析器在未消费任何字节时返回成功（例如 `many(pure(1))` 或 `many(opt(char('a')))`），立即返回 `Fatal` 错误并指出偏移，而不是陷入无限循环或内存耗尽。
4. **零热路径行列追踪开销**：解析过程中只推进整数 `offset`，不维护行号列号；仅当构造错误报告（`pos_at` / `format_error`）或查询 `Span` 时按需单次扫描计算 1-based `line` 与 Unicode 标量列号 `col`，并输出带行号、源码行与 `^` 指针的可读诊断片段。

## 2. 核心数据模型与错误合并规则

| 类型 | 定义与语义 |
|---|---|
| `Input` | `{ src: String, raw: Bytes, offset: Int }`，不可变输入游标；`offset` 始终位于合法 UTF-8 字符边界。 |
| `Pos` | `{ offset: Int, line: Int, col: Int }`，字节偏移与 1-based 行号/Unicode 标量列号（兼容 `\n` 与 `\r\n`）。 |
| `Span` | `{ start: Int, end: Int }`，半开 UTF-8 字节区间 `[start, end)`。 |
| `ParseError` | `{ offset: Int, expected: List[String], message: Option[String], committed: Bool }`。 |
| `Outcome[T]` | `Parsed(T, Input) \| Failed(ParseError) \| Fatal(ParseError)`。 |
| `Parser[T]` | `{ run_fn: (Input) -> Outcome[T] }`，闭包驱动的一等解析器值。 |

错误合并与标签规则：

- `alt(a, b)` 与 `choice(ps)` 在两个分支都返回 `Failed` 时按最远进度原则（furthest offset wins）合并：偏移更大者胜出；偏移相等时去重合并 `expected` 列表并保留首条具体 `message`。
- `label(p, expected)` 仅在错误发生于进入 `p` 时的同一偏移处替换 `expected` 标签；若 `p` 已消费前缀后在更深处失败，则保留深层精确错误不被外层标签覆盖。
- `cut(p)` 将 `Failed` 提升为 `Fatal`（置 `committed = true`），阻断外层 `alt`、`choice`、`opt`、`many`、`sep_by` 吞掉该错误。

## 3. 组合子分层与常用构建块

- **运行与构造**：`input`、`run`、`run_all`、`parser`、`lazy`、`pos_at`、`span_slice`、`format_error`。
- **原语匹配**：`pure`、`fail`、`eof`、`any_char`、`satisfy`、`char`、`tag`、`one_of`、`none_of`、`take_while`、`take_while1`。
- **变换与顺序**：`map`、`and_then`、`flat_map`、`pair`、`left`、`right`、`between`、`delimited`。
- **分支、可选与重复**：`opt`、`alt`、`choice`、`many`、`many1`、`sep_by`、`sep_by1`。
- **前瞻、切片、位置与错误控制**：`peek`、`not_followed_by`、`recognize`、`spanned`、`cut`、`label`。
- **词法与优先级表达式**：
  - `ws`、`ws1`、`lexeme`：空白跳过与词素包装。
  - `ident`：ASCII 标识符（首字符字母或 `_`，后续字母/数字/`_`）。
  - `int_lit`：带符号 64 位十进制整数，采用负数域累加，精确接受 `Int.MIN`（`-9223372036854775808`）与 `Int.MAX`（`9223372036854775807`），对越界数字显式报错。
  - `quoted_string`：双引号字符串，完整处理 `\"`、`\\`、`\/`、`\b`、`\f`、`\n`、`\r`、`\t` 与 `\uXXXX`（含 UTF-16 代理对合成），拒绝未转义控制字符（`0x00..0x1F`），在命中开引号后对未闭合字符串与非法转义报 `Fatal` 精确错误。
  - `chainl1` / `chainr1`：左结合与右结合二元运算符链式归约，配合 `lazy` 可在数十行内搭出完整带优先级、一元运算与括号的递归表达式语法。

## 4. 左递归、性能边界与实测说明

- **为什么不支持自动左递归（Packrat memoization）**：Packrat 记忆化表需要为每个 `(parser_id, offset)` 分配表项，在无 GC 的原生 RC 后端下会显著放大内存占用，且无法对通用闭包解析器自动分配稳定键。`packages/parsec` 遵循 LL(k) / 组合子主流设计，通过 `chainl1`、`chainr1` 与 `lazy` 显式消除左递归，保持线性栈深与零全局状态。
- **UTF-8 解码与切片复杂度**：`Input` 一次性构造 `bytes.utf8(src)`，后续每次前瞻与解码直接按字节索引读取 `bytes.at(raw, offset)`（$O(1)$），仅在 `take_while` / `recognize` / `ident` 返回结果时切片解码一次，避免在字节串上做二次拷贝。
- **原生安全与测试覆盖**：内建测试涵盖全部核心组合子、`cut` 与 `format_error` 精准 `line:col` 报错、`many`/`many1` 零进展死循环拦截、2/3/4 字节 UTF-8 边界、完整四则+幂次+括号计算器以及递归 mini-JSON 解析器，实测 Native、JVM 与 ASan+UBSan+LSan 全部通过且零泄漏零 UB。

## 5. 不做的（及理由）

1. **不做 Packrat 全量记忆化或自动左递归改写**：通用闭包缺乏可哈希身份，且记忆化表会引入 $O(n \cdot |G|)$ 堆内存与 RC 压力；`chainl1` / `chainr1` 已覆盖绝大多数表达式左递归需求。
2. **不做流式分块增量解析（Streaming / `Incomplete` 状态）**：文件、配置与查询 DSL 以内存完整字符串为主，引入增量挂起状态会让每个组合子返回类型与用户闭包复杂度翻倍。
3. **不做二进制字节级解析器**：`packages/parsec` 专注 UTF-8 文本与源码位置诊断；定长/变长二进制协议解析应使用 `std/bytes` 直接操作。
4. **不引入编译器语法糖或外部依赖**：保持零 `[deps]` 与零 `selfhost/` 侵入，让任意纯 Dawn 项目可开箱引用。
