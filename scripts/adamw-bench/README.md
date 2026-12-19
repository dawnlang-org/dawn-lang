# GPU P0 N15: Fused Mixed-Precision AdamW Cold-L2 Bandwidth Benchmark

Measures cold-L2 effective HBM bandwidth (GB/s) for Dawn N15 fused AdamW kernels
(`adamw_step_record` `trace6` moving 28 B/param for `BF16` model + `BF16` grad,
and `adamw_fp32_step_record` `trace5` moving 28 B/param for pure FP32) against:

1. PyTorch `torch.optim.AdamW(fused=True)` plus `model_w.copy_(master_w)` (2-kernel mixed-precision baseline);
2. PyTorch eager unfused mixed-precision AdamW (master update + `.to(bfloat16)` copy);
3. PyTorch `torch.optim.AdamW(fused=True)` on pure FP32 weights (vs 5-param `adamw_fp32_step_record`).

## Usage

```bash
python3 -B scripts/adamw-bench/bench.py \
  --dawnc /path/to/dawnc \
  --tileiras /path/to/tileiras \
  --rounds 15 \
  --out /path/to/out.json
```

Protocol:
- Compiles every kernel with pinned `tileiras -O3` and asserts `LOCAL_SIZE_BYTES == 0`.
- Verifies numerical agreement against PyTorch `torch.optim.AdamW(fused=True)` on GPU before timing.
- Flushes at least `max(2 * L2_cache_size, 128 MiB)` before every timed sample.
- Interleaves Dawn and PyTorch across `--rounds` and reports median latency and effective GB/s.
