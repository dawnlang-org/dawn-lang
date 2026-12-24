# `packages/wav` 纯 Dawn 零依赖 RIFF/WAV 音频编解码与基础 DSP 设计

> 状态：current

## 1. 背景与定位

语音识别（如 Whisper 16 kHz 单声道前端）、声学合成、音频流水线测试与多媒体后端服务都需要可靠且无外部依赖的 WAV 容器读写与基础信号处理能力。本包 `packages/wav`（公开模块 `wav/wav`，零外部依赖）严格按 Microsoft/IBM RIFF WAVE 规范实现 8/16/24/32-bit PCM、`IEEE_FLOAT` 与 `WAVE_FORMAT_EXTENSIBLE` 编解码以及声道混缩、线性重采样、响度分析与测试信号合成，在 Native、ASan 与 JVM 三端表现一致。

## 2. 核心设计取舍

### 2.1 RIFF 块解析、奇数字节填充与 Fail-Closed 校验
- 扫描 `RIFF`/`WAVE` 容器内全部子块，按规范在奇数字块末尾自动跳过 1 字节对齐填充，安全跳过 `LIST`/`JUNK`/`fact`/`bext`/`INFO` 等扩展元数据块，并同时兼容 `fmt ` 与 `data` 块任意顺序。
- 支持标准 `WAVE_FORMAT_PCM (1)`、`WAVE_FORMAT_IEEE_FLOAT (3)` 与常见 `WAVE_FORMAT_EXTENSIBLE (0xFFFE)`（校验 40 字节最小长度及 PCM/IEEE Float 16 字节 SubFormat GUID）。
- 严格校验 `WavLimits`（`max_bytes`、`max_frames`）、通道数（`1..8`）、采样率（`1..384000`）、`block_align` 以及 `data_size % block_align == 0`，拒绝截断与越界炸弹。

### 2.2 零 UB 量化互转与整数快路径
- 所有小端有符号整数解码通过无符号位拼接后在 64 位 `Int` 空间减偏移还原，杜绝 C UBSan 有符号移位溢出；IEEE-754 32-bit float 直接复用 `std/bytes.unpack_floats` / `pack_floats`。
- 8/16/24/32-bit PCM 与 `[-1.0, 1.0]` 浮点互转统一采用对称分母 `2^(bits-1)` 并对量化结果钳位到合法有符号区间，保证 `decode_wav -> encode_wav` 在全部整型位深下逐值无损往返；另提供零浮点转换的 `decode_pcm16_samples` / `encode_pcm16` 整数快路径。

### 2.3 基础音频 DSP 与语音预处理
- 提供声道混缩/拆分（`to_mono`、`mono_to_stereo`、`extract_channel`）、帧级裁剪与拼接（`trim_frames`、`concat_wav`）、边界安全线性重采样（`resample_linear`）、电平分析（`peak_amplitude`、`rms_amplitude`、`rms_dbfs`）、增益/峰值归一化/淡入淡出（`apply_gain`、`normalize_peak`、`fade_in_out`）与正弦测试音合成（`generate_sine`）。

## 3. 验证与实测数据

- **内置全格式往返与负控单测**：覆盖 5 种采样格式（`PcmU8`/`PcmI16`/`PcmI24`/`PcmI32`/`IeeeF32`）编码解码往返、`WAVE_FORMAT_EXTENSIBLE` + 奇数字节 `JUNK` 跳过、整数 PCM16 快路径、全套 DSP 算子（含 `44100 -> 16000 Hz` 重采样与声道/电平断言）以及坏魔数、截断块、未对齐帧、缺块、超限负控。
- **Python 标准库 `wave` 双向真机互操作实测**：Python `wave` 写出 16-bit 立体声 44.1 kHz 与 8-bit 单声道 WAV 由本包精确解码验证；本包写出 16-bit 与 24-bit PCM WAV 由 Python `wave.open(..., 'rb')` 零报错读回且原始 PCM 帧逐字节完全一致。
- **三端门禁**：Native、JVM、ASan+UBSan+LSan（0 泄漏、0 UB）及 26 包 `doc_metadata.py` 逐字节对拍全绿。

## 4. 不做的（理由）

- **不内置有损音频编解码器（MP3 / Opus / AAC / Vorbis）与 FLAC 无损压缩**：有损心理声学模型与熵编码属于独立大型媒体编解码工程，超出轻量无依赖 WAV/DSP 基础包范围。
- **不实现多相窗控 Sinc 抗混叠滤波器组**：轻量线性重采样足以覆盖大多数语音预处理与原型流水线；高精度专业音频母带重采样可在需要时作为扩展模块叠加。
