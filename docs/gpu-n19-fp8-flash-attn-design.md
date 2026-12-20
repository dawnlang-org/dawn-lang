# GPU P0 N19 设计：FP8 (`E4M3`) GQA / Causal FlashAttention（`sm_90` + `sm_100`）

> 状态：**current**

## 1. 目标与边界

N19 在**零改动** `packages/tileir/`、`std/gpu.dawn`、`std/narrow.dawn`、`runtime/c/` 与 `.github/workflows/` 的前提下，交付基于 `F8E4M3FN` 硬件 Tensor Core MMA 的原生 GQA / Causal FlashAttention 工厂（`fp8_gqa_flash_attn_record` 与 `causal_fp8_gqa_flash_attn_record`），将 Dawn 的注意力算力从 N7 BF16 推向 Hopper（`sm_90`）与 Blackwell（`sm_100`）的 FP8 Tensor Core 天花板。

- **架构墙（`arch_floor = sm_90`）**：沿用 N12 的 `arch_floors` 契约。
  - `sm_86`：`tileiras 13.5.37` 精确返回 `rc = 5`（`unsupported type 'f8E4M3FN'`），静态拒收测试显式校验，设备对拍洁净 `SKIP`。
  - `sm_90`（H200）与 `sm_100`（B200）：全量编译、100% `LOCAL: 0, STACK: 0`、通过双路径 FP64 独立 Oracle 与 12 项设备级负控。
- **多精度抽象与前端呈现**：输入 `Q/K/V` 为 `F8E4M3FN`；输出 `O` 通过库层 `Fp8FaOut` 枚举支持 `BF16`、`F16`、`F32`，前端基准统一呈 `BF16`。

## 2. 精确 6 槽 `trace6` 布局与每头反缩放协议

为在零修改 `packages/tileir/src/prog.dawn`（最高 6 槽 `trace6`）前提下支持 per-tensor 与 per-head 两种 FP8 量化协议，将缩放因子合并进连续 `descales` 缓冲：

1. `q`：`In(F8E4M3FN, cells([bhq, seq_q, d], [1, bm, d], along = [Axis(2), Axis(0), Axis(1)], squeeze = [0], pad = PadZero))`
2. `k`：`In(F8E4M3FN, cells([bhkv, cap_kv, d], [1, bn, d], along = [Grouped(2, hq / hkv), Free, Axis(1)], squeeze = [0], pad = PadZero))`
3. `v`：`In(F8E4M3FN, cells([bhkv, cap_kv, d], [1, bn, d], along = [Grouped(2, hq / hkv), Free, Axis(1)], squeeze = [0], pad = PadZero))`
4. `o`：`Out(OutElem, cells([bhq, seq_q, d], [1, bm, d], along = [Axis(2), Axis(0), Axis(1)], squeeze = [0]))`
5. `descales`：`In(F32, Whole)`，逻辑形状 `[bhq, 2]`（`descales[bh, 0] = qk_scale = scale_q * scale_k * softmax_scale`，`descales[bh, 1] = v_scale = scale_v`）。每个 CTA 在进入 KV 主循环前仅执行 2 次标量加载，并在循环外折叠 `log2e = 1.4426950408889634` 与 `1.0 / 256.0`。
6. `kv_len`：`Scalar(I32)`，运行时动态有效前缀长度（`1 <= kv_len <= cap_kv`），沿用 N7 的 `read_prefix` 收窄与右下角对齐因果屏蔽。

## 3. 核心数值算法：免 `reduce_max` 精确 2 的幂在线 `P` 量化与双架构累加防线

### 3.1 第一 GEMM 与在线 Softmax

- `raw = mma(tq, key.transpose(), 0.0)`：沿 `head_dim in {64, 128}` 单次完成 `F8E4M3FN x F8E4M3FN -> F32`，无跨 K 块 WGMMA 串行累加，天然不受 Hopper 14 位截断影响。
- `scores = raw * (qk_scale * log2e)`，经单一有效列界 `eff_limit` 将越界/未来键屏蔽为 `-inf`。
- `m_new = max(m, reduce_max(masked, keepdims = true))`，`p = exp2(masked - m_new, ftz = true)`，`alpha = exp2(m - m_new, ftz = true)`，`l = l * alpha + reduce_sum(p, keepdims = true)`。

### 3.2 精确 2 的幂在线 `P` 量化（`P * 256.0 -> F8E4M3FN`）

由于 `p in [0.0, 1.0]` 数学严格有界，内循环直接计算：

```text
p_f8 = float_to_float(p * 256.0, F8E4M3FN)
```

- `256.0 = 2^8 <= 448.0`（`F8E4M3FN` 最大有限值），乘法仅做无损指数平移 `+8`，0 尾数舍入。
- 将原本处于次正规或下溢区的 `[2^-14, 2^-7]` 注意力权重全部抬升进 `F8E4M3FN` 正规区（最小非零权重下探至 `2^-17 = 7.63e-6`，精度提升 256 倍），同时彻底免除内循环逐块 `reduce_max(p)` 与除法开销。
- 在 epilogue 一次乘回 `v_scale * (1.0 / 256.0)` 并除以 `l`，内循环零额外反缩放操作。

### 3.3 第二 GEMM 双架构防线（`pv_promote`）

- **`sm_90`（Hopper 默认 `pv_promote = true`）**：每块先以零初值执行 `pv = mma(p_f8, v_tile, 0.0)`，再由 CUDA Core 以完整 23 位 IEEE FP32 执行 `acc = acc * alpha + pv`，彻底消除 Hopper FP8 WGMMA 14 位内部累加器在长序列（如 `cap_kv = 2048` 跨 32 块）上的累加截断漂移。
- **`sm_100`（Blackwell 默认 `pv_promote = false`）**：Blackwell Tensor Core 原生提供完整 FP32 累加精度，直接执行 `acc = mma(p_f8, v_tile, acc * alpha)`，省去一张 `[bm, d]` FP32 临时瓦片以换取更高驻留率与峰值 TFLOPS。

## 4. 域约束、Golden 矩阵、双路径 Oracle 与负控矩阵

- **域约束**：`batch, hq, hkv, seq_q, cap_kv >= 1`，`hq % hkv == 0`，`head_dim in {64, 128}`，`bm in {64, 128, 256}`，`bn in {64, 128}`（均须为 2 的幂），所有张量元素计数严防 `I32` 溢出。
- **8 组 Golden**：`fp8_fa_g1_mha_d64_f32`、`fp8_fa_g2_gqa_d128_bf16`、`fp8_fa_g3_causal_gqa_d128_bf16`、`fp8_fa_g4_tail_nonaligned_f32`、`fp8_fa_g5_mqa_d64_f16`、`fp8_fa_g6_longk_hopper14_f32`、`fp8_fa_g7_decode_sq1_bf16`、`fp8_fa_g8_sm100_direct_acc_bf16`。
- **双路径独立 FP64 Oracle（`scripts/tile-gpu-diff/fp8_fa_diff.dawn`）**：
  - Oracle 1（FP8 量化模拟参考）：用 FP64 读取 `f8e4m3fn_of_bits(Q/K/V)`，精确模拟 `P_q = f8e4m3fn_round(P * 256.0) / 256.0` 的参考输出，并在 2 的幂精确算例与 `cap_kv = 2048` Hopper 14 位防线算例上校验极紧误差与 2 次启动位级确定性。
  - Oracle 2（纯 FP64 理想注意力参考）：同步报告相对未量化 `P` 的端到端量化误差包络，实证 `256.0` 缩放显著优于无缩放 `P` 量化。
- **2 项静态负控 + 12 项设备级负控**：
  - 静态：`fp8-fa-invalid-domain-reject`、`fp8-fa-sm86-arch-reject`（验证 `sm_86` `rc = 5` `unsupported type 'f8E4M3FN'`）。
  - 设备级：`fp8-fa-drop-qk-scale`、`fp8-fa-drop-v-scale`、`fp8-fa-drop-log2e`、`fp8-fa-drop-p-quant-scale`、`fp8-fa-wrong-p-unscale`、`fp8-fa-drop-causal-mask`、`fp8-fa-wrong-causal-align`、`fp8-fa-drop-kv-len-mask`、`fp8-fa-drop-gqa-group`、`fp8-fa-drop-alpha-rescale`、`fp8-fa-drop-l-norm`、`fp8-fa-swap-head-descales`。

## 5. 三卡实测台账与冷 L2 基准

三卡均在 `tileiras 13.5.37` 下完成 L0 按家族独立台账（`family=497d7bcf16ce`）：`sm_86` 按 `arch_floor = sm_90` 洁净记录 `skipped:arch_floor@sm_90`（静态探针校验 `tileiras rc = 5`）；`sm_90`（H200）与 `sm_100`（B200）双卡 `10/10` 独立 FP64 Oracle 全过、`12/12` 实卡设备负控全部硬红（0 SKIP），且双卡 16 组冷 L2 基准共 32/32 实例全部满足 `LOCAL_SIZE_BYTES = 0`、与 FP32 参考余弦相似度全程 `>= 0.99962`。

| 架构 | 硬件 | 正式录账行与状态 | 冷 L2 峰值 TFLOPS（`D=128` / `D=64`） | Decode 有效带宽与精度备注 |
| --- | --- | --- | --- | --- |
| `sm_86` | RTX 3080 (`617.42`) | `skipped:arch_floor@sm_90`（架构墙 `rc = 5`） | 不适用 | 静态探针实证 `unsupported type 'f8E4M3FN'` |
| `sm_90` | NVIDIA H200 (`580.95.05`) | `pass` (`10/10`, `12/12` 硬红, `LOCAL=0`) | `464.3 TF` (`llama3_8b_s8192_nc`, `0.67x` PT BF16 SDPA) / `418.1 TF` (`causal`) / `313.6 TF` (`D=64`) | `dec_kv8192`: `549.5 GB/s`, `cos=0.99962..0.99974`（`pv_promote=true` 杜绝 Hopper 14-bit 截断） |
| `sm_100` | NVIDIA B200 (`580.159.04`) | `pass` (`10/10`, `12/12` 硬红, `LOCAL=0`) | `533.9 TF` (`llama3_8b_s8192_nc`) / `506.1 TF` (`causal`) / `582.9 TF` (`mha_d64_s4096_nc`, `0.62x` PT) | `dec_kv8192`: `434.2 GB/s`, `cos=0.99964..0.99975`（单 CTA 在线 `P*256` 量化无 warp 特化流水） |

注：在无后端改动的通用单层循环结构下，内循环逐块 `exp2` + `P * 256.0 -> F8E4M3FN` 转换及 H200 的 `pv_promote` 独立累加使当前 FP8 吞吐低于手写 warp-specialized cuDNN/FA3 BF16 SDPA 与 N7 BF16（H200 `510.7 TF` / B200 `857.6 TF`），但完整打通了零溢出 `F8E4M3FN` 注意力数值契约、Hopper 14-bit 防线与双卡 12/12 设备负控守护。

## 6. 不做的（理由）

1. **不做核内动态 Hadamard 不相干变换**：正交矩阵乘法属于量化前处理阶段，在注意力块内循环重复计算会吞噬寄存器与算力，应由外部预处理核完成并复用 FP8 缓冲。
2. **不做 per-block 分块缩放 FP8 FlashAttention**：每 `[bm]`/`[bn]` 块独立 `s_q/s_k/s_v` 需要突破 `trace6` 6 参上限并把缩放乘拉入 `V` 累加内循环；per-head `descales[B*hq, 2]` 已覆盖主流推理协议且零改动底座。
3. **不做 FP8 Attention 反向传播**：梯度动态范围通常需 `E5M2` 与更高精度分块重算，留待后续底座演进后再评估。
