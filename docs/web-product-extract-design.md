# `web/extract`：基于 `derive Product` 与 Supertrait 的零宏类型安全请求提取与 JSON 编解码设计

> 状态：**current**（2026-12-20 落地，对应 `packages/web` `10.2.0`、`packages/web/src/extract.dawn`）。

## 1. 动机与问题背景

在 `packages/web` 既有 API 中，业务处理函数读取 query、form 与 JSON 请求体时需要逐字段手工调用 `query(req, ...)`、`parse_int`、`parse_form`、`map.get` 与 `match j { JStr(s) -> ... }`，拼装响应时也要逐字段构造 `JObj(map.from([...]))`。这种手工胶水既冗长，又容易在字段改名、缺失校验、`Option` 与 `null` 区分、以及重复键拒绝上引入隐性疏漏。

Dawn 的语言设计明确不引入过程宏、变参泛型与运行期反射（`docs/spec.md`）。随着 `derive Product`（[derive-product-design.md](derive-product-design.md)）与轻量静态 Supertrait 蕴含约束（[supertrait-design.md](supertrait-design.md)）落地，`packages/web` 可以在 100% 纯 Dawn、零编译器特化、零运行时开销的前提下，提供面向记录类型的声明式提取与 JSON 对象编解码。

## 2. 核心设计取舍

### 2.1 为什么引入 `Prototype[T]` 作为解码 trait 的 supertrait

`Product.field_names(r: R) -> List[String]` 按 Dawn 无调用点显式类型参数的原则接收一个值实参 `r: R`。在编码阶段调用方已持有 `r: R`，但**解码阶段尚未构造出 `R`**。

为在不改动编译器或引入幽灵类型代理的前提下读取声明序字段名，本模块定义极简的 `Prototype[T]` trait，并让 `FromParam[T]`、`FromParamList[L]`、`FromJsonVal[T]`、`FromJsonFields[L]` 通过静态 supertrait 继承它：

1. 标量实现返回纯内存占位值（`0`、`0.0`、`false`、`""`、`JNull`），无 IO、无 panic。
2. 容器实现 `impl[T] Prototype[Option[T]]` 与 `impl[T] Prototype[List[T]]` 直接返回 `None` 与 `[]`，不递归调用元素类型的 `prototype()`，因此即使存在递归树形 DTO 也能保证终止。
3. 积链表实现 `HNil` / `HCons[H: Prototype, T: Prototype]` 与 `from_product(prototype())`（或 `product_prototype(x => to_product(x), r => from_product(r))`）组合出临时 `R` 值，仅用于调用 `field_names(proto)`。

### 2.2 为什么保留一行式 record impl 与零 impl `*_product` 桥接双入口

Dawn 采用擦除字典传递，不支持 blanket impl（`impl[R: Product] FromJsonVal[R]`）与关联类型约束（`where R.Repr: FromJsonFields`）。因此泛型入口 `extract_query[R: FromParams]`、`extract_json_body[R: Product + FromJsonVal]`、`encode_json_record[R: Product + ToJsonVal]` 需要由具体记录上的 trait 见证提供字典：

- **可复用与嵌套记录**：为记录写一行委托至 `decode_product_params` / `decode_product_json_at` / `encode_product_json` / `from_product(prototype())` 的 `impl`，即可同时作为顶层请求/响应 DTO，也可任意嵌套在另一记录、`Option[R]` 或 `List[R]` 字段中。
- **一次性轻量记录**：直接调用 `extract_query_product`、`extract_form_product`、`extract_json_body_product` 或 `json_product_response`（传入 `x => to_product(x)` 与 `r => from_product(r)`；先传 `project: fn(R) -> L` 让左到右实参检查从 `R` 急切归约并求解 `L = R.Repr`），零 `impl` 即可工作。

### 2.3 `Option[T]` 缺键与显式 `null` 的精确区分

`FromJsonVal[T]` 提供带默认体的 `from_json_field(path: String, v: Option[Json]) -> Result[T, ExtractError]`：

- 所有必填类型（`Int`、`Float`、`Bool`、`String`、`List[T]`、`Json` 及嵌套记录）直接继承默认体：键缺失（`None`）报 `MissingField`，显式传 `null`（`Some(JNull)`）走 `from_json_val` 报 `InvalidValue`，两者错误类别严格区分。
- `Option[T]` 覆写 `from_json_field`：键缺失与显式 `null` 均返回 `Ok(None)`；若字段存在且非 `null` 但类型不匹配（例如 `bio: 123`），精确返回 `InvalidValue` 与字段路径 `bio`。

### 2.4 重复键拒绝与数值保真

- `extract_json_body` 与 `extract_json_body_product` 固定调用 `json/parser.parse(raw, duplicates = Reject)`，拒绝同名重复键并把冲突键名回填到 `ExtractError.field`，防止跨代理的参数/字段走私。
- `FromJsonVal[Int]` 仅接受 `JInt` 而拒绝带小数/指数的 `JNum`，避免静默截断；`FromJsonVal[Float]` 接受 `JNum` 与 `JInt` 拓宽；`FromParam[Float]` 额外校验有限性（`f - f == 0.0`），拒绝 `NaN`/`Infinity`。
- 编码阶段 `ToJsonFields` 按 `Product.field_names(r)` 声明顺序写入 `Map[String, Json]`，经 `json/render.render` 输出确定性字段顺序的紧凑 JSON。

### 2.5 错误模型与既有 `web/types` 契约对齐

- `ExtractError` 携带 `kind: ExtractErrorKind`（`MissingField`、`InvalidValue`、`MalformedBody`、`NotAnObject`、`SchemaMismatch`）、精确字段路径 `field`（支持嵌套路径如 `address.zip`、`items[1].qty`）与人类可读 `message`。
- `extract_error_to_http` 与 `extract_to_http`（默认 `status = 400`，可按需传 `422`）将其映射为带机读 `code`（`extract.*`）的 `HttpError`，业务 handler 可用 `?` 直接透传。
- `json_record_response` 与 `json_product_response` 遵循 `web` v9 约定携带默认参数 `at: Loc = caller()` 并透传给 `json_response`，非法状态码 panic 归因到业务调用点。

## 3. 不做的（理由）

1. **不做字段重命名标签（如 `#[serde(rename = "...")]`）或默认值注解**：Dawn 没有过程宏与字段级元数据属性；若线协议字段名与 Dawn 标识符冲突（如保留字 `type` 或连字符字段），业务方仍可对单个记录手写 `FromJsonVal`/`ToJsonVal` 或局部映射，不为此向核心语言引入注解语法。
2. **不做严格拒绝未知字段（`deny_unknown_fields`）默认模式**：HTTP query/form 与演进中的 JSON API 通常需要向前兼容额外字段（例如统计参数或客户端灰度字段）；未知字段默认忽略，安全边界由重复键拒绝（`duplicates = Reject`）与路径/body 上限守护。
3. **不在 `packages/json` 引入 `web` 依赖或迁移 `packages/json` 公开面**：`packages/json` 是 `selfhost` 生态的基础包，本模块留在 `packages/web` 内消费 `packages/json`，保持包依赖图单向且零扰动 `selfhost` 种子纪律。
4. **不在本模块支持 `enum` 和类型派生编解码**：`derive Product` 仅面向单构造器记录，和类型（tagged union）JSON 形态在各业务协议间差异极大（内部标签、相邻标签、无标签等），留给业务方按协议显式实现 `FromJsonVal`/`ToJsonVal`。
