# nccl

Zero-hard-dependency Dawn bindings for NVIDIA Collective Communications Library
(NCCL 2.x) over `extern c` and `dlopen("libnccl.so.2")`.

## Design

- **No compile-time `-lnccl` dependency**: `libnccl.so.2` is loaded lazily at
  runtime via `dlopen(..., RTLD_NOW | RTLD_LOCAL)`. Machines without NCCL,
  CPU-only test environments, and the JVM backend compile and pass tests cleanly
  (refusing with `nccl.no_library` or `nccl.unsupported_backend`), and linked
  native binaries carry zero `libnccl.so` entry in `DT_NEEDED`.
- **CUDA Primary Context compatibility**: pairs with `std/gpu`'s
  `cuDevicePrimaryCtxRetain` multi-device runtime and validated
  `gpu.device_ptr_raw` / `gpu.stream_ptr_raw` bridges so callers never touch raw
  device pointers or `CUstream` addresses directly.
- **RAII communicator and event safety**: `nccl.with_comm`, `nccl.with_split_comm`,
  `nccl.with_group`, and `nccl.with_event` wrap lifecycle teardown in `bracket`,
  guaranteeing leak-free cleanup under ASan/LSan on both normal return and unwind.
- **Zero atomic RC tax**: designed for SPMD multi-process execution (one OS
  process per GPU rank) as well as single-process multi-GPU `with_group` calls.

## Key API

- Discovery and communicator lifecycle: `nccl.version`, `nccl.get_unique_id`,
  `nccl.with_comm`, `nccl.with_split_comm`, `nccl.comm_world_size`,
  `nccl.comm_rank`, `nccl.comm_abort`, `nccl.with_group`.
- Collectives: `nccl.all_reduce`, `nccl.all_reduce_bf16`, `nccl.all_reduce_f32`,
  `nccl.all_gather`, `nccl.broadcast`, `nccl.reduce_scatter`.
- Point-to-point communication: `nccl.send`, `nccl.recv`, `nccl.send_bf16`,
  `nccl.recv_bf16`.
- Cross-stream GPU synchronization: `nccl.NcclEvent`, `nccl.event_create`,
  `nccl.event_destroy`, `nccl.with_event`, `nccl.event_record`,
  `nccl.stream_wait_event`.
