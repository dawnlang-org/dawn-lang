# `packages/toml` 纯 Dawn 零宏 TOML v1.0.0 解析、序列化与配置加载设计

> 状态：current（2026-12-24）

## 1. 背景与目标

Dawn 工具链清单（`dawn.toml`）、服务端与命令行配置全面采用 TOML，而主干已完整具备 `derive Product`、`TypeProxy[R]`、`Product.type_field_names` 与关联类型约束（`R.Repr: TomlFields`）等零宏元编程能力。此前仓库内缺乏独立、可复用且完整遵循 TOML v1.0.0 规范的通用解析、序列化与强类型配置加载包。

`packages/toml`（模块 `toml/toml`）以 100% 纯 Dawn、零外部依赖、零 C FFI 实现完整 TOML v1.0.0 解析器、确定性规范序列化器、零宏嵌套记录编解码器以及纯函数环境变量覆盖层，在 Native、JVM 与 WASI 三端语义完全一致。

## 2. 核心设计

### 2.1 AST、位置诊断与严格表语义

- **公开 AST（`TomlValue`）**：`TString`、`TInt`、`TFloat`、`TBool`、`TDatetime(String)`、`TArray(List[TomlValue])` 与 `TTable(List[(String, TomlValue)])`，保留键插入顺序；错误类型 `TomlError` 携带精确 1-based `line`/`col` 与点分/下标字段路径 `path`。
- **完整词法与标量校验**：
  - 支持基本字符串（含 `\b`/`\t`/`\n`/`\f`/`\r`/`\"`/`\\`/`\uXXXX`/`\UXXXXXXXX`，拒绝代理码点与越界码点）、多行基本字符串（含首行换行裁剪、行尾反斜杠续行裁剪与 3 至 5 连引号闭合规则）、字面字符串 `'...'` 与多行字面字符串 `'''...'''`；严格拒绝 TOML v1.0.0 禁止的控制字符与孤立 `\r`。
  - 支持十进制、下划线分隔符及 `0x`/`0o`/`0b` 64 位有符号整数（在无符号量级空间内精确检查 `INT64_MIN`/`INT64_MAX` 边界并拒绝非法前导零与相邻/首尾下划线），以及浮点（含指数、`+inf`/`-inf`/`nan`）。
  - 严格按 RFC 3339 校验偏移日期时间、本地日期时间（支持 `T`/`t`/空格分隔）、本地日期与本地时间，含公历闰年天数与偏移范围检查。
- **表与表数组状态机（fail-closed）**：解析期在内部树 `Node` 上区分四类表状态（`TblImplicit`、`TblExplicit`、`TblDotted`、`TblInline`）与表数组 `NArrayTbl`：
  - 重复键、重复定义 `[table]`、重定义点分键已建表、向内联表 `{ ... }` 追加子表或键、对静态数组或普通表执行 `[[table]]`、内联表换行或尾逗号均严格拒绝；
  - 解析结束后剥离内部状态元数据，输出干净的 `TomlValue`。

### 2.2 确定性规范序列化（`format_toml`）

- 先输出当前表的标量与非表数组键，再递归输出子表 `[section]` 与表数组 `[[items]]`；纯 ASCII `[A-Za-z0-9_-]` 裸键不加引号，其余键自动按基本字符串转义。
- 有限浮点数保证包含小数点或指数标记（避免如 `1.0` 往返退化为整数），特殊浮点输出规范 `inf`/`-inf`/`nan`；内嵌于普通数组内的表与空表按规范内联/节头输出，保证复杂嵌套 `parse_toml(format_toml(v)) == Ok(v)`。

### 2.3 零宏强类型配置记录与环境变量覆盖

- **`TomlCodec[T]` / `TomlFields[L]` / `TomlRecord[R]`**：
  - 基于 `HNil` / `HCons` 与 `TypeProxy[R]` + `Product.type_field_names`，内置支持 `String`、`Int`、`Float`、`Bool`、`TomlValue`、`Option[T]`、`List[T]` 与任意多层嵌套 `TomlRecord[R]`；
  - 因 TOML v1.0.0 没有 `null` 值，`TomlCodec.to_toml_field` 为 `Option[T]` 返回 `None` 时省略该键，解码时缺键对应 `Ok(None)`，保证编码往返闭环；
  - `decode_toml_record[R](src, strict = false)` 与 `encode_toml_record[R](value)` 零 `impl` 即可工作；`strict = true` 在每一层嵌套记录拒收未知键并报精确点分路径，缺必填字段与类型不匹配均报精确路径。
- **`overlay_env_vars(table, prefix, env_pairs)`**：
  - 纯函数输入环境变量键值对列表，将 `PREFIX_SECTION__FIELD_NAME` 映射为 `["section", "field_name"]`（双下划线分节、单下划线保留在 `snake_case` 字段名内）；
  - 当目标路径已存在时按目标字段原类型严格解析或保留原始字符串，不存在时自动尝试 TOML 标量/数组/内联表解析并在非字面量时回落为 `TString`；中间路径撞非表节点时 fail-closed 报错。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- Native `./bin/dawn test packages/toml`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/toml` 与 ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/toml`，0 泄漏）全部通过；
- `./bin/dawn fmt packages/toml --check`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、24 包清单锁（`site/java-metadata.lock.json` 与 `scripts/native-cli-contract/doc_metadata.py`）与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不内置 `std/io` 读文件或隐式读进程环境变量**：保持全部解析、序列化与 `overlay_env_vars` 100% 纯函数确定性可测，避免引入隐式 `!io` 副作用；调用方可在应用入口读取文件与环境对后传入。
- **不将 `TDatetime` 拆解为时区日历运算库**：TOML v1.0.0 规范已覆盖完整 RFC 3339 语法与日历有效性校验，以 `TDatetime(String)` 保留无损原始字面量足以满足配置往返与校验需求，复杂时区运算留给独立时间包。
- **不提供宽松非标准扩展（如内联表尾逗号、重复键后写覆盖）**：配置解析一旦静默吞错极易在生产环境中掩盖拼写或覆盖事故，严格遵守 TOML v1.0.0 fail-closed 语义。
