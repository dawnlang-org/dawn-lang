# Changelog

## 0.1.0

- Initial release of `packages/nccl` with lazy `dlopen("libnccl.so.2")` loader,
  zero link-time `-lnccl` dependency, monotonic handle tables, `bracket`-guarded
  `with_comm`, `with_split_comm`, `with_group`, and `with_event`, bounds-checked
  collectives (`all_reduce`, `all_reduce_bf16`, `all_reduce_f32`, `all_gather`,
  `broadcast`, `reduce_scatter`), point-to-point `send` / `recv` (`send_bf16`,
  `recv_bf16`), and lightweight `NcclEvent` cross-stream synchronization over
  `std/gpu` buffers and streams.
