# GPU P0 N18 Mamba-2 SSD Chunked Scan Cold-L2 Benchmark

Measures cold-L2 end-to-end latency, effective TFLOPS, and effective HBM bandwidth
of Dawn's three-kernel Mamba-2 State Space Duality (SSD) chunked scan pipeline
(`ssd_chunk_cumsum_state_record` -> `ssd_state_passing_record` ->
`ssd_chunk_scan_out_record`) against PyTorch chunked SSD and sequential SSM
recurrence references (plus `mamba_ssm` when installed).

## Usage

```bash
python3 -B scripts/ssd-bench/bench.py \
  --arch sm_90 \
  --tileiras /path/to/tileiras \
  --dawnc /path/to/dawnc \
  --std /path/to/std \
  --rounds 15 \
  --out /tmp/ssd-bench.json
```

## Protocol

- Records all three kernels per workload through `scripts/tile-golden/kernels.dawn --ssd-bench-record`
  and assembles with pinned `tileiras -O3`.
- Asserts `CU_FUNC_ATTRIBUTE_LOCAL_SIZE_BYTES == 0` on every loaded function.
- Verifies numerical agreement of `y` and `final_state` against the PyTorch
  reference prior to timing.
- Flushes `max(2 * L2_cache_size, 128 MiB)` before every timed sample and
  interleaves Dawn and PyTorch across `--rounds` iterations using a single
  `cudaEventRecord` pair around all three back-to-back launches.
