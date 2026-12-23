# `packages/uring_fs` 可选 Linux `io_uring` 批量磁盘异步 I/O 包设计

> 状态：current（2026-12-23）

## 1. 背景与架构边界

2026-12-20 对 Dawn 运行时网络层与存储层的实测探针（`io_uring` vs `epoll`）确立了清晰的架构分工：

1. **网络层留在 `epoll`**：在 8 核 HTTP/1.1 Keep-Alive 压测下，`std/net` 的 `epoll` 反应堆全线领先 `io_uring`（5.1% 至 36.4%），且不触发 Docker 默认 seccomp 与 gVisor 的 `EPERM` 拦截。因此 `runtime/c/dawn_rt.c` 与 `std/net` 不引入 `io_uring`。
2. **高队列批量磁盘 I/O 独立成可选源码包**：在 `O_DIRECT` 或冷块设备随机读场景下（如大模型分片权重加载、大索引随机批量检索、批量存储校验），单次系统调用批量提交 32 至 64 个并发 `IORING_OP_READ` / `IORING_OP_WRITE` / `IORING_OP_FSYNC` 请求能大幅隐藏设备队列延迟。
3. **零外部库依赖与隔离边界**：
   - `packages/uring_fs` 仅通过 `extern c` 与 `[native] sources = ["src/uring_fs_shim.c"]` 接入原生编译器，零改动 `selfhost/`、`std/` 与 `runtime/c/`；
   - 直接面向 Linux UAPI 头文件 `<linux/io_uring.h>` 与原始系统调用（`__NR_io_uring_setup` / `__NR_io_uring_enter`），**零 `liburing` 编译与链接依赖**，产出 ELF 的 `NEEDED` 仅含 `libc.so.6` 与 `libgcc_s.so.1`。

## 2. 显式不可用策略（严禁静默伪装）

容器运行时（Docker 默认 seccomp 策略、gVisor、精简内核）常以 `EPERM`、`EACCES` 或 `ENOSYS` 拒绝 `io_uring_setup`。本包将「显式汇报不可用」设为强制契约：

- **`probe_io_uring() -> UringProbe !io`**：实际调用 `io_uring_setup(8, &p)` 探测当前宿主机与后端，返回 `UringAvailable(sq_entries, cq_entries, features)` 或 `UringUnavailable(errno_code, reason)`，绝不返回伪造成功状态；
- **严格 fail-closed**：`open_ring`、`with_ring`、`read_batch`、`write_batch`、`fsync_fd` 在 `io_uring_setup` 返回 `ENOSYS` / `EPERM` / `EACCES` 时一律返回 `ForeignError { kind = "uring.unavailable", ... }`；在 JVM 与 WASI 后端返回 `ForeignError { kind = "uring.unsupported_backend", ... }`；
- **显式可选回退**：需要跨环境便携回退的调用方显式调用 `read_batch_or_pread(file, ranges, queue_depth)`，仅当 `open_ring` 返回 `uring.unavailable` 时退化为同步 `pread_batch`，并通过返回值 `BatchReadOutcome { chunks, used_uring }` 明确告知本次实际执行的路径。

## 3. 内存与缓冲区生命周期安全边界

`runtime/c/dawn_ffi.h`（ABI 1）禁止 C 层跨调用持有借用的 Dawn RC 对象指针或直接操作引用计数。`packages/uring_fs/src/uring_fs_shim.c` 遵守三条硬不变量：

1. **内核零接触 Dawn 堆对象**：所有 `read_batch` 与 `write_batch` 在 C 层独立分配拥有缓冲区（`O_DIRECT` 模式下使用 `posix_memalign(4096, ...)` 保证 4096 字节地址与长度对齐），写路径先 `memcpy` 入 C 缓冲区再提交 SQE，读路径在全部完成收割后经 `dawn_ffi_bytes_copy` 拷回 Dawn `Bytes`。
2. **整波次 100% CQE 排空**：当请求数超过 `sq_entries` 时按波次提交，每波调用 `io_uring_enter(..., IORING_ENTER_GETEVENTS)` 并循环收割该波全部 `queued` 个 CQE 后才释放缓冲区或返回；即便波次中前序请求返回错误（如目录 FD 触发 `-EISDIR`），仍强制排空该波剩余全部在途 CQE，杜绝内核写入已释放内存（UAF）或残留 CQE 污染后续批次。同时 SQ 尾指针与 CQ 头指针严格使用 C11 `__ATOMIC_ACQUIRE` / `__ATOMIC_RELEASE` 屏障，并兼容 `IORING_FEAT_SINGLE_MMAP` 与分离映射两种内核特性。
3. **句柄隔离与零泄漏**：`UringRing` 与 `UringFile` 在 C 层由受 `pthread_mutex_t` 保护的单调递增正整数令牌表管理，兼容 `std/domain` 多域隔离；重复关闭或使用已关闭令牌返回 `uring.invalid_handle`；Dawn 侧通过 `with_ring` / `with_file` 绑定 `bracket` 自动释放，确保正常路径、错误路径与早退均保持 LeakSanitizer 零字节泄漏。

## 4. 公开 API 概览（`uring_fs/uring_fs`）

- **类型**：`OpenMode`（`ReadOnly | ReadWrite | CreateTrunc`）、`UringProbe`（`UringAvailable | UringUnavailable`）、`IoRange`、`WriteRange`、`BatchReadOutcome`、不透明句柄 `UringRing` 与 `UringFile`。
- **核心操作**：`probe_io_uring`、`open_ring`、`close_ring`、`with_ring`、`open_file`、`close_file`、`file_size`、`with_file`、`read_batch`、`write_batch`、`fsync_fd`、`pread_batch`、`read_batch_or_pread`。
- **错误码前缀**：`uring.unsupported_backend`、`uring.unavailable`、`uring.invalid_arg`、`uring.invalid_handle`、`uring.embedded_nul`、`uring.no_memory`、`uring.setup_failed`、`uring.mmap_failed`、`uring.io_error`。

## 5. WSL2 实机探测与 64 MiB 随机读基准

测试环境：Linux `6.18.35.2-microsoft-standard-WSL2` x86_64，编译器 `B/dawnc build -O2`，零 `liburing`（`readelf -d` 确认 `NEEDED` 仅 `libgcc_s.so.1` 与 `libc.so.6`）。

- **内核探测结果**：`probe_io_uring()` 实测返回 `UringAvailable(sq_entries=8, cq_entries=16, features=262143)`（即 `0x3ffff`，支持 `IORING_FEAT_SINGLE_MMAP`）。
- **64 MiB 文件随机块读实测对比**（全部组别先经 `read_batch` vs `pread_batch` 逐字节校验和核对一致）：

| 场景（64 MiB 文件随机读） | 模式 | 队列深度 | 批规模与轮次（总读量） | `io_uring` 耗时 / 吞吐 | `pread` 耗时 / 吞吐 | 加速比 |
|---|---|---|---|---|---|---|
| 4 KiB 随机读 | `O_DIRECT` | QD=32 | 1,024 x 5（20.0 MiB） | 214.68 ms / 93.16 MiB/s | 1,041.90 ms / 19.20 MiB/s | **4.85x** |
| 4 KiB 随机读 | `O_DIRECT` | QD=64 | 1,024 x 5（20.0 MiB） | 163.79 ms / 122.11 MiB/s | 963.68 ms / 20.75 MiB/s | **5.88x** |
| 64 KiB 随机读 | `O_DIRECT` | QD=32 | 512 x 3（96.0 MiB） | 267.09 ms / 359.43 MiB/s | 552.81 ms / 173.66 MiB/s | **2.07x** |
| 64 KiB 随机读 | `O_DIRECT` | QD=64 | 512 x 3（96.0 MiB） | 272.12 ms / 352.79 MiB/s | 529.36 ms / 181.35 MiB/s | **1.95x** |
| 4 KiB 随机读 | 热页缓存 | QD=64 | 1,024 x 5（20.0 MiB） | 102.15 ms / 195.79 MiB/s | 99.98 ms / 200.03 MiB/s | 0.98x |
| 64 KiB 随机读 | 热页缓存 | QD=64 | 512 x 3（96.0 MiB） | 214.58 ms / 447.39 MiB/s | 204.20 ms / 470.13 MiB/s | 0.95x |

结论与先前裸机探针高度一致：在 `O_DIRECT` 随机读上，`io_uring` 凭借深队列并发显著胜过串行 `pread`（4 KiB `QD=64` 达 **5.88x**，64 KiB 达 **2.07x**）；而在热页缓存命中场景下，瓶颈已在内存拷贝与 Dawn 切片构造，两种接口基本持平。这验证了将其定位于「可选大文件/直读批量包」而非替换 `std/io` 默认路径的正确性。

## 6. 不做的（理由）

- **不链接 `liburing`**：避免给原生工具链、CI 镜像与跨机部署增加额外系统包依赖，直接面向稳定 Linux UAPI 即可覆盖全部核心操作且零外部依赖。
- **不用 `io_uring` 替换 `std/net` 的 `epoll` 反应堆**：8 核实测 `epoll` 全面更快且不受容器默认 seccomp 限制。
- **不启用 `IORING_SETUP_SQPOLL` 或跨 `ctl` 挂起点持有在途缓冲区**：`SQPOLL` 需要额外内核轮询线程与更高权限，跨纤程挂起暴露在途缓冲区会引入 `discard(k)` 取消时的内核悬垂指针风险；同步排空整波 CQE 在零 UAF 前提下已能跑满 32 至 64 队列并发。
- **不将 `io_uring` 塞进 `runtime/c/dawn_rt.c` 或 `std/io`**：保持核心运行时极简、跨平台可移植与 GPU 输入摘要零变动。
