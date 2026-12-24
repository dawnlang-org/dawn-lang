# `packages/signal` 纯 Dawn 零依赖数字信号处理与频谱分析包设计

> 状态：current（2026-12-24，`packages/signal` `0.1.0`，模块 `signal/signal`）

## 1. 定位与目标

`packages/signal` 提供纯 Dawn、零外部依赖的 IEEE-754 双精度数字信号处理（DSP）与频谱分析能力，与音频读写和数值统计场景互补，并确保 Native 与 JVM 后端在浮点计算结果上保持一致。

核心公开面：

- 复数算术：`Complex`、`complex`、`complex_add`、`complex_sub`、`complex_mul`、`complex_conj`、`complex_mag`、`complex_phase`
- Radix-2 Cooley-Tukey 变换：`is_power_of_two`、`next_power_of_two`、`fft`、`ifft`、`rfft`、`power_spectrum`、`dominant_frequency`
- 窗函数与时频分析：`WindowKind`（`Hann`、`Hamming`、`Blackman`、`Rectangular`）、`window_weights`、`apply_window`、`StftFrame`、`stft`、`hz_to_mel`、`mel_to_hz`、`mel_filterbank`、`log_mel_spectrogram`
- 双二阶 IIR 滤波器与时域运算：`BiquadCoeffs`、`biquad_lowpass`、`biquad_highpass`、`biquad_bandpass`、`biquad_notch`、`biquad_filter`、`biquad_filtfilt`、`convolve`、`correlate`、`moving_average`、`autocorrelation_lag_peak`

## 2. 数值算法与精度取舍

1. **作用域平面 Arena 零外部副作用**：`fft`、`ifft`、`rfft`、`stft`、`mel_filterbank`、`biquad_filter`、`biquad_filtfilt`、`convolve`、`correlate`、`moving_average` 与 `autocorrelation_lag_peak` 内部均通过 `std/mem.with_mem` 申请平面 `F64Buf` 缓冲执行原地蝶形、位反转与滤波，公开函数签名保持纯函数（不泄露 `!Mem` 效应）。
2. **Cooley-Tukey 旋转因子直接求值**：每一蝶形级按角度 `sign * TAU * k / stage_len` 直接用 `math.cos`/`math.sin` 生成旋转因子表，避免递推复乘的累计相位漂移，实测 512 点多频复信号 Parseval 能量误差 `< 1e-9`、FFT/IFFT 往返误差 `< 1e-11`、卷积定理时频对拍误差 `< 1e-10`。
3. **RBJ Audio EQ Cookbook 与零相位滤波**：四类双二阶滤波器按 RBJ 经典公式以 `a0 = 1 + alpha` 归一化，因果滤波采用数值稳定的 Direct Form II Transposed；`biquad_filtfilt` 采用两端奇对称反射填充加稳态直流初值初始化，前向与反向双通实现零相位畸变且阻带衰减翻倍。
4. **连续 Hz 三角 Mel 滤波器组**：`mel_filterbank` 基于 HTK 互逆公式（`2595 * log10(1 + f / 700)`）生成 Mel 节点后在连续 Hz 频率轴上评估三角权重，避免低频整数 bin 取整导致的零宽空带，并使内部频点满足单位分解（行和为 `1.0`）。
5. **严格 Fail-Closed 校验**：所有公开入口校验非有限浮点（`NaN`/`Infinity`）、非 2 的幂 FFT 长度、Nyquist 违规（`cutoff <= 0` 或 `cutoff >= sample_rate / 2`）、`Q <= 0`、`hop_size` 越界、非法 Mel 频段以及空输入。

## 3. 不做的（理由）

- **不做任意长度 Bluestein / Chirp-Z FFT**：任意长度变换需要隐式补零至 2 的幂并执行三次额外 FFT 卷积，容易掩盖调用方的性能预期；本包只接受 2 的幂并提供 `next_power_of_two` 让调用方显式控制补零策略。
- **不做 C/FFTW 或 SIMD FFI 绑定**：本包定位为跨 Native/JVM 一致的纯 Dawn 零依赖基础包，不引入外部动态库或平台差异。
- **不做高阶 Butterworth/Chebyshev 自动级联设计器**：调用方可按需串联多个 `biquad_*` 系数执行二阶节（SOS）滤波，保持核心 API 精简正交。
