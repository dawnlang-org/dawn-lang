# signal

Pure-Dawn, zero-dependency digital signal processing (DSP) and spectral
analysis package (`signal/signal`).

## Features

- Complex arithmetic (`Complex`, `complex_add`, `complex_sub`, `complex_mul`,
  `complex_conj`, `complex_mag`, `complex_phase`)
- Iterative radix-2 Cooley-Tukey `fft` / `ifft`, real-input `rfft`,
  `power_spectrum`, and parabolic-interpolated `dominant_frequency`
- Window functions (`Hann`, `Hamming`, `Blackman`, `Rectangular`), `stft`,
  HTK Mel scale (`hz_to_mel`, `mel_to_hz`), `mel_filterbank`, and
  `log_mel_spectrogram`
- RBJ Audio EQ Cookbook biquad IIR filters (`biquad_lowpass`,
  `biquad_highpass`, `biquad_bandpass`, `biquad_notch`), Direct Form II
  Transposed `biquad_filter`, and zero-phase `biquad_filtfilt`
- Time-domain `convolve`, `correlate`, `moving_average`, and
  `autocorrelation_lag_peak`
- Strict fail-closed validation on non-power-of-two FFT sizes, Nyquist
  violations, non-positive `Q` / hop sizes, and `NaN` / `Infinity` inputs

## Quick Example

```dawn
use signal/signal
use std/math

pub fn main() -> Unit !io = {
  let fs = 16000.0
  let n = 1024
  var samples: List[Float] = []
  var i = 0
  while i < n {
    let t = to_float(i) / fs
    let v = math.sin(math.TAU * 200.0 * t) + math.sin(math.TAU * 4000.0 * t)
    samples = samples ++ [v]
    i = i + 1
  }
  match signal.biquad_lowpass(fs, 800.0, 0.7071067811865476) {
    Ok(lp) -> match signal.biquad_filtfilt(samples, lp) {
      Ok(filtered) -> match signal.dominant_frequency(filtered, fs) {
        Ok(freq) -> println("dominant_hz=${math.round(freq)}")
        Err(e) -> println(signal.error_message(e))
      }
      Err(e) -> println(signal.error_message(e))
    }
    Err(e) -> println(signal.error_message(e))
  }
}
```
