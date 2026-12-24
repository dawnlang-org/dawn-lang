# `packages/jsonpath` 纯 Dawn IETF RFC 9535 JSONPath 规范查询引擎设计

> 状态：current（2026-12-24）

包名：`packages/jsonpath`（导入路径 `jsonpath/jsonpath`），纯 Dawn 实现（Native / JVM / WASI 一致，零 C FFI，仅依赖同仓 `packages/json`）。

## 1. 背景与目标

JSON 文档路径查询与条件筛选是配置管线、API 网关、策略规则与 Agent 工具链的高频基础能力。早期社区 JSONPath 实现（Goessner 方言）在空白、负索引、数组切片、过滤表达式类型及结果路径格式上分歧严重。2024 年发布的 IETF RFC 9535 为 JSONPath 确立了完整形式文法与语义标准。

`packages/jsonpath` 严格按照 RFC 9535 从零实现，达成以下目标：

1. **严格遵循 RFC 9535 正式文法与类型检查**：支持根节点 `$`、子段（`.name`/`.*`/`[...]`）、后代段（`..name`/`..*`/`..[...]`）及全部 5 类选择器（单双引号名称选择器含 `\uXXXX` UTF-16 代理对、通配符 `*`、I-JSON 安全范围整数索引、正/负/零步长数组切片、逻辑过滤选择器 `[?...]`），并在解析期即拦截缺失 `$`、前导零 `[01]`、负零 `[-0]`、`.` 后非法空白、比较表达式中的非奇异通配符/后代查询及非法裸字面量测试。
2. **标准 Normalized Path 输出（RFC 9535 §2.7）**：每个 `NodeMatch` 携带规范化路径（如 `$['store']['book'][0]['author']`），成员名统一按单引号规范转义（`\b`/`\f`/`\n`/`\r`/`\t`/`\'`/`\\` 及控制字符 `\u00xx`）。
3. **标准过滤语义与内置函数扩展（RFC 9535 §2.3.5 / §2.4）**：完整实现 `Nothing == Nothing` 为 `true`、对象键序无关的深度结构相等、`1 == 1.0` 跨 `JInt`/`JNum` 数值相等、异类型 `<` 返回 `false` 而不报错，以及 `length(v)`（字符串按 Unicode 标量数）、`count(nodes)`、`value(nodes)`（仅单节点取值，其余返回 `Nothing`）。
4. **Fail-Closed 资源限额**：`QueryLimits` 同时限制 `max_depth`、`max_results` 与 `max_steps`，在 `$..*..*` 等组合爆炸查询耗尽 CPU 或内存前确定性返回 `JsonPathError`。

## 2. 架构与关键取舍

### 2.1 基于 Unicode 标量列表的纯递归下降解析器

`parse_query` 先通过 `std/str.code_points` 将查询串展开为 Unicode 标量值列表 `List[Int]`，再以代码点偏移 `pos` 驱动纯递归下降解析：

- 索引与切片的分支消歧、过滤表达式中奇异查询比较与存在性测试的消歧均可 O(1) 前瞻，无需回滚可变状态；
- `JsonPathError.offset` 直接报告精确代码点位置，解析深度上限 `MAX_PARSE_DEPTH = 64` 防止恶意多层括号爆栈；
- 整数解析采用防溢出上界检查 `acc > (MAX_SAFE_INT - d) / 10`，将索引与切片边界严格限制在 I-JSON 范围 `[-(2^53) + 1, (2^53) - 1]`，零 C UBSan 有符号溢出风险。

### 2.2 求值状态与切片防溢出

求值器将步数计数 `EvalState` 显式贯通全部选择器、后代前序遍历与过滤子查询。数组切片严格按 RFC 9535 §2.3.4.2.2 规范化正/负 `step` 边界，并在步进累加前做防溢出守卫（`i > upper - step` / `i < lower - step`），避免极大步长引发 64 位整数溢出。

## 3. 公开 API 概览（`jsonpath/jsonpath`）

- 类型：`JsonPathError`、`QueryLimits`、`JsonPathQuery`（不透明预编译查询）、`NodeMatch(path, value)`
- 限额：`default_limits`
- 解析与求值：`parse_query`、`query_compiled`、`query`、`query_values`、`query_paths`、`query_first`、`exists`

## 4. 不做的（理由）

1. **不做非标准脚本扩展与旧方言语法**：如 `(...)` 脚本求值、`^` 父节点操作符、`~` 属性名提取器或非标准正则运算符 `=~`，这些扩展破坏可移植性与纯函数沙箱保证，在解析期 fail-closed 拒收。
2. **不做原位 JSON 修改器（JSONPath Update）**：RFC 9535 仅定义只读查询；结构化补丁更新由同仓 `packages/json` 的 RFC 6901/6902/7396 `json/patch` 承担，调用方可通过 `NodeMatch.path` 组合使用。
