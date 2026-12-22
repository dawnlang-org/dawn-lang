# llm_gpu changelog

Newest first.

## 0.1.0

- Initial release of `packages/llm_gpu`: pure Dawn Tile IR forward and backward
  kernels, Layer-1 `tileauto` cubin cache integration, streaming zero-boxing
  single-file and multi-shard Safetensors weight loading, single-GPU CUDA Graph
  Prefill + Decode engine, OpenAI-compatible `/v1/chat/completions` streaming
  SSE HTTP server, single-GPU fine-tuning loop, multi-GPU tensor-parallel
  inference (`TP=1/2/4`) with joint CUDA Graph + NCCL capture, multi-GPU FSDP2 /
  ZeRO-2 dual-stream overlapped training, live autotuner host helpers, and
  standalone zero-Python CLI.
