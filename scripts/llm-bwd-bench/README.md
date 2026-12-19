# N13a Fused LLM Backward Cold-L2 Benchmark

Standalone card-side benchmark for GPU P0 N13a (`swiglu_bwd_record`,
`swiglu_packed_bwd_record`, `cross_entropy_bwd_record`, `rmsnorm_bwd_part_record`,
and `rmsnorm_bwd_dgamma_record`) against PyTorch `loss.backward()` on the same
locked GPU.

This directory lives outside `TILE_PATHS` (`scripts/tile-gpu-diff/inputs.py`) so
benchmark changes never invalidate device ledgers.

## Workloads

1. **SwiGLU backward (`BF16 -> BF16`, separate and packed `[M, 2*D]`)**:
   `M = 4096`, `D in {8192, 11008, 14336}`.
2. **Cross-Entropy backward (`BF16 -> BF16`)**:
   `N = 4096`, `V in {32000, 50257, 128256, 152064}`, plus peak GPU memory
   (`torch.cuda.max_memory_allocated()`) comparison for Dawn N9+N13a vs PyTorch.
3. **Deterministic two-stage RMSNorm backward (`BF16 -> BF16` and `BF16 -> F32`)**:
   `M = 4096`, `D in {1024, 3072, 4096, 8192, 12288}`, timing Stage 1 + Stage 2
   under a single `cudaEvent` pair.

## Usage

```bash
python3 scripts/llm-bwd-bench/bench.py \
  --tileiras /path/to/tileiras \
  --dawnc /path/to/dawnc \
  --std /path/to/std \
  --rounds 15 \
  --out /tmp/gpu-n13a-bench.json
```

Protocol:
- Compiles every kernel with pinned `tileiras -O3` and asserts `LOCAL == 0`.
- Verifies numerical accuracy against PyTorch on the live GPU before timing.
- Flushes at least `2 * L2_cache_size` (minimum 128 MiB) before every timed sample.
- Interleaves Dawn and PyTorch across `--rounds` (default 15) and reports median
  latency, effective HBM bandwidth (GB/s), speedup vs PyTorch, and peak memory
  savings for Cross-Entropy.
