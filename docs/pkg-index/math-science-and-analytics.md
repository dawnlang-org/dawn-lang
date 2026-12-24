# 数学、科学计算与数据分析包设计索引

> 状态：**current**

| 文档 | 生命周期 | 说明 |
|---|---|---|
| [pkg-math-design.md](../pkg-math-design.md) | current | 纯 Dawn 零依赖任意精度数学包 `packages/math`（`math/math`）：采用基数 $2^{30}$ 无符号小端 limb 布局（零 UBSan 有符号溢出、Native/JVM/WASI 逐位一致），提供 `BigInt`（十进制与十六进制编解码、大端字节互转、Knuth Algorithm D 除余、有界幂、位移、`gcd`/`lcm`/`ext_gcd`、256/512 位 `mod_pow`/`mod_inv` 与 12 基确定性 Miller-Rabin 素性检验）、自动约分正分母有理数 `BigRat` 与精确十进制定点数 `Decimal`（科学计数法解析与 `RoundHalfUp`/`RoundHalfEven`/`RoundTrunc` 舍入，保证 `0.1 + 0.2 == 0.3`），Native/JVM/ASan 全绿。 |
| [pkg-stats-design.md](../pkg-stats-design.md) | current | 纯 Dawn 零依赖数值统计、稠密矩阵、FFT 与确定性 PRNG 基础包 `packages/stats`（`stats/stats`）：提供 Welford 单遍稳定统计、R-7 分位数、Pearson/Spearman 相关与 OLS/多项式拟合、部分主元 LU / Cholesky 矩阵分解、迭代 Radix-2 FFT/IFFT 与频谱分析、零 UBSan 分肢无符号 `SplitMix64 + Xoshiro256**` 采样器与正态/泊松解析分布，Native/JVM/ASan 全绿。 |
| [pkg-opt-design.md](../pkg-opt-design.md) | current | 纯 Dawn 零依赖线性规划、非线性最优化与求根基础包 `packages/opt`（`opt/opt`）：提供二阶段单纯形法（含 Bland 防退化循环、不可行与无界精准判定）、Brent (1973) 求根、黄金分割极小化、Nelder-Mead 无导数单纯形法及带 Armijo 线搜索与曲率守卫的 BFGS 拟牛顿法（含中心差分数值梯度），Native/JVM/ASan 全绿。 |
| [pkg-signal-design.md](../pkg-signal-design.md) | current | 纯 Dawn 零依赖数字信号处理与频谱分析包 `packages/signal`（`signal/signal`）：基于 `std/mem.with_mem` 平面双精度 Arena 提供 Radix-2 Cooley-Tukey FFT/IFFT、`rfft`/功率谱/主频估计、Hann/Hamming/Blackman/Rectangular 窗与 STFT、HTK Mel 滤波器组与 log-Mel 频谱图、RBJ Audio EQ Cookbook 双二阶 IIR（低通/高通/带通/陷波）与零相位 `filtfilt` 以及线性卷积/互相关/移动平均/自相关基频估计，严格 fail-closed 校验非 2 次幂、Nyquist 越界与 `NaN`/`Infinity`，Native/JVM/ASan 全绿。 |
| [pkg-df-design.md](../pkg-df-design.md) | current | 纯 Dawn 零依赖列式 DataFrame 与关系分析引擎包 `packages/df`（`df/df`）：提供类型化可空列存（`Int`/`Float`/`String`/`Bool`）、投影/过滤/去重、$O(n \log n)$ 稳定多键归并排序（含 `nulls_last`）、首次出现序分组聚合（`Count`/`CountNonNull`/`Sum`/`Mean`/`Min`/`Max`）、1:N/M:N 哈希连接（`Inner`/`Left`/`Right` 含 `_right` 后缀防冲突）、数值 `df_describe` 摘要及 ASCII/Markdown/RFC 4180 CSV 格式化，Native/JVM/ASan 全绿。 |
| [pkg-geo-design.md](../pkg-geo-design.md) | current | 纯 Dawn 零外部依赖 WGS-84 球面测地、Geohash 空间索引与地理几何包 `packages/geo`（`geo/geo`）：覆盖经纬度校验与包围盒、Haversine 测地距离/方位角/目标点/中点、Niemeyer Base32 Geohash（`1..12` 位）与整数网格精确 8 邻域、射线法凹凸多边形内外判定、球面面积与 Ramer-Douglas-Peucker 折线抽稀，Native/JVM/ASan 全绿。 |
| [pkg-spatial-design.md](../pkg-spatial-design.md) | current | `packages/spatial` 纯 Dawn 零外部依赖 2D 计算几何（凸包/多边形/线段/RDP）与平衡 KD-Tree / BVH 空间索引设计。 |
| [pkg-tsdb-design.md](../pkg-tsdb-design.md) | current | `packages/tsdb` 纯 Dawn 零外部依赖 Gorilla 位级无损时序压缩、LTTB 降采样、翻转窗口聚合、Prometheus 计数器率与异常检测设计。 |
