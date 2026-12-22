# Phase M4-e：全栈 3D 混合并行（`TP x PP x DP`）与 7.5B HSDP / FSDP2 扩展设计

> 状态：current

## 1. 背景与目标

Phase M4-d（[m4d-pp-hsdp-design.md](m4d-pp-hsdp-design.md)）交付了纯 Dawn `std/net` TCP Rendezvous、2D HSDP（`DP x FSDP`）与 4 阶段非交错 `1F1B` 流水线并行，但张量并行（TP）、流水线并行（PP）与数据并行（DP）仍各自独立执行。Phase M4-e 在 `packages/llm_gpu` 内新增 `src/parallel_3d.dawn`，在不改动编译器、`std/`、`runtime/c/`、`packages/nccl/`、`packages/tileir/` 或任何既有核目录的前提下，统一实现：

1. **正交 3D 进程网格与三子通信域切分**：单次纯 Dawn `std/net` TCP Rendezvous 分发 `ncclUniqueId`，经三次正交 `nccl.with_split_comm` 从同一 `world_comm` 切出 `tp_comm`、`pp_comm` 与 `dp_comm`；坐标映射按 `rank = dp_rank * (pp_size * tp_size) + pp_rank * tp_size + tp_rank` 排布，让通信最密集的层内 TP 始终落在最快变化轴上（贴合单机 NVSwitch 拓扑）。
2. **全链路 TP 感知训练核目录（零改既有核文件）**：`build_3d_train_catalog` 复用 `build_tp_catalog` 与 `build_fsdp_train_catalog`，按本地头数 `(hq_loc, hkv_loc)` 替换 `gqa_attn_prefill_lse`、`attn_bwd_preprocess`、`attn_bwd_dkdv`、`attn_bwd_dq` 与 `rope_qkv_bwd` 5 个头数相关训练核，并补充确定性非零 BF16 初始化核 `init_bf16`，同时支持 `Qwen2.5-0.5B` 与 `Llama-3-8B` 的 Megatron Column/Row TP 前反向训练。
3. **非阻塞流下零竞态的 `TP x PP x DP` 端到端训练**：每层执行列并行 `QKV` / `GateUp` 与行并行 `O` / `Down` 的前反向共轭 `AllReduce(NcclSum)`，阶段间经 `pp_comm` 执行成对 `nccl.with_group` 非交错 `1F1B` 调度，外层经 `dp_comm` 执行梯度 `AllReduce(NcclAvg)`，并按微批预上传独立 `token_ids_mb` / `labels_mb` 设备缓冲以彻底消除 `CU_STREAM_NON_BLOCKING` 与旧版默认流 `cuMemcpyHtoD` 之间的覆盖竞态。
4. **通用 `1x / 2x / 4x / 8x` `Llama-3-8B` HSDP / FSDP2 扩展**：支持 16 层（`4.02B` 参数）与完整 32 层（`7.50B` 可训练参数，未分片持久状态 `135.09 GB`）的双流重叠 `AllGather` / `ReduceScatter` / `AllReduce` 训练，全程走纯 Dawn TCP Rendezvous。

## 2. 架构与关键工程取舍

### 2.1 正交 3D 网格与三次 `ncclCommSplit`

给定 `world_size = dp_size * pp_size * tp_size` 与全局序号 `rank`：

- `dp_rank = rank / (pp_size * tp_size)`
- `pp_rank = (rank / tp_size) % pp_size`
- `tp_rank = rank % tp_size`

三套切分键保证任意两个维度固定时，第三维形成互不相交且阶数精确匹配的通信域：

- `tp_comm`：`color = dp_rank * pp_size + pp_rank`，`key = tp_rank`
- `pp_comm`：`color = dp_rank * tp_size + tp_rank`，`key = pp_rank`
- `dp_comm`：`color = pp_rank * tp_size + tp_rank`，`key = dp_rank`

`make_mesh_3d` 与上述切分函数均附带 8 卡（`2x2x2`）与 4 卡（`1x2x2`）双射单元测试及非法维度/越界 rank 负控，可在无 GPU 环境下在 Native、JVM 与 ASan/UBSan/LSan 后端完整验证。

### 2.2 微批输入缓冲预上传（消除非阻塞流竞态）

在 `1F1B` 流水线中，Stage 0 会在非阻塞流 `st` 上连续排队多个微批的 `embed_gather` 与前向核，Stage `P-1` 会在 `PpBwd(mb)` 排队 `cross_entropy_bwd` 后立即进入下一个 `PpFwd(mb+1)`。若在每微批热路径里复用单一 `ws.token_ids` / `labels_i32` 并调用默认流 `gpu.copy_bytes_from_host`，主机侧会在非阻塞流尚未消费完旧微批前覆盖设备缓冲，导致前向或反向读取错位微批。

`alloc_p3d_state` 在训练步循环开始前为每个本地微批分配并一次性预上传独立的 `token_ids_mb[mb]` 与 `labels_mb[mb]`（每微批仅 256 字节，8 个微批总计 2 KiB）。热路径由此完全零 `cuMemcpyHtoD`、零额外 `stream_sync`，同时把 3 组正交 4 卡面的数值误差压回 BF16/FP32 舍入本底。

## 3. 4x NVIDIA H200 `NV18` 实卡验收数据

测试环境：单节点 4x NVIDIA H200（`sm_90`，141 GB HBM3e，全互联 `NV18`），单一纯 Dawn 原生 ELF（`6.9 MB`，动态依赖仅 `libm.so.6`、`libgcc_s.so.1`、`libc.so.6`，零 Python，零共享文件系统）。

### 3.1 真实 24 层 `Qwen2.5-0.5B-Instruct`（`494,032,768` 可训练参数）三组正交 3D 面全覆盖对账

统一条件：`global_mb = 8`，`seq_len = 64`（每步 512 全局 token），`steps = 5`，`lr = 3e-5`，全部 42 个前反向 Tile IR cubin 经 CUDA 驱动 `cuFuncGetAttribute` 实测 `LOCAL_SIZE_BYTES = 0`。

| 拓扑 `(DP x PP x TP)` | 激活正交通信域 | 5 步损失轨迹（对比 1 卡参考） | Stage 首层 QKV `rel_l2` | `lm_head` `rel_l2` | 参数分片比 | 单步均值耗时 | 全局吞吐 | 相对 1 卡加速 | 溢出核数 |
|---|---|---|---|---|---|---|---|---|---|
| `1 x 1 x 1`（单卡参考） | 无 | `5.8304 -> 3.8551 -> 2.2459 -> 0.9308 -> 0.2995` | `0.0` | `0.0` | `1.00x` | `471.95 ms` | `1,084.9 tok/s` | `1.00x` | `0/42` |
| `1 x 2 x 2`（`PP x TP`） | `tp_comm` + `pp_comm`（1F1B） | `5.8280 -> 3.8345 -> 2.2395 -> 0.9090 -> 0.2877`（`r2 == r3` 16 位一致） | `2.43e-4` 至 `7.59e-4` | `5.56e-4` | `5.52x`（S0）/ `2.19x`（S1） | `279.77 ms` | `1,830.1 tok/s` | `1.69x` | `0/42` |
| `2 x 1 x 2`（`DP x TP`） | `tp_comm` + `dp_comm` | `5.8280 -> 3.8348 -> 2.2335 -> 0.9078 -> 0.2910`（4 卡 16 位一致） | `2.51e-4` 至 `3.23e-4` | `5.56e-4` | `1.57x` | `210.90` 至 `258.83 ms` | `1,978.1` 至 `2,427.7 tok/s` | `1.82x` 至 `2.24x` | `0/42` |
| `2 x 2 x 1`（`DP x PP`） | `pp_comm`（1F1B）+ `dp_comm` | `5.8304 -> 3.8548 -> 2.2483 -> 0.9330 -> 0.3024`（`r1 == r3` 16 位一致） | `6.63e-5` 至 `7.37e-5` | `6.81e-5` | `2.76x`（S0）/ `1.57x`（S1） | `197.51` 至 `242.31 ms` | `2,113.0` 至 `2,592.3 tok/s` | `1.95x` 至 `2.39x` | `0/42` |

### 3.2 `Llama-3-8B`（16 层 `4.02B` 与完整 32 层 `7.50B`）HSDP / FSDP2 实卡扩展

统一条件：`seq_len = 64`，`steps = 4`，纯 Dawn TCP Rendezvous，全部 42 个 cubin 实测 `LOCAL_SIZE_BYTES = 0`。

| 模型深度 | 可训练参数量 | 配置 `(DP x FSDP)` | 单卡持久分片状态 | 精确分片比 | 单步均值耗时 | 全局吞吐 | 相对 1 卡扩展 | 末步损失（4 卡一致） | 溢出核数 |
|---|---|---|---|---|---|---|---|---|---|
| 16 层 | `4,015,132,672`（`4.02B`） | `1 x 1`（1x H200） | `72.27 GB`（`72,272,388,096 B`） | `1.0000x` | `237.99 ms` | `268.9 tok/s` | `1.00x` | `11.761784` | `0/42` |
| 16 层 | `4,015,132,672`（`4.02B`） | `1 x 4`（4x FSDP2） | `18.07 GB`（`18,068,097,024 B`） | `4.0000x` | `257.22 ms` | `995.2 tok/s` | `3.70x`（`92.5%` 效率） | `11.761784` | `0/42` |
| 16 层 | `4,015,132,672`（`4.02B`） | `2 x 2`（4x HSDP） | `36.14 GB`（`36,136,194,048 B`） | `2.0000x` | `283.11 ms` | `904.2 tok/s` | `3.36x`（`84.1%` 效率） | `11.761784` | `0/42` |
| 完整 32 层 | `7,504,924,672`（`7.50B`） | `1 x 4`（4x FSDP2） | `33.77 GB`（`33,772,161,024 B`，未分片 `135.09 GB`） | `4.0000x` | `486.64 ms` | `526.0 tok/s` | 突破单卡 141 GB 上限 | `11.761784` | `0/42` |

## 4. 不做的（理由）

- **不做 Sequence Parallelism（SP）与交错式 Interleaved 1F1B**：SP 需要在 LayerNorm/RMSNorm 边界拆分序列维并引入 `AllGather` / `ReduceScatter`，会显著增加 `parallel_3d.dawn` 状态机复杂度；当前 `seq_len = 64..256` 下激活远非瓶颈，留在后续长上下文训练专项推进。
- **不做 Vocab-Parallel LM Head 与 Cross-Entropy 训练**：单节点 0.5B/8B 模型在末阶段持有完整 `lm_head`（8B 仅占 `1.05 GB` BF16 权重）且 FSDP2 路径已将 `lm_head` 精确 4 分片，避免为 0.5B 3D 演示引入分布式词表 `AllReduce(max/sum)` 复杂度。
- **不做跨节点 RoCEv2 多机启动编排**：单节点 4x/8x H200 已能容纳完整 7.5B 至 70B 训练，跨机容器/RDMA 作业编排属基础设施层，待 70B+ 多机训练立项后再单独验证。
- **不将 8 卡全节点实跑硬编入单机门禁**：8 卡全节点（`2x2x2`）网格、通信域切分与 `1F1B` 调度已在 `parallel_3d.dawn` 内以无 GPU 单测全覆盖；待整节点 8 卡空闲时可直接以同一 `qwen_gpu 3d-train ... 2 2 2` 与 `hsdp-llama8b ... 1 8` 命令无改码执行。
