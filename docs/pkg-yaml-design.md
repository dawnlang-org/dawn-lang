# `packages/yaml` 纯 Dawn YAML 1.2 Core Schema 解析、序列化与零宏记录编解码设计

> 状态：current（2026-12-24）

## 1. 背景与目标

CI 工作流（GitHub Actions）、容器编排（Docker Compose）、OpenAPI 3.1 规范与模型配置普遍采用 YAML，此前仓库内缺乏独立、可复用且遵循 YAML 1.2 Core Schema 语义的纯 Dawn 解析与序列化基础包。

`packages/yaml`（模块 `yaml/yaml`）仅依赖仓库内本地纯 Dawn 包 `packages/json`，以零 C FFI、零外部依赖实现 YAML 1.2 Core Schema 解析器、多文档流读取、防指数爆炸的锚点/别名/合并键展开、可读规范序列化器、`Json` 双向转换以及零宏 `Product` 强类型记录编解码，在 Native、JVM 与 WASI 三端语义完全一致。

## 2. 核心设计

### 2.1 数据模型、资源配额与严格 YAML 1.2 Core Schema

- **公开类型**：`YamlValue`（`YNull`、`YBool(Bool)`、`YInt(Int)`、`YFloat(Float)`、`YString(String)`、`YSeq(List[YamlValue])`、`YMap(List[(String, YamlValue)])`）、`YamlError(line, col, message)` 与资源限额 `YamlLimits(max_depth, max_nodes, max_alias_expansions, max_bytes)`（`default_limits()` 默认 `max_depth = 64`、`max_nodes = 50000`、`max_alias_expansions = 1000`、`max_bytes = 4194304`）。
- **彻底规避 YAML 1.1 挪威问题**：仅对未加引号的普通标量执行 YAML 1.2 Core Schema 判定：`null`/`Null`/`NULL`/`~`/空值归 `YNull`；仅 `true`/`True`/`TRUE` 与 `false`/`False`/`FALSE` 归 `YBool`（`NO`/`yes`/`no`/`on`/`off` 严格保留为 `YString`）；十进制、`0x` 十六进制与 `0o` 八进制归 `YInt`；常规浮点及 `.inf`/`-.inf`/`.nan` 归 `YFloat`。
- **块级与行内语法**：完整支持任意嵌套块映射与块序列（含紧凑 `- key: val` 及映射键下零缩进同级序列）、跨行行内 `{...}`/`[...]`、`#` 注释、UTF-8 BOM 剥离、`---`/`...` 多文档流、单双引号转义（含 `\xXX`/`\uXXXX`/`\UXXXXXXXX` 代理码点拒收），以及字面块 `|` 与折叠块 `>`（完整支持默认 clip、`-` strip、`+` keep 与显式缩进数字如 `|2`/`>2`）。

### 2.2 锚点、别名、合并键与防炸弹安全模型

- **作用域与合并语义**：每篇 `---` 文档维护独立锚点表，支持 `&anchor`、`*alias` 与未加引号的 `<<: *base` / `<<: [*a, *b]` 映射合并；当前映射显式键优先于合并键，合并列表按从左到右优先，带引号的 `"<<"` 保持普通字面键。
- **防御 Billion Laughs 与循环引用**：每次展开 `*alias` 均递减全局 `max_alias_expansions` 计数并按目标子树节点总数计入 `max_nodes`（短路计数，绝不越界构造膨胀树），同时检测当前活跃锚点栈以立即拦截 `&a [*a]` 等循环别名；解析器同步严格拒收 Tab 缩进、同级重复键与缩进错位，全部返回精确 1-based `line:col` 错误。

### 2.3 规范序列化、`Json` 互转与零宏 `Product` 记录编解码

- **`emit_yaml` / `emit_yaml_documents`**：默认输出 2 空格可读块风格；凡空串、首尾空白、含控制符或特殊语法字符以及可能被 Core Schema 误判为布尔/空/数值的字符串均自动转义并双引号包裹，保证 `parse_yaml(emit_yaml(v)) == Ok(v)` 100% 无损往返。
- **`yaml_to_json` / `json_to_yaml`**：将 `YamlValue` 与 `json/value.Json` 无损桥接，`yaml_to_json` 对 JSON 无法表达的 `NaN` 与 `+/-Inf` 严格 fail-closed 报错。
- **`decode_yaml_record[R]` / `encode_yaml_record[R]`**：直接复用 `json/codec` 的 `Product`、`TypeProxy[R]` 与关联类型约束，对任意 `derive Product` 记录（含 `JsonRecord[Sub]` 多层嵌套与 `strict = true` 未知键拒收）实现零 per-type `impl` 的强类型 YAML 编解码。

## 3. 验证概况

本包全部验证均在纯本机 CPU 与零 C FFI 下完成：

- Native `./bin/dawn test packages/yaml`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/yaml` 与 ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/yaml`，0 泄漏 0 UB）全部通过；
- `./bin/dawn fmt packages/yaml --check`、`./bin/dawn test site`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、25 包清单锁与 `scripts/native-cli-contract/doc_metadata.py` 逐字节对拍以及 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不支持非字符串复杂映射键（如序列或映射作键）**：服务配置、OpenAPI、JSON 桥接与 `Product` 记录编解码均以字符串键为核心语义；限定 `YMap(List[(String, YamlValue)])` 使数据模型简洁并天然与 `Json` 同构。
- **不实现自定义 `!tag` 任意类型反序列化**：YAML 任意标签构造是历史上多起远程代码执行漏洞的根源，本包严格限定在安全封闭的 YAML 1.2 Core Schema 内。
- **不兼容 YAML 1.1 隐式布尔与六十进制字面量**：拒绝将 `NO`/`yes`/`on`/`off` 或 `12:34` 隐式转布尔或秒数，彻底消除挪威问题等静默数据损坏风险。
