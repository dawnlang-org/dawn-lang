# GPU N14：MoE Top-K Softmax Routing、Grouped GEMM 与加权归约无原子三核管线与三卡契约

> 状态：**current**。本文作为 N1 至 N14 GPU P0 现代大模型算子谱系的收官设计，定义稀疏混合专家（Mixture-of-Experts, MoE）前向三核无原子确定性管线：`moe_topk_route_record`（`trace3`）、`moe_grouped_gemm_record`（`trace5`）与 `moe_weighted_combine_record`（`trace4`）。全管线在零修改 `packages/tileir/`、`std/gpu.dawn`、`std/narrow.dawn`、`runtime/c/` 与 `.github/workflows/*.yml`、零 `atomicAdd`、100% 位级确定性前提下，实现 `sm_86` / `sm_90` / `sm_100` 全三卡 `LOCAL: 0, STACK: 0`、独立 FP64 Oracle、12 项设备负控、1 项域拒控与冷 L2 有效 TFLOPS / 带宽对账契约。

## 1. 目标、零后端改动与模块化三核范式

稀疏 MoE 层（Mixtral 8x7B、Qwen-MoE、DeepSeek-V3）的核心挑战在于两处：一是对变长专家负载做零丢弃（Dropless）块调度，避免为每个专家单独发起小 GEMM 导致 launch 碎片化；二是避免多专家输出回写同一 token 时引入全局浮点 `atomicAdd`，确保推理与训练的跨次逐比特确定性。

本设计对齐工业界 MegaBlocks 与 vLLM `fused_moe` 的块调度范式，将 MoE 拆分为三个严格模块化、参数数均不超过 `trace5` 的 Tile IR 核，并复用现有原语（`gather_scatter_view` + `load_gather(..., PadZero)`、数据依赖 `idx_of(expert_id)` 驱动 3D `PartitionView` / TMA、`reduce_max` / `reduce_min` 整型破平）：

1. 既有 N1 至 N13b 全部 golden、合约与台账保持逐字节不动。
2. 库层保留 `BF16` / `F16` 抽象；对外前端、站点与文档遵循 `fa-bf16-only` 仅呈现 `BF16`。
3. 端到端 MoE FFN 可自然串联为：`moe_topk_route -> 轻量块排程 -> moe_grouped_gemm(gate_up) -> N6 swiglu_packed -> moe_grouped_gemm(down) -> moe_weighted_combine`。
4. `moe_grouped_gemm_record` 仅占用 `trace5`，天然预留第 6 参数槽（`trace6`）供后续无缝衔接 N12 FP8 块缩放专家权重 `w_scales: [E, ceil_div(K_in, 128), ceil_div(N, 128)]`，无需扩展任何后端接口。

## 2. 模块化三核管线与排程契约

### 2.1 三核参数槽位（全 `<= trace5`）

| 阶段 | 核入口 | `trace` | 参数清单 | 启动网格 |
| --- | --- | --- | --- | --- |
| Kernel 1 | `moe_topk_route_record` | `trace3` | `(logits: In(D, [T, E], PadNegInf), topk_ids: Out(I32, [T, K]), topk_weights: Out(F32, [T, K]))` | `[T, 1, 1]` |
| Kernel 2 | `moe_grouped_gemm_record` | `trace5` | `(x: In(D, Whole), w: In(D, [E, K_in, N], PadZero), sorted_token_ids: In(I32, [M_padded]), tile_expert_ids: In(I32, [num_tiles]), out_sorted: Out(O, [M_padded, N]))` | `[num_tiles, ceil_div(N, tn), 1]` |
| Kernel 3 | `moe_weighted_combine_record` | `trace4` | `(out_sorted: In(D, Whole), token_slot_ids: In(I32, [T, K]), topk_weights: In(F32, [T, K]), y: Out(O, [T, N]))` | `[T, ceil_div(N, bn), 1]` |

### 2.2 Kernel 1：`moe_topk_route_record`（确定性最小索引破平 Top-K 剥离）

对每个 token `t in [0, T)` 的路由向量 `z[t, 0..E)`（`2 <= E <= 256`，`e_pad = max(16, ceil_pow2(E))`，`K in {1, 2, 4, 8}` 且 `K <= E`）：

1. 以 `PadNegInf` 载入长度 `e_pad` 的 FP32 瓦片，计算安全 Softmax：`m = reduce_max(z)`，`e_exp = exp(z - m)`，`probs = e_exp / reduce_sum(e_exp)`；尾部填充槽 `e >= E` 因 `-inf` 贡献 `0.0`，且额外用 `valid = lt_i(cols, E)` 将其掩码为 `-inf`。
2. 静态展开 `K` 趟确定性剥离循环（无需额外 `sort` 方言指令）：
   - `best_v = reduce_max(cur)`；
   - `is_max = eq(cur, best_v)`；
   - `best_i = reduce_min(select(is_max, cols, E))`（平分时严格选最小专家编号，保证跨硬件/宿主 100% 确定一致）；
   - 将 `cols == best_i` 置为 `-inf` 防止重复选取；
   - 将 `(best_i, best_v)` 写入输出瓦片的第 `s` 槽。
3. 若编译期开关 `renormalize = true`，执行 `final_ws = out_ws / reduce_sum(out_ws)`（因 `probs >= 0` 且总和为 `1`，前 `K` 项之和恒 `>= K / E > 0`，永不除零）。

### 2.3 轻量块排程契约（供 Kernel 2 与 Kernel 3 共享）

给定 `topk_ids: [T, K]` 与行块高 `tm`（2 的幂，默认 `64`）：

1. 按专家升序 `e in [0, E)` 收集所有路由到专家 `e` 的 `(t, s)` 列表 `L_e`（长度 `c_e`）。
2. 若 `c_e == 0` 则直接跳过（分配 0 个 tile，零浪费计算）；否则分配 `nt_e = ceil_div(c_e, tm)` 个 M-tile，向 `tile_expert_ids` 追加 `nt_e` 个 `e`，向 `sorted_token_ids` 写入 `c_e` 个源 token 编号 `t` 并补 `nt_e * tm - c_e` 个越界哨兵 `T`，同时同步写入逆映射 `token_slot_ids[t, s] = assigned_slot`。
3. 对齐总行数 `M_padded = num_tiles * tm`（静态上界 `T * K + E * (tm - 1)` 供固定容量预分配）。

### 2.4 Kernel 2：`moe_grouped_gemm_record`（边收集边乘 Gather-on-the-Fly）

每个 CTA 负责一个 `(m_tile, n_tile)` 输出块：

1. 通过 `load_cell(tile_expert_ids)` 取得该块归属专家 `expert_id`（rank-0 `Tile[I32]`），通过 `load_cell(sorted_token_ids)` 取得 `tm` 个源行号 `tok_rows`（填充槽为哨兵 `T`）。
2. 基于未置换原始激活 `x: [T, K_in]` 构造 `gather_scatter_view(tensor_view(x, 0, [T, K_in], [K_in, 1]), [tm, tk], 0, PadZero)`：
   - 循环 `kb in [0, ceil_div(K_in, tk))` 内，用 `load_gather(x_view, [Rows(tok_rows), At(kb)])` 直接收集 `[tm, tk]` 激活块，哨兵行号 `T` 与非对齐列尾均由硬件/视图 `PadZero` 自动补 `0.0`，彻底省去独立 token 置换核与 `[M_padded, K_in]` 拷贝开销；
   - 用 `load_at(w, [idx_of(expert_id), kb])` 经 3D `PartitionView` / TMA 加载对应专家权重块 `[tk, tn]`（列尾与 K 尾由 `PadZero` 自动清零）；
   - 送入硬件 Tensor Core `acc = mma(ta, tb, acc)`（FP32 累加），循环结束后一次写回 `out_sorted`。
3. 与 N12 FP8 权重的第 6 槽衔接边界：当前 5 参数留出第 6 槽，后续扩展 FP8 专家权重时直接传入 `w_scales` 并在内循环复用 N12 块缩放外积即可。

### 2.5 Kernel 3：`moe_weighted_combine_record`（无原子确定性归约）

网格 `[T, ceil_div(N, bn), 1]` 中每个 CTA 独占一个输出 token 的 `bn` 列，顺序遍历 `s in [0, K)`，读取 `slot = token_slot_ids[t, s]`、`w = topk_weights[t, s]` 与 `v = out_sorted[slot, col_blk].to(F32)` 并执行 `acc = fma(v, w, acc)`，循环结束一次写回 `y[t, col_blk]`。因写域互不相交且归约顺序固定为 `s = 0..K-1`，全程零 `atomicAdd` 且 100% 位级确定。

## 3. 三卡分块计划与寄存器预算

| 架构 | Grouped GEMM `(tm, tn, tk)` | Combine `bn` | 设计考量 |
| --- | --- | --- | --- |
| `Sm100` | `(64, 128, 64)` | `256` | `tm = 64` 平衡中小批量稀疏填充率与 TMA/Tensor Core 吞吐；`64x128` 累加器 `32 KiB`，全三核 `LOCAL: 0, STACK: 0` |
| `Sm90` | `(64, 128, 32)` | `256` | `tk = 32` 避免大 `K_in`（如 `4096`）流水线寄存器溢栈，实测 `73 KiB` 共享内存全零溢出 |
| `Sm86` / `Generic` | `(64, 64, 32)` | `256` | 严控共享内存与寄存器在 Ampere 预算内，保证三架构全零溢出零栈帧 |

## 4. 8 组 Golden、独立 FP64 Oracle 与 12 项设备负控

### 4.1 8 组新 Golden（三架构 `LOCAL: 0, STACK: 0`，零变动既有 Golden）

| # | Golden 名称 | 核入口 | 形状 | 精度 | 覆盖目标 |
| --- | --- | --- | --- | --- | --- |
| G1 | `moe_route_mixtral_e8_k2` | `moe_topk_route_record` | `T = 64, E = 8, K = 2, renorm = true` | `BF16` | Mixtral 8x7B 经典路由 + 重归一化 |
| G2 | `moe_route_nonpow2_e12_k4` | `moe_topk_route_record` | `T = 17, E = 12, K = 4, renorm = false` | `F32` | 非 2 次幂专家数 (`PadNegInf`) + 最小索引破平 |
| G3 | `moe_route_qwen_e64_k8` | `moe_topk_route_record` | `T = 32, E = 64, K = 8, renorm = true` | `BF16` | Qwen-MoE 64 专家 Top-8 路由 |
| G4 | `moe_ggemm_mixtral_bf16` | `moe_grouped_gemm_record` | `T = 64, E = 8, K_in = 128, N = 128, num_tiles = 8` | `BF16 -> BF16` | 含空专家、不均衡负载与哨兵 `T` 尾填充 |
| G5 | `moe_ggemm_tail_f32` | `moe_grouped_gemm_record` | `T = 37, E = 6, K_in = 131, N = 195, num_tiles = 6` | `BF16 -> F32` | 全三轴非对齐尾块 (`T`, `K_in`, `N`) + 0-ULP 精确 |
| G6 | `moe_ggemm_f16_e16` | `moe_grouped_gemm_record` | `T = 64, E = 16, K_in = 128, N = 256, num_tiles = 12` | `F16 -> F16` | 库层 `F16` 抽象覆盖 |
| G7 | `moe_combine_k2_bf16` | `moe_weighted_combine_record` | `T = 64, K = 2, N = 257, M_padded = 256` | `BF16 -> BF16` | 非 2 次幂隐藏维 `N = 257` + 零原子确定归约 |
| G8 | `moe_combine_k8_f32` | `moe_weighted_combine_record` | `T = 32, K = 8, N = 512, M_padded = 512` | `F32 -> F32` | Top-8 多路加权精确 0-ULP 校验 |

### 4.2 独立 FP64 Oracle（`scripts/tile-gpu-diff/moe_diff.dawn`）

端到端串联三核 `moe_topk_route -> 确定性 host 排程表 -> moe_grouped_gemm -> moe_weighted_combine` 并与独立 FP64 逐 token 参考公式 `y[t] = sum_{s=0}^{K-1} w[t, s] * (x[t] @ W[e_{t, s}])` 对拍：

1. **平分破平与极端偏移精确用例**：全等 logits 行必选 `[0, 1, ..., K-1]` 且 `renorm = true` 得精确 `1/K`；极端差值 `+100 / -100` 精确无溢出；`E = 12` 负 logits (`-10.0`) 校验无幽灵专家污染；
2. **极不均衡负载与 0-ULP 确定性**：二进输入、构造专家 0 跨多 tile、专家 1 单 token 配 `tm - 1` 个哨兵 `T`、专家 2 零 token，并在 `x` 尾部附加 `+Inf` 毒值检验 `PadZero` 屏障，同时执行双次完整三核管线验证逐比特一致；
3. **Mixtral (`E=8, K=2`)、非对齐尾块 (`T=37, E=6, K_in=131, N=195`) 与 Qwen-MoE (`E=64, K=8`)**：覆盖随机全尾数 `BF16` / `F32`、只读输入零篡改与 256 元素尾部哨兵完好。

### 4.3 12 项设备负控与 1 项静态域拒控

| # | 类别 | 负控名 | 注入故障 | 击杀机理 |
| --- | --- | --- | --- | --- |
| 1 | Route | `moe-route-drop-mask-out` | 剥离循环漏将已选专家掩码为 `-inf` | 重复选同一专家，路由用例立即打红 |
| 2 | Route | `moe-route-bad-tie-break` | 破平 `reduce_min` 错改为 `reduce_max` | 全等 logits 最小索引破平用例打红 |
| 3 | Route | `moe-route-drop-renorm` | `renormalize = true` 时省略除以 `reduce_sum(out_ws)` | 权重和不为 `1.0` 打红 |
| 4 | Route | `moe-route-pad-zero` | `logits` 把 `PadNegInf` 错改为 `PadZero` | 非 2 次幂 `E = 12` 负 logits (`renorm = false`) 概率遭尾部 `0.0` 污染打红 |
| 5 | Route | `moe-route-drop-max-shift` | Softmax 漏减 `reduce_max(z)` | 高偏移 `+100` logits 溢成 `NaN` 打红 |
| 6 | GGEMM | `moe-ggemm-ignore-expert` | `load_at(w, ...)` 写死 `idx_const(0)` | 多专家不同权重用例打红 |
| 7 | GGEMM | `moe-ggemm-ignore-sorted` | 忽略 `sorted_token_ids` 改用线性行号 | 乱序/跨专家排程用例打红 |
| 8 | GGEMM | `moe-ggemm-no-pad-sentinel` | `gather_scatter_view` 将 `PadZero` 改为 `PadPosInf` | 哨兵行号 `T` 填充 `+Inf` 令 `out_sorted` 填充槽非有限打红 |
| 9 | GGEMM | `moe-ggemm-bad-k-loop` | K 块循环少算末块 (`ceil_div - 1`) | 非对齐 `K_in = 131` 尾块打红 |
| 10 | Combine | `moe-combine-drop-weight` | 归约漏乘 `topk_weights` | 非均匀路由权重用例打红 |
| 11 | Combine | `moe-combine-only-s0` | 归约循环仅执行 `s = 0` | `K >= 2` 多专家加权用例打红 |
| 12 | Combine | `moe-combine-wrong-slot` | `load_view` 错用线性 `block_id(0)` 替代 `idx_of(slot)` | 排程重排后的多专家归约用例打红 |
| S1 | 静态 | `moe-invalid-domain-reject` | `K > E`、`K` 非 `{1,2,4,8}`、`E > 256`、越界瓦片或非法 `num_tiles` | 录制期 panic 拒绝 |

## 5. 三卡实测台账与冷 L2 性能对账

所有三卡均通过 L0-b 独立家族源 `scripts/tile-golden/families/moe/kernels.dawn`（`family=19eda2717d94`）完成增量录账，全部 27 组工作负载（81 枚 CUBIN：`route`、`ggemm`、`combine`）在三张卡上均达到 `LOCAL_SIZE_BYTES = 0`。

| 设备 | 架构 | 驱动 / `tileiras` | 三核端到端台账 | 12 项设备负控 | 关键冷 L2 性能（`rounds=15`，对比 PyTorch 逐专家循环） |
| --- | --- | --- | --- | --- | --- |
| NVIDIA RTX 3080 | `sm_86` | `617.42` / `13.5.37` | `pass` (`exact=2 tolerance=6`, `base=75752c9e1b43`, `family=19eda2717d94`) | `12/12` 硬红（0 SKIP） | Qwen-MoE (`E=64, K=8`) `T=32/256` 达 `6.49x`/`6.47x`、`T=2048` 达 `1.75x`；GGEMM 最高 `37.7 TFLOPS`，Combine 最高 `811.6 GB/s` |
| NVIDIA H200 | `sm_90` | `580.95.05` / `13.5.37` | `pass` (`exact=2 tolerance=6`, `base=0515d76db3ef`, `family=19eda2717d94`) | `12/12` 硬红（0 SKIP） | Qwen-MoE `T=256/32` 达 `18.13x`/`17.58x`、`T=2048` 达 `4.61x`；GGEMM 最高 `109.0 TFLOPS`，Combine 最高 `2,432.0 GB/s` |
| NVIDIA B200 | `sm_100` | `580.159.04` / `13.5.37` | `pass` (`exact=2 tolerance=6`, `base=d07db2cbb5df`, `family=19eda2717d94`) | `12/12` 硬红（0 SKIP） | Qwen-MoE `T=32/256` 达 `21.40x`/`19.66x`、`T=2048` Zipf 达 `5.51x`；GGEMM 最高 `187.2 TFLOPS`，Combine 最高 `2,797.1 GB/s` |

三卡 Mixtral 8x7B 与 Qwen-MoE 冷 L2 端到端实测明细（`BF16`，全 `LOCAL_SIZE_BYTES = 0`）：

| 工作负载 | RTX 3080 (`sm_86`) | H200 (`sm_90`) | B200 (`sm_100`) | 填充比 |
| --- | --- | --- | --- | --- |
| `mixtral_t16_unif` (`T=16, E=8, K=2`) | `1,333.2 us` (`1.04x`) | `489.2 us` (`1.25x`) | `336.9 us` (`1.23x`) | `14.00x` |
| `mixtral_t128_unif` (`T=128, E=8, K=2`) | `1,417.2 us` (`1.26x`) | `571.9 us` (`1.31x`) | `458.7 us` (`1.06x`) | `2.00x` |
| `mixtral_t1024_zipf` (`T=1024, zipf`) | `6,382.6 us` / `37.7 TFLOPS` (`1.07x`) | `2,486.2 us` / `98.5 TFLOPS` (`0.46x`) | `1,464.3 us` / `168.2 TFLOPS` (`0.54x`) | `1.12x` |
| `mixtral_t4096_unif` (`T=4096`) | `33,979.4 us` / `811.6 GB/s comb` (`0.69x`) | `9,010.5 us` / `109.0 TFLOPS` (`0.37x`) | `5,268.3 us` / `187.2 TFLOPS` (`0.42x`) | `1.03x` |
| `qwen_e64_t32_unif` (`T=32, E=64, K=8`) | `598.0 us` (`6.49x`) | `260.4 us` (`17.58x`) | `153.8 us` (`21.40x`) | `16.00x` |
| `qwen_e64_t256_unif` (`T=256, E=64, K=8`) | `649.2 us` (`6.47x`) | `261.9 us` (`18.13x`) | `174.9 us` (`19.66x`) | `2.00x` |
| `qwen_e64_t2048_unif` (`T=2048, uniform`) | `3,296.3 us` (`1.75x`) | `1,049.5 us` (`4.54x`) | `663.2 us` / `159.9 TFLOPS` (`5.21x`) | `1.12x` |
| `qwen_e64_t2048_zipf` (`T=2048, zipf`) | `3,060.7 us` (`1.74x`) | `1,046.5 us` (`4.61x`) | `632.8 us` / `169.4 TFLOPS` (`5.51x`) | `1.09x` |

## 6. 不做的（理由）

1. **不在 N14 首刀实现 GPU 侧并行基数排序 / 前缀和排程核 (`align_block_size`)**：当前批次排程表体量小且宿主生成耗时在微秒级，首刀解耦排程契约与三计算核，后续若建零宿主往返推理管线可独立补单块设备排程核。
2. **不在 N14 强行融合 `Grouped GEMM + SwiGLU`**：遵循 N6 已实测的寄存器预算边界，保持 `moe_grouped_gemm` 与 N6 `swiglu_packed_record` 清晰组合，避免双累加器 spill。
3. **不在 N14 首刀包含 MoE Grouped GEMM Backward 或跨卡 Expert Parallel (All-to-All)**：跨卡通信超出单机 Tile IR 边界；反向可复用同一 `sorted_token_ids` 排程契约在后续独立推进。
