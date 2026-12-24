# tsdb

Pure-Dawn, zero-dependency time-series compression, downsampling, rollup,
Prometheus-style counter rate, and anomaly detection package.

## Highlights

- **Facebook Gorilla (VLDB 2015) Bit-Exact Lossless Compression**:
  - `encode_gorilla` / `decode_gorilla` with delta-of-delta timestamp bit
    packing and IEEE-754 Float64 XOR bit-window compression (preserving `-0.0`
    and every exact bit, zero signed-shift UB).
  - Bounded decoding via `TsLimits` (`max_samples`) to prevent decompression
    bombs on untrusted bitstreams.
- **Visual-Fidelity Downsampling (LTTB)**:
  - `downsample_lttb` (Largest-Triangle-Three-Buckets, Steinarsson 2013)
    preserving endpoints, peaks, and troughs.
- **Window Rollups, Counter Rates, and Anomaly Detection**:
  - Aligned tumbling window aggregation `rollup_window` (`RollupAvg`,
    `RollupMin`, `RollupMax`, `RollupSum`, `RollupCount`, `RollupP50`,
    `RollupP95`, `RollupP99`).
  - Prometheus-style monotonic counter `counter_increase` and
    `counter_rate_per_sec` with automatic counter-reset detection.
  - `detect_zscore_anomalies` and robust `detect_iqr_anomalies`.

## Quick Example

```dawn
use tsdb/tsdb

fn gorilla_roundtrip_ratio() -> Result[Bool, tsdb.TsError] = {
  let samples = [
    tsdb.Sample { timestamp = 1700000000000, value = 42.5 },
    tsdb.Sample { timestamp = 1700000001000, value = 42.5 },
    tsdb.Sample { timestamp = 1700000002000, value = 42.75 },
    tsdb.Sample { timestamp = 1700000003000, value = 42.75 },
  ]
  let wire = match tsdb.encode_gorilla(samples) {
    Err(e) -> { return Err(e) }
    Ok(b) -> b
  }
  let decoded = match tsdb.decode_gorilla(wire, tsdb.default_limits()) {
    Err(e) -> { return Err(e) }
    Ok(xs) -> xs
  }
  Ok(len(decoded) == 4 && decoded[2].value == 42.75)
}
```
