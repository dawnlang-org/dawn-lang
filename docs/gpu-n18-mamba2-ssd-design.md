# GPU N18：Mamba-2 State Space Duality（SSD）分块扫描三核流水线契约

> 状态：**current**。本文定义 Dawn GPU 面向非 Attention 序列架构（Mamba-2、Qwen3-Next、Nemotron-H、Jamba）的核心状态空间对偶算子家族：`ssd_chunk_cumsum_state_record`（`trace5`，块内对数衰减前缀和与块终端局部隐状态）、`ssd_state_passing_record`（`trace5`，跨块状态递推传递与终态输出）与 `ssd_chunk_scan_out_record`（`trace6`，融合块内因果半可分矩阵乘、跨块状态贡献与逐头残差跳连 `D * x`）。全套在零修改 `packages/tileir/`、`std/gpu.dawn`、`std/narrow.dawn`、`runtime/c/` 与 `.github/workflows/*.yml`、零 `atomicAdd`、100% 位级确定性前提下，实现 `sm_86` / `sm_90` / `sm_100` 全三卡 `LOCAL: 0, STACK: 0`、SASS 硬件 Tensor Core MMA 核验、双路径（逐步递推 SSM 与全局半可分矩阵乘）独立 FP64 Oracle、分段流式等价验证、12 项实卡设备负控、1 项静态域拒控与冷 L2 延迟 / TFLOPS 对账契约。

## 1. 目标、零后端改动与外部先例

状态空间对偶（Structured State Space Duality, SSD，Dao & Gu ICML 2024）把线性递归状态空间模型（SSM）与分块因果半可分矩阵乘法统一在同一数学框架下：将长度为 `L` 的序列切分为 `C = ceil(L / Q)` 个长度为 `Q in {32, 64}` 的块，块内利用 Tensor Core 执行半可分矩阵乘，块间仅对长度压缩 `Q` 倍的终端状态执行一次紧凑传递，以 `O(L)` 复杂度充分释放硬件矩阵算力。

1. **纯高级 Tile IR 零后端改动**：直接复用 `scan_sum`、`exp`、`min`、`arange`、`ge_i`、`select`、`mma`、`transpose`、`d_range`、`tensor_view`、`partition_view`、`load_view`、`store_view`、`trace5` 与 `trace6`，全部三核严格落在 `<= trace6` 内，三架构（`sm_86` / `sm_90` / `sm_100`）全通。
2. **双平面 `bc_packed` 零拷贝共享布局**：将投影矩阵 `B`（平面 0）与 `C`（平面 1）合并为单一五维缓冲 `[2, B * ngroups, C, Q, N]`（与 N11 `kv_pool`、N17 `kv_in` 同源双平面设计），既免除冗余拷贝，又把三核全部收敛在 `trace5` / `trace6` 参数预算内。
3. **库层多精度抽象与前端 `bf16` 呈现**：库层 `pub trait SsdElem[D]` 支持 `BF16` 与 `F16` 激活/投影输入（编译期拒收 `F32` 输入），`da` / `states` / `d_skip` 始终 `F32`，输出支持 `BF16` / `F16` / `F32`；对外前端与公开基准遵循 `fa-bf16-only` 默认呈现 `BF16`。既有 N1 至 N17 全部 golden、合约与台账逐字节保持不动。

## 2. 数学定义、数值守卫与三核契约

### 2.1 离散化输入与单步 SSM 方程

对于批大小 `B`、头数 `H`（合并 `BH = B * H`）、`B/C` 分组数 `G = ngroups`（要求 `H % G == 0`，令 `BG = B * G`，`group_ratio = H / G`）、块数 `C`、块长 `Q in {32, 64}`、头维 `P = 64`、状态维 `N in {64, 128}`：

- 步进输入 `x: [BH, C, Q, P]`（已含步长 `dt * x_raw`，类型 `dt in {BF16, F16}`）
- 对数衰减 `da: [BH, C, Q]`（`F32`，设备侧夹紧 `da_safe = min(da, 0.0)` 保证衰减因子 `a_t in (0, 1]`）
- 双平面投影 `bc_packed: [2, BG, C, Q, N]`（类型 `dt`，平面 0 为 `B`，平面 1 为 `C`）
- 序列初态 `init_state_in: [BH, P, N]`（`F32`，冷启动全 0，流式续算接上段 `final_state`）
- 逐头残差跳连 `d_skip: [H]`（`F32`）

单步递推（对每个 `bh`，`g = bh / group_ratio`，`t in [0, C * Q)`）：

- `a_t = exp(min(da[bh, t], 0.0))`
- `h_t[p, n] = a_t * h_{t-1}[p, n] + x[bh, t, p] * B[g, t, n]`
- `y_t[p] = sum_{n=0..N-1} C[g, t, n] * h_t[p, n] + d_skip[bh % H] * x[bh, t, p]`

数值防溢出守卫：对全部指数差项（`da_last - da_cs[q]`、`da_cs[i] - da_cs[j]`、`da_end`、`da_cs[i]`）在 `exp` 前统一执行 `min(..., 0.0)`，彻底杜绝上三角 `i < j` 处 `exp(+large) * 0.0 = NaN`；极强负衰减下 `exp` 自然下溢为合法 `0.0`。

### 2.2 内核一：`ssd_chunk_cumsum_state_record`（`trace5`）

- Grid：`[BH, C]`
- 参数：`0: x`（`In(dt, [BH, C, Q, P])`）、`1: bc_packed`（`In(dt, Whole)`，平面 0 读 `B`）、`2: da`（`In(F32, [BH, C, Q])`）、`3: da_cumsum`（`Out(F32, [BH, C, Q])`）、`4: chunk_states`（`Shared(F32)`，展平 `[BH * C * P, N]` 分块 `[P, bn]` 写入）。
- 计算：`da_cs = scan_sum(min(da, 0.0), dim = 0)`；`decay_st = exp(min(da_cs[Q-1] - da_cs, 0.0))`；`x_scaled = (x.to(F32) * reshape(decay_st, [Q, 1])).to(dt)`；沿 `N` 分 `N / bn` 子块执行 `st_blk = mma(transpose(x_scaled), b_blk, zeros)` 写回 `chunk_states`。

### 2.3 内核二：`ssd_state_passing_record`（`trace5`）

- Grid：`[BH, P / pass_bp, N / pass_bn]`（默认 `pass_bp = 32, pass_bn = 32`，每 CTA 仅 8 KB F32 状态瓦片）。
- 参数：`0: chunk_states`（`In(F32, [BH, C, P, N])`）、`1: da_cumsum`（`In(F32, Whole)`）、`2: init_state_in`（`In(F32, [BH, P, N])`）、`3: out_states`（`Shared(F32)`，每块入态 `h_{c-1}`）、`4: final_state`（`Out(F32, [BH, P, N])`，末块后终态 `h_{C-1}`）。
- 计算：从 `init_state_in` 出发，对 `c = 0 .. C - 1` 顺序先写入 `out_states[bh, c]`，再读 `scale = exp(min(da_cumsum[bh, c, Q - 1], 0.0))`，更新 `state = state * scale + chunk_states[bh, c]`，循环结束后写出 `final_state`。

### 2.4 内核三：`ssd_chunk_scan_out_record`（`trace6`）

- Grid：`[BH, C]`
- 参数：`0: x`（`In(dt, [BH, C, Q, P])`）、`1: bc_packed`（`In(dt, Whole)`，平面 0 读 `B`，平面 1 读 `C`）、`2: da_cumsum`（`In(F32, [BH, C, Q])`）、`3: prev_states`（`In(F32, [BH, C, P, N])`，tile `[P, bn]`）、`4: d_skip`（`In(F32, Whole)`，读 `d_skip[bh % H]`）、`5: y_out`（`Out(out_dt, [BH, C, Q, P])`）。
- 计算：
  1. 块内下三角半可分衰减矩阵 `l_mat = select(ge_i(rows, cols), exp(min(da_cs[i] - da_cs[j], 0.0)), 0.0)`；
  2. 沿 `N` 分块先累算 `cb = sum_nb mma(c_blk, transpose(b_blk))`，立即与 `l_mat` 相乘并经 `mma((cb * l_mat).to(dt), x_tile, zeros)` 得 `y_intra`（随即便释放 `cb` 与 `l_mat`，将三架构峰值寄存器压入零溢出区间）；
  3. 再沿 `N` 分块累算跨块状态贡献 `y_off = sum_nb mma(c_blk, transpose(prev_st_blk.to(dt)))`，乘 `exp(min(da_cs, 0.0))`；
  4. 合并 `y_total = y_intra + y_off + x_tile.to(F32) * d_val`，写出 `y_out`。

## 3. 静态拒绝规则、Golden 矩阵与 12 项设备负控

- 静态拒绝规则（`ssd-invalid-domain-reject`）：任一维度 `<= 0`、`nheads % ngroups != 0`、`chunk_size` 非 `{32, 64}`、`headdim != 64`、`dstate` 非 `{64, 128}`、`bn` 非 `{32, 64}` 或不整除 `dstate`、`pass_bp`/`pass_bn` 不整除 `headdim`/`dstate`、元素总数溢出 `I32` 均录制期 panic；非 `BF16`/`F16` 输入由 `SsdElem` 编译期拒收。
- **8 组 Golden**：`ssd_single_chunk_n64_bf16`（Kernel 1）、`ssd_pass_n64_f32`（Kernel 2）、`ssd_scan_single_n64_bf16`（Kernel 3）、`ssd_scan_multi_n64_f32`、`ssd_scan_mamba2_n128_bf16`、`ssd_state_mamba2_n128_bf16`、`ssd_scan_q32_g3_bf16`、`ssd_scan_multi_n64_f16`（覆盖全部 3 个工厂、多 `Q`/`N`/`G`/`bn` 与库层 `F16`）。
- **双路径独立 FP64 Oracle（`scripts/tile-gpu-diff/ssd_diff.dawn`）**：同时实现逐步状态机递推 Oracle A 与全局 `L x L` 半可分矩阵乘 Oracle B，先自检两套参考差异 `< 1e-11`，再验证 GPU 三核输出与 `final_state`、0-ULP `da = 0` 精确证人、两段流式拆分 `C = 2 + 2` 逐位等价于 `C = 4`、极端负衰减零 NaN、双发射位级确定性与全缓冲 256 尾哨兵。
- **12 项实卡设备负控 + 1 项静态域拒控**：
  1. `ssd-drop-scan-sum`（Kernel 1 跳过 `scan_sum`）
  2. `ssd-drop-state-decay`（Kernel 1 块内状态衰减恒写 1.0）
  3. `ssd-flip-state-decay`（Kernel 1 错用 `exp(da_cs)` 替代 `exp(da_last - da_cs)`）
  4. `ssd-pass-drop-scale`（Kernel 2 漏乘跨块衰减 `exp(da_end)`）
  5. `ssd-pass-drop-init`（Kernel 2 忽略 `init_state_in`）
  6. `ssd-pass-post-store`（Kernel 2 先更新 `state` 再写 `out_states[c]`）
  7. `ssd-scan-drop-causal-mask`（Kernel 3 去掉下三角因果掩码）
  8. `ssd-scan-drop-off-decay`（Kernel 3 漏乘跨块输出衰减 `exp(da_cs)`）
  9. `ssd-scan-drop-y-off`（Kernel 3 漏加跨块贡献 `y_off`）
  10. `ssd-scan-drop-d-skip`（Kernel 3 漏加残差 `d_skip * x`）
  11. `ssd-scan-swap-bc-plane`（Kernel 3 错将 `bc_packed` 平面 0 当作 `C` 读取）
  12. `ssd-bad-group-map`（错把分组索引 `bg` 恒置 0，破坏 `ngroups > 1` 映射）

## 4. 三卡正式台账与冷 L2 基准

三卡均在 `tileiras 13.5.37` 下通过 L0 按家族独立台账（`family=9fefe2ce5d60`）全量实卡验证：双路径独立 FP64 Oracle（逐步递推与全局半可分矩阵乘互相自检）`exact=1 tol=8 passed=9/9` 全过、`12/12` 实卡设备负控全部硬红（0 SKIP），且三卡 12 组冷 L2 基准共 36/36 实例全部满足 `LOCAL_SIZE_BYTES = 0`。

| 架构 / 设备 | 驱动 / `tileiras` | `LOCAL / STACK` | SASS MMA | 双路径 Oracle & 12/12 负控 | 代表性 Mamba-2-2.7B 冷 L2 延迟 / TFLOPS / 带宽 / vs PyTorch |
| --- | --- | --- | --- | --- | --- |
| `sm_86` (RTX 3080) | `617.42` / `13.5.37` (`pass`) | `0 / 0` (12/12) | 硬件 MMA | `9/9` PASS, `12/12` 硬红 | `hybrid_g8_n64_l2048`: `325.6 us` (`15.23x` chunked / `441.7x` rec); `mamba2_n128_l8192`: `15.44 TF` / `627.8 GB/s`; `hybrid_g8_n128_l8192`: `638.9 GB/s` |
| `sm_90` (NVIDIA H200) | `580.95.05` / `13.5.37` (`pass`) | `0 / 0` (12/12) | 硬件 MMA | `9/9` PASS, `12/12` 硬红 | `mamba2_n64_l512`: `43.84 us` (`21.42x` chunked / `1,271.7x` rec); `mamba2_n128_l16384`: `54.36 TF` / `2,207.0 GB/s` (`11.42x`); `mamba2_n64_l2048`: `1,683.2x` rec |
| `sm_100` (NVIDIA B200) | `580.159.04` / `13.5.37` (`pass`) | `0 / 0` (12/12) | 硬件 MMA | `9/9` PASS, `12/12` 硬红 | `mamba2_n64_l512`: `36.83 us` (`15.72x` chunked); `mamba2_n128_l16384`: `60.16 TF` / `2,442.4 GB/s` (`9.32x`); `hybrid_g8_n128_l8192`: `2,505.7 GB/s` / `58.60 TF` |

## 5. 不做的（理由）

1. **不做变长打包 `seq_idx` 跨文档块内重置**：需额外 `seq_idx` 参数并显著增大块内掩码复杂度，先以定长分块 + 流式 `init_state_in` / `final_state` 闭合标准 SSD 前向契约。
2. **不把 `dt_softplus`、`conv1d` 与门控 `z * silu(z)` 塞入三核**：保持三核严格聚焦 SSD 数学本质且 `<= trace6` 零后端改动，可与既有 N3/N6 组合构成完整 Mamba-2 块。
3. **不含 SSD 反向传播**：N18 定位为非 Attention 架构前向收官基准，反向传播留待后续独立批次规划。
