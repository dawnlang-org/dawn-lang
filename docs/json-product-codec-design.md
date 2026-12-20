# `json/codec`：基于 `derive Product` 与 Supertrait 的零宏类型安全 JSON 编解码设计

> 状态：**current**（2026-12-22 随 `v0.108.0` `seq4` 种子落地，对应 `packages/json` `json3 3.1.0`、`packages/json/src/codec.dawn`）。

## 1. 动机与问题背景

`packages/json`（`json3`）已提供严格遵循 RFC 8259 的纯 Dawn 词法、语法解析与紧凑渲染（保留 64 位精确整数 `JInt`、支持 `Duplicates.Reject` 重复键拒绝与结构化 `JsonError`）。但在 `3.0.0` 及以前，调用方把记录类型转为 `Json` 或从 `Json` 解码回记录类型仍需手工逐字段读写 `map.get`、`match` 与 `JObj`，既重复又容易在嵌套路径报错、缺键与 `null` 区分以及未知字段检查上出现疏漏。

Dawn 的语言设计明确不引入过程宏、变参泛型与运行期反射（`docs/spec.md`）。随着 `derive Product`（[derive-product-design.md](derive-product-design.md)）与轻量静态 Supertrait 蕴含约束（[supertrait-design.md](supertrait-design.md)）进入主干，`packages/json` 可以在不改动既有四个模块（`value.dawn`、`lexer.dawn`、`parser.dawn`、`render.dawn`）、零编译器特化、零运行期反射的前提下，提供独立模块 `json/codec`，与 `sqlite/codec`、`web/extract` 共同构成 Dawn 零宏结构化编解码三件套。

## 2. 核心设计取舍

### 2.1 `ToJson` / `FromJson` 与菱形 Supertrait `JsonCodec`

- `ToJson[T]` 仅要求编码为 `json/value.Json`，`FromJson[T]: Prototype[T]` 承接解码并静态蕴含 `Prototype[T]`。
- `JsonCodec[T]: ToJson[T] + FromJson[T]` 组成静态菱形 Supertrait 层级（`JsonCodec -> ToJson + FromJson -> Prototype`），并连同 `impl[T: JsonCodec] JsonCodec[Option[T]]`、`impl[T: JsonCodec] JsonCodec[List[T]]` 一起闭合。泛型函数只需写 `[T: JsonCodec]` 即可同时调用 `to_json_string`、`from_json_string` 与 `prototype()`，无需重复书写多条约束。
- 与 `web/extract` 保持一致，`Prototype[T]` 为解码阶段提供无副作用的内存占位值以调用 `Product.field_names(proto)`；容器实例 `Option[T]` 与 `List[T]` 短路返回 `None` 与 `[]`，保证递归记录模式也必然终止。

### 2.2 精确数值语义、缺键与显式 `null` 区分

- `FromJson[Int]` 只接受 `JInt` 而拒绝带小数或指数的 `JNum`，严格延续 `packages/json` 不静默截断 64 位整数的核心契约；`FromJson[Float]` 接受 `JNum` 及 `JInt` 拓宽。
- `FromJson.from_json_field(path, Option[Json], opts)` 将对象成员缺键（`None`）与显式 `null`（`Some(JNull)`）分离：必填类型继承默认实现，缺键报 `MissingField`、显式 `null` 报 `TypeMismatch`；`Option[T]` 覆写该方法使缺键与显式 `null` 均返回 `Ok(None)`，而内部类型不匹配（如 `note: 123`）仍精确定位到对应字段路径并报 `TypeMismatch`。

### 2.3 贯穿嵌套层的严格模式（`DecodeOptions.strict`）与路径诊断

- `DecodeOptions` 携带 `strict: Bool`（默认 `false`，兼容演进中的额外字段）与 `duplicates: Duplicates`（默认 `Reject`，透传给 `json/parser.parse` 阻止重复键走私）。
- 将 `opts: DecodeOptions` 贯通至 `FromJson.from_json_at`、`from_json_field` 与 `FromJsonFields.from_json_fields`：当调用方传入 `strict = true` 时，未知键校验自动下传到每一层嵌套记录、`Option[R]` 与 `List[R]`，按输入对象键的插入顺序确定性返回第一个多余键的 `UnknownField(name)` 及完整点分路径（如 `shipping.legacy`、`items[0].bogus`）。
- 全部解码错误统一收口为结构化 `CodecError { kind, path, message }`，覆盖 `MissingField`、`TypeMismatch`、`NotAnObject`、`UnknownField(name)`、`ParseFailure(error)` 与 `SchemaMismatch`，路径覆盖顶层（`""`）、点分嵌套（`billing.zip`）与数组下标（`[1]`、`items[1].qty`）。

### 2.4 一行式记录 `impl` 与零 `impl` 桥接双入口

Dawn 采用擦除字典传递且刻意不支持 blanket impl（`impl[R: Product] FromJson[R]`）或关联类型约束。为此 `json/codec` 同时提供两套互补入口：

1. **可复用与嵌套记录**：为记录补全四条一行委托 `impl`（`Prototype`、`ToJson`、`FromJson`、`JsonCodec`，分别转发至 `from_product(prototype())`、`encode_product`、`decode_product_at`），即可在任意嵌套记录、`Option[R]`、`List[R]` 与泛型 `[T: JsonCodec]` 中无缝复用，并直接使用 `encode_record`、`decode_record`、`to_json_string`、`from_json_string`。
2. **一次性轻量记录**：直接调用 `encode_product`、`decode_product`、`product_to_json_string`、`product_from_json_string`（先传 `x => to_product(x)` 再传 `r => from_product(r)`，由左到右类型检查从 `R` 推出 `L = R.Repr`），零 `impl` 即可工作。

### 2.5 为什么留在 `packages/json` 且与 `selfhost` 零冲突

- `selfhost` 仅消费 `json/value`、`json/parser` 与 `json/render`，新增的 `json/codec` 依赖 `derive Product` 与静态 supertrait，随 `v0.108.0`（`seq4`）种子晋级正式落地主干；既有四个模块一字节未动，`version` 由 `3.0.0` 平滑微升至 `3.1.0`（包标识保持 `json3`），完全向后兼容。

## 3. 不做的（理由）

1. **不做字段重命名标签、跳过空字段或自定义默认值注解**：Dawn 没有过程宏与字段级属性注解；当线协议字段名与 Dawn 标识符冲突（如保留字或连字符命名）或需要省略 `None` 字段时，直接对该类型手写 `ToJson`/`FromJson` 即可，不为此在核心语言引入注解语法。
2. **不做 `enum` 和类型的统一派生规则**：`derive Product` 仅面向单构造器记录；和类型在 JSON 中的编码形式（内部标签、相邻标签、外部标签、无标签）因业务协议而异，留给调用方按自身协议显式实现 `ToJson`/`FromJson`。
3. **不在 `json/codec` 中引入 HTTP/SQL 或反射耦合**：保持 `packages/json` 仅依赖 `std`，使 `packages/web`、`packages/llm`、`packages/safetensors` 及任意纯 Dawn 命令行/服务端程序均可无负担消费。
4. **不将 `strict = true` 设为默认**：多数 JSON 协议需要向后兼容新增可选字段，因此默认忽略未知键而默认拒绝重复键（`duplicates = Reject`），严格模式通过显式 `strict = true` 或 `strict_options()` 按需开启。
