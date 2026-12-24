# `packages/authz` 纯 Dawn 零依赖 RBAC / ABAC / Zanzibar ReBAC 统一授权包设计

> 状态：current（2026-12-24）

包名：`packages/authz`（导入路径 `authz/authz`），纯 Dawn 实现（Native / JVM / WASI 一致，零 C FFI，零外部依赖）。

## 1. 背景与目标

现代后端与多租户系统往往同时面临两类授权需求：基于角色与请求属性的策略裁决（RBAC + ABAC，如租户隔离、MFA 要求与显式高危拒绝），以及基于对象关系图的细粒度权限传递（Google Zanzibar ReBAC，如嵌套群组、目录父子继承与 `owner -> editor -> viewer` 蕴含）。若缺少统一且可解释的授权核心，业务层极易退化为分散的 `if` 分支并埋下越权或死循环隐患。

`packages/authz` 达成以下目标：

1. **铁律级默认拒绝与显式拒绝优先**：无匹配 `Allow` 策略一律返回 `Denied`（Default Deny）；任何命中的 `Deny` 规则压倒全部 `Allow`（Explicit Deny Wins）；每次裁决均附带完整可读原因链 `reasons: List[String]` 供审计日志记录。
2. **分层 RBAC + 通配符与 ABAC 条件**：`add_role_inheritance` 在配置期即通过 DFS 拒绝角色继承环；动作支持 `*` 通配，资源路径支持分段 `*` 与 `**` 线性时间 DP 匹配（免疫 ReDoS）；ABAC 条件支持 `subject.*` / `resource.*` / `env.*` 相等、跨属性相等（`AttrEqAttr`）、集合成员、前缀、存在性、整数区间与布尔组合，缺失或非整数属性安全求值为 `false`。
3. **Google Zanzibar 风格 ReBAC（`RebacStore`）**：支持直接关系元组、`UsersetSubject`（如 `group:eng#member`）、`ImpliedBy` 关系蕴含与 `TupleToUserset` 父对象继承；`rebac_check` 与 `rebac_list_objects` 均携带每路径 `visited` 防环集合与 `max_depth` 上限，安全终止于环状群组并输出逐跳 `proof_trace`。

## 2. 架构与关键取舍

### 2.1 配置期防环与线性时间路径通配

- 角色继承图在 `add_role_inheritance` 时执行 `role_reaches(parent, child)` DFS 检环，保证 `RbacEngine` 内部角色图恒为 DAG；
- 资源通配 `match_resource_pattern` 将路径按 `/` 分段后以 $O(P \cdot R)$ 动态规划表匹配 `*` 与 `**`，避免递归回溯在恶意长路径上出现指数爆炸。

### 2.2 Zanzibar 推导路径与环状群组终止

`check_dfs` 按 `obj_type:obj_id#relation` 记录当前递归路径的 `visited` 集合，同时检测 `depth > max_depth`；任何已访问节点直接剪枝返回 `None`，确保环状群组（`group:a#member <-> group:b#member`）在有限步内安全返回 `allowed = false`，且成功推导时逐层拼接 `proof_trace` 形成完整审计证据。

## 3. 公开 API 概览（`authz/authz`）

- 裁决类型：`AuthzError`、`Effect`（`Allow`/`Deny`）、`Decision`（`Allowed`/`Denied`）、`decision_is_allowed`、`decision_reasons`
- RBAC + ABAC：`Condition`、`PolicyRule`、`AuthzRequest`、`make_request`、`RbacEngine`、`rbac_new`、`add_role_inheritance`、`bind_role_policy`、`assign_subject_role`、`rbac_effective_roles`、`rbac_evaluate`
- Zanzibar ReBAC：`ObjectRef`、`obj_ref`、`SubjectRef`、`RelationTuple`、`RelationRule`、`RebacCheckResult`、`RebacStore`、`rebac_new`、`rebac_add_rule`、`rebac_add_tuple`、`rebac_check`、`rebac_list_objects`

## 4. 不做的（理由）

1. **不做外部数据库存储适配器（SQLite / Postgres / Redis）与分布式 Zookie 一致性协议**：保持 `packages/authz` 为零依赖纯函数策略与关系图引擎，调用方可自由将关系元组持久化到任意存储后再加载求值。
2. **不做完整 Zanzibar 集合差/交集重写或策略 DSL 文本解析器**：通过强类型 Dawn ADT 直接构造 `PolicyRule` 与 `RelationRule`，兼顾编译期类型安全与最小包体积。
