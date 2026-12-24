# wav

Pure-Dawn, zero-dependency RIFF/WAVE audio codec (8/16/24/32-bit PCM, IEEE-754 32-bit float, and `WAVE_FORMAT_EXTENSIBLE`) plus foundational audio DSP primitives for channel mixing, linear resampling, level analysis, normalization, fades, and test-tone synthesis.

## Overview

`wav/wav` operates with zero external dependencies and zero C FFI, producing identical results across Native, ASan/UBSan, and JVM targets:

- **RIFF/WAVE Codec**: `SampleFormat` (`PcmU8`, `PcmI16`, `PcmI24`, `PcmI32`, `IeeeF32`), `WavSpec`, `WavData`, `WavLimits`, `default_limits`, `decode_wav`, `encode_wav`, plus lossless integer fast paths `decode_pcm16_samples` and `encode_pcm16`.
  - Handles odd-sized chunk 2-byte padding, skips metadata chunks (`LIST`, `JUNK`, `fact`, `bext`, `INFO`), and recognizes `WAVE_FORMAT_PCM` (`1`), `WAVE_FORMAT_IEEE_FLOAT` (`3`), and `WAVE_FORMAT_EXTENSIBLE` (`0xFFFE`) PCM/Float SubFormat GUIDs.
  - Fails closed on truncated chunks, missing `fmt ` or `data`, unaligned `data_size % block_align != 0`, invalid channels/sample-rates/bit-depths, and oversized payloads.
- **Audio DSP & Speech Preprocessing**:
  - Channel & framing ops: `frame_count`, `to_mono`, `mono_to_stereo`, `extract_channel`, `trim_frames`, `concat_wav`.
  - Resampling: `resample_linear` (e.g., `44100`/`48000 Hz -> 16000 Hz`).
  - Level analysis & dynamics: `duration_seconds`, `peak_amplitude`, `rms_amplitude`, `rms_dbfs`, `apply_gain`, `normalize_peak`, `fade_in_out`.
  - Signal synthesis: `generate_sine`.

## Quick Example

```dawn
use wav/wav

let tone = wav.generate_sine(44100, 440.0, 4410, 0.5)
let encoded = match tone {
  Ok(w) -> wav.encode_wav(w)
  Err(e) -> Err(e)
}
```
