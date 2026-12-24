# `packages/regex` 线性时间 Thompson NFA / PikeVM 正则引擎设计

> 状态：current（2026-12-24）

包名：`packages/regex`（导入路径 `regex/regex`），纯 Dawn 实现（Native / JVM / WASI 一致，零 C FFI，零外部依赖）。

## 1. 背景与目标

Dawn 标准库与包生态此前缺少通用正则表达式引擎。主流回溯式引擎（如 Perl/PCRE/Python `re`）在 `(a?){n}a{n}` 或 `(a+)+b` 等病态模式上会出现指数级回溯（ReDoS），使面向网络输入或用户查询的服务面临拒绝服务风险。

`packages/regex` 按 Russ Cox / RE2 线性时间架构从零实现双引擎 NFA/PikeVM，达成以下目标：

1. **严格 $O(n \cdot m)$ 线性最坏时间复杂度**：无论输入与模式如何组合，永不发生指数回溯；对 `(a?){28}a{28}` 匹配 28 个 `'a'` 及 `(a+)+b` 匹配 60 个 `'a'` 加 `'c'` 均在毫秒级完成。
2. **完整 RE2 实用子集与 fail-closed 编译护栏**：覆盖字面量、`.`、字符类 `[...]`/`[^...]`、简写类 `\d`/`\D`/`\w`/`\W`/`\s`/`\S`、锚点 `^`/`$`/`\A`/`\z`/`\b`/`\B`、选择 `|`、捕获组 `(...)`、非捕获组 `(?:...)`、内联标志 `(?i)`/`(?m)`/`(?s)` 与贪婪/非贪婪量词（含 `{m,n}`）；对超大重复展开、指令数超限、非法范围 `[z-a]`、未闭合括号/字符类、悬空 `\` 以及破坏线性时间保证的反向引用/环视全部返回带精确字节偏移的 `RegexError`。
3. **无外部依赖且双后端一致**：通过 `std/mem.with_mem` 在纯函数内部使用平面 `I64Buf@s` 存储字符码点、UTF-8 字节偏移、generation timestamp 去重表与 PikeVM 捕获槽矩阵，无递归 epsilon 闭包，Native/JVM/ASan+UBSan+LSan 行为完全一致。

## 2. 架构与关键取舍

### 2.1 UTF-8 码点步进与字节偏移表

执行前将输入字符串一次性解码为平面 `cps: I64Buf@s`（Unicode 码点）与 `offsets: I64Buf@s`（每个码点对应的 UTF-8 字节起点，`offsets[n] = byte_len`）：

- `.`、`[^...]` 与空匹配推进始终按完整 Unicode 码点前进，绝不劈裂多字节 UTF-8 字符；
- 公开类型 `Span(start, end)` 与 `Match(start, end, text)` 报告精确 UTF-8 字节区间，与 `bytes.slice` 直接对齐；
- 后续匹配（`find_all`/`captures_all`/`replace_all`/`split`）在同一解码表上带 `search_start` 启动，完整保留 `^`、多行 `^`/`$` 与 `\b`/`\B` 的前瞻/后顾上下文。

### 2.2 双引擎执行模型

- **无捕获判定快路径（Thompson NFA，`is_match`）**：仅维护活动/下一步 `pc` 队列与 `visited[pc] == gen` 单调代际戳数组（每次步进仅 `gen = gen + 1`，无需每字节清零数组），跳过 `ISave` 指令，匹配即刻返回。
- **捕获组与精确子串路径（PikeVM，`find`/`captures` 等）**：采用显式迭代工作栈加 `(-1 - slot, old_val)` 撤销帧完成零递归 epsilon 闭包，严格保持最左优先（leftmost-first）贪婪/非贪婪线程优先级；一旦高优先级线程命中 `IMatch` 即记录当前最优匹配并丢弃所有更低优先级线程，保证单遍 $O(n \cdot m)$ 完成。

### 2.3 安全护栏（`RegexLimits`）

`compile_with_limits` 默认限制 `max_instructions = 8192`、`max_repeat = 1000`、`max_nesting = 64`。对 `{m,n}` 先校验边界与上限再逐段编译，每发射一条指令均检查 `len(prog) <= max_instructions`，在编译期彻底阻断内存放大炸弹（如 `a{100000}` 或 `(a{100}){100}`）。

## 3. 公开 API 概览（`regex/regex`）

- 类型：`Regex`（不透明）、`RegexLimits`、`RegexError(offset, message)`、`Span(start, end)`、`Match(start, end, text)`、`Captures`（含 `impl Len[Captures, ^{}]`、`group`、`group_span`）
- 编译：`default_limits`、`compile`、`compile_with_limits`
- 匹配与提取：`is_match`、`find`、`find_all`、`captures`、`captures_all`
- 替换与切分：`replace_first`、`replace_all`（支持 `$0`、`$1..$9`、`${n}`、`$$`）、`split`、`split_n`、`escape`

## 4. 不做的（理由）

1. **不做反向引用（`\1`）与任意环视（`(?=...)` / `(?<=...)`）**：带反向引用的正则匹配为 NP 完全问题，无法保证线性最坏时间与 ReDoS 免疫；编译期显式报错拒收。
2. **不做完整 Unicode 属性表（`\p{L}`）与全 Unicode 大小写折叠**：避免将巨型属性表静态内嵌进独立源码包；ASCII 大小写不敏感 `(?i)` 与 UTF-8 码点字符类已覆盖常规工程需求。
3. **不做 JIT 或 C FFI 包装**：保持 100% 纯 Dawn，零平台差异，Native/JVM/WASI 行为逐字节一致。
