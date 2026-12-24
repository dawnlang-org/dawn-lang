# `packages/crdt` 设计文档

> 状态：**current**

## 1. 定位与半格收敛原则

`packages/crdt`（模块 `crdt/crdt`）是纯 Dawn、零外部依赖的分布式逻辑时钟与状态型无冲突复制数据类型（CvRDT）基础包，面向多副本服务、离线优先协同编辑与最终一致性缓存。

所有状态型副本合并操作 `merge` 均严格满足结合半格（Join-Semilattice）三大公理，不仅在外部可观测值上等价，而且通过规范排序与因果裁剪保证内部不可变表示同样逐字段相等：

- 交换律：`merge(a, b) == merge(b, a)`；
- 结合律：`merge(merge(a, b), c) == merge(a, merge(b, c))`；
- 幂等律：`merge(a, a) == a`。

## 2. 分布式逻辑时钟

- **向量时钟 `VClock`**：记录各副本严格正整数计数，提供 `vclock_increment`、`vclock_merge` 与偏序判定 `vclock_compare`（`Equal`/`Before`/`After`/`Concurrent`）。
- **混合逻辑时钟 `HlcTimestamp`（Kulkarni et al. 2014）**：以 `(physical_ms, logical, node_id)` 提供严格全序 `hlc_compare`；`hlc_tick` 与 `hlc_receive` 推进物理/逻辑分量，并在远端物理时钟超前本地墙钟超过 `max_drift_ms` 时 fail-closed 返回 `Err(ClockDriftExceeded)`。

## 3. 状态型 CvRDT 家族

- **`GCounter` 与 `PnCounter`**：分别通过单向每副本取最大值与正负双计数器差值实现无协调计数，负增量严格返回 `Err(NegativeDelta)`。
- **`LwwRegister[T]` 与 `LwwMap`**：以 `HlcTimestamp` 全序决胜，旧时间戳回写自动忽略，删除以 `None` 墓碑保留因果覆盖能力。
- **`MvRegister[T]`**：采用因果上下文（`summary: VClock`）裁剪保留并发兄弟值（类似 Dynamo）。合并时若某条目同时存在于两端或尚未被对端 `summary` 支配则保留，后续写入推进 `summary` 后自动将多个冲突值收口为单值。
- **`OrSet`**：采用唯一因果标签 `replica:seq` 与墓碑集实现严格 add-wins 语义，支持同一元素删除后再次添加而不被历史墓碑吞噬。

## 4. RGA 协同文本 CRDT（`RgaText`）

`RgaText` 将每个字符节点记录为 `(id = (clock, replica), parent, ch, deleted)` 森林，使 `rga_merge` 退化为纯节点表并集与墓碑逻辑或（天然满足半格三大公理）。线性化时对每个父节点的直接子节点按 `(clock DESC, replica DESC)` 排序并执行前序深度优先遍历，保证并发同位插入在任意合并顺序与重复投递下 100% 收敛且不发生连续键入交错。

## 5. 不做的（理由）

- **不内置网络反熵同步协议（Gossip/RPC/WebSocket）与存储落盘**：保持纯内存零依赖边界，调用方可自由与 `std/net`、`packages/web`、`packages/mqtt` 或 `packages/sqlite` 组合。
- **不做操作型 CmRDT（需要可靠恰好一次因果广播层）**：状态型 CvRDT 对乱序、重复与临时断网天然免疫，更契合无额外传输假设的通用基础包定位。
- **不内置垃圾回收（GC）墓碑压缩协调协议**：墓碑安全裁剪依赖全局成员视图与稳定性共识，属于集群管理层职责而非纯数据结构层职责。
