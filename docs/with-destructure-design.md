# `with` 语句扩展设计：零参、丢弃绑定、多参回调与不可反驳模式解构

> 状态：current（2026-12-24）

## 1. 背景与动机

Dawn 既有的 `with` 续延糖（见 [spec.md](spec.md) §4.10）仅允许单标识符绑定 `with x <- f(...)`，完全在解析器内脱糖为单参尾闭包 `f(..., x => { ... })`。该限制在实际 Web、IO 与 GPU 代码中带来三类高频摩擦：

1. **不能写 `with _ <- ...` 丢弃单参返回值**：例如在 `bracket` 或信号量守卫中，只需作用域生命周期而无需使用绑定值，被迫发明哑变量名（如 `with _tok <- bracket(...)`）。
2. **不能写零参 `with <- ...`**：`std/io.with_fs_real`、`std/io.with_clock_real`、`std/io.with_env_real`、`std/net.with_reactor`、`std/gpu.with_gpu_real` 等作用域处理器均接收 `() -> T` 零参闭包，导致多层作用域嵌套回调与右括号堆积。
3. **不能写多参回调或模式解构**：接收多参回调 `(a, b) => ...` 的资源/构建器 API 或接收单参元组/记录回调 `((a, b)) => ...`、`Point { x, y }` 的 API 无法使用 `with` 展平缩进。

本设计在**零新增 AST/IR/后端节点**的前提下，将 `with ... <- callee` 左侧绑定器扩展为四种正交形态，完全复用既有的 `ELambda` 与 `SLetPat`。

## 2. 四种正交语法形态与语义

延续 `with ... <- callee` 箭头拼写，扩展为四种互不冲突的正交形态（`with handle E { ... }` 保持不变）：

```text
with_stmt :=
  | "with" "handle" ...                                         # 既有效果处理器（不变）
  | "with" "<-" callee sep rest_of_block                        # [形态 1] 0 参续延
  | "with" "_" "<-" callee sep rest_of_block                    # [形态 2] 1 参丢弃
  | "with" binder "<-" callee sep rest_of_block                 # [形态 3] 1 参命名或不可反驳模式解构
  | "with" binder ("," binder)+ "<-" callee sep rest_of_block   # [形态 4] 多参回调（每槽位兼容 ident/_/模式）
```

核心语义约定（纯语法区分，零类型驱动回溯）：

- `with <- f()` 脱糖为 `f(() => { rest })`（0 参）。
- `with _ <- f()` 脱糖为 `f((_) => { rest })`（1 参丢弃，可重复出现多个 `_`，不写入词法环境，不可在后续代码引用）。
- `with x <- f()` 脱糖为 `f((x) => { rest })`（既有 1 参命名绑定，逐字节不变）。
- `with (a, b) <- f()` 固定按 **1 参元组解构** 处理，脱糖为 `f(($with0) => { let (a, b) = $with0; rest })`；同理 `with Point { x, y } <- f()`、`with m.Point { x, y } <- f()`、`with [..all] <- f()` 均为 1 参不可反驳模式解构。
- `with a, b <- f()` 固定按 **多参回调** 处理，脱糖为 `f((a, b) => { rest })`；多参的每个位置均独立支持普通标识符、`_` 或不可反驳模式（例如 `with _, (a, b) <- f()`）。

固定用圆括号区分「1 参元组解构」与无括号逗号「多参回调」，与 `let (a, b) = pair` 及多参 lambda `(a, b) => ...` 一一对应，彻底避免多态函数 `fn run[T](f: fn(T) -> R)` 上期望类型为 `TyVar` 时的二义性。

## 3. 零歧义前瞻证明（`LPAREN` / `LBRACKET` 配对扫描）

`with` 在 Dawn 中是上下文关键字，在非语句首或作为普通函数/值使用时保持普通标识符语义。`starts_with_stmt(p, st)` 需保证普通调用 `with(x)`、`with(a, b)`、`with(a, b) + 1`、`[with(a, b), c]` 与下标访问 `with[0]` 100% 不被误判为 `with` 语句：

1. 当 `k1` 为 `IDENT`、`UNDERSCORE`、`TYPEIDENT`、`LARROW` 或 `<keyword> <-` 时，与原有规则一致直接命中（相邻两个标识符/类型名/下划线绝非合法普通表达式，`<-` 仅属于 `with`）。
2. 当 `k1` 为 `LPAREN` 或 `LBRACKET` 时，执行有界平衡括号前瞻扫描（`starts_with_delimited_binders`）：
   - 先跳过从 `k1` 开始的平衡括号对（支持嵌套 `()`、`[]`、`{}`，遇 `EOF` 或括号失配立即返回 `false`）。
   - 闭合括号后的下一个非换行 token 若为 `LARROW`（`<-`），则必然是 `with (...) <- ...` 或 `with [...] <- ...`，返回 `true`。
   - 若闭合括号后为 `COMMA`（`,`），则继续扫描后续逗号分隔的绑定器（仅允许绑定器可能出现的 token 与平衡括号对），仅当在语句结束前遇到 `LARROW` 时返回 `true`；若遇到 `EOF`、语句外换行、外层闭括号 `)`/`]`/`}` 或赋值/运算符等非绑定器 token（如 `[with(a, b), c]` 中的 `]`），立即返回 `false`。
3. 对 `with handle` 的上下文判定同步收紧为 `kind_ahead(p, st1, 1) != LARROW && kind_ahead(p, st1, 1) != COMMA`，使 `with handle, x <- f()` 与 `with handle <- f()` 同样保持普通绑定名 `handle`。

由此保证：一切既有合法程序（含把 `with` 作为函数名调用或列表名索引的写法）解析树 100% 不变。

## 4. `ELambda` + `SLetPat` 脱糖语义与各层分工

- **AST（0 改动）**：不引入新节点。普通标识符直接生成 `LambdaParam`；`_` 生成 `LambdaParam { name = "_" }`；复合模式 `pat` 在第 `idx` 个参数槽生成卫生合成名 `"$with" ++ to_string(idx)`（词法器不接受用户写出 `$` 前缀，零命名碰撞），并在闭包体 `EBlock` 语句列表头部前置 `SLetPat(pat, false, EVar(syn, plo, phi), plo, phi)`。当存在前置 `SLetPat` 时，闭包体 `EBlock` 的 `lo` 取首个模式起址，确保 AST 区间嵌套不变式成立；无前置模式时 `EBlock` 区间与既有实现完全相同。
- **Checker（`selfhost/src/check/checker.dawn`）**：
  - `declare_sym` 已天然支持 `name == "_"`（分配独立符号 ID 供参数槽与下沉对齐，但不写入当前作用域表，不触发重复定义错误，且无法被引用）。
  - 既有 `check_let_pat` 自动对前置 `SLetPat` 执行完整的不可反驳性（usefulness）检查：可反驳模式（如 `with Some(x) <- f()`、`with [a, b] <- f()`）直接给出清晰的不可反驳性报错，提示改用 `match`。
  - 参数个数不匹配时沿用既有 `the closure \`with\` introduced takes N parameter(s), but ... is expected` 诊断，对 0 参、1 参、多参统一准确生效。
- **IR / JVM / C 后端（0 改动）**：直接下沉既有的 `XLambda` 与 `TSLetPat`。
- **Formatter（`selfhost/src/front/fmt.dawn`）**：token 级格式化器天然处理 `with <- f()`、`with _ <- f()`、`with (a, b) <- f()`、`with a, b <- f()` 空格与换行续行，保持全仓既有代码零格式化差分与严格幂等。
- **LSP（`selfhost/src/lsp/lspq.dawn`）**：在 `offer_lambda_params`、`hint_lambda_params` 与 `collect_e(ELambda)` 中过滤 `"_"` 与 `"$with"` 前缀合成参数；在 `SLetPat` 的遍历与补全收集中跳过合成初始化表达式 `EVar("$with...", ...)`，使悬停、跳转定义、查找引用、重命名、补全与内联类型提示精确落到用户解构变量上，完全隐藏内部合成名。

## 5. 种子兼容性与自举边界

本特性完全向后兼容。在当前种子推进之前，`selfhost/src/` 与 `std/` 源码本体**不使用**新 `with` 语法（仅在测试字符串用例中验证），从而确保既有 `v0.107.0` native `seq3` 与 `v0.108.0` JAR 种子可直接编译 HEAD 并通过 `S -> A -> B -> C`（`B == C`）固定点验证。

## 6. 不做的（理由）

1. **不做 `with x = ...` 拼写**：`=` 属于值绑定（`let`），`<-` 是 Dawn 明确的续延绑定箭头（[spec.md](spec.md) §4.10），保持单一记号避免语法分裂。
2. **不做单行逗号串接多条 `with`（如 `with a <- f(), b <- g(a)`）**：多行 `with` 本身已经恒定缩进自然嵌套，单行多 `<-` 既与多参逗号 `with a, b <- f()` 视觉混淆，又无额外表达力。
3. **不做 `with` 体内开放捕获外层 `var` 或允许 `return`/`break`/`continue` 穿透**：续延在运行期本质是闭包（可能逃逸或多次调用），穿透控制流需要非局部返回基础设施，不在本特性范围内。
4. **不做 `with [@s] <- mem.with_mem()` 作用域量词糖**：显式作用域多态闭包 `[@s] () => ...` 出现频率低，显式保留量词更利于辨识 region 生命周期边界。
