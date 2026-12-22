# packages/llm_gpu

Pure Dawn zero-Python GPU LLM inference, OpenAI-compatible streaming SSE
serving, and multi-GPU tensor-parallel / FSDP2 training package built on
`std/gpu`, `packages/tileir`, `packages/tileauto`, `packages/safetensors`,
`packages/bpe`, `packages/llm`, `packages/nccl`, and `packages/web`.

## Modules

- `llm_gpu/kernels`: pure Dawn Tile IR forward kernels (BF16 GEMV/GEMM, GQA
  FlashAttention / Decode, RMSNorm, RoPE, SwiGLU, LM head, argmax) compiled
  through `packages/tileauto` Layer-1 cubin caching with zero register spills
  (`local_size_bytes == 0`).
- `llm_gpu/engine`: single-GPU Prefill + CUDA Graph Decode engine with
  zero-boxing streaming BF16 weight upload via `gpu.copy_bytes_from_host` and
  `cuEvent` profiling.
- `llm_gpu/serve`: OpenAI-compatible `/v1/chat/completions` streaming SSE HTTP
  server (`/health`, `/v1/models`, `/v1/chat/completions`) over
  `packages/web/reactor_server` with zero Python and zero `async/await`.
- `llm_gpu/train_kernels` and `llm_gpu/train`: pure Dawn BF16/F32 forward,
  backward, and fused AdamW fine-tuning loop.
- `llm_gpu/nccl_tp` and `llm_gpu/tp_scale`: multi-shard HuggingFace Safetensors
  loader integration and multi-GPU tensor-parallel inference (`TP=1/2/4`) with
  joint CUDA Graph + `ncclAllReduce` / `ncclAllGather` capture.
- `llm_gpu/fsdp_train`: multi-GPU FSDP2 / ZeRO-2 training engine with 4x state
  sharding and dual-stream `NcclEvent` compute/communication overlap.
- `llm_gpu/autotune_host`: live CUDA autotuning helper with L2 cache flush
  support over `packages/tileauto`.
- `llm_gpu/cli` and `llm_gpu/main`: standalone native CLI entrypoint covering
  generation, parity dumps, CUDA Graph benchmarks, SSE serving, fine-tuning,
  multi-GPU TP, and FSDP2 runs.

The unit test suite (`dawn test packages/llm_gpu`) validates Tile IR recording,
geometry invariants, cache key derivation, HTTP/SSE framing, and sharding math
without requiring GPU hardware.

Changes between versions: [CHANGELOG.md](CHANGELOG.md).
