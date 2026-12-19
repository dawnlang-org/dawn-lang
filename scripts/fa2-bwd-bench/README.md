# FlashAttention-2 GQA / Causal Backward Benchmark (GPU P0 N13b)

Standalone cold-L2 benchmark comparing the Dawn N13b zero-atomic deterministic
backward pipeline (`attn_bwd_preprocess -> attn_bwd_dkdv -> attn_bwd_dq`,
timed inside a single `cudaEvent` pair) against PyTorch
`torch.nn.functional.scaled_dot_product_attention(..., enable_gqa=True)`
`backward()` across Llama-3 GQA workloads (`D = 64` and `D = 128`, non-causal
and causal, `seq = 1024 / 2048 / 4096`, `BF16`).

## Protocol

- Every kernel is assembled with pinned `tileiras -O3` and verified to have
  `LOCAL_SIZE_BYTES == 0`.
- Live GPU numerical accuracy (`dQ`, `dK`, `dV`) is checked against PyTorch
  autograd before timing starts.
- Each timed sample flushes at least `2 * L2_cache_size` (minimum 128 MiB).
- Dawn and PyTorch backward passes are interleaved across `--rounds` (default 15),
  with forward graph construction outside the timed region.
- Effective backward TFLOPS uses `10 * B * H_q * seq_q * seq_kv * D * causal_factor`
  (`causal_factor = 0.5` for causal, `1.0` for non-causal).

## Usage

```bash
python3 -B scripts/fa2-bwd-bench/bench.py \
  --dawnc <path/to/dawnc> \
  --std <path/to/std> \
  --tileiras <path/to/tileiras> \
  --rounds 15 \
  --json-out /tmp/fa2-bwd-bench.json
```
