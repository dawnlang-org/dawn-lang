# GPU P0 N19 FP8 FlashAttention Cold-L2 Benchmark

Card-side cold-L2 benchmark harness comparing Dawn N19 FP8 (`F8E4M3FN`) GQA / Causal FlashAttention against PyTorch BF16 SDPA (`enable_gqa=True`) on Hopper (`sm_90`) and Blackwell (`sm_100`) GPUs.

## Usage

```bash
python3 scripts/fp8-fa-bench/bench.py \
  --dawnc <path-to-dawnc> \
  --tileiras <path-to-tileiras-13.5.37> \
  --rounds 15 \
  --out-dt bf16 \
  --json-out /tmp/fp8-fa-bench.json
```

Protocol:
- Compiles every kernel with pinned `tileiras -O3` and asserts `LOCAL_SIZE_BYTES == 0`.
- Verifies numerical agreement against dequantized FP32 SDPA before timing.
- Flushes `max(2 * L2_cache_size, 128 MiB)` before each timed launch.
- Interleaves Dawn N19 and PyTorch BF16 SDPA across 15 cold-L2 rounds.
