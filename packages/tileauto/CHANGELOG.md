# tileauto changelog

## 0.2.0

- Add `tileauto/cuda_host` with `CudaHostConfig`, `LiveTuneRun`, `device_caps_from_info`, `flush_f32_elems`, pure-Dawn `record_l2_flush` and `record_init_bf16` helper kernels, `assemble_prog_cubin`, `record_tuned_bf16_gemm`, `gemm_grid_x`, `live_bf16_gemm_candidates`, generic `autotune_cuda`, and turnkey `run_bf16_gemm_autotune`.

## 0.1.0

- Add `tileauto/config` with `TileConfig`, `DeviceCaps`, `OpKind`, `GuardrailPolicy`, Tile IR `EntryHints`/`ViewHints` conversions, `persistent_grid_x`, `candidate_space_hash`, `preset_candidates`, and the four empirical N20 hardware guardrail filters.
- Add `tileauto/cache` with dual-layer content-addressed disk caching (`cubin_key` and `tune_key`), strict `json/parser.Reject` duplicate-key parsing, atomic `temp_file` + `rename` writes, and safe invalidation on corrupted or mismatched entries.
- Add `tileauto/engine` with `effect TileAutoHost`, `TunePolicy`, `TuneMode` (`ModeTune`, `ModeCacheOnly`, `ModeOff`), and the three-stage tuning pipeline (Stage 1 resource hard-kill, Stage 2 single-probe safety breaker, Stage 3 cold-L2 median selection).
