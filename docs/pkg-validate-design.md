# `packages/validate` 组合式数据校验、规范化转换与全路径报错收集设计

> 状态：current（2026-12-24）

包名：`packages/validate`（导入路径 `validate/validate`），纯 Dawn 实现（仅依赖同仓 `packages/json`，Native / JVM / WASI 一致，零 C FFI）。

## 1. 背景与定位（与 JSON Schema 的边界区分）

JSON Schema 面向跨语言静态线协议声明，仅对不可变 JSON 载荷回答合法与否；而在真实 Web API（HTTP 422 表单与请求体）、CLI 参数以及配置边界上，业务层往往需要在一次遍历中同步完成 **清洗规范化（trim、小写化、默认值填充、未知键剥离）**、**安全类型转换（十进制整数与布尔字符串安全转标量）**、**跨字段业务不变量校验** 以及 **全路径报错汇总**。

`packages/validate` 采用 Zod / Pydantic 风格的组合式 Schema 构建器，直接操作 `json/value.Json` 并在单次遍历内输出规范化后的 `Valid(Json)` 或完整 `Invalid(List[ValidationIssue])`。

## 2. 核心设计

### 2.1 全路径报错收集与 RFC 6901 JSON Pointer

- `ValidationIssue(path, code, message)` 的 `path` 严格遵循 RFC 6901 转义规则（`~` 转为 `~0`，`/` 转为 `~1`，根路径为 `""`，数组下标为 `/items/2/price`），`code` 采用机器可读稳定错误码（`invalid_json`、`max_depth`、`type_mismatch`、`required`、`unknown_key`、`too_small`、`too_large`、`invalid_format`、`not_in_enum`、`duplicate_item`、`not_finite`、`not_multiple`、`literal_mismatch`、`invalid_union`、`custom`）。
- 所有容器（`v_object`、`v_array`、`v_record`）均采用错误累加（Error Accumulation），绝不在第一个字段或元素报错时提前终止，并按声明序或排序键序确定性输出，同时提供 `format_issues` 与直接适配 HTTP 422 响应体的 `issues_to_json`。

### 2.2 组合式构建器、对象策略与防炸弹护栏

1. **标量清洗与无溢出转换**：
   - 字符串支持 `str_trim`/`str_lowercase` 先清洗再校验，提供按 Unicode 码点计数的长度约束、前后缀/包含/ASCII/枚举约束以及 6 种内置格式校验器（`FmtEmail`、`FmtUuid`、`FmtIpv4`、`FmtIsoDate` 含公历闰年、`FmtHttpUrl`、`FmtSlug`）。
   - `v_int_coerce` 采用负数累加解析十进制有符号 64 位整数，覆盖 `INT64_MIN..INT64_MAX` 且零 C 有符号溢出 UB，拒绝浮点小数、科学计数法、空白与超界；`v_bool_coerce` 仅接受大小写不敏感 `"true"`/`"false"`；`v_float_coerce` 严格校验字面量并拒绝非有限数。
2. **复合容器与防 Mass Assignment**：
   - `v_object(fields, policy)` 支持 `req_field`/`opt_field`/`default_field` 与三种未知键策略：`StrictKeys`（逐键报 `unknown_key`）、`StripKeys`（自动剥离未声明字段如 `is_admin` 防批量赋值注入）、`PassthroughKeys`（原样透传）。
   - `v_array` 支持长度约束与按规范化结构键判重的 `arr_unique`；`v_record` 支持任意键值字典与键数上下界；`v_discriminated_union(tag_field, variants)` 按判别字段精准路由报错，避免无差别吐出全部无关分支噪声；`v_refine` 在结构合法并完成规范化后执行跨字段业务谓词。
3. **嵌套深度与错误数防炸弹上限**：
   - `ValidateLimits(max_depth = 64, max_issues = 128)` 在深嵌套载荷超限时返回 `code = "max_depth"` 并停止下潜，在大扇出坏载荷上稳定截断至 `max_issues`，杜绝内存与 CPU 放大。

## 3. 不做的（理由）

1. **不做代码生成宏或编译器插件**：保持零宏纯函数式组合器，确保无编译期复杂度膨胀，且 Native/JVM/WASI 语义完全一致；如需强类型记录反序列化，可直接将规范化输出交给 `packages/json/src/codec.dawn`（`derive Product`）。
2. **不做异步外部 I/O 校验（如查库唯一性或远程 DNS 查询）**：保持校验器 100% 纯函数确定性，便于单元测试与无副作用并发复用。
