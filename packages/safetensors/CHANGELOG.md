# safetensors changelog

## 0.2.0

- Add `safetensors/sharded` with `ShardedSafe`, `open_checkpoint`, and `open_checkpoint_with_limit` unifying multi-shard HuggingFace `model.safetensors.index.json` checkpoints and single-file `model.safetensors` fallback with header-only opening.
- Enforce fail-closed index validation: strict duplicate-key JSON rejection, path-traversal refusal on shard filenames, non-empty `weight_map` check, and cross-verification that every indexed tensor exists in its declared shard header.
- Add rank-sliced streaming helpers (`read_row_shard_chunk` for ColumnParallel partitions and `read_col_shard_row` for 2D RowParallel partitions) issuing targeted `std/io.read_range` calls without reading peer ranks' payload bytes.

## 0.1.0

- Add `safetensors/dtype` supporting all Safetensors v1 element formats (`BOOL`, `U8`, `I8`, `U16`, `I16`, `F16`, `BF16`, `U32`, `I32`, `F32`, `U64`, `I64`, `F64`, `F8_E4M3`, `F8_E5M2`) with wire-name parsing and byte widths.
- Add `safetensors/format` with strict Safetensors v1 header parsing, 100 MiB header ceiling, duplicate-key rejection, overflow-checked shape arithmetic, contiguous non-overlapping data-offset validation, and deterministic binary serialization.
- Add `safetensors/safetensors` with header-only `open_file`, streaming range reads (`read_tensor_chunk` and `read_tensor_bytes`), and `write_file` over `std/io` `!Fs`.
