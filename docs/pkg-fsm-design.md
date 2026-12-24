# `packages/fsm` 纯 Dawn 确定性状态机、事件溯源回放与 DAG 工作流编排设计

> 状态：current（2026-12-24）

## 1. 背景与目标

网络协议状态机、订单与任务生命周期管理以及多步骤流水线编排都需要编译期/构造期可静态校验的确定性状态机、可审计的事件溯源回放、带失败级联传播的 DAG 调度器以及文档化图谱导出。此前仓库内缺乏独立、零外部依赖的纯 Dawn 状态机与工作流基础包。

`packages/fsm`（模块 `fsm/fsm`）以 100% 纯 Dawn、零外部依赖、零 C FFI 实现上述全部能力，在 Native、JVM 与 WASI 三端语义一致。

## 2. 核心设计

### 2.1 确定性状态机与静态可达性/死锁检验

- **不透明校验句柄（`StateMachine`）**：仅允许通过 `compile_machine(def)` 构造，严格 fail-closed 拦截空状态集、空或重复状态名、非法初始态/终态、引用未定义起止状态的边、空事件名以及同一 `(from, event)` 的重复二义边。
- **静态分析（`analyze_machine`）**：以 `initial` 为起点执行 BFS 遍历得到所有可达状态集合，精准报告所有不可达孤岛状态 `unreachable_states` 与所有非终态但零出边的死胡同/死锁状态 `dead_end_states`。
- **查询原语**：`allowed_events(m, state)` 按字典序确定性返回当前状态允许触发的事件集合，`can_fire` 与 `next_state` 提供 O(1)/O(deg) 迁移查询。

### 2.2 事件溯源运行时、守卫条件与时间旅行回放

- **不可变审计实例（`FsmInstance`）**：每次迁移追加递增序号 `AuditEntry(seq, from, event, to, note)`。`fsm_fire_guarded(m, inst, event, guard_ok, note)` 在守卫为 `false` 时返回 `GuardRejected` 且原实例状态保持不变。
- **时间旅行与回放**：`fsm_replay(m, events)` 从初始态按序重放事件流；`fsm_state_at(m, inst, seq)` 支持 `0`（初始态）至 `len(history)` 的任意历史步状态精确还原，越界序号返回 `InvalidSequence`。

### 2.3 声明式工作流 DAG 调度器（`Workflow`）

- **静态拓扑与无环校验（`workflow_new`）**：校验非空任务集、任务名非空且唯一、所有依赖均存在，并在构造期运行 Kahn 拓扑排序，若已访问节点数小于总任务数则 fail-closed 返回 `CycleDetected`。
- **确定性调度与失败级联**：`workflow_ready_tasks` 按字典序返回全部前置依赖均为 `Succeeded` 的 `Pending` 任务；`workflow_start` 与 `workflow_succeed` 严格校验状态与前置条件；`workflow_fail` 将目标 `Running` 任务置为 `Failed` 后，沿反向依赖图 BFS 将所有传递依赖下游的 `Pending` 任务自动标记为 `Skipped`。

### 2.4 图谱导出（`to_mermaid` / `to_dot`）

- `to_mermaid(m)` 导出标准 `stateDiagram-v2` 源码（含初始箭头 `[*] --> initial`、带可选 `[guard]` 标签的迁移边及终态 `term --> [*]`）。
- `to_dot(m)` 导出标准 Graphviz `digraph fsm` 源码，对节点名与边标签中的反斜杠、双引号和换行做安全转义，终态使用 `doublecircle` 区分。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- 单元测试覆盖订单支付/发货/退款全生命周期状态机与时间旅行回放、`analyze_machine` 精准检出孤岛态与死胡同态、守卫条件拦截、`Workflow` 菱形 DAG 逐步推进、节点失败自动级联 `Skipped`、环依赖 Kahn 拦截、`to_mermaid` 与 `to_dot` 转义输出核验，以及空状态集、重复状态、未定义状态、重复二义边、非法状态迁移与越界时间旅行序号等全套负控；
- Native `./bin/dawn test packages/fsm`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/fsm`、ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/fsm`，0 泄漏 0 UB）、`./bin/dawn test site`、`./bin/dawn fmt packages/fsm --check`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、26 包文档元数据双端逐字节对拍与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不内置层次嵌套状态机（Harel Statecharts）与并行正交区域**：扁平确定性 FSM 加独立 DAG `Workflow` 已清晰解耦协议状态迁移与并发依赖编排，避免状态机语义膨胀。
- **不内置异步回调执行器或定时器超时驱动**：保持 `StateMachine` 与 `Workflow` 为 100% 纯值、零 `!io` 副作用的数据与转换核心，便于测试与事件溯源重放；宿主层可按需结合 `std/io` 驱动任务执行。
- **不内置持久化日志存储格式**：`AuditEntry` 为公开结构体，调用方可自由序列化至 JSON、Protobuf 或 SQLite，不绑定特定存储介质。
