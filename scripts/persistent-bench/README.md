# GPU N20 Persistent & Group-M L2 Swizzle Cold-L2 Benchmark

Card-side cold-L2 (256 MiB flush) benchmark comparing N20 Persistent/Swizzled
factories (`gemm_bf16_persistent_record`, `fp8_block_gemm_swizzled_record`,
`fp8_mxfp8_persistent_record`, `moe_grouped_gemm_swizzled_record`) against
N2/N12/N14 baselines and PyTorch (`cuBLAS` / grouped expert reference).

## Usage

```bash
python3 -B scripts/persistent-bench/bench.py \
  --arch sm_90 \
  --tileiras /path/to/tileiras \
  --dawnc /path/to/dawnc \
  --rounds 15 \
  --out /tmp/n20-bench.json
```

All kernels are recorded through `scripts/tile-golden/kernels.dawn`
(`--n20-bench-gemm` and `--n20-bench-moe`) and assembled with `tileiras -O3`.
Each timed launch is preceded by a 256 MiB GPU buffer zero-fill to evict L2.
