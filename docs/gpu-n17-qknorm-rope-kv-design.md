# GPU N17：融合 QK-Norm + RoPE + Paged KV-Cache Append 契约

> 状态：**current**。本文定义 Dawn GPU 推理前导融合算子家族：`q_norm_rope_record`（`trace5`，单趟融合 Q 逐头 RMSNorm 与 RoPE）与 `kv_norm_rope_paged_append_record`（`trace6`，单趟融合 K 逐头 RMSNorm、K-RoPE 与非连续分页 KV-Cache 写入）。全套在零修改 `packages/tileir/`、`std/gpu.dawn`、`std/narrow.dawn`、`runtime/c/` 与 `.github/workflows/*.yml`、零 `atomicAdd`、100% 位级确定性前提下，与 N11 `paged_split_kv_part_record` 分页池布局 **100% 字节对齐**，实现 `sm_86` / `sm_90` / `sm_100` 全三卡 `LOCAL: 0, STACK: 0`、独立 FP64 Oracle、N17 到 N11 端到端闭环数值验真、12 项实卡设备负控、1 项静态域拒控与冷 L2 有效带宽 / 延迟对账契约。

## 1. 目标、零后端改动与外部先例

新一代大语言模型（Qwen-3、Gemma-2 / Gemma-3、Llama-4）在 QKV 线性投影之后、Attention 之前对每个 Q 头与 K 头分别执行逐头 **QK-Norm**（RMSNorm），再施加 **RoPE** 旋转位置编码，最后将新 token 的 K 与 V 写入非连续分页 **Paged KV-Cache**。若以非融合方式依次启动 Q-RMSNorm、K-RMSNorm、Q-RoPE、K-RoPE 与 `reshape_and_cache` 五个独立内核，Decode 与小批量 Chunked Prefill 阶段会产生 4 次冗余 HBM 中间写读与 5 次核启动开销。

本设计对齐 FlashInfer（`append_paged_kv_cache` 与 `apply_rope_with_cos_sin_cache`）、Qwen-3（`head_dim = 128` 标准 `gamma` RMSNorm + Half-Split RoPE）与 Gemma-2/3（`head_dim = 256` 带 `+1` 偏置的 `1 + gamma` RMSNorm）：

1. **纯高级 Tile IR 零后端改动**：直接复用 `trace5`、`trace6`、`Shared(out_dt)`、`tensor_view`、`partition_view`、`load_view`、`store_view`、`d_return_if`、`rsqrt`、`reduce_sum`、`extract`、`cat` 与 `reshape`，三架构（`sm_86` / `sm_90` / `sm_100`）全通。
2. **与 N11 `paged_attn` 100% 字节对齐**：`kv_pool` 沿用 N11 统一 HND 分页池布局 `[2, num_pages, H_kv, page_size, D]`（展平为 `[2 * num_pages * H_kv * page_size, D]`，平面 0 为 K，平面 1 为 V），同时 `q_out: [T, H_q, D]` 在 `T = batch` 单步 Decode 下与 N11 的 `q: [batch * H_kv, H_q / H_kv, D]` 行优先内存布局逐字节一致，支持零 Host 拷贝、零转置的 N17 到 N11 端到端衔接。
3. **库层多精度抽象与前端 `bf16` 呈现**：库层定义 `pub trait QkNormRopeElem[D]` 支持 `BF16`、`F16`、`F32` 输入与 `BF16`、`F16`、`F32` 输出（`gamma` 与 `cos_sin` 始终 `F32`，全流程中间量在 `F32` 计算）；对外前端与公开基准遵循 `fa-bf16-only` 默认呈现 `BF16`。既有 N1 至 N16 全部 golden、合约与台账逐字节保持不动。

## 2. 数学定义、布局与双融合核契约

### 2.1 统一内存布局与公式

变长混批（Decode 单 token 与 Chunked Prefill 多 token）统一展平为 `T` 个 token：

- **合并三角缓存 `cos_sin: [max_seq, D]`（`F32`）**：每行前 `D / 2` 元素为 `cos(pos, 0..D/2-1)`，后 `D / 2` 元素为 `sin(pos, 0..D/2-1)`，合并单缓冲对齐 FlashInfer 并节省参数槽位。
- **逐 token 位置表 `pos_ids: [T]`（`I32`）**：逻辑位置 `p in [0, max_seq)`，设备侧执行 `pos = max_i(0, min_i(pos_raw, max_seq - 1))` 防越界访存。
- **逐 token 物理槽位表 `slot_mapping: [T]`（`I32`）**：`slot = phys_page * page_size + page_off`；负值（如 `-1`）或 `>= num_pages * page_size` 表示填充/无效槽位，由 `d_return_if` 零写回安全早退。
- **双风格逐头 RMSNorm**（编译期标量 `eps > 0.0`、`gamma_offset in {0.0, 1.0}` 内联为 `f_const`）：
  - `x_f32 = x.to(F32)`（形状 `[bh, D]`）
  - `mean_sq = reduce_sum(x_f32 * x_f32, dim = 1, keepdims = true) * (1.0 / D)`
  - `inv_rms = rsqrt(mean_sq + eps)`
  - `x_norm = x_f32 * inv_rms * (gamma + gamma_offset)`
- **双风格全维 RoPE**（`interleaved: Bool`）：
  - Half-Split（`false`，Qwen-3 / Gemma-2/3 / Llama-4）：`x0 = x_norm[:, 0:D/2]`，`x1 = x_norm[:, D/2:D]`，`y0 = x0 * c - x1 * s`，`y1 = x1 * c + x0 * s`，`out = cat(y0, y1, dim = 1)`；
  - Interleaved（`true`）：`reshape(x_norm, [bh, D/2, 2])` 拆出偶奇分量 `x0, x1`，同公式旋转后 `cat(..., dim = 2)` 再 `reshape([bh, D])`。

### 2.2 `q_norm_rope_record`（`trace5`）

- Grid：`[T, ceil(H_q / bh)]`（默认 `bh = 1`；小头 `D = 64` 可取 `bh in {1, 2, 4, 8}`，按 `[1, bh, D]` 沿 `H_q` 打包，`PadZero` 处理尾块填充头）。
- 参数表：
  - `0: q_in`：`In(dt, [T, H_q, D])`，`tile = [1, bh, D]`，`along = [Axis(0), Axis(1), Free]`，`squeeze = [0]`，`pad = PadZero`
  - `1: gamma_q`：`In(F32, [D])`，`Whole`
  - `2: cos_sin`：`In(F32, [max_seq, D])`，`Whole`（以 `partition_view([1, D/2])` 按 `[pos, 0]` 与 `[pos, 1]` 读取 `cos` / `sin`）
  - `3: pos_ids`：`In(I32, [T])`，`tile = [1]`，`along = [Axis(0)]`，`squeeze = [0]`
  - `4: q_out`：`Out(out_dt, [T, H_q, D])`，`tile = [1, bh, D]`，`along = [Axis(0), Axis(1), Free]`，`squeeze = [0]`

### 2.3 `kv_norm_rope_paged_append_record`（`trace6`）

- Grid：`[T, H_kv]`（每 CTA 负责单个 `(t, h_kv)` 对应的 K 与 V 向量，与 `kv_pool` 物理槽位一对一无竞争、零原子加）。
- 参数表：
  - `0: kv_in`：`In(dt, [2, T, H_kv, D])`，`tile = [1, 1, 1, D]`，`along = [Free, Axis(0), Axis(1), Free]`，`squeeze = [0, 1]`（分别用 `load_at(kv_in, [0, 0])` 读 `K_in: [1, D]`、`load_at(kv_in, [1, 0])` 读 `V_in: [1, D]`）
  - `1: gamma_k`：`In(F32, [D])`，`Whole`
  - `2: cos_sin`：`In(F32, [max_seq, D])`，`Whole`
  - `3: pos_ids`：`In(I32, [T])`，`tile = [1]`，`along = [Axis(0)]`，`squeeze = [0]`
  - `4: slot_mapping`：`In(I32, [T])`，`tile = [1]`，`along = [Axis(0)]`，`squeeze = [0]`
  - `5: kv_pool`：`Shared(out_dt)`，逻辑 `[2, P, H_kv, page_size, D]`，展平 `tensor_view([2 * P * H_kv * page_size, D], [D, 1])`
- 物理行索引与 `d_return_if` 安全早退证明：
  - 记 `total_slots = P * page_size`，`invalid = lt_i(slot, 0) | ge_i(slot, total_slots)`，内核首步执行 `d_return_if(invalid)`。
  - 该早退守卫绝非 `store_view` 越界掩码的冗余项：在展平二维视图 `[2 * P * H_kv * page_size, D]` 上，若移除早退，当 `slot = -1` 时向零截断给出 `phys_page = 0, page_off = -1`，致使 `h_kv >= 1` 的 `k_row = h_kv * page_size - 1` 落入相邻头合法行内、`h_kv = 0` 的 `v_row = P * H_kv * page_size - 1` 污染 K 平面末行；而当 `slot = total_slots` 时 `k_row` 直接越过 K 平面跨入 V 平面首行。因此 `d_return_if` 是分页池隔离的必要安全边界，并由独立设备负控 `qknorm-drop-slot-guard` 实卡守护。
  - 有效槽位计算：`phys_page = div_i(slot, page_size)`，`page_off = rem_i(slot, page_size)`，`h_kv = block_id(1)`，`k_row = (phys_page * H_kv + h_kv) * page_size + page_off`，`v_row = k_row + P * H_kv * page_size`；仅对 `K` 执行 RMSNorm + RoPE，`V` 保留原值直接转 `out_dt` 写回 V 平面。

## 3. 录制期静态拒绝与寄存器预算

- `QkNormRopeShape` 与 `QkNormRopePlan` 录制期静态拒收以下非法输入：
  1. `tokens <= 0`、`hq <= 0`、`hkv <= 0`、`max_seq <= 0` 或 `num_pages <= 0`；
  2. `head_dim` 不在 `{64, 128, 256}`；
  3. `page_size` 不在 `{16, 32, 64, 128}`；
  4. `eps <= 0.0` 或非有限（NaN/Inf），或 `gamma_offset` 非有限；
  5. `bh` 非 `[1, 8]` 内 2 的幂；
  6. `2 * num_pages * hkv * page_size * head_dim`、`tokens * hq * head_dim` 或 `max_seq * head_dim` 超出有符号 32 位整数上限。
- 寄存器预算：最大头宽 `D = 256` 下单 CTA 活跃瓦片合计 `< 8 KB`，全部三卡（`sm_86` / `sm_90` / `sm_100`）默认与 `-O3` 满足 `LOCAL_SIZE_BYTES = 0, STACK = 0`。

## 4. Golden 矩阵、独立 Oracle、N17 到 N11 闭环与 12 项设备负控

- **8 组 Golden**：`qknorm_q_qwen3_d128_bf16`、`qknorm_kv_qwen3_p16_bf16`、`qknorm_kv_gemma3_d256_bf16`、`qknorm_q_interleaved_d64_f32`、`qknorm_kv_interleaved_p64_bf16`、`qknorm_kv_pad_slots_bf16`、`qknorm_q_gemma_bh4_bf16`、`qknorm_kv_d128_f16`。
- **独立 FP64 Oracle（`scripts/tile-gpu-diff/qknorm_diff.dawn`）**：覆盖 0-ULP 精确证人（`x = [3.0, ...]`, `eps = 7.0`, `rsqrt(16) = 0.25`, `cos = 1, sin = 0`）+ 双发射位级确定性、Qwen-3 `D = 128` 标准 `gamma_offset = 0.0` + Half-Split、Gemma-3 `D = 256` `gamma_offset = 1.0` + `bh = 4` 非 2 次幂尾头、Interleaved `D = 64` F32/BF16、含 `-1` 与 `>= P*page_size` 空槽哨兵零污染、库层 F16 控制，以及 **N17 实卡写入 `q_out` 与 `kv_pool` 后零拷贝直喂 N11 `paged_split_kv_part` + `split_kv_combine` 的端到端闭环验真**。
- **12 项实卡设备负控 + 1 项静态域拒控**：
  1. `qknorm-drop-rmsnorm`（旁路 RMSNorm）
  2. `qknorm-drop-gamma`（丢弃 `gamma`）
  3. `qknorm-drop-gamma-offset`（忽略 `gamma_offset`；Gemma 红、Qwen-3 绿）
  4. `qknorm-drop-eps`（丢弃 `+ eps`；`exact-eps7` 红、大范数 `eps = 1e-6` 绿）
  5. `qknorm-rope-bad-sign`（`y0` 漏负号；`sin != 0` 红、`pos = 0` 绿）
  6. `qknorm-rope-swap-cos-sin`（`cos`/`sin` 列瓦片互换）
  7. `qknorm-rope-wrong-layout`（Interleaved 路径错走 Half-Split；Interleaved 红、Half-Split 绿）
  8. `qknorm-rope-ignore-pos`（忽略 `pos_ids[t]` 固定读行 0；多位置红、`pos = 0` 绿）
  9. `qknorm-drop-slot-guard`（移除 `d_return_if` 负槽/越界槽守卫；`kv_pad_slots` 哨兵红、合法槽绿）
  10. `qknorm-drop-v-plane-offset`（V 漏加平面偏移覆盖 K 平面；KV 红、Q 绿）
  11. `qknorm-swap-hkv-page-stride`（颠倒 `H_kv` 与 `page_size` 步幅破坏 N11 HND 布局；KV 与 N17 到 N11 红、Q 绿）
  12. `qknorm-norm-v-mistake`（误对 V 施加 RMSNorm；KV 与 N17 到 N11 红、Q 绿）
  13. 静态域拒控：`qknorm-invalid-domain-reject`（验证全部非法参数域录制期 panic）。

## 5. 三卡正式台账与冷 L2 基准

三卡均在 `tileiras 13.5.37` 下通过 L0 按家族独立台账（`family=4fe6533013c2`）全量实卡验证：`10/10` 独立 FP64 Oracle 与 N17 到 N11 端到端闭环全部通过（最大绝对误差 `<= 0.0078125`）、`12/12` 实卡设备负控全部硬红（0 SKIP），且三卡 15 组冷 L2 基准共 45/45 实例全部满足 `LOCAL_SIZE_BYTES = 0`。同时，实卡录账阶段在 B200 上复现并同步清除了随 N17 家族内嵌的 N11 辅助计划中残余的 `Sm100 -> occupancy=Some(2)` 屏障提示，与 N8/N11 既有 Blackwell 修复保持一致。

| 架构 / 设备 | 驱动 / `tileiras` | `LOCAL / STACK` | Oracle & N17 到 N11 | 12/12 负控 | 代表性冷 L2 Decode 延迟 / 有效带宽 / vs 非融合 PyTorch |
| --- | --- | --- | --- | --- | --- |
| `sm_86` (RTX 3080) | `617.42` / `13.5.37` (`pass`) | `0 / 0` (15/15) | `10/10` PASS | `12/12` 硬红 | `qwen3_8b_t16`: `9.22 us` (`32.44x`); `gemma3_27b_t64`: `16.38 us` (`59.94x`); `gemma3_27b_t512`: `564.2 GB/s` (`12.90x`) |
| `sm_90` (NVIDIA H200) | `580.95.05` / `13.5.37` (`pass`) | `0 / 0` (15/15) | `10/10` PASS | `12/12` 硬红 | `llama4_w_t1`: `10.88 us` (`40.03x`); `gemma3_27b_t1`: `11.01 us` (`39.60x`); `gemma3_27b_t512`: `437.1 GB/s` (`5.76x`) |
| `sm_100` (NVIDIA B200) | `580.159.04` / `13.5.37` (`pass`) | `0 / 0` (15/15) | `10/10` PASS | `12/12` 硬红 | `gemma3_27b_t16`: `11.30 us` (`22.65x`); `llama4_w_t1`: `11.26 us` (`21.29x`); `gemma3_27b_t512`: `444.6 GB/s` (`3.32x`) |

## 6. 不做的（理由）

1. **不将 Q、K、V 强行塞入单 9 参数核**：GQA 中 `H_q` 为 `H_kv` 的 4x 至 8x，拆成 `q_norm_rope_record`（`trace5`）与 `kv_norm_rope_paged_append_record`（`trace6`）既严格守住零后端改动，又避免 7/8 CTA 在 KV 写路径上空等发散。
2. **不做 Partial RoPE 与在线 FP8 KV 量化写入**：当前主力推理链路采用全维 RoPE 与 BF16 Paged KV 池（对齐 N11）；FP8 KV 池留待独立 FP8 PagedAttention 批次整体设计。
3. **不对 V 向量施加 RMSNorm 或 RoPE**：QK-Norm 仅归一化 Q 与 K 以稳定注意力点积尺度，V 必须保留原值直通写入分页池，由 `qknorm-norm-v-mistake` 负控守护。
