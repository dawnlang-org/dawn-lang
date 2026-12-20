# GPU N16：W4A16 / INT4 分组量化仅权重量化 GEMM 与两阶段无原子加 Split-K 契约

> 状态：**current**。本文定义 Dawn GPU 推理端解码带宽受限区的仅权重量化矩阵乘算子家族：`w4a16_gemm_record`（`trace5` 标准主核）、`w4a16_gemm_splitk_record`（`trace5` 两阶段 Split-K Stage 1）与 `w4a16_splitk_reduce_record`（`trace2` 无原子加确定性 Stage 2 归约）。全套在零修改 `packages/tileir/`、`std/gpu.dawn`、`std/narrow.dawn`、`runtime/c/` 与 `.github/workflows/*.yml`、零 `atomicAdd`、100% 位级确定性前提下，沿输出列维 `N` 做 8x4-bit 打包与无循环寄存器位解包直喂 Tensor Core `mma`，实现 `sm_86` / `sm_90` / `sm_100` 全三卡 `LOCAL: 0, STACK: 0`、SASS 硬件 Tensor Core MMA 核验、独立 FP64 Oracle、12 项实卡设备负控、1 项域拒控与冷 L2 有效带宽 / 延迟对账契约。

## 1. 目标、零后端改动与工业界对齐

大语言模型推理的 Decode 阶段（批量 `M in {1, 8, 16, 32}`）严格受限于 HBM 权重读取带宽。将线性投影权重从 BF16（16 bit）压缩为分组 4-bit 无符号整数（`group_size = 128` 约 4.25 bit/参数）并在寄存器内即时反量化送入硬件 Tensor Core `mma`，可将权重访存流量压缩约 3.76 倍。

本设计对齐 Marlin、AWQ 与 GPTQ 的通用分组量化公式 `w = (q - z) * s`：

1. **纯高级 Tile IR 零后端改动**：直接复用 `TileBitsDtype[I32]` / `TileShiftDtype[I32]`（`>>>`、`&`）、`int_to_float(..., F32)`、`broadcast`、`reshape`、`mma`、`trace5` 与 `trace2`，天然全通 `sm_86`、`sm_90` 与 `sm_100`。
2. **库层多精度抽象与前端 `bf16` 呈现**：库层定义 `pub trait W4A16Elem[D]` 实现 `BF16` 与 `F16` 激活/缩放/零点类型（编译期拒收 `F32` 等非半精度激活），输出支持 `BF16` / `F16` / `F32`；对外前端与公开基准遵循 `fa-bf16-only` 默认仅呈现 `BF16`。
3. **两阶段无原子加 Split-K**：针对低 `M`（`ceil(M / bm) == 1`）时单按 `N` 切分 CTA 数不足以饱和 H200 / B200 SM 的场景，内建确定性两阶段 Split-K（`partial: [S, M, N]` FP32 中间和 + Stage 2 顺序归约），零 `atomicAdd`、跨次 100% 比特可复现。既有 N1 至 N15 全部 golden、合约与台账逐字节保持不动。

## 2. 打包布局、反量化数学与三核契约

### 2.1 沿 N 维 8x4-bit 打包布局与单组 K 瓦片不变量

给定激活 `A: [M, K]`（类型 `dt in {BF16, F16}`）与无符号 4-bit 权重 `q[k, n] in [0, 15]`（要求 `N % 8 == 0`、`group_size in {32, 64, 128}`、`K % group_size == 0`）：

1. **打包权重 `qweight: [K, N / 8]`（`I32`）**：沿输出列维 `N` 将连续 8 个 4-bit 权重打入 1 个 32-bit 字：
   `qweight[k, p] = sum_{j=0..7} ((q[k, 8*p + j] & 0xF) << (4 * j))`，
   与 `std/gpu.dawn` 的 `nibble_at` / `nibble_into` 同序（低位 `j = 0` 占 `[3:0]`，高位 `j = 7` 占 `[31:28]`），沿 `N` 连续访存满足 128-bit 合并读取。
2. **分组缩放与零点 `scales: [K / G, N]`、`zeros: [K / G, N]`（类型 `dt`）**：每组 `g = k / G` 存储对应输出列缩放 `s[g, n]` 与零点 `z[g, n]`（对称量化直接传 `8.0`，非对称量化传逐组零点）。
3. **无循环向量解包与反量化**：强制 `G % bk == 0`（如 `G = 128, bk in {32, 64}`；`G = 64, bk in {32, 64}`；`G = 32, bk = 32`），使每个 K 瓦片 `kt` 完整落入单一分组 `g_idx = idx_div(kt, idx_const(G / bk))`：
   - 载入 `q_raw: [bk, bn / 8]`（`I32`），经 `broadcast(reshape(q_raw, [bk, bn / 8, 1]), [bk, bn / 8, 8])` 扩至 3D；
   - 生成移位表 `shifts = reshape(mul_i(arange(8), i_const(4)), [1, 1, 8])`；
   - 无循环提取全部 8 个 nibble：`nibbles = (q_3d >>> shifts) & consti(I32, 15)`，重排 `[bk, bn]` 并转 `F32`（`0..15` 精确无损）；
   - 载入当前组 `scales[g_idx]` 与 `zeros[g_idx]`（`[1, bn]` 升 `F32` 广播至 `[bk, bn]`），计算 `w_deq = ((w_f32 - z_f32) * s_f32).to(dt)` 并直喂 `acc = mma(a_tile, w_deq, acc)`。

### 2.2 三核参数槽位表（全部 `<= trace5`）

| 核入口 | `trace` | 参数槽位清单 | 启动网格 |
| --- | --- | --- | --- |
| `w4a16_gemm_record` | `trace5` | `0: a In(dt, [M, K], [bm, bk], [Axis(0), Free], PadZero)`, `1: qweight In(I32, [K, N/8], [bk, bn/8], [Free, Axis(1)], PadZero)`, `2: scales In(dt, [K/G, N], [1, bn], [Free, Axis(1)], PadZero)`, `3: zeros In(dt, [K/G, N], [1, bn], [Free, Axis(1)], PadZero)`, `4: out Out(out_dt, [M, N], [bm, bn])` | `[ceil_div(M, bm), ceil_div(N, bn), 1]` |
| `w4a16_gemm_splitk_record` | `trace5` | `0: a In(dt, [M, K], [bm, bk], [Axis(1), Free], PadZero)`, `1: qweight In(I32, [K, N/8], [bk, bn/8], [Free, Axis(2)], PadZero)`, `2: scales In(dt, [K/G, N], [1, bn], [Free, Axis(2)], PadZero)`, `3: zeros In(dt, [K/G, N], [1, bn], [Free, Axis(2)], PadZero)`, `4: partial Out(F32, [S, M, N], [1, bm, bn], squeeze=[0])` | `[S, ceil_div(M, bm), ceil_div(N, bn)]` |
| `w4a16_splitk_reduce_record` | `trace2` | `0: partial In(F32, [S, M, N], [1, bm, bn], [Free, Axis(0), Axis(1)], squeeze=[0])`, `1: out Out(out_dt, [M, N], [bm, bn])` | `[ceil_div(M, bm), ceil_div(N, bn), 1]` |

Split-K Stage 1 的分段循环边界为：`k_tiles = K / bk`、`t_per_split = ceil_div(k_tiles, S)`、`k_lo = min_i(split_id * t_per_split, k_tiles)`、`k_hi = min_i(k_lo + t_per_split, k_tiles)`。当 `k_tiles < S` 时，多余空分片得到 `k_lo == k_hi`，循环执行 0 趟并写出精确 `0.0` 部分和，零越界、零 NaN。

### 2.3 录制期静态域守卫

1. `m > 0`、`n >= 8`、`n % 8 == 0`、`k > 0`、`num_splits > 0`；
2. `group_size in {32, 64, 128}` 且 `k % group_size == 0`；
3. `bm in {16, 32, 64}`、`bn in {32, 64, 128}`、`bk in {32, 64}` 且 `group_size % bk == 0`；
4. 所有张量元素总数（`m * k`、`k * (n / 8)`、`(k / group_size) * n`、`num_splits * m * n`）在 `I32` 安全范围内；
5. 非 `BF16`/`F16` 激活类型由 `W4A16Elem` 编译期拒收。

## 3. 三卡分块计划与寄存器预算

| 架构 | 解码区 (`M <= 32`) `(bm, bn, bk)` | 批量区 (`M > 32`) `(bm, bn, bk)` | 策略与零溢出约束 |
| --- | --- | --- | --- |
| `Sm100` | `(16, 64, 32)` (`occupancy=2`) | `(64, 64, 32)` (`occupancy=2`) | 活跃瓦片总计 `<= 28 KiB`，全三核 `LOCAL: 0, STACK: 0` |
| `Sm90` | `(16, 64, 32)` (`occupancy=2`) | `(64, 64, 32)` (`occupancy=2`) | 配合 Split-K 在解码低 `M` 拉满 SM 并发，实测 `LOCAL: 0, STACK: 0` |
| `Sm86` / `Generic` | `(16, 64, 32)` (`[]`) | `(32, 64, 32)` (`[]`) | 严控 Ampere 寄存器预算，保证三架构全零溢出并全部命中硬件 MMA |

## 4. 9 组 Golden、独立 FP64 Oracle 与 12 项设备负控

### 4.1 9 组新 Golden（三架构 `LOCAL: 0, STACK: 0`，主核与 Split-K 全命中硬件 MMA）

| # | Golden 名称 | 核入口 | 形状 `(M, N, K, G, S)` | 精度 | 覆盖目标 |
| --- | --- | --- | --- | --- | --- |
| G1 | `w4a16_decode_m1_g128_bf16` | `w4a16_gemm_record` | `(1, 128, 256, 128, 1)` | `BF16 -> BF16` | 单 token 解码基线、`M = 1 < bm = 16` 尾行掩码、2 分组 |
| G2 | `w4a16_decode_m16_g128_f32` | `w4a16_gemm_record` | `(16, 256, 512, 128, 1)` | `BF16 -> F32` | 整块 `M = bm`、F32 输出高精度非对称零点 |
| G3 | `w4a16_nonpow2_mn_g64_bf16` | `w4a16_gemm_record` | `(19, 136, 192, 64, 1)` | `BF16 -> BF16` | 非 2 次幂 `M = 19`、`N = 136`（非 `bn` 倍数）、`G = 64` 跨 3 组 |
| G4 | `w4a16_g32_sym_bf16` | `w4a16_gemm_record` | `(32, 128, 128, 32, 1)` | `BF16 -> BF16` | 细粒度 `G = 32 == bk` 每瓦片切组 + 对称零点 `8.0` |
| G5 | `w4a16_splitk_m1_s4_bf16` | `w4a16_gemm_splitk_record` | `(1, 256, 1024, 128, 4)` | `BF16 -> F32(part)` | 两阶段 Split-K Stage 1 (`S = 4`) |
| G6 | `w4a16_splitk_empty_s8_f32` | `w4a16_gemm_splitk_record` | `(7, 120, 128, 64, 8)` | `BF16 -> F32(part)` | `k_tiles = 4 < S = 8` 空分片写零压力 + 非整块 `M=7, N=120` |
| G7 | `w4a16_splitk_reduce_s4_bf16` | `w4a16_splitk_reduce_record` | `(1, 256, 1024, 128, 4)` | `F32(part) -> BF16` | 两阶段 Split-K Stage 2 确定性归约 |
| G8 | `w4a16_batch_m65_g128_bf16` | `w4a16_gemm_record` | `(65, 256, 256, 128, 1)` | `BF16 -> BF16` | 批量区 `M = 65`（跨 `bm` 边界 + 1 尾行） |
| G9 | `w4a16_decode_m8_g128_f16` | `w4a16_gemm_record` | `(8, 128, 256, 128, 1)` | `F16 -> F16` | 库层 `F16` 抽象覆盖 |

### 4.2 独立 FP64 Oracle（`scripts/tile-gpu-diff/w4a16_diff.dawn`）

宿主独立解码 8x4-bit 打包字 `qweight`，在 FP64 中先按目标精度舍入 `a`、`scales`、`zeros` 并反量化 `w_deq = round(dt, (q - z) * s)`，再累加 `sum_k a[m, k] * w_deq[k, n]`：

1. **0-ULP 精确证人**：二进/整数激活与 2 次幂缩放、整数零点、覆盖全部 `q in 0..15` 极值，断言设备输出 0-ULP 精确一致且双次运行逐比特确定。
2. **非对称多组与尾块通用证人**：覆盖 `M = 1, 7, 8, 16, 19, 32, 65`、`N = 120, 128, 136, 256`、`G = 32, 64, 128`、`BF16` 与 `F16`、对称与逐组非对称零点，核验只读输入零篡改与输出尾后 256 元素哨兵完整。
3. **Split-K 交叉对账与空分片**：验证 `S = 4` 两阶段 Split-K 与 `S = 1` 标准核结果一致，且 `k_tiles = 4 < S = 8` 空分片零 NaN 精确收敛。

### 4.3 12 项设备负控与 1 项静态域拒控

| # | 类别 | 负控名 | 注入故障 | 击杀机理 |
| --- | --- | --- | --- | --- |
| 1 | 解包 | `w4a16-bad-shift-stride` | nibble 移位步长 `4` 错改为 `2` | 立即大误差打红 |
| 2 | 解包 | `w4a16-drop-nibble-mask` | 漏掉 `& consti(I32, 15)` 高位掩码 | 高 nibble 污染低位打红 |
| 3 | 解包 | `w4a16-reverse-nibbles` | 逆序移位 `(7 - j) * 4` 替代 `j * 4` | 非均匀列权重用例打红 |
| 4 | 解包 | `w4a16-bad-unpack-perm` | `reshape` 前错加 `permute_tile([0, 2, 1])` | 列重排错位打红 |
| 5 | 反量化 | `w4a16-drop-zero-point` | 漏减 `z_f32`（退化为 `w_f32 * s_f32`） | 非零零点用例全红，`zero=0` 绿 |
| 6 | 反量化 | `w4a16-drop-scale` | 漏乘 `s_f32`（退化为 `w_f32 - z_f32`） | 非单位缩放用例全红，`scale=1` 绿 |
| 7 | 反量化 | `w4a16-scale-before-sub` | 反量化顺序错写为 `w_f32 * s_f32 - z_f32` | 非单位缩放 + 非零零点打红 |
| 8 | 分组 | `w4a16-bad-group-idx` | 分组下标写死 `idx_const(0)` | 多组异缩放用例打红，单组绿 |
| 9 | 主核 | `w4a16-drop-k-tail` | 标准主核 K 循环少算末块 (`k_tiles - 1`) | 多 K 块标准核用例打红，Split-K 绿 |
| 10 | Split-K | `w4a16-splitk-ignore-split-id` | Stage 1 忽略 `split_id`（`k_lo = 0`） | `S = 4` / `S = 8` 打红，标准核绿 |
| 11 | Split-K | `w4a16-splitk-drop-last-split` | Stage 2 循环上限 `S - 1` 漏末分片 | `S = 4` 非空末分片打红，标准核绿 |
| 12 | Split-K | `w4a16-splitk-overwrite-acc` | Stage 2 覆盖 `acc` 而非累加 | `S = 4` / `S = 8` 打红，标准核绿 |
| S1 | 静态 | `w4a16-invalid-domain-reject` | `n % 8 != 0`、非法 `group_size`、`k % G != 0`、`G % bk != 0` 等 9 探针 | 录制期 panic 拒绝 |

## 5. 三卡实测台账与冷 L2 性能对账

三卡均在 `tileiras 13.5.37` 下通过 L0 按家族独立台账（`family=15b843908ea9`）全量实卡验证：`12/12` 独立 FP64 Oracle 算例全过、`12/12` 实卡设备负控全部硬红（0 SKIP），且三卡 20 组冷 L2 基准共 60/60 实例全部满足 `LOCAL_SIZE_BYTES = 0`。

| 架构 / 设备 | 驱动 / 家族台账 | `LOCAL` | Oracle & 负控 | 代表性冷 L2 Decode 性能（对比 PyTorch BF16 cuBLAS） | 批量 Prefill (`M=2048`) |
| --- | --- | --- | --- | --- | --- |
| `sm_86` (RTX 3080) | `617.42` / `pass` (`15b843908ea9`) | `0 B` (20/20) | `12/12`, `12/12` 硬红 | `l3_70b_down_m1_def`: `413.7 us` / `301.8 GB/s` (`1.448x`); `l3_8b_down_m1_s16`: `322.6 us` (`1.019x`) | `26.35 TF` (`0.404x`) |
| `sm_90` (NVIDIA H200) | `580.95.05` / `pass` (`15b843908ea9`) | `0 B` (20/20) | `12/12`, `12/12` 硬红 | `l3_8b_qkv_m1_s8`: `18.27 us` / `488.7 GB/s` (`1.198x`); `l3_70b_up_m1_s4`: `1,079.9 GB/s` (`1.132x`); `l3_70b_down_m1_s8`: `1,048.6 GB/s` (`1.009x`); `l3_8b_qkv_m16_s8`: `1.137x` | `114.06 TF` (`0.173x`) |
| `sm_100` (NVIDIA B200) | `580.159.04` / `pass` (`15b843908ea9`) | `0 B` (20/20) | `12/12`, `12/12` 硬红 | `l3_70b_down_m1_s8`: `113.8 us` / `1,096.9 GB/s` (`0.801x`); `l3_8b_qkv_m16_s8`: `19.49 us` (`1.000x`); `l3_70b_qkv_m1_s8`: `849.3 GB/s` (`0.855x`) | `261.16 TF` (`0.191x`) |

实测验证了设计预期：Decode 带宽受限区（`M in {1, 16}`）启用两阶段无原子加 Split-K 将 `l3_8b_qkv_m1` 延迟在 H200 上由 `43.07 us` 降至 `18.27 us`（`2.36x` 自身提速、`1.198x` 快于 PyTorch BF16 cuBLAS），在 B200 上由 `46.08 us` 降至 `19.46 us`（`2.37x` 自身提速，`M=16` 追平 cuBLAS）；进入高 `M` 计算受限区（`M >= 128`）后，通用 Tile IR 位解包指令发射带宽成为主导，吞吐按预期低于稠密 BF16 Tensor Core cuBLAS。

## 6. 不做的（理由）

1. **不在 N16 实现 4-bit 打包零点（`qzeros: I32 [K/G, N/8]`）**：`group_size = 128` 时 BF16 `zeros` 每参数仅多占 0.125 bit，且同时兼容整数与浮点零点，无需重复维护第二条位解包路径。
2. **不在 N16 实现 `desc_act = True` 行重排索引（`g_idx`）**：破坏连续 K 瓦片分组不变量，且现代生产量化（AWQ 与新版 GPTQ/Marlin）已普遍采用静态分组布局。
3. **不在 `packages/tileir` 新增低层 PTX `lop3` / `I4` 专用指令**：坚持零后端改动，先基于标准 Tile IR `>>>` + `& 15` + `itof` 实测三卡真实解码加速比与吞吐边界。
