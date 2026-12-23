# llm changelog

Newest first.

## 0.2.0

- Add `llm/radix`: block-aligned persistent Radix prefix tree (`RadixTree`) over `KvPool` with full-block longest-prefix matching, active path pinning/unpinning, and deterministic LRU leaf eviction.
- Add `llm/scheduler`: unified `max_num_batched_tokens` Continuous Batching and Chunked Prefill scheduler (`Scheduler`) integrating Radix prefix caching, deterministic tail preemption with recovery recomputation, and request abort.
- Extend `llm/kvcache` with additive cache-refcount and prefix-sequence helpers (`retain_blocks`, `release_cached_blocks`, `create_sequence_with_prefix`, `block_table_padded`).

## 0.1.0

- Initial release of `packages/llm`: HuggingFace `config.json` parser for Qwen2 and Llama-3, Safetensors weight planner, paged KV-cache pool with copy-on-write prefix sharing, Qwen2.5 ChatML and Llama-3 Instruct chat formatters, deterministic sampler, and pure Dawn reference Transformer forward engine.
