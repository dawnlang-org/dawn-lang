# `packages/stats` 纯 Dawn 零依赖数值统计、稠密矩阵、FFT 与确定性 PRNG 设计

> 状态：current（2026-12-24）

## 1. 背景与目标

基准测试显著性评估（Welch t 检验、p95/p99 分位数、OLS/多项式拟合）、遥测时间序列平滑、信号频谱分析与蒙特卡洛仿真均需要严谨的数值计算基础库。此前仓库缺少独立、零 C 依赖、且在 Native/JVM/ASan+UBSan 下逐比特一致的纯 Dawn 数值统计与矩阵/FFT 包。

`packages/stats`（模块 `stats/stats`）以 100% 纯 Dawn、零外部依赖、零 C FFI 提供 Welford 描述统计、相关性与回归、部分主元 LU 与 Cholesky 矩阵分解、Radix-2 FFT/IFFT、显式无符号 `SplitMix64 + Xoshiro256**` PRNG 与常用分布函数。

## 2. 核心设计

### 2.1 Welford 稳定描述统计、相关性与回归

- 全部统计入口在计算前严格校验非空、长度一致、参数合法与有限浮点（拒收 `NaN` 与 `+/-Inf`）。
- 方差与标准差采用 Welford 单遍算法（实测 `1e9 + {1, 2, 3}` 零灾难相消，精确还原 `variance_sample = 1.0`）；分位数采用 R-7 线性插值；相关系数提供 Pearson 与含平局平均秩的 Spearman 秩相关，另提供 `ols_fit`/`ols_predict`、`welch_t_stat`、`rolling_mean`、`ema` 与 `z_scores`。

### 2.2 稠密矩阵与线性方程求解

- `Matrix(rows, cols, data)` 使用行主序 `List[Float]` 并附完整维度与有限值校验；提供 `mat_new`、`mat_identity`、`mat_get`、`mat_transpose`、`mat_mul`。
- `mat_solve` 与 `mat_det` 使用部分主元高斯消去（在 `Map[Int, Float]` 稀疏/平铺工作区上原地消元以避免 O(N^4) 切片拷贝），主元量级 `< 1e-12` 时 fail-closed 返回 `SingularMatrix`；`mat_cholesky` 严格校验对称性与正定性后分解下三角 `L`（满足 `L L^T = A`）；`poly_fit` 通过正规方程 `V^T V c = V^T y` 经 `mat_solve` 拟合任意阶多项式。

### 2.3 迭代 Radix-2 FFT / IFFT 与频谱

- `fft` / `ifft` 实现迭代位反转 Cooley-Tukey Radix-2 变换（要求长度为 2 的正整数次幂，非 2 的幂 fail-closed），`power_spectrum` 输出各频点功率 `re^2 + im^2`；单测验证 Parseval 能量守恒、单频正弦波精确峰值定位与 `ifft(fft(x))` 往返误差 `< 1e-11`。

### 2.4 零 UBSan 确定性 PRNG 与分布函数

- `Rng` 使用 `SplitMix64` 将 64 位种子展开为 4 个状态字并运行 `Xoshiro256**`。因 Dawn `Int` 为有符号 64 位整数且 C 有符号溢出触发 UBSan，所有无符号 64 位加/乘均采用 32 位 / 16 位分肢无溢出实现（`u64_add` / `u64_mul`），配合逻辑右移 `>>>` 实现 Native 与 JVM 逐比特一致且 UBSan 零告警。
- 提供 `rng_unit_f64`（取高 53 位除 `2^53`）、`rng_uniform`、Box-Muller `rng_normal`、`rng_exponential`、Fisher-Yates `rng_shuffle` 与蓄水池/无放回抽样 `rng_sample_k`，以及 `erf_approx`（Abramowitz-Stegun 7.1.26，最大误差 `< 1.5e-7`）、`normal_pdf`、`normal_cdf` 与对数空间防溢出的 `poisson_pmf`。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- Native `./bin/dawn test packages/stats`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/stats` 与 ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/stats`，0 泄漏 0 UB）全部通过；
- `./bin/dawn fmt packages/stats --check`、`./bin/dawn test site`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、25 包清单锁（`site/java-metadata.lock.json` 与 `scripts/native-cli-contract/doc_metadata.py`）与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不内置 BLAS/LAPACK FFI 或 GPU 张量内核**：本包定位轻量通用数值分析与基准遥测统计，保持 100% 纯 Dawn 与 WASI/JVM 零差异；大规模 GPU 矩阵与算子留在 `packages/tileir` / `packages/llm_gpu`。
- **不实现任意长度 Bluestein/Chirp-Z FFT**：Radix-2 覆盖绝大多数谱分析与基准需求且可通过零填充扩展，避免为非 2 次幂长度引入过度复杂度。
- **不将 `Xoshiro256**` 标榜为密码学安全随机数（CSPRNG）**：`Xoshiro256**` 专为统计仿真与可复现采样设计，密码学场景应使用操作系统 CSPRNG 或 `packages/sha2` HKDF 派生。
