# N17 Cold-L2 Benchmark Harness (Fused QK-Norm + RoPE + Paged KV-Cache Append)

Compares Dawn N17's two-kernel fused frontend (`q_norm_rope_record` +
`kv_norm_rope_paged_append_record`) against the standard PyTorch unfused
multi-kernel sequence (`Q-RMSNorm -> K-RMSNorm -> Q-RoPE -> K-RoPE -> Paged KV
scatter`) under strict cold-L2 discipline (`max(2 * L2_cache_size, 128 MiB)`
flush before every timed sample, 15 interleaved rounds, median latency).

## Workloads

Covers real Qwen-3 (`H_q=32/64, H_kv=8, D=128, page_size=16, gamma_offset=0`),
Gemma-2/3 (`H_q=32, H_kv=16, D=256, page_size=32, gamma_offset=1`), and
Llama-4-scale Decode (`T in {1, 16, 64}`) and Chunked Prefill
(`T in {512, 2048, 4096}`) shapes in BF16.

## Usage

```bash
python3 -B scripts/qknorm-bench/bench.py \
  --dawnc <path-to-dawnc> \
  --std std \
  --tileiras <path-to-tileiras> \
  --rounds 15 \
  --json-out /tmp/n17-bench.json
```

This directory sits outside `TILE_PATHS` (`scripts/tile-gpu-diff/inputs.py`).
