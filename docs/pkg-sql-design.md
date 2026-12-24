# packages/sql 设计文档

> 状态：current（2026-12-24，纯 Dawn 零外部依赖多方言参数化安全 SQL 查询构建器与词法器）

## 1. 目标与边界

`packages/sql`（模块路径 `sql/sql`）是纯 Dawn 零外部依赖的多方言参数化安全 SQL 查询构建器与词法器，直接服务 SQLite、PostgreSQL 与 MySQL 后端生态，且在 Native、JVM 与 WASI 三个后端上行为完全一致。

本包负责从 AST 构造层彻底根除值注入与标识符注入，并提供严谨的 SQL 词法切分与脚本分句能力。本包不建立网络连接、不绑定任何数据库 C 驱动，也不做方言特定的 DDL 迁移或 ORM 反射映射（SQLite 绑定与迁移留在 `packages/sqlite`）。

## 2. 安全模型与方言差异

- **值参数化**：所有运行期值都通过 `SqlParam`（`PNull`、`PBool`、`PInt`、`PFloat`、`PString`、`PBytes`）收集到 `BuiltQuery.params`，SQL 文本中只发出占位符：`Sqlite` 与 `Mysql` 发出 `?`，`Postgres` 按参数出现次序发出严格连续的 `$1`、`$2`、...（跨 CTE、`JOIN`、`WHERE`、`HAVING`、`UNION` 与 `ON CONFLICT` 共享单一递增计数器）。
- **标识符白名单转义**：`quote_ident` 与 `quote_qualified` 拒绝空串、NUL 字节（`0x00`）以及任何 ASCII 控制字符（`< 0x20` 或 `0x7F`），并对内部引号执行双写转义（`Sqlite`/`Postgres` 使用 `""`，`Mysql` 使用 `` `` ``），避免在列名或表名位置被闭合注入。
- **空集合与全表误操作防护**：
  - `in_params(expr, [])` 确定性编译为 `1 = 0`，绝不生成非法的 `IN ()` 语法错误。
  - `UpdateQuery` 与 `DeleteQuery` 在缺少 `WHERE` 条件时默认 fail-closed 返回 `UnboundedMutation`，必须显式调用 `update_allow_unbounded` / `delete_allow_unbounded` 才允许全表更新或删除。
  - `limit` / `offset` 为负数、`InsertQuery` 缺少行或行列数与声明列不匹配、`UpdateQuery` 缺少 `SET` 项、MySQL 上使用 `ON CONFLICT` / `RETURNING` 等不支持语法时均 fail-closed 返回结构化 `SqlError`。

## 3. AST、DML 与词法器设计

- **组合式表达式 `SqlExpr`**：支持列引用 `col`/`qcol`、绑定参数 `param`（及 `p_*` 便捷构造）、比较（`eq`/`neq`/`lt`/`lte`/`gt`/`gte`/`like`/`ilike`，其中 `ilike` 在 PostgreSQL 发出 `ILIKE`，在 SQLite/MySQL 发出 `LOWER(a) LIKE LOWER(b)`）、空值判断、范围 `between`、`in_params`、逻辑组合 `and_all`/`or_all`/`not_expr`、聚合函数与别名 `expr_as`。
- **完整 DML + CTE + 集合运算**：`SelectQuery` 支持 `WITH` CTE、`DISTINCT`、四类 `JOIN`、多 `WHERE` 自动 `AND`、`GROUP BY`、`HAVING`、`ORDER BY`（含 `NullsFirst`/`NullsLast`）、`LIMIT`/`OFFSET` 与 `UNION`/`UNION ALL`；`InsertQuery` 支持多行批量插入、`ON CONFLICT DO NOTHING` / `DO UPDATE` 与 `RETURNING`；`UpdateQuery` 与 `DeleteQuery` 支持 `SET`/`WHERE`/`RETURNING`。
- **SQL 词法器与分句器**：`tokenize_sql` 识别单引号/双引号/反引号转义、PostgreSQL `$$...$$` 及 `$tag$...$tag$` 美元引用、单行 `--` 与块注释 `/* ... */`（未闭合时 fail-closed）、数字、标识符、占位符 `?`/`$N` 与运算符；`split_statements` 基于词法流按顶层 `;` 拆句，自动忽略字符串、美元引用与注释内的分号并丢弃空白尾段。

## 4. 不做的（理由）

- 不内置异步驱动或连接池：网络协议与驱动属于上层独立包职责，保持 `packages/sql` 零依赖与纯函数可测试性。
- 不提供原始字符串拼入 `WHERE` 的逃生舱：凡是允许未经校验的原始 SQL 片段混入表达式树的接口都会破坏“构造即无注入”的核心不变量。
- 不在词法器中实现完整 SQL 语法解析器：本包定位为安全查询构造与迁移脚本切分，完整多方言 SQL 解析器复杂度与收益不匹配。
