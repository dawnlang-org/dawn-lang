# MoE Top-K Routing + Grouped GEMM + Weighted Combine Benchmark (GPU P0 N14)

Standalone cold-L2 benchmark comparing the Dawn N14 zero-atomic deterministic
three-kernel MoE pipeline (`moe_topk_route -> moe_grouped_gemm ->
moe_weighted_combine`) against a PyTorch per-expert loop baseline across
Mixtral 8x7B (`E = 8, K = 2, K_in = 4096, N = 14336`) and Qwen-MoE
(`E = 64, K = 8, K_in = 2048, N = 1408`) configurations under both uniform
and Zipf-skewed routing distributions.

## Protocol

- Every kernel is assembled with pinned `tileiras -O3` and verified to have
  `LOCAL_SIZE_BYTES == 0`.
- Live GPU numerical accuracy is verified against PyTorch before timing.
- Each timed sample flushes at least `2 * L2_cache_size` (minimum 128 MiB).
- Grouped GEMM effective TFLOPS counts only real token work
  (`2 * T * K * K_in * N / (median_s * 1e12)`), excluding sentinel padding rows.
- Route and Combine effective bandwidth is computed from minimum theoretical
  HBM read/write bytes.

## Usage

```bash
python3 -B scripts/moe-bench/bench.py \
  --dawnc <path/to/dawnc> \
  --std <path/to/std> \
  --tileiras <path/to/tileiras> \
  --rounds 15 \
  --json-out /tmp/moe-bench.json
```
