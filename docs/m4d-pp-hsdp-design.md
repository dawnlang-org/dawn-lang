# Phase M4-d：纯 Dawn `std/net` TCP Rendezvous、2D HSDP 与 4 阶段 `1F1B` 流水线并行设计

> 状态：**current**（在 `packages/llm_gpu` 内新增 `bootstrap.dawn`、`hsdp.dawn` 与 `pp_1f1b.dawn` 三个纯 Dawn 模块，零改动编译器、标准库、`packages/nccl` 与 `packages/tileir`，以纯 `std/net` TCP 彻底去除共享文件系统引导并在 4x NVIDIA H200 `NV18` 上完成 2D HSDP 与 4 阶段 `1F1B` 流水线并行实卡数值与性能验证）

## 1. 动机与总体结构

在 Phase M4-c（1D FSDP2 / ZeRO-2）基础上，迈向完整分布式多卡训练仍需补齐三块正交拼图：

1. **去共享文件系统引导（`llm_gpu/bootstrap`）**：此前多卡引导依赖共享目录 `/tmp/nccl.id` 文件交换，在无共享盘环境或跨机场景下不可用。`bootstrap.dawn` 基于 `std/net` 非阻塞 `epoll` 反应堆实现固定二进制协议帧的纯 Dawn TCP Rendezvous Store 与同步 TCP Barrier，Rank 0 监听 `--master-addr <host:port>` 并等待全部 `world_size - 1` 个唯一工作秩连接后原子广播 128 字节 `ncclUniqueId`，工作秩自带退避重试与超时保护。
2. **2D 混合分片数据并行 HSDP（`llm_gpu/hsdp`）**：纯 1D FSDP 在跨机或双 NUMA 拓扑下需将全层 `AllGather` / `ReduceScatter` 流量推向跨组慢链路。`hsdp.dawn` 经 `packages/nccl.with_split_comm` 正交切分出组内分片通信域 `shard_comm`（大小 `fsdp_size`）与跨组副本通信域 `replica_comm`（大小 `dp_size`），在组内保留双流重叠 `AllGather` + `ReduceScatter` 线性显存分片，在跨组仅对分片梯度执行一次 `AllReduce(NcclAvg)`。
3. **非交错 `1F1B` 流水线并行 PP（`llm_gpu/pp_1f1b`）**：当单层权重或全模型激活受限时，需要跨卡按层切分。`pp_1f1b.dawn` 将全部 Transformer 层均分至 `P` 个阶段，并实现严格 1F1B 微批次调度（预热 -> 稳态 `1F1B` -> 冷却），每阶段仅分配 `min(P - stage, M)` 个激活环形槽，所有稳态双向边界收发均包裹在同一 `nccl.with_group` 中配对 `send_bf16` / `recv_bf16`，从协议层杜绝环形死锁。

## 2. 协议与调度设计要点

### 2.1 纯 Dawn TCP Rendezvous 协议（`bootstrap.dawn`）
- **客户端 Hello 帧（24 字节小端）**：`[magic=0x44574E52, version=1, op, world_size, rank, step]`，支持 `OP_UNIQUE_ID (1)` 与 `OP_BARRIER (2)`。
- **服务端 Reply 帧（16 字节头 + 载荷）**：`[magic, status, step, payload_len]` + `payload`（`OP_UNIQUE_ID` 为 128 字节 `ncclUniqueId`，`OP_BARRIER` 为 0 字节）。
- **连接持有与无泄漏退出**：服务端使用尾递归 + `bracket(s, net_close_stream)` 持有已校验工作秩连接，直至全部 `world_size - 1` 个互异秩到齐后统一写回并释放，天然构成同步屏障；即便命中 `with_timeout` 取消续延，所有已接纳连接仍由 `bracket` 自动关闭，ASan + UBSan + LSan 实测 0 泄漏。
- **负控覆盖**：非法 magic（`STATUS_BAD_MAGIC`）、协议版本错（`STATUS_BAD_VERSION`）、`world_size` 不一致（`STATUS_WORLD_MISMATCH`）、越界秩（`STATUS_RANK_OUT_OF_RANGE`）、重复秩（`STATUS_DUPLICATE_RANK`）、轮次号错（`STATUS_STEP_MISMATCH`）与超时拒绝均在环回 TCP 4-rank 单测中逐一命中。

### 2.2 2D HSDP 正交网格（`hsdp.dawn`）
- 对 `world_size = dp_size * fsdp_size` 与全局秩 `rank`，正交坐标定义为 `dp_rank = rank / fsdp_size`、`fsdp_rank = rank % fsdp_size`。
- `shard_comm` 以 `color = dp_rank, key = fsdp_rank` 切分，负责组内 `AllGather` 权重拼装与 `ReduceScatter(NcclAvg)` 梯度分片平均。
- `replica_comm` 以 `color = fsdp_rank, key = dp_rank` 切分，负责跨副本组对分片梯度执行 `AllReduce(NcclAvg)`，使 `(组内平均) -> (跨组平均)` 精确等价于全局 `world_size` 微批次平均。

### 2.3 非交错 `1F1B` 调度与无死锁配对（`pp_1f1b.dawn`）
- 阶段 `s` 预热前向步数为 `warmup = min(P - 1 - s, M)`，稳态步数为 `steady = M - warmup`，冷却反向步数为 `warmup`。
- 稳态第 `k` 步执行 `Fwd(warmup + k)` 后，对下游 `s + 1` 在单个 `nccl.with_group` 内执行 `PpSendFwdRecvBwd(warmup + k, k)`，与 `s + 1` 完成 `Bwd(k)` 后对上游 `s` 执行的 `PpSendBwdRecvFwd(k, warmup + k)` 形成精确 1 对 1 配对。
- 激活环形槽容量仅需 `num_slots = min(P - s, M)`，下标 `mb % num_slots` 在 `Bwd(k)` 完成瞬间恰好释放给 `RecvFwd(k + P - s)` 复用（零冗余拷贝、零别名冲突）。
- 理论气泡率为 `(P - 1) / (M + P - 1)`（`P = 4, M = 8` 时为 `3/11 = 27.27%`）；纯 Dawn 离散事件模拟器单测验证了 `P=4/M=8`、`P=4/M=4` 与 `P=2/M=6` 全部 P2P 收发 1 对 1 零死锁完成。

## 3. 4x NVIDIA H200 `NV18` 实卡实测结果

以下全部数据均由独立编译的 `6.2 MB` 零 Python 原生二进制（`packages/llm_gpu`）在单机 4x NVIDIA H200（`sm_90`，全互联 `NV18`，NCCL 2.28.9）上运行真实 `Qwen2.5-0.5B-Instruct` 权重实测取得，**全程采用纯 Dawn `std/net` TCP Rendezvous（零共享文件）**：

### 3.1 独立 4-Rank TCP Barrier
- 4 个独立 OS 进程经 `tcp-barrier 127.0.0.1:29610 4 <rank> 1` 同步完成，全部返回 `ok: true`；HSDP 与 1F1B PP 全程均经 TCP Rendezvous 分发 128 字节 `ncclUniqueId`（Rank 0 耗时 `53.3` 至 `258.6 ms`）。

### 3.2 2D HSDP（`DP=2 x FSDP=2`，真实 `Qwen2.5-0.5B-Instruct`，10 步微调）

| 指标 | 1x H200 参考基线（`1x1`） | 4x H200 2D HSDP（`DP=2 x FSDP=2`） | 对比与结论 |
| --- | --- | --- | --- |
| 持久化模型状态 / 卡 | `2,987,285,760 B` (`2.782 GiB`) | `1,493,650,944 B` (`1.391 GiB`) | 精确 **`2.000x`** 分片缩减 |
| 10 步损失轨迹 | `6.083427 -> 0.004915` | `6.083427 -> 0.004936` | 最大差 `6.0e-4`，终值差 **`2.1e-5`** |
| `lm_head` FP32 权重误差 | `0.0` (ref) | `max_abs <= 3.14e-5`，`rel_l2 <= 3.57e-5` | 两 DP 副本组（`r0==r2`、`r1==r3`）逐位一致 |
| `l23_down` / `l22_qkv` 误差 | `0.0` (ref) | `max_abs <= 1.94e-5`，`rel_l2 <= 4.07e-5` | 远优于 `< 1e-3` 门槛 |
| 单步平均耗时 / 吞吐 | `125.14 ms` / `1,510.3 tok/s` | `33.00 ms` / `5,727.6 tok/s`（轻负载）；`39.08 ms` / `4,835.5 tok/s`（跨 NUMA 实测） | **`3.25x` 至 `3.79x`** 加速 |
| 微调后目标精确召回 | `4/4` | **`4/4`** | 与单卡完全一致 |

### 3.3 4 阶段非交错 `1F1B` 流水线并行（`P=4, M=8`，全 24 层 `Qwen2.5-0.5B-Instruct`，`494,032,768` 可训参数，5 步训练）

| 阶段 / 指标 | `1x H200` 全 24 层参考（`P=1`） | `4x H200 NV18` `1F1B`（`P=4, M=8`） | 对比与结论 |
| --- | --- | --- | --- |
| 5 步损失轨迹 | `5.131311 -> 3.169324 -> 1.536490 -> 0.462127 -> 0.099946` | **`5.131311 -> 3.169324 -> 1.536490 -> 0.462127 -> 0.099946`** | **全 5 步 16 位十进制逐位一致（`0.0` 误差）** |
| 全 4 阶段主权重误差 | `0.0` (ref) | Stage 0 (`l0_qkv`) / Stage 1 (`l6_qkv`) / Stage 2 (`l12_qkv`) / Stage 3 (`l18_qkv`, `lm_head`) 全为 **`0.0`** | 激活与梯度 P2P 传输零数值误差 |
| 1F1B 峰值激活槽（vs GPipe `8` 槽） | `1` 槽（顺序累加） | Stage 0..3 分别为 **`4 / 3 / 2 / 1` 槽**（`59.9 / 44.9 / 29.9 / 15.0 MiB`） | 单卡省 `2.0x / 2.67x / 4.0x / 8.0x`，全管线聚合 **`3.20x`**（`149.6 MiB` vs `478.8 MiB`） |
| 理论气泡率 | `0.0%` | `27.27%`（`3/11`） | 与 `(P-1)/(M+P-1)` 理论一致 |
| 单步平均耗时 / 吞吐 | `467.84 ms` / `1,094.4 tok/s` | `273.33 ms` / `1,873.2 tok/s` | **`1.71x`** 端到端加速（受 Stage 3 承载 151,936 词表 `lm_head` + CE 负载不均约束） |

（注：`pp_1f1b` 统计的 `avg_p2p_ms` 包含阶段在 P2P 边界等待相邻阶段完成计算的流水线气泡与负载均衡等待时间，如 Stage 0..2 等待较重的 Stage 3 `lm_head` 耗时约 `182 ms`，而 Stage 3 自身仅等待 `31.8 ms`；裸 4x H200 `NV18` 双向 P2P 线速带宽已由 `packages/nccl` 基准实测确认为 `246 GB/s`。）

## 4. 不做的（理由）

1. **不在本阶段实现交错 1F1B（Virtual Pipeline Stages）与 Zero-Bubble 调度**：非交错 1F1B 已通过纯 Dawn 调度器、环形激活槽与 `with_group` 无死锁 P2P 验证了 0.0 误差全模型多卡流水线；交错虚拟阶段与 `B`/`W` 反向拆分为更高阶吞吐优化，留待 70B+ 多机场景出现明显气泡瓶颈时再行立项。
2. **不在本阶段做跨机多节点 RoCEv2 / InfiniBand 自动编排（Slurm / MPI）**：`bootstrap.dawn` 已经提供标准 TCP `host:port` Rendezvous 接口，本身天然跨机可用；具体多机拉起脚本属于部署环境编排层，不内置进语言源码包。
3. **不在本阶段引入非均匀层切分（如首尾阶段减层以平衡 `embed` / `lm_head` 算力）**：当前均匀 `L / P` 切分清晰展示了 Stage 3 词表头的真实不均衡剖面并简化了 `pp_stage_layer_range` 契约；后续如需追求 4 卡近线性 PP 加速，只需将 `[start, end)` 接口推广为显式每阶段层数列表即可。
