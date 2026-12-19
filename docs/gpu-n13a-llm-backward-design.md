# GPU N13a：融合 LLM 反向核心套件（SwiGLU、Cross-Entropy、确定性两阶段 RMSNorm）与三卡契约

> 状态：**current**。本文承接 [GPU N3：RMSNorm 核与三卡数值及性能契约](gpu-n3-rmsnorm-design.md)、[GPU N6：混合精度 SwiGLU 门控激活核（双缓冲与打包 `[M, 2*D]`）与三卡契约](gpu-n6-swiglu-design.md) 与 [GPU N9：融合在线交叉熵损失（Fused Online Cross-Entropy Loss）核与三卡契约](gpu-n9-cross-entropy-design.md)，定义面向 LLM 端到端训练反传的三组融合反向核：`swiglu_bwd_record` / `swiglu_packed_bwd_record`、`cross_entropy_bwd_record` / `smooth_cross_entropy_bwd_record`（消费 N9 前向 `lse`）、以及确定性两阶段 `rmsnorm_bwd_part_record` + `rmsnorm_bwd_dgamma_record`（配便捷入口 `rmsnorm_bwd_record`），并在 `sm_86` / `sm_90` / `sm_100` 全三卡上建立 `LOCAL: 0, STACK: 0`、FP64 解析与中心有限差分双 Oracle、12 项负控与冷 L2 反向带宽及显存节省契约。

## 1. 目标与零后端改动边界

在标准 PyTorch 训练反传中，MLP SwiGLU、大词表 Cross-Entropy（`V = 128256` / `152064`）与 RMSNorm 反向若按算子拆开执行，会产生大量中间张量往返 HBM，且交叉熵反向常需要物化整张 `[N, V]` FP32 概率表（在 Llama-3 `N = 4096, V = 128256` 下单张表高达 `2.10 GB`），RMSNorm 反向若使用全局原子加 `atomicAdd` 归约 `d_gamma` 则会破坏训练比特确定性并受高并发写热点拖累。

N13a 在**零修改 `packages/tileir/`、`std/gpu.dawn`、`std/narrow.dawn`、`runtime/c/` 与 `.github/workflows/*.yml`** 的前提下，全部保持在 `<= trace6` 固定入口边界内，且 100% 跨 `sm_86`（RTX 3080）、`sm_90`（H200）、`sm_100`（B200）三代架构全通。既有 N1 至 N12 全部 golden、台账与前向核保持逐字节不动。

库层对激活与梯度输出保留 `BF16` / `F16` / `F32` 抽象；对外前端、站点与文档示例遵循 `BF16` / `F32` 呈现约定。

## 2. 三组反向核数学推导与 Tile IR 表达

### 2.1 SwiGLU 反向：`swiglu_bwd_record` 与 `swiglu_packed_bwd_record`

前向定义为 `y = silu(g) * u`，其中 `silu(g) = g * sig(g)`、`sig(g) = 1 / (1 + exp(-g))`。记上游梯度为 `dy = dL / dy`，全部中间量在 FP32 中计算：

```text
sig        = 1.0 / (1.0 + exp(-g))
silu_g     = g * sig
silu_prime = sig * (1.0 + g * (1.0 - sig))
d_gate     = cast_out(dy * u * silu_prime)
d_up       = cast_out(dy * silu_g)
```

**全有限浮点无 NaN 证明**：对任意有限 `g in F32`，若 `g >= 89.0`，则 `exp(-g) = 0.0`、`sig = 1.0`、`1.0 - sig = 0.0`、`g * 0.0 = 0.0`、`silu_prime = 1.0`；若 `g <= -89.0`，则 `exp(-g) = +inf`、`sig = 0.0`、`1.0 - sig = 1.0`、`g * 1.0 = g`（有限）、`1.0 + g`（有限）、`0.0 * (1.0 + g) = -0.0`（绝不出现 `0 * inf`）。因此无需额外分段裁剪即可覆盖 `g = 0, +100, -100` 等极端值。

- **双缓冲版本 `swiglu_bwd_record`**（`trace5`）：签名 `(d_out, gate, up, d_gate, d_up)`，复用 N6 `SwiGLUShape`、`SwiGLUPlan`、`SwiGLUElem`，按 `[bm, bd]` 瓦片逐块读取 `dy, g, u` 并写出 `d_gate, d_up`；
- **打包版本 `swiglu_packed_bwd_record`**（`trace3`）：签名 `(d_out, gate_up, d_gate_up)`，复用 `Shared` 句柄与双 `tensor_view`（`gate` 偏移 `0`、`up` 偏移 `dim`，行步长 `[2 * dim, 1]`），避免上游合并投影额外搬运内存。

### 2.2 2D 零循环 Cross-Entropy 反向：`cross_entropy_bwd_record` 与 `smooth_cross_entropy_bwd_record`

设前向 logits 为 `Z: [N, V]`、目标索引 `targets: [N]`（`I32`）、N9 前向写出的每行 log-sum-exp 为 `lse: [N]`（`F32`）、上游标量行损失梯度 `d_loss: [N]`（`F32`，典型取 `1 / N_valid` 或逐 token 权重），忽略标签 `ignore_index: Scalar(I32)`，标签平滑系数 `eps in [0, 1)`（在录制期折叠为编译期常量，保持 `trace6` 签名）。

对任意行 `r in [0, N)` 与列 `c in [0, V)`：

```text
若 targets[r] == ignore_index：
    d_logits[r, c] = 0
否则：
    p_{r,c}        = exp(f32(Z[r, c]) - lse[r])
    d_logits[r, c] = cast_out((p_{r,c} - (1 - eps) * 1[c == targets[r]] - eps / V) * d_loss[r])
```

关键设计决策：

1. **2D 零循环并行网**：直接消费 N9 前向保存的 `lse[r]`，整行 softmax 归一化统计量无需二次规约。发射 2D 网格 `[N, ceil_div(V, bv), 1]`，每个 CTA 仅处理单个 `[1, bv]` 瓦片（默认 `bv = 2048` 面向 `sm_90`/`sm_100`，`bv = 1024` 面向 `sm_86`），在 `N` 较小时也能充分打满全卡 SM 并发，且绝不物化 `[N, V]` 中间概率张量；
2. **64 位 `TensorView` 寻址**：通过 `tensor_view` 64 位步长寻址 `[N, V]`，天然支持 `N * V > 2^31 - 1`（如 `N = 16384, V = 152064`，总元素 `2.49e9`）而不发生 `I32` 溢出；
3. **`ignore_index` 零 HBM 读早退与防毒值**：CTA 先读取标量 `t = targets[r]`，若 `t == ignore_index`，在 `d_if` 分支内**直接跳过 `load_cell(logits)`** 并写出精确零瓦片。即便忽略行的 logits 含 `+Inf` 或 `NaN`，输出梯度仍保持精确 `0.0`，且节省整行 HBM 读带宽；
4. **严格行守恒性质**：对任意非忽略行，`sum_c p_{r,c} = 1`，故精确数学上满足 `sum_c d_logits[r, c] = (1 - (1 - eps) - eps) * d_loss[r] = 0`。

### 2.3 确定性两阶段 RMSNorm 反向：`rmsnorm_bwd_part_record` 与 `rmsnorm_bwd_dgamma_record`

前向为 `y_j = x_j * rstd * gamma_j`，其中 `rstd = 1 / sqrt((1 / D) * sum_j x_j^2 + eps)`。给定上游梯度 `dy: [M, D]`、输入 `x: [M, D]`、权重 `gamma: [D]`（`F32`），逐行梯度与权重梯度为：

```text
sq   = sum_{j=0}^{D-1} x_j^2
rstd = 1.0 / sqrt(sq / D + eps)
dot  = sum_{j=0}^{D-1} (dy_j * gamma_j * x_j)
c    = (dot / D) * rstd^2
dx_j = cast_out((dy_j * gamma_j - x_j * c) * rstd)
d_gamma_j = sum_{r=0}^{M-1} (dy_{r,j} * x_{r,j} * rstd_r)
```

关键设计决策：

1. **为什么选择确定性两阶段规约而非全局 `atomic_red_view`**：
   - **比特级确定性**：连续多次运行相同输入输出逐比特一致（0 ULP 漂移），满足可复现训练要求；
   - **消除高并发原子写热点**：当 `M = 4096` 时，全卡数千行同时对同一 `[D]` 向量做 `atomicAdd` 会严重串行化 L2 写带宽，而两阶段规约让每个 CTA 只写私有行 `d_gamma_part[g, :]`，Stage 2 再沿列并行归约仅 `G` 行（如 `G = 128`），开销极低；
   - **零调用方清零（Zero Memset）**：Stage 1 在每个 CTA 的首行 `r == r_start` 直接覆写 `d_gamma_part[g, :]`，无需宿主提前 `cudaMemset` 清零中间缓冲。
2. **均衡非空行切分（Balanced Row Partition）**：约束 `1 <= G <= rows`，定义：
   ```text
   q       = rows / G
   rem     = rows % G
   r_start = g * q + min(g, rem)
   r_end   = r_start + q + (1 if g < rem else 0)
   ```
   每个 CTA `g in [0, G)` 严格分配至少 1 行（零空 CTA），所有行不重不漏覆盖 `[0, rows)`，且仅使用 32 位安全乘法（`g * q <= rows`），不会像 `(g + 1) * rows / G` 在大 `rows * G` 下触发 `I32` 溢出。默认 `G = min(rows, 128)`（`sm_90`/`sm_100`）与 `min(rows, 64)`（`sm_86`）。
3. **Pass 1 同趟重算 `rstd`（零额外 HBM 读、100% 兼容 N3）**：计算 `dot` 必须读 `x`，顺手在同一趟累加 `sq = sum(x^2)` 并按 N3 同口径精确 IEEE `sqrt` + `div`（无 FTZ）计算 `rstd`，不仅避免额外 HBM 流量，还无需修改 N3 前向核签名以额外落盘 `rstd`。
4. **单块（`chunks == 1`）与多块（`chunks > 1`）零溢出路径**：
   - `chunks == 1`（`dim <= block`）：`gamma` 与 `dg_acc` 常驻寄存器，主循环结束后单次 `store_view(pv_dg, [g, 0], dg_acc)`；
   - `chunks > 1`（如 `D = 4096 / 8192 / 12288`，`block = 1024`）：在行循环前先由当前 CTA 无分支清零自身私有行 `d_gamma_part[g, :]`（仍保持零调用方 memset 契约且避免内层 `k` 循环分支触发 `-O3` 溢出），Pass 1 跨块规约标量 `(sq, dot)`，Pass 2 逐块写出 `dx` 并读回累加 `d_gamma_part[g, k]`，始终只在寄存器保留单块瓦片，确保全三代架构在默认与 `-O3` 下均 `LOCAL: 0, STACK: 0`。
5. **Stage 2 `rmsnorm_bwd_dgamma_record`**（`trace2`）：签名 `(d_gamma_part, d_gamma)`，沿 `ceil_div(dim, bd)` 并行网格对 `g in 0..G` 累加 `d_gamma_part[g, :]` 并写出 `d_gamma`。便捷工厂 `rmsnorm_bwd_record` 一次返回 `(stage1, stage2)` 两个核。

## 3. 9 组 Golden、双 Oracle 与 12 项负控

### 3.1 9 组 Golden（全三卡 `sm_86` / `sm_90` / `sm_100` 均要求 `LOCAL: 0, STACK: 0`）

| # | Golden 名称 | 核工厂 | 形状 | 精度 | 覆盖重点 |
| --- | --- | --- | --- | --- | --- |
| G1 | `swiglu_bwd_bf16_tail` | `swiglu_bwd_record` | `(17, 257)` | `BF16 -> BF16` | 非对齐尾块与混合精度 |
| G2 | `swiglu_bwd_f32_ffn` | `swiglu_bwd_record` | `(64, 3072)` | `F32 -> F32` | 典型 FFN 宽度与 FP32 路径 |
| G3 | `swiglu_packed_bwd_bf16` | `swiglu_packed_bwd_record` | `(17, 257)` | `BF16 -> BF16` | `Shared` 双偏移 `[M, 2*D]` 打包布局 |
| G4 | `ce_bwd_bf16_v32k` | `cross_entropy_bwd_record` | `(64, 32000)` | `BF16 -> BF16` | Llama-2 词表 2D 零循环与 `ignore_index` 分支 |
| G5 | `ce_bwd_f32_v50257` | `cross_entropy_bwd_record` | `(17, 50257)` | `F32 -> F32` | 奇词表非对齐尾块与 FP32 路径 |
| G6 | `ce_smooth_bwd_bf16_v50257` | `smooth_cross_entropy_bwd_record` | `(17, 50257)` | `BF16 -> BF16` | `label_smoothing = 0.1` 编译期常量折叠 |
| G7 | `rmsnorm_bwd_part_bf16_d257` | `rmsnorm_bwd_part_record` | `(65, 257, G=16)` | `BF16 -> BF16` | 单块路径、非整除 `rows % G != 0` 与非 2 的幂 `dim` |
| G8 | `rmsnorm_bwd_part_bf16_d4096` | `rmsnorm_bwd_part_record` | `(128, 4096, G=32)` | `BF16 -> F32` | 多块 2 趟路径、CTA 私有回写与混合输出精度 |
| G9 | `rmsnorm_bwd_dgamma_d4096` | `rmsnorm_bwd_dgamma_record` | `(G=32, dim=4096)` | `F32 -> F32` | Stage 2 确定性 `d_gamma` 归约 |

### 3.2 独立 FP64 解析 + 中心有限差分双 Oracle（`scripts/tile-gpu-diff/llm_bwd_diff.dawn`）

所有数值用例均配备 64 元素前后哨兵核验只读输入零篡改、输出零越界写，覆盖两层独立校验：

1. **SwiGLU 反向**：
   - Exact 极端点：`g in {0.0, +100.0, -100.0}` 验证精确无 NaN（`silu_prime` 分别命中 `0.5, 1.0, 0.0`）；
   - 双缓冲与打包 `[M, 2*D]` 逐元素一致性与 FP64 解析参考（`F32 <= 1e-5`、`BF16` 单调包络 + `1 ULP`）；
   - 中心有限差分梯度检验（`(4, 17)`，`h = 1e-5`，`(f(x + h) - f(x - h)) / (2h)` 相对误差 `<= 1e-3`）。
2. **Cross-Entropy 反向**：
   - **端到端联动 N9 前向**：先在真卡上跑 N9 `cross_entropy_record` 产出 `lse`，直接喂入 `cross_entropy_bwd_record` 与 `smooth_cross_entropy_bwd_record`；
   - `ignore_index` 毒值保护：在忽略行注入 `+Inf` / `NaN` logits，验证整行梯度精确为 `0.0`；
   - One-Hot 与均匀 logits 精确解析检验、行梯度守恒 `|sum_c d_logits[r, c]| <= 1e-4 * |d_loss[r]|`；
   - 64 位大张量步长覆盖（`N * V > 2^31 - 1` 零溢出寻址校验）；
   - 中心有限差分梯度检验（`(4, 65)`，`h = 1e-5`，含普通与 `label_smoothing = 0.1` 两条路径）。
3. **RMSNorm 反向**：
   - **端到端联动 N3 前向 + 确定性两阶段复跑**：在真卡上先跑 N3 `rmsnorm` 校验前向，再连续两次运行 Stage 1 + Stage 2，验证 `dx` 与 `d_gamma` 的逐比特 0 ULP 可复现性；
   - Exact 0-ULP 解析点：`x_{r,j} = (-1)^(r+j)`、`gamma = 1`、`dy = 1`、`eps = 3.0`，精确 `rstd = 0.5`、`dx = 0.375 * (-1)^(r+j)`（0 ULP）、`d_gamma = rows * 0.5`（0 ULP）；
   - 非整除 `rows = 65, G = 16`、非 2 的幂 `dim = 257`、多块 `D = 4096 / 8192 / 12288`（覆盖 Llama-3 8B / 70B 宽度）；
   - 中心有限差分梯度检验（`(7, 33)`，`h = 1e-5`，同时核验 `dx` 与 `d_gamma`）。

### 3.3 12 项设备负控清单（另配 `llm-bwd-domain-rejections` 录制期域拒绝负控）

1. `swiglu-bwd-drop-deriv-term`：删去 `silu_prime` 中的 `g * (1 - sig)` 项；
2. `swiglu-bwd-swap-outputs`：对调 `d_gate` 与 `d_up` 输出句柄；
3. `swiglu-bwd-exp-pos-sign`：`exp(-g)` 误写为 `exp(+g)`；
4. `swiglu-bwd-packed-bad-off`：打包版本 `up` 视图偏移误用 `0` 替代 `dim`；
5. `ce-bwd-drop-target-one`：漏减目标列指示项 `(1 - eps) * 1[c == t]`；
6. `ce-bwd-drop-ignore-zero`：`ignore_index` 命中行仍写出非零梯度；
7. `ce-bwd-drop-dloss-mul`：漏乘上游标量梯度 `d_loss[r]`；
8. `ce-bwd-smooth-drop-eps-v`：标签平滑路径漏减均匀补偿 `eps / V`；
9. `rmsnorm-bwd-drop-proj`：漏减切向投影项 `x * c`；
10. `rmsnorm-bwd-div-padded-d`：`mean` 归一化误除以填充块宽 `block` 而非真实 `dim`；
11. `rmsnorm-bwd-bad-row-part`：行切分漏加余数 `min(g, rem)` 导致尾部行漏算/重叠；
12. `rmsnorm-bwd-dgamma-drop-g0`：Stage 2 规约循环起点误从 `1` 开始漏加 `g = 0`。

## 4. 三卡实测台账与冷 L2 反向带宽 / 显存节省

所有三卡均通过 L0-b 独立家族源 `scripts/tile-golden/families/llm_bwd/kernels.dawn`（`family=c4c0ac4eb93e`）完成增量录账，全家族全部 20 组冷 L2 基准在三张卡上均保持 `LOCAL_SIZE_BYTES = 0`（零本地内存溢出）。

| 设备 | 架构 | 驱动 / `tileiras` | 三组反向核台账 | 12 项设备负控 | 冷 L2 反向带宽 / 相对 PyTorch `backward()` 加速与显存节省（`rounds=15`，L2 flush `>= 128 MiB`） |
| --- | --- | --- | --- | --- | --- |
| NVIDIA RTX 3080 | `sm_86` | `617.42` / `13.5.37` | `pass` (`exact=4 tolerance=21`, `base=75752c9e1b43`, `family=c4c0ac4eb93e`) | `12/12` 硬红（0 SKIP） | SwiGLU 反向最高 `806.5 GB/s`（`1.74x` 至 `1.76x`）；CE 反向最高 `805.0 GB/s`（`2.20x` 至 `2.57x`，`3.00x` 显存节省：`1188.0` vs `3564.0 MiB`）；RMSNorm 反向 `bf16->f32` 最高 `575.0 GB/s`（`1.24x` 至 `2.42x`） |
| NVIDIA H200 | `sm_90` | `580.95.05` / `13.5.37` | `pass` (`exact=4 tolerance=21`, `base=0515d76db3ef`, `family=c4c0ac4eb93e`) | `12/12` 硬红（0 SKIP） | SwiGLU 反向最高 `3,705.6 GB/s`（`1.73x` 至 `1.82x`）；CE 反向最高 `3,680.6 GB/s`（`1.43x` 至 `2.52x`，`3.00x` 显存节省）；RMSNorm 反向 `bf16->f32` `D=1024` 达 `961.3 GB/s`（`2.38x`） |
| NVIDIA B200 | `sm_100` | `580.159.04` / `13.5.37` | `pass` (`exact=4 tolerance=21`, `base=d07db2cbb5df`, `family=c4c0ac4eb93e`) | `12/12` 硬红（0 SKIP） | SwiGLU 反向最高 `4,888.5 GB/s`（`1.63x` 至 `4.62x`）；CE 反向最高 `3,995.2 GB/s`（`1.26x` 至 `3.47x`，`V=152064` 达 `2.18x` 与 `3.00x` 显存节省）；RMSNorm 反向 `bf16->f32` `D=1024..4096` 达 `1.54x` 至 `2.09x` |

代表性大尺寸形状三卡冷 L2 实测明细（`rows=4096`，`BF16`）：

| 子族与形状 | RTX 3080 (`sm_86`) | H200 (`sm_90`) | B200 (`sm_100`) | 额外显存比 |
| --- | --- | --- | --- | --- |
| `swiglu_bwd` `4096x8192` | `425.0 us` / `789.6 GB/s` (`1.74x`) | `94.1 us` / `3,565.4 GB/s` (`1.80x`) | `68.6 us` / `4,888.5 GB/s` (`4.62x`) | 零中间激活 |
| `swiglu_packed_bwd` `4096x14336` | `731.1 us` / `803.1 GB/s` (`1.76x`) | `158.8 us` / `3,696.6 GB/s` (`1.74x`) | `132.1 us` / `4,445.3 GB/s` (`1.63x`) | 零中间激活 |
| `ce_bwd` `4096x128256` (Llama-3) | `3,088.4 us` / `680.4 GB/s` (`2.20x`) | `570.9 us` / `3,680.6 GB/s` (`2.40x`) | `529.0 us` / `3,972.2 GB/s` (`2.17x`) | `3.00x` (`1,002` vs `3,006 MiB`) |
| `ce_bwd` `4096x152064` (Qwen-2.5) | `3,564.5 us` / `699.0 GB/s` (`2.25x`) | `677.9 us` / `3,675.3 GB/s` (`2.38x`) | `623.6 us` / `3,995.2 GB/s` (`2.18x`) | `3.00x` (`1,188` vs `3,564 MiB`) |
| `rmsnorm_bwd` `4096x4096` (`bf16->f32`) | `312.2 us` / `430.0 GB/s` (`1.82x`) | `185.9 us` / `722.3 GB/s` (`0.87x`) | `187.4 us` / `716.4 GB/s` (`1.54x`) | 两阶段确定性规约 |

## 5. 不做的（理由）

1. **不在 N13a 中纳入 FlashAttention / GQA 反向（`flash_attn_bwd`）与 LayerNorm / RoPE 反向**：FlashAttention 反向需要独立的 `D_i` 预处理核、双向 `dQ` / `dK` / `dV` 重算循环与更高寄存器压力管理，划归独立后续 N13b 专题；本篇先交付纯内存受限与大词表训练三大热点的完整反向闭环。
2. **不在 `rmsnorm_bwd_part_record` 中使用 `atomic_red_view` 跨 CTA 原子累加 `d_gamma`**：全局原子加无法提供跨运行的比特级确定性，且在高行并发下存在明显写竞争；两阶段 CTA 私有累加再归约同时保证确定性、零清零开销与高吞吐。
3. **不修改既有 N3 `rmsnorm_record` 签名去落盘 `rstd`**：反向 Pass 1 计算 `dot` 时原本就必须读取整行 `x`，顺手重算 `rstd` 零额外 HBM 读带宽，且保持 N3 前向接口与全部既有 golden 逐字节不动。
