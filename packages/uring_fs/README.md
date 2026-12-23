# uring_fs

Optional Linux `io_uring` asynchronous batch disk I/O package for Dawn native
binaries, implemented directly over raw Linux UAPI syscalls
(`__NR_io_uring_setup`, `__NR_io_uring_enter`) with zero `liburing` link
dependency.

Why this package exists. Dawn's core network reactor (`std/net`) stays on
`epoll`, where real 8-core benchmarks outperform `io_uring` for HTTP/1.1
Keep-Alive traffic and avoid container seccomp blocks. Conversely, high-queue
NVMe batch disk reads (such as large model weight shards, index scans, and
batch storage checks) benefit substantially from submitting 32 to 64 concurrent
`IORING_OP_READ` / `IORING_OP_WRITE` / `IORING_OP_FSYNC` operations per syscall.
Keeping `io_uring` in an opt-in standalone package leaves `runtime/c/dawn_rt.c`,
`std/io`, and `std/net` untouched and avoids any third-party link dependency.

## Policy: Explicit Unavailability, Zero Silent Masquerading

Container runtimes (Docker default seccomp, gVisor, older kernels) frequently
block `io_uring_setup` with `EPERM`, `EACCES`, or `ENOSYS`.

- `probe_io_uring()` probes `io_uring_setup` directly and returns
  `UringAvailable(sq_entries, cq_entries, features)` or
  `UringUnavailable(errno_code, reason)`.
- `open_ring` / `with_ring` / `read_batch` / `write_batch` / `fsync_fd`
  strictly fail closed with `ForeignError.kind == "uring.unavailable"` (or
  `"uring.unsupported_backend"` on JVM and WASI) rather than pretending to use
  `io_uring`.
- Callers that explicitly want a portable fallback can call
  `read_batch_or_pread`, which returns `BatchReadOutcome { chunks, used_uring }`
  so the execution path is always observable.

## Buffer Lifetime and Memory Safety

`uring_fs_shim.c` never hands borrowed Dawn RC pointers to the kernel. Every
batch allocates owned C heap buffers (4096-byte aligned for `O_DIRECT`
compatibility), submits SQEs in waves up to `sq_entries`, drains 100% of
in-flight CQEs (even when an individual request fails) before freeing C buffers,
and copies completed bytes back into Dawn `Bytes` via `dawn_ffi_bytes_copy`.

## Example

```dawn
use uring_fs/uring_fs.{
  ReadOnly,
  IoRange,
  UringAvailable,
  UringUnavailable,
  probe_io_uring,
  with_ring,
  with_file,
  read_batch,
}

pub fn read_two_blocks(path: String) -> Result[List[Bytes], ForeignError] !io =
  match probe_io_uring() {
    UringUnavailable(_, reason) ->
      Err(ForeignError { kind = "uring.unavailable", message = reason, cause = None })
    UringAvailable(_, _, _) ->
      with_ring(64, ring =>
        with_file(path, ReadOnly, false, file =>
          read_batch(ring, file, [
            IoRange { offset = 0, length = 4096 },
            IoRange { offset = 65536, length = 4096 },
          ])))
  }
```

## Error Kinds

Recoverable errors use `ForeignError.kind` with the `uring.` prefix:
`uring.unsupported_backend`, `uring.unavailable`, `uring.invalid_arg`,
`uring.invalid_handle`, `uring.embedded_nul`, `uring.no_memory`,
`uring.setup_failed`, `uring.mmap_failed`, and `uring.io_error`.

## Non-Goals

This package does not link `liburing`, replace `std/net`'s `epoll` reactor for
sockets, register `io_uring` fixed files or `SQPOLL` background kernel threads,
or expose asynchronous in-flight buffers across Dawn `ctl` continuations.
