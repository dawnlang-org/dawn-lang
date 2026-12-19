# GPU N13b：FlashAttention-2 GQA / Causal 反向四核无原子确定性管线与三卡契约

> 状态：**current**。本文承接 [GPU N7：生产级 GQA/MQA FlashAttention 核与三卡契约](gpu-n7-gqa-flash-attn-design.md) 与 [GPU N13a：融合 LLM 反向核心套件（SwiGLU、Cross-Entropy、确定性两阶段 RMSNorm）与三卡契约](gpu-n13a-llm-backward-design.md)，定义面向混合精度 LLM 预训练与长上下文微调的完整注意力反传四核确定性链路：`gqa_flash_attn_lse_record`（含因果版 `causal_gqa_flash_attn_lse_record`）、`attn_bwd_preprocess_record`、`attn_bwd_dkdv_record` 与 `attn_bwd_dq_record`，在零修改后端与零 `atomicAdd` 前提下实现 `sm_86` / `sm_90` / `sm_100` 全三卡 `LOCAL: 0, STACK: 0`、FP64 解析与中心有限差分双 Oracle、12 项设备负控、以及冷 L2 端到端反向 TFLOPS 对账契约。

## 1. 目标、零后端改动与零原子确定性原则

标准 FlashAttention-2 单核反向若同时回写 `dQ` 与 `dK/dV`，必须对 `dQ` 使用全局浮点 `atomicAdd`，不仅破坏训练逐比特确定性，还会在长序列与 GQA 高并发下造成写竞争。本文沿用工业界 Triton / FlashAttention-3 的无原子双反向核范式，在**零修改 `packages/tileir/`、`std/gpu.dawn`、`std/narrow.dawn`、`runtime/c/` 与 `.github/workflows/*.yml`**、全部入口参数严格保持 `<= trace6` 的前提下，通过四核无原子链路完整支持 MHA（`g = 1`）、GQA（`g = H_q / H_kv` 任意正整数，含 `g = 4, 7, 8`）、非方阵（`seq_q != seq_kv`）、非对齐尾块与右下对齐 Causal 掩码。

既有 N1 至 N13a（含 N7 `gqa_flash_attn_record` 与既有 `attn_bwd_ds` / `attn_bwd_mmt`）全部 golden 与台账保持逐字节不动。库层沿用 `GqaFaElem` 保留 `BF16` / `F16` 抽象；对外前端、站点与文档遵循 `fa-bf16-only` 仅呈现 `BF16`。

## 2. 四核无原子确定性架构与关键布局设计

设 `Q, O, dO, dQ: [bhq, seq_q, D]`（`bhq = B * H_q`）、`K, V, dK, dV: [bhkv, seq_kv, D]`（`bhkv = B * H_kv`）、分组比 `g = H_q / H_kv`、缩放 `scale`（默认 `1 / sqrt(D)`）、`c = scale * log2(e)`（`log2(e) = 1.4426950408889634`）、右下对齐因果偏移 `offset = seq_kv - seq_q`（与 N7 前向完全一致；`causal = true` 时有效位置为 `0 <= j <= min(i + offset, seq_kv - 1)`）。

### 2.1 四核参数槽位（全 `<= trace6`）

| 阶段 | 核入口 | `trace` | 参数清单 | 启动网格 |
| --- | --- | --- | --- | --- |
| 前向伴生 | `gqa_flash_attn_lse_record` / `causal_gqa_flash_attn_lse_record` | `trace6` | `(q, k, v, o: Out(O), lse: Out(F32, [bhq, seq_q, 1]), kv_len: Scalar(I32))`（`scale` 编译期折叠） | `[ceil_div(seq_q, bq), 1, bhq]` |
| Stage 0 | `attn_bwd_preprocess_record` | `trace4` | `(o: In(O), do: In(D), lse: In(F32, [bhq, seq_q, 1]), lse_delta: Out(F32, [bhq, 2, seq_q]))` | `[ceil_div(seq_q, bq), 1, bhq]` |
| Stage 1 | `attn_bwd_dkdv_record`（含 `causal: Bool`） | `trace6` | `(q: In(D, Whole), k: In(D, Whole), v: In(D, Whole), do: In(D, Whole), lse_delta: In(F32, Whole), dkdv: Shared(O))`（`scale` 编译期折叠） | 显式 `[ceil_div(seq_kv, bn), 1, bhkv]` |
| Stage 2 | `attn_bwd_dq_record`（含 `causal: Bool`） | `trace6` | `(q: In(D), k: In(D, Grouped(2, g)), v: In(D, Grouped(2, g)), do: In(D), lse_delta: In(F32, [bhq, 2, seq_q]), dq: Out(O))`（`scale` 编译期折叠） | 自动 `[ceil_div(seq_q, bm), 1, bhq]` |

### 2.2 关键数据布局与数学推导

1. **前向 Base-2 LSE（零换底）**：伴生核静态折叠 `scale` 腾出第 5 槽位，输出 `LSE[bhq, i] = m_i + log2(l_i)`（FP32，单位 base-2 对数），使反向直接以 `P = exp2(S * c - LSE, ftz = true)` 重算注意力概率，零换底误差与开销。
2. **非交错打包 `lse_delta: [bhq, 2, seq_q]`**：Stage 0 计算 `Delta[bhq, i] = sum_{k=0}^{D-1} f32(O[bhq, i, k]) * f32(dO[bhq, i, k])`，使用 `cat` 将 `[1, bq]` 的 `LSE` 与 `[1, bq]` 的 `Delta` 沿 `dim = 0` 拼接为 `[2, bq]` 一次写入。平面 0 为连续 `LSE`，平面 1 为连续 `Delta`，消除 1 个参数槽位且无跨步反交错损耗。
3. **平面分离零拷贝 `dkdv: [2 * bhkv, seq_kv, D]`**：Stage 1 将 `dkdv` 声明为 `Shared(O)`，在物理缓冲上建立两个同形 3D 视图 `pv_dk`（偏移 `0`）与 `pv_dv`（偏移 `bhkv * seq_kv * D`），各自形状 `[bhkv, seq_kv, D]`、步长 `[seq_kv * D, D, 1]`、`NoPadding` 硬件裁剪越界行 `>= seq_kv`。前半连续段即完整 `dK`，后半连续段即完整 `dV`，调用方零拷贝切片。
4. **单 CTA 升序循环 GQA 组内 Q 头（零原子加确定性）**：在 `attn_bwd_dkdv_record` 中，每个 CTA 独占单个 `(bhkv_id, j_blk)` 的 `tk`、`tv` 与 FP32 累加器 `dk_acc`、`dv_acc`，外层按严格升序 `r in 0..g-1` 遍历同组 `q_head = bhkv_id * g + r`，内层沿 Q 块遍历 `q_blk in q_start..q_blocks`：
   ```text
   S     = mma(tq, tk^T, 0.0) * c        # [bm, bn] FP32
   P     = exp2(masked(S) - LSE, ftz=true)
   dv_acc = mma(P.to(D)^T, tdo, dv_acc)  # [bn, D] FP32
   dP    = mma(tdo, tv^T, 0.0)           # [bm, bn] FP32
   dS    = P * (dP - Delta)              # [bm, bn] FP32
   dk_acc = mma(dS.to(D)^T, tq, dk_acc)  # [bn, D] FP32
   ```
   全部 `g` 个 Q 头累加完毕后在循环外统一乘一次 `scale` 写出 `dK = (dk_acc * scale).to(O)` 与 `dV = dv_acc.to(O)`，彻底杜绝全局 `atomicAdd`，保证连续运行逐比特 0 ULP 可复现。
5. **Stage 2 `attn_bwd_dq_record`**：网格 `[ceil_div(seq_q, bm), 1, bhq]`，经 `Grouped(2, g)` 复用 `K` / `V` 视图，内层遍历 `k_blk in 0..k_end` 累加 `dq_acc = mma(dS.to(D), tk, dq_acc)`，循环外统一乘 `scale` 写出 `dQ = (dq_acc * scale).to(O)`。
6. **尾行与尾列防幽灵权重硬规则**：
   - 在 `attn_bwd_dkdv_record` 中，越界 Q 行（`q_row >= seq_q`）经 `PadZero` 补零后 `Q = 0`、`LSE = 0`，若不加 `lt_i(q_row, seq_q)` 屏蔽，将得到 `S = 0 => exp2(0 - 0) = 1.0` 的幽灵注意力权重污染 `dK`/`dV`！因此必须对所有 `(q_row, k_col)` 施加 `lt_i(q_row, seq_q) & lt_i(k_col, seq_kv)`（因果模式下再叠加 `le_i(k_col, q_row + offset)`）将越界与上三角分数置为 `-inf`，使 `P = 0.0`、`dS = 0.0`。
   - 在 `attn_bwd_dq_record` 中，越界 K 列（`k_col >= seq_kv`）同样必须经 `lt_i(k_col, seq_kv)`（因果再叠加 `le_i(k_col, q_row + offset)`）屏蔽为 `-inf`，防尾列幽灵权重污染 `dQ`。
7. **因果块稀疏剪枝**：
   - `attn_bwd_dkdv_record`：`k_start = j_blk * bn`，仅 `q_row + offset >= k_start` 的 Q 块有效，下界 `q_start = max(0, (k_start - offset) / bm)`；
   - `attn_bwd_dq_record`：`q_end = (i_blk + 1) * bm - 1`，仅 `k_col <= q_end + offset` 的 KV 块有效，上界 `k_end = min(k_blocks, ceil_div(max(0, q_end + offset + 1), bn))`。

## 3. 三架构寄存器分块预算（`LOCAL: 0, STACK: 0` 硬红线）

`attn_bwd_dkdv_record` 同时驻留 `dk_acc`、`dv_acc`、`tk`、`tv`、`tq`、`tdo` 与 `P`/`dS` 瓦片，寄存器需求约为前向 N7 的 2.2 倍；按架构与头维 `D` 分级配置默认分块，全部以 `tileiras 13.5.37`（含 `-O3`）在 `sm_86`、`sm_90`、`sm_100` 上实测验证 `LOCAL: 0, STACK: 0` 且命中 Tensor Core MMA：

| 架构 | 头维 `D` | `dkdv (bm, bn)` | `dq (bm, bn)` | 设计取舍 |
| --- | ---: | --- | --- | --- |
| `Sm86`（RTX 3080） | `64` | `(32, 32)` | `(64, 32)` | 双累加器 + 活跃瓦片约 40 KiB，严守 `LOCAL: 0` |
| `Sm86`（RTX 3080） | `128` | `(16, 32)` | `(32, 32)` | 压缩 `bm` 保零溢出与零栈帧 |
| `Sm90`（H200） | `64` | `(64, 64)` | `(64, 64)` | 大块释放 Hopper Tensor Core 算力与高算术强度 |
| `Sm90`（H200） | `128` | `(32, 32)` | `(64, 32)` | `dkdv` 兼顾零溢出与 `D = 128` 吞吐 |
| `Sm100`（B200） | `64` | `(64, 64)` | `(64, 64)` | 对齐 Blackwell 高带宽与 TMA 流水 |
| `Sm100`（B200） | `128` | `(32, 32)` | `(64, 32)` | 全三代架构零溢出零栈帧 |

## 4. 8 组 Golden、双 Oracle 与 12 项设备负控

### 4.1 8 组 Golden

| # | Golden 名称 | 核入口 | `(B, H_q, H_kv, S_q, S_kv, D)` | 因果 | 精度 | 覆盖重点 |
| --- | --- | --- | --- | --- | --- | --- |
| G1 | `fa_fwd_lse_gqa_bf16` | `causal_gqa_flash_attn_lse_record` | `(2, 8, 2, 128, 128, 64)` | 是 | `BF16 -> BF16` | 前向双 `Out`（`o` + base-2 `lse`） |
| G2 | `fa_bwd_pre_bf16` | `attn_bwd_preprocess_record` | `(2, 8, 2, 128, 128, 64)` | 否 | `BF16 -> F32` | `Delta` 与 `cat` 非交错打包 `[bhq, 2, seq_q]` |
| G3 | `fa_bwd_dkdv_gqa_bf16_d64` | `attn_bwd_dkdv_record` | `(2, 8, 2, 128, 128, 64)` | 否 | `BF16 -> BF16` | 非因果 GQA `g = 4` 确定性跨 Q 头累加 `dK/dV` |
| G4 | `fa_bwd_dq_gqa_bf16_d64` | `attn_bwd_dq_record` | `(2, 8, 2, 128, 128, 64)` | 否 | `BF16 -> BF16` | 非因果 GQA `dQ`（`Grouped(2, 4)`） |
| G5 | `fa_bwd_dkdv_causal_tail_f32` | `attn_bwd_dkdv_record` | `(2, 6, 2, 65, 131, 64)` | 是 | `BF16 -> F32` | 矩形非对齐尾块（`65 x 131`）+ 因果块稀疏 + 尾行 `lt_i` 屏蔽 |
| G6 | `fa_bwd_dq_causal_tail_f32` | `attn_bwd_dq_record` | `(2, 6, 2, 65, 131, 64)` | 是 | `BF16 -> F32` | 矩形非对齐尾块 `dQ` + 因果早停 + 尾列 `lt_i` 屏蔽 |
| G7 | `fa_bwd_dkdv_d128_bf16` | `attn_bwd_dkdv_record` | `(1, 8, 2, 128, 128, 128)` | 是 | `BF16 -> BF16` | `D = 128` 寄存器零溢出三卡守门 |
| G8 | `fa_bwd_dq_d128_f16` | `attn_bwd_dq_record` | `(1, 8, 1, 128, 128, 128)` | 是 | `F16 -> F16` | MQA `g = 8`、`D = 128`、库层 `F16` 覆盖 |

### 4.2 独立 FP64 解析 + 中心有限差分双 Oracle（`scripts/tile-gpu-diff/fa2_bwd_diff.dawn`）

同流端到端串联真实前向伴生核与反向三核（`fwd_lse -> preprocess -> dkdv -> dq`），独立 FP64 宿主参考直接从量化输入重构 `(O, LSE, Delta, dQ, dK, dV)`，并附只读输入不变性与输出尾部哨兵核验：

1. **Exact 0-ULP 与双跑逐比特确定性**：`Q = 0, K = 0`（均匀权重 `P = 1 / valid_k`），`V` 与 `dO` 取小二进数，核验 `Delta, dV, dK, dQ` 精确 0 ULP，且连续两次完整四核运行逐比特一致（0 ULP 漂移）；
2. **General 覆盖矩阵**：覆盖非因果与因果、MHA（`g = 1`）与 GQA（`g = 4, 7, 8`）、非对齐尾块（`65 x 131`）与 `D = 64, 128`，核验 `F32 <= 5e-3`、`BF16 <= 2.5e-2`；
3. **数值中心有限差分梯度核验**：在小形状 `(B = 1, H_q = 4, H_kv = 2, S_q = 9, S_kv = 13, D = 64)`（非因果与因果双路径）上对标量损失 `L(Q, K, V) = sum(O * dO)` 执行 FP64 中心差分 `(L(x + h) - L(x - h)) / (2h)`（`h = 1e-4`），抽检 `Q, K, V` 梯度元素与 GPU `F32` 梯度比对误差 `<= 5e-3`，杜绝解析推导同错。

### 4.3 12 项设备负控清单（另配 `fabwd-bad-domain-reject` 静态域拒绝负控）

1. `fabwd-drop-delta`：`dS = P * (dP - Delta)` 漏减 `Delta`；
2. `fabwd-wrong-ds-sign`：`dS` 误写为 `P * (Delta - dP)`；
3. `fabwd-drop-p-mul`：`dS` 漏乘 `P`；
4. `fabwd-drop-causal-dkdv`：`attn_bwd_dkdv` 漏掉因果上三角屏蔽；
5. `fabwd-drop-causal-dq`：`attn_bwd_dq` 漏掉因果上三角屏蔽；
6. `fabwd-bad-causal-offset`：矩形 `seq_q != seq_kv` 漏加 `offset = seq_kv - seq_q`；
7. `fabwd-gqa-only-r0`：`attn_bwd_dkdv` GQA 组循环上界误写为 `1`，漏累加其余 `g - 1` 个 Q 头；
8. `fabwd-drop-dk-scale`：`attn_bwd_dkdv` 末尾漏乘 `scale`；
9. `fabwd-drop-dq-scale`：`attn_bwd_dq` 末尾漏乘 `scale`；
10. `fabwd-drop-q-tail-mask`：`attn_bwd_dkdv` 漏 `lt_i(q_row, seq_q)` 尾行掩码导致幽灵权重污染 `dK`/`dV`；
11. `fabwd-drop-k-tail-mask`：`attn_bwd_dq` 漏 `lt_i(k_col, seq_kv)` 尾列掩码导致幽灵权重污染 `dQ`；
12. `fabwd-lse-delta-swap`：`lse_delta` 读取对调平面 0（`LSE`）与平面 1（`Delta`）。

## 5. 三卡实测台账与冷 L2 端到端反向 TFLOPS

所有三卡均通过 L0-b 独立家族源 `scripts/tile-golden/families/fa2_bwd/kernels.dawn`（`family=c4a63e70216e`）完成增量录账。真卡实测中修正了两处架构瓦片计划以保证全三卡 100% 零溢出与无对齐故障：Ampere (`sm_86`) `D=128` 的 `attn_bwd_dq` 采用 `bm_dq=64, bn_dq=16, occupancy=2`（消除 `tileiras 13.5.37` 在 `bm_dq=32` 下的地址未对齐异常并维持 `local=0, regs=243`）；Blackwell (`sm_100`) `D=64` 的 `attn_bwd_dq` 采用 `bn_dq=32`（消除 `bn_dq=64` 时的 `104 B` 本地溢出）。修正后三卡全部 24 组工作负载（96 枚 CUBIN）均达到 `LOCAL_SIZE_BYTES = 0`。

| 设备 | 架构 | 驱动 / `tileiras` | 四核端到端台账 | 12 项设备负控 | 冷 L2 反向 TFLOPS（`preprocess+dkdv+dq` vs PyTorch SDPA `backward()`，`rounds=15`） |
| --- | --- | --- | --- | --- | --- |
| NVIDIA RTX 3080 | `sm_86` | `617.42` / `13.5.37` | `pass` (`exact=1 tolerance=7`, `base=75752c9e1b43`, `family=c4a63e70216e`) | `12/12` 硬红（0 SKIP） | 最高 `39.6 TFLOPS`（`gqa_d64_s2048_nc`，`0.76x` SDPA）；`llama3_8b_s4096_c` 达 `30.5 TFLOPS`（`0.56x`）；全部 8 组 `0.55x` 至 `0.77x` |
| NVIDIA H200 | `sm_90` | `580.95.05` / `13.5.37` | `pass` (`exact=1 tolerance=7`, `base=0515d76db3ef`, `family=c4a63e70216e`) | `12/12` 硬红（0 SKIP） | 最高 `211.7 TFLOPS`（`gqa_d64_s2048_nc`，`0.52x` SDPA）；`llama3_8b_s4096_c` 达 `141.4 TFLOPS`（`0.30x`）；全部 8 组 `0.30x` 至 `0.52x` |
| NVIDIA B200 | `sm_100` | `580.159.04` / `13.5.37` | `pass` (`exact=1 tolerance=7`, `base=d07db2cbb5df`, `family=c4a63e70216e`) | `12/12` 硬红（0 SKIP） | 最高 `290.3 TFLOPS`（`gqa_d64_s2048_nc`，`0.44x` SDPA）；`llama3_8b_s4096_c` 达 `251.6 TFLOPS`；`llama3_70b_s2048_c` 达 `221.8 TFLOPS`；全部 8 组 `0.26x` 至 `0.68x` |

三卡 8 组冷 L2 反向工作负载实测明细（`BF16`，全 `LOCAL_SIZE_BYTES = 0`）：

| 工作负载 | RTX 3080 (`sm_86`) | H200 (`sm_90`) | B200 (`sm_100`) |
| --- | --- | --- | --- |
| `gqa_d64_s2048_nc` (`B=4, 32/8, S=2048, D=64`) | `8,670.2 us` / `39.6 TFLOPS` (`0.76x`) | `1,623.1 us` / `211.7 TFLOPS` (`0.52x`) | `1,183.8 us` / `290.3 TFLOPS` (`0.44x`) |
| `gqa_d64_s2048_c` (`causal`) | `5,308.4 us` / `32.4 TFLOPS` (`0.77x`) | `1,181.0 us` / `145.5 TFLOPS` (`0.49x`) | `1,121.3 us` / `153.2 TFLOPS` (`0.38x`) |
| `gqa_d64_s4096_c` (`B=2, 32/8, S=4096, D=64`) | `9,995.3 us` / `34.4 TFLOPS` (`0.70x`) | `2,155.5 us` / `159.4 TFLOPS` (`0.44x`) | `2,073.4 us` / `165.7 TFLOPS` (`0.26x`) |
| `llama3_8b_s1024_nc` (`B=4, 32/8, S=1024, D=128`) | `5,998.6 us` / `28.6 TFLOPS` (`0.55x`) | `1,069.7 us` / `160.6 TFLOPS` (`0.39x`) | `806.9 us` / `212.9 TFLOPS` (`0.46x`) |
| `llama3_8b_s1024_c` (`causal`) | `3,138.6 us` / `27.4 TFLOPS` (`0.67x`) | `768.2 us` / `111.8 TFLOPS` (`0.42x`) | `468.6 us` / `183.3 TFLOPS` (`0.68x`) |
| `llama3_8b_s2048_c` (`B=2, 32/8, S=2048, D=128`) | `5,819.4 us` / `29.5 TFLOPS` (`0.58x`) | `1,388.4 us` / `123.7 TFLOPS` (`0.34x`) | `800.8 us` / `214.5 TFLOPS` (`0.33x`) |
| `llama3_8b_s4096_c` (`B=2, 32/8, S=4096, D=128`) | `22,549.5 us` / `30.5 TFLOPS` (`0.56x`) | `4,858.9 us` / `141.4 TFLOPS` (`0.30x`) | `2,731.0 us` / `251.6 TFLOPS` (`0.26x`) |
| `llama3_70b_s2048_c` (`B=2, 64/8, S=2048, D=128`) | `11,629.6 us` / `29.6 TFLOPS` (`0.63x`) | `2,723.5 us` / `126.2 TFLOPS` (`0.32x`) | `1,549.2 us` / `221.8 TFLOPS` (`0.36x`) |

## 6. 不做的（理由）

1. **不做单核 `atomicAdd` 写 `dQ` 版本**：浮点原子加破坏训练逐比特确定性，且在高并发写竞争下性能不稳定；拆分为 `dkdv` 与 `dq` 两个独立核是工业界无原子确定性范式。
2. **不在首刀引入 Dropout、ALiBi、Sliding Window 或 Varlen Ragged 反向**：这些特性需要额外 RNG 状态或变长偏移表参数槽，首刀聚焦 GQA + Causal + 矩形非对齐尾块核心闭环。
3. **不修改既有 N7 `gqa_flash_attn_record` 签名**：通过伴生入口 `gqa_flash_attn_lse_record`（静态折叠 `scale` 输出 base-2 `lse`）保持既有 N7 golden 与台账零字节变动。
