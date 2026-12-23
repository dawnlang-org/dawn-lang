# `packages/cli` 零宏声明式命令行解析与子命令分发设计

> 状态：current（2026-12-23）

## 1. 背景与目标

`origin/main` 已完整交付方案 2A 的泛用函数积与关联约束能力（`FnProduct[F]`、`Product`、`TypeProxy[T]`、`Product.type_field_names`、关联类型 trait 约束 `R.Repr: Bound`、关联类型相等约束 `F.Args = R.Repr` / `F.Ret = U` 与关联效应上界约束 `F.FnCall <= !e`），并已在 `packages/web`、`packages/sqlite` 与 `packages/json` 三个领域验证了零宏元编程能力。

`packages/cli` 是 `FnProduct` 生态的第 4 个落地领域：100% 纯 Dawn、零外部依赖、零 C FFI，将任意 `derive Product` 记录直接转化为严格 fail-closed 的命令行解析器、自动对齐 `--help` 文档生成器以及支持任意元数处理器函数与效应多态的子命令调度器，且在 Native、JVM 与 WASI 三端行为完全一致。

## 2. 核心设计

### 2.1 两层 Trait 架构（零重叠、零记录样板）

- **`CliValue[T]`**：标量解析协议（`parse_cli_value`、`cli_type_name`、`cli_is_bool`），内置支持 `String`、`Int`、`Float`（拒绝 `NaN`/`Infinity`）与 `Bool`。用户自定义枚举或新类型仅需实现 `CliValue[MyEnum]` 即可直接用于 `Option[MyEnum]` 与 `List[MyEnum]`，再加两行委托 `CliField[MyEnum]` 即可作为必填字段使用。
- **`CliField[T]`**：字段基数与开关语义协议，内置实现覆盖 `String`、`Int`、`Float`、`Bool`、`Option[T: CliValue]` 与 `List[T: CliValue]`：
  - `Bool`：支持 `--flag`（置 `true`，不吞噬后续位置参数）、`--no-flag`（置 `false`）、`--flag=true|false`，缺省为 `false`；
  - `Option[T]`：缺省为 `None`，提供时解析为 `Some(v)`（`Option[Bool]` 同步支持 `--flag`/`--no-flag`）；
  - `List[T]`：可重复出现（`--tag a --tag=b`），保持输入顺序，缺省为 `[]`；
  - 其他标量 `T`：必填，缺省报 `MissingRequired("--kebab-case")`，重复标量/可选/布尔标志均 fail-closed 报 `DuplicateFlag`。
- **`CliFields[L]`**：递归遍历 `HNil` / `HCons[H, T]`，结合 `TypeProxy[R]` 与 `Product.type_field_names` 将 `lower_snake_case` 字段名自动映射为规范 `--kebab-case`（同时兼容 `--snake_case` 输入）。

### 2.2 Fail-Closed 扫描器与自动 `--help`

- 支持 `--flag value`（含负数字面量如 `--delta -42`）、`--flag=value`、`--` 选项终止符（其后全部参数原样落入 `rest`，含 `--help`）、`parse_flags`（拒绝多余位置参数）与 `parse_flags_with_rest`。
- 遇 `-h` / `--help` 立即返回 `Err(HelpRequested(help_text))`；`format_help` / `format_help_with_rest` 从 `Product.type_field_names` 与 `cli_fields_specs` 自动计算左列最大宽度，对齐输出 `[required]`、`[optional]`、`[repeatable]`、`[bool, default: false]`、`[optional bool]` 与 `-h, --help`。
- 未知标志与未知子命令通过纯 Dawn Levenshtein 编辑距离在全部合法候选（含布尔 `--no-*` 形式）中检索最近匹配，输出 `"did you mean --...?"` / `"did you mean '...'?"`。

### 2.3 基于 `FnProduct` 的任意元数处理与子命令调度

- **`run_command` / `apply_flags` / `run_no_flags`**：以 `[R: Product, R.Repr: CliFields, F: FnProduct, F.Args = R.Repr]`（零参数为 `F.Args = HNil`）直接将解析后的记录经 `to_product` + `apply_product` 展开喂给任意元数普通函数或闭包，零手写拆包胶水，并透传完整效应行 `!F.FnCall`（支持纯函数、`!io` 与自定义代数效应如 `!Audit`）；`run_command_with_rest` 将 `(R, List[String])` 喂给带剩余位置参数的处理器。
- **`App[U]` / `Subcommand[U]`**：基于 `F.Args = R.Repr`、`F.Ret = U` 与 `F.FnCall <= !io` 统一接纳纯函数与 `!io` 子命令处理器（含 `command`、`command_with_rest` 与 `command_no_flags`），`dispatch` 统一处理顶层 `-h`/`--help`、`help`、`help <subcommand>`、`<subcommand> --help`、`MissingCommand` 与 `UnknownCommand` 拼写建议（含相邻字符对调的 Damerau-Levenshtein 距离）。

## 3. 验证概况

本包全部验证均在无 C FFI、零外部依赖条件下覆盖：

- Native `./bin/dawn test packages/cli` 与 JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/cli` 全量通过；
- ASan + UBSan + LSan（`scripts/native-asan-tests.sh packages/cli`）零报错、零字节泄漏；
- `dawn fmt packages/cli --check`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、22 包清单锁（`site/java-metadata.lock.json` 与 `scripts/native-cli-contract/doc_metadata.py`）与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不绑定 `std/io.args` 或隐式读取环境变量**：保持全部解析与子命令分发纯数据驱动、可确定性单元测试，调用方可在入口 `main` 一行传入 `argv`。
- **不引入单字母短标志组合（如 `-abc`）**：单字母组合在标志名演进中极易产生歧义与拼写掩盖，统一长选项 `--kebab-case`（仅保留 `-h` 别名）更利于自动文档与 fail-closed 诊断。
- **不引入过程宏或代码生成脚本**：全部元信息直接来自编译器原生 `derive Product` 与 `FnProduct` 类型系统约束，零构建期额外步骤。
