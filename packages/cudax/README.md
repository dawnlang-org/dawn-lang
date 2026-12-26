# cudax

Zero-hard-dependency extended CUDA 12/13 Driver API bindings (`cuLaunchKernelEx`,
hardware Programmatic Dependent Launch, thread-block clusters, dynamic shared
memory > 48 KiB, 128-byte `CUtensorMap` TMA descriptors) and content-addressed
`ptxas` compilation for Dawn.

## Design Separation: Tile IR (`cuTile`) vs CUDA/PTX (`SIMT`)

`cudax` shares the active CUDA Primary Context, `DeviceBuffer[D]`, `GpuStream`,
and `std/gpu.capture_graph` `CUgraph` substrate with `std/gpu`, while exposing
two strictly separated nominal APIs so illegal cross-paradigm launches are
compile-time type errors:

1. **Tile IR (`cuTile`, tile-centric, grid-only)**
   - `TileModule` / `TileKernel` (`load_tile_cubin`, `with_tile_cubin`,
     `get_tile_kernel`, `tile_kernel_attrs`, `unload_tile_module`)
   - `TileLaunch = { grid: (Int, Int, Int), pdl: Bool }` (`tile_launch`,
     `validate_tile_launch`) - no `block`, no `smem_bytes`, no `cluster`
   - `TileArg` (`tile_buf`, `tile_ptr`, `tile_i32`, `tile_i64`, `tile_f32`,
     `tile_f32_val`, `tile_f64`) - no `TensorMap`
   - `launch_tile` / `launch_tile_default`
2. **CUDA / PTX (`SIMT`, thread/warp-centric, full hardware control)**
   - `CudaModule` / `CudaKernel` (`load_cuda_cubin`, `with_cuda_cubin`,
     `get_cuda_kernel`, `cuda_kernel_attrs`, `set_max_dynamic_smem`,
     `unload_cuda_module`)
   - `CudaLaunch = { grid, block, smem_bytes, cluster, pdl }` (`cuda_launch`,
     `validate_cuda_launch`; auto-opts into `MAX_DYNAMIC_SHARED_SIZE_BYTES`
     when `smem_bytes > 48 KiB`)
   - `CudaArg` (`arg_buf`, `arg_ptr`, `arg_i32`, `arg_i64`, `arg_f32`,
     `arg_f32_val`, `arg_f64`, `arg_tma(TensorMap)`)
   - `TensorMap` (`encode_tma_tiled_2d`, `TmaDtype`, `TmaInterleave`,
     `TmaSwizzle`, `TmaL2Promo`, `TmaOobFill`)
   - `launch_cuda` / `launch_cuda_default`
3. **`cudax/ptx`**
   - `accel_arch` (`sm_90 -> sm_90a`, `sm_100 -> sm_100a`)
   - `compile_ptx`: content-addressed SHA-256 disk cache + mandatory
     `local_size_bytes == 0` check

Both `launch_tile` and `launch_cuda` target the same `std/gpu.GpuStream` and
capture seamlessly into a single `std/gpu.capture_graph` with cross-origin PDL.

## Zero-Hard-Dependency Guarantee

- `src/cudax_stub.c` lazily loads `libcuda.so.1` via `dlopen` (zero `-lcuda`
  `DT_NEEDED` link dependency).
- CPU-only hosts, JVM builds, and WASM targets compile and pass all offline
  tests cleanly; driver calls fail closed with structured `ForeignError` kinds
  (`cudax.no_driver`, `cudax.driver_too_old`, `cudax.unsupported_backend`).
