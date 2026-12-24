# Trait 默认空捕获实参 `^{}` 省略设计

> 状态：**current**，对应 `cx.dawn` 中 `resolve_trait_application` 的单规则默认空捕获实参补全，零 AST / Core IR / 后端变更，兼容既有自举种子。

## 1. 背景与根因

Dawn 的捕获多态体系（见 [mem-capture-scope-design.md](mem-capture-scope-design.md)）在 K3b-2 中已为计算声明引入默认空值捕获界：`selfhost/src/check/cx.dawn` 的 `bind_computation_params` 自动将 `fn`、`trait`、`impl` 中未显式写捕获上界的类型参数默认绑定为 `^{}`，使普通非域代码无需手写 `[T: ^{}]`。

但 trait 应用检查路径 `resolve_trait_application` 仍强制要求 `len(arguments) == len(tr.scope_params.captures)`。由于 `Len`、`Iter`、`Index` 与四个 staged 协议 trait（`StagedIter`、`StagedVar`、`StagedCond`、`StagedResult`）以及自定义带捕获参数的 trait 声明了 1 个或多个 `Capture` 参数，普通非域代码在四类位置都必须反复书写样板 `^{}`：

1. `impl` 头：`impl Len[MyBox, ^{}]`、`impl Index[Grid, ^{}]`
2. 泛型参数 bound：`fn count[C: Len[^{}]](xs: C) -> Int`
3. supertrait 声明：`trait SizedBox[T]: Len[T, ^{}]`
4. 关联类型约束：`fn first[T: Container, T.Items: Len[^{}]](x: T) -> Int`

这四类位置均经由唯一入口 `cx.resolve_trait_application` 解析，问题纯粹源于该入口未对「完全省略捕获实参」给出与 `bind_computation_params` 对称的默认空集语义。

## 2. 单规则设计

在 `selfhost/src/check/cx.dawn` 的 `resolve_trait_application` 中引入唯一默认补全规则：

- **全省略默认 `^{}`**：当且仅当 `len(arguments) == 0 && len(tr.scope_params.captures) > 0` 时，为该 trait 的每一个声明 `Capture` 参数各填入一个空捕获集 `[]`（即 `^{}`），构造完整 `TraitApplication { id = id, args = [[], ...] }`。
- **继续走既有上界校验**：默认补全后的 `values` 与显式传入路径共用后续的 `trait_contract.substitutions` 与 `capture.subset_in` 上界校验循环，不绕过任何声明约束。
- **半省略与多余参数仍严格拒绝**：若 `len(arguments) > 0 && len(arguments) != len(tr.scope_params.captures)`（包括向 2 参 trait 只传 1 参，或向无捕获参数 trait 传参），仍报错 `trait \`<name>\` requires <N> Capture argument(s), got <M>`。
- **完全向后兼容**：显式书写 `impl Len[MyBox, ^{}]`、`[C: Len[^{}]]` 与带域实参 `impl[@s] Measure[I64Buf@s, ^{s}]`、`[T: Measure[c] + ^{c}, ^c]` 语义逐字节不变。

该规则天然覆盖全部四类调用点（`passes.dawn` 中的 supertrait 解析、impl 头解析、类型参数 bound 解析、关联类型 bound 解析），无需改动词法、语法、AST、格式化器、LSP、Core IR、JVM 后端或 C 后端。

## 3. K4 捕获健全性证明

在捕获集合偏序格中，空集 `^{}` 是**最小元（最严上界）**。完全省略实参只会填入最小允许捕获集，绝不会弱化任何 K4 `Mem[@s]` 或域隔离安全保证：

1. **带域主体 `impl` 仍被 fail-closed 拒绝**：`impl[@s] Len[I64Buf@s]` 或 `impl[@s] StagedVar[Marker[s]]` 在默认补全后等价于 `..., ^{}`。紧随其后的 `check_impl_capture_contract` 仍以 `allowed = []` 检查 `data_capture.permits` 与 `data_capture.support_permits`，含真实资源域或幽灵域参数的主体会立即因 `impl subject support is not covered by its trait Capture arguments` 被拒绝；仅有普通值捕获界而无完整 support 证明的 `impl[T] StagedVar[Marker[T]]` 同样在协议入口被同一规则拒绝。
2. **泛型调用点不会放行带域值**：`fn count[C: Len](xs: C) -> Int` 在类型内部表示为 `Len[^{}]` 且 `C` 受计算默认 `C: ^{}` 约束。向其传入 `I64Buf@s` 时，`check_type_capture_arguments`（值捕获界）与见证 support 检查（`trait witness does not cover its subject support`）双重拒绝逃逸。
3. **见证不变性与模块接口不变**：内部 `TraitApplication.args` 长度始终等于 `len(tr.scope_params.captures)`，字典键（`capture.dictionary_key`）、见证不变性（`capture.trait_equal`）、接口导出重载与 `sig_render` 均保持完整应用不变。
4. **既有白盒变异体契约保持有效**：`scripts/trait-capture-contract/cases.json` 中 `staged_var_phantom` 与 `staged_result_phantom` 从原先的 arity 报错平滑过渡到 `impl subject support is not covered by its trait Capture arguments`，`staged_value_bound_only` 过渡到调用点 support 拒绝 `trait witness does not cover its subject support`，`cell-content-V-only` 的白盒所有权断言保持不变。

## 4. 两阶段自举边界

`selfhost/src/` 与 `std/` 必须能被当前钉住的既有种子编译器（`v0.107.0` native `seq3` / `v0.108.0` jar）编译通过：

- **阶段 1（本次落地）**：只修改编译器检查器 `cx.dawn`、单元测试、契约测试与规范文档，**不移除 `std/` 与 `selfhost/src/` 中既有的显式 `, ^{}` / `[^{}]`**。旧种子可无缝编译 Stage A，Stage A/B/C 达成 `B == C` 固定点，且对所有现有程序保持零 `Emit-Change`。
- **阶段 2（下一次种子晋级之后）**：待推进后的种子内置本规则，再以独立提交移除 `std/` 中 7 处 `impl Len/Iter/Index[..., ^{}]` 与冗余的 `[T: ^{}]`。

## 5. 不做的（理由）

- **不支持部分省略（如 2 参 trait 只写 1 参）**：部分省略会引入位置归属歧义，且极易掩盖作者漏传第二个捕获轴的真实错误；必须全写或全省。
- **不根据主体类型自动把省略的实参放宽为 `^{s}`**：作用域依赖是显式契约，自动放宽会让带域 `impl` 与普通闭类型 `impl` 在源码表面无法区分，违背 K4 显式捕获原则。
- **不改变 `Data` 类型参数的默认规则**：`bind_capture_params` 与 `bind_computation_params` 的分工保留不变，名义数据定义继续保持表示多态。
- **阶段 1 不修改 `std/` 源码**：避免破坏当前旧种子的自举闭环，确保无须提前推进种子即可安全合入。
- **不修改既有诊断文案或新增 AST/IR 节点**：避免引入无必要的 `Emit-Change` 与后端维护面。
