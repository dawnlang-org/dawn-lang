# `packages/raft` Sans-I/O Raft 分布式共识引擎与确定性仿真设计

> 状态：current（2026-12-24）

包名：`packages/raft`（导入路径 `raft/raft`），纯 Dawn 实现（Native / JVM / WASI 一致，零 C FFI，零外部依赖）。

## 1. 背景与定位

Dawn 已有嵌入式存储 `packages/kv` 与并发/网络基础能力，但在构建多副本强一致状态机时缺少核心共识协议层。传统将网络套接字、定时器与磁盘 WAL 耦合在共识状态机内部的做法难以做确定性分区与时序故障注入。

`packages/raft` 遵循 Ongaro & Ousterhout（2014）Raft 论文及博士论文第 9.6 节 Pre-Vote 扩展，采用纯 Sans-I/O 不可变状态机架构，使共识逻辑与传输层、存储层完全解耦，并内置确定性多节点仿真器 `ClusterSim`，可直接作为 Dawn 分布式底座复用。

## 2. 核心设计

### 2.1 Sans-I/O 状态机与显式动作表

`RaftNode` 以 `pub opaque type` 封装持久化与易失状态，绝不直接调用时钟、网络或文件接口。全部外部驱动仅通过 5 个纯函数入口：

- `node_new(cfg)`：fail-closed 校验配置（拒绝空 `peers`、非正或重复节点 ID、自身不在 `peers`、`heartbeat_interval <= 0` 及 `election_timeout <= heartbeat_interval`）。
- `node_tick(node)`：推进一个逻辑时钟滴答，Leader 按 `heartbeat_interval` 广播心跳或快照，非 Leader 超时发起 Pre-Vote 或选举。
- `node_step(node, from_id, msg)`：处理 `RequestVote`/`RequestVoteResp`/`AppendEntries`/`AppendEntriesResp`/`InstallSnapshot`/`InstallSnapshotResp` 六类 RPC，忽略未知或自发消息。
- `node_propose(node, command)`：仅 Leader 追加当前任期日志并触发复制；非 Leader 返回 `Err(NotLeader(known_leader))`。
- `node_compact_log(node, up_to_index, snapshot_data)`：仅允许截断 `last_included_index < up_to_index <= commit_index` 的已提交前缀。

每次转移返回更新后的 `RaftNode` 与有序 `List[RaftAction]`（`SendMsg`、`CommitEntries`、`PersistState`、`InstallSnapshotAction`），由宿主按自身存储与传输模型执行。

### 2.2 四项安全与活性机制

1. **Election Safety**：投票前严格校验候选者日志不落后于自身（`(last_term > my_term) || (last_term == my_term && last_index >= my_index)`），单任期单节点至多投出一票。
2. **Pre-Vote（§9.6）**：开启 `enable_prevote` 后，超时节点先进入 `PreCandidate` 以 `current_term + 1` 探询多数派可达性，不递增自身 `current_term` 也不修改 `voted_for`；接收方在存在活跃健康 Leader 时拒绝 Pre-Vote 且绝不因 Pre-Vote 退位。分区少数派在网络恢复时不会携带虚高任期打断健康 Leader。
3. **Figure 8 Commit Safety 铁律**：Leader 绝不靠多数派副本数直接提交旧任期日志；仅当 `term_at(N) == current_term` 且 `N` 复制至多数派时才推进 `commit_index = N`，间接提交前序旧任期条目。选举成功后不自动插入空操作条目，使客户日志索引与提案一一对应且可直接验证 Figure 8 边界场景。
4. **Log Matching、快速回退与快照兜底**：收到更高任期消息立即退回 `Follower` 并清空 `voted_for`；`AppendEntries` 在遇到不同任期冲突时截断覆写，遇到相同任期条目绝不截断后续合法日志；失败响应携带 `(conflict_term, conflict_index)` 加速回退 `next_index`；当 `next_index <= snapshot_meta.last_included_index` 时自动改发 `InstallSnapshot` 同步落后节点，安装后无缝接续 `AppendEntries`。

### 2.3 确定性多节点仿真器与不变量检验

`ClusterSim` 以排序节点 ID 与确定性错峰选举超时构造集群，支持双向分区（`sim_partition`/`sim_heal`）、定向丢包（`sim_drop_next`）、单节点步进与日志压缩，并在全程记录历史任期 Leader 映射与各节点提交历史。`sim_check_invariants` 实时断言：

- **Election Safety**：历史上与当前均不存在同一任期出现两个不同 Leader；
- **Log Structure & Log Matching**：各节点日志索引连续且任期单调不减，任意两节点共享 `(index, term)` 时对应指令及全部共享前缀完全一致；
- **State Machine Safety**：所有已提交索引在全部节点上的 `(term, command)` 完全一致，且 `last_applied <= commit_index <= last_log_index`。

## 3. 不做的（理由）

1. **不做真实网络传输与磁盘 WAL 持久化**：保持纯 Sans-I/O 零依赖使 Native、JVM 与 WASI 行为完全一致，且宿主可自由组合 TCP、HTTP、QUIC 或 `packages/kv` WAL。
2. **不做联合共识（Joint Consensus）动态成员变更与线性一致只读租约（ReadIndex/LeaseRead）**：首版聚焦单配置核心共识安全、Pre-Vote、Figure 8、快速回退与快照同步，后续可在不破坏 `RaftMessage`/`RaftAction` 核心契约的前提下独立扩展。
