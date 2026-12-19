# GPU P0 N16: W4A16 / INT4 Group-Quantized Weight-Only GEMM Cold-L2 Benchmark

Measures cold-L2 decode (`M in {1, 8, 16, 32}`) and prefill (`M in {128, 512}`)
latency, effective HBM bandwidth (GB/s), and effective TFLOPS for Dawn N16
W4A16 kernels (`w4a16_gemm_record` and two-stage zero-atomic Split-K
`w4a16_gemm_splitk_record` + `w4a16_splitk_reduce_record`) against PyTorch
BF16 `torch.mm` (cuBLAS) on Llama-3-8B / Llama-3-70B linear projection shapes.

## Usage

```bash
python3 -B scripts/w4a16-bench/bench.py \
  --dawnc /path/to/dawnc \
  --tileiras /path/to/tileiras \
  --rounds 15 \
  --out /path/to/out.json
```

Protocol:
- Compiles every kernel with pinned `tileiras -O3` and asserts `LOCAL_SIZE_BYTES == 0`.
- Verifies numerical agreement against FP32 dequantized reference on GPU before timing.
- Flushes at least `max(2 * L2_cache_size, 128 MiB)` before every timed sample.
- Measures effective HBM bandwidth strictly from minimum mathematical traffic
  `2*M*K + 0.5*K*N + 4*(K/G)*N + 2*M*N` (excluding Split-K intermediate buffer traffic).
- Interleaves Dawn and PyTorch across `--rounds` and reports median latency, GB/s, TFLOPS, and speedup.
