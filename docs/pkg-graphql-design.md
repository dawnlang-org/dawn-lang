# `packages/graphql` 纯 Dawn 零依赖 GraphQL（October 2021）词法、解析、静态校验与格式化设计

> 状态：current

## 1. 背景与定位

API 网关查询校验、持久化查询（Persisted Queries）规范化哈希、查询深度/字段数防 DoS 限流以及代码生成工具链都离不开完整的 GraphQL 文档解析与静态分析。本包 `packages/graphql`（公开模块 `graphql/graphql`，零外部依赖）严格按 GraphQL October 2021 规范实现词法分析、Executable + SDL 完整 AST 解析、规范 §5 核心静态校验、查询复杂度估算、规范格式化与压缩，在 Native、ASan 与 JVM 后端输出逐字节一致。

## 2. 核心设计取舍

### 2.1 规范词法器与 BlockString 去缩进算法
- 严格区分 GraphQL 忽略字符（空白、逗号 `,`、BOM、`#` 注释），对字符串字面量支持 `\uXXXX`（含 UTF-16 代理对合成）与 October 2021 新增的 `\u{...}` 变长标量转义，并拒绝未转义换行与非法孤立代理。
- 完整实现规范 §2.9.4 `BlockStringValue` 算法：将 `\"""` 反转义为 `"""`、统一 `\r\n`/`\r` 为 `\n`、计算除首行外所有非空行的最小公共前导空白并统一剥离、裁剪首尾空白行。
- 全部词法与语法错误均携带精确 1-based `line` 与 `col`。

### 2.2 Executable + SDL 统一 AST 与防 DoS 限额
- 引入 `ParseLimits`（`max_depth`、`max_tokens`、`max_nodes`）并在词法扫描与递归下降解析全程计数拦截，防止恶意深层嵌套查询（如 10,000 层 `{ a { a { ... } } }`）耗尽栈或内存。
- `VInt` / `VFloat` 保留原始词法文本以实现 `parse -> print -> parse` 与 `parse -> minify -> parse` 100% 精确往返，避免浮点舍入漂移；输入对象字面量 `VObj` 在解析期与校验期双重拒绝重复键。
- 同时覆盖 Executable（操作、变量、别名、指令、命名/内联 Fragment）与完整 Type System SDL（Schema、Scalar、Object、Interface、Union、Enum、InputObject、Repeatable Directive 与 Description）。

### 2.3 规范 §5 静态校验与复杂度度量
- `validate_document(doc)` 通过 3 色 DFS 检测任意长度直接/间接 Fragment 循环（`A -> B -> C -> A`），沿可达 Fragment 闭包传递追踪 `$var` 使用情况，同时校验操作唯一性、唯一匿名简写操作、Fragment 唯一/已定义/已使用、变量唯一/已声明/已使用、字段与指令参数唯一性以及输入对象键唯一性。
- `query_depth(doc)` 与 `field_count(doc)` 在带防环保护的前提下展开 Fragment 计算最大嵌套深度与总展开字段数，直接服务 API 网关查询预算控制。

## 3. 验证与实测数据

- **Executable + SDL 双向往返测试**：对含别名、多指令、变量默认值、Named/Inline Fragment、BlockString 公共缩进剥离与全部 SDL 类型的复合文档执行 `parse -> print -> parse` 及 `parse -> minify -> parse`，验证 AST 逐字段结构等价。
- **静态校验正反例与防 DoS 负控**：覆盖 3 节点间接 Fragment 环、经 Fragment 传递使用 `$var`、匿名与命名操作混排、重复参数/重复变量/未用 Fragment/重复输入对象键、深层嵌套超 `max_depth`、非法转义、未闭合 BlockString 与精确 `line:col` 断言。
- **三端门禁**：Native、JVM、ASan+UBSan+LSan（0 泄漏、0 UB）及 26 包 `doc_metadata.py` 逐字节对拍全绿。

## 4. 不做的（理由）

- **不内置 GraphQL 运行时执行引擎（Resolver / DataLoader / Subscription 推送）**：执行调度强依赖具体业务类型系统、数据库或网络 I/O；本包聚焦纯无副作用的前端语言处理与静态校验，方便接入任意服务端框架或 CLI 工具。
- **不做完整跨 Schema 类型推导校验（如字段返回类型与变量输入类型逐一比对）**：Schema 级类型检查可在本包既有 SDL + Executable AST 之上按需叠加，不与核心语法/结构静态校验耦合。
