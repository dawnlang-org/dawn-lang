# Standard library changelog

The standard library ships with the compiler release. Source package versions
are recorded separately in their own changelogs.

## 0.111.0 (release preparation)

- Add `std/view` (`BytesView` zero-copy slice view with `Eq`/`Ord`/`Hash`/`Show`/`Len`/`Iter`, `to_utf8 -> Result[String, Utf8Error]`, `to_utf8_lossy`, `slice(v, from, to)`, and strictly bounded SIMD scanning intrinsics `index_of_byte`, `index_of`, and `is_ascii`).
- Add `std/arena` (`Arena[@s]`, `with_arena`, `ArenaBytes@s`, `ArenaI64Buf@s`, `ArenaF64Buf@s`, and cross-scope `bytes_copy_from`) backed by the pure-C `DAWN_K_ARENA` guard-frame runtime.
- Add `std/shared` (`Shared[T]` immutable off-heap snapshots) and typed `std/domain.Chan[T]` channels with prelude closed marker traits `Snapshotable` and `Sendable`.
- **Breaking:** replace the raw `TcpStream` return of `std/domain.chan_watch` with opaque `std/net.WatchHandle` (`net_watch_wait`, `net_watch_close`), add cross-platform lazy notification handles (Linux `eventfd`, BSD/macOS lazy `pipe`), and add cooperative async typed channel helpers (`tchan_watch_read`, `tchan_watch_write`, `tchan_recv_async`, `tchan_send_async`) to `std/domain`.
- Add nanosecond `Timer.sleep_ns` with saturating deadlines, cooperative `io.Clock` handling inside `std/net.with_reactor` / `with_timeout` (`with_reactor_clock`), and single-turn ready-queue fairness budgets.
- Propagate polymorphic `!e` effects through all eight `std/io` `with_*_real` handlers, and enable POSIX TTY `_IOLBF` line buffering plus pre-block stdin `stdout` flushing in `runtime/c/dawn_rt.c` while keeping pipe `_IOFBF` and flush contracts unchanged.

## 0.110.0 (release preparation)

- Add `std/simd` (CPU SIMD Tier-2 portable fixed-width vectors `U8x16`, `I32x4`, `U32x4`, `F32x4`, `F64x2`, `U8x32`, `U32x8`, `F32x8`, and `F64x4`, lane/load/store/arithmetic/bitwise operations, and `has_avx2_fma`) backed by three-backend runtime support across native C, JVM, and the interpreter.
- Add Tier-1a bulk `std/bytes` operations (`index_of_byte`, `is_ascii`, `xor_repeating`, `crc32_ieee`) backed by `RtBytes` primitives across native C, JVM, and interpreter backends.
- Optimize core hot paths in `std/pvec`, `std/hamt`, `std/list`, `std/map`, `std/cursor`, and `std/str`, paired with `emitc` borrowed-iterator inlining, unboxed non-escaping `Option` lookups, and multi-way `dawn_str_concat_n` flattening.

## 0.109.0 (release preparation)

- **Breaking:** replace fixed-arity `std/gpu` `Entry1`..`Entry6` and `trace1`..`trace6` host launch APIs with record-driven Route B `Entry[P]` and `KBuild`.
- Add non-blocking CUDA stream, CUDA Graph capture/replay, and multi-device Primary Context primitives to `std/gpu`.
- Compact cancelled timer entries in the `std/net` reactor heap in `O(n)` via bottom-up heapify so long-lived timeout workloads stay bounded at `O(live)` memory.

## 0.108.0 (release preparation)

- **Breaking:** `std/mem` capture checking now rejects escaping `Mem[@s]` buffers across `ctl` continuations and Java SAM boundaries, and `discard` tracks callback captures.
- Add `std/net` (non-blocking TCP and Unix domain sockets on an `epoll` reactor, `Net` and `Timer` effects, DNS host resolution via `resolve_host` and `net_resolve`, and Linux `signalfd` shutdown signal handling).
- Add `std/domain` (share-nothing multi-core domains, `SharedBytes`, and `eventfd` fiber channels).
- Add `effect Spawn` (`Child`, `Stdio`, `ExitStatus`, `SpawnSpec`, `spawn`, `wait_child`, `wait_any`, `kill_child`, `with_child`, `with_spawn_real`) and `close_stdout_write` to `std/io`.
- Add prelude `HNil`, `HCons[H, T]`, and derivable `Product[R]` for record types.
- Add four thin native execution primitives to `std/gpu`, and optimize hot paths in `std/pvec`, `std/hamt`, and `std/list`.

## 0.107.0 (release preparation)

- **Breaking:** remove `std/provenance` and the provenance primitives together
  with handler-arm `origin` clauses and observed twin compilation. Remove those
  imports and clauses; compiler-generated call records continue through the
  existing effect `calls` contract. There are no compatibility aliases. See
  [the removal and migration record](../docs/observe-removal.md).

## Bitwise operator migration (2026-10-22)

- Implement `BitAnd`, `BitOr`, `BitXor`, `BitNot`, `Shl`, `Shr` and `Ushr` for all seven fixed-width integer types. Shift Amounts are `Int`; each associated effect is pure.
- Mask counts with `width - 1`, including negative counts. Left shifts wrap, `>>` follows subject signedness, and `>>>` zero fills within the subject width. A zero count preserves the original bit pattern.
- Remove the 42 named `and`, `or`, `xor`, `complement`, `shl` and `shr` exports without compatibility wrappers. Keep rotations, checked arithmetic, conversions and device format witnesses.
- The matching [tileir migration](../packages/tileir/CHANGELOG.md) uses same-type Tile Amounts and `!Dev`, supports signed integer Tiles for all seven operators, and Bool Tiles for `& | ^ ~`. Both libraries use the same masked-count semantics.
- Share independent integer expectations across runtime, comptime, LSP, tileinterp and tileref checks. Preserve the native C unsigned shift path and verify GCC and Clang at O0 and O2 under UBSan.
