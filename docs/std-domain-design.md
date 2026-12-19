# `std/domain` Share-Nothing 多核域、`SharedBytes` 与 `eventfd` 纤程通道设计

> 状态：current（Phase 2B 已落地；单核 TLS 封装见 [domain-tls-design.md](domain-tls-design.md)）

## 1. 背景与目标

Phase 2A（[domain-tls-design.md](domain-tls-design.md)）已将原生 C 运行时所有域私有可变状态（Slab 分配器、Perceus RC 统计、`ctl` 纤程上下文栈、`epoll` 句柄表、参数化 trait 字典表等）迁入 `_Thread_local dawn_domain`，并验证单核零退化与跨核越界防误释放。

Phase 2B 在此基础上向语言与标准库交付 **Share-Nothing 多核并行模型**（`std/domain`），核心设计目标：

1. **零原子 RC 税**：普通 Dawn 堆对象头部 `dawn_hdr.rc` 保持 100% 非原子 `int32_t`，绝不跨核共享；每个子域拥有独立 OS 线程与独立 Slab 虚址段，单核与域内代码零额外开销。
2. **静态与动态双层隔离**：`io_domain_spawn` 与 `domain_spawn` 在类型签名中强制入口闭包携带空捕获界 `^{}`（`fn() -> Int !io ^{}`），编译期直接拒绝区域借用 `Mem[@s]`、`I64Buf[@s]`、`F64Buf[@s]` 与 handler 局部能力跨核逃逸；运行时再对捕获槽位做堆外深拷贝并在子域 Slab 内重建，显式拒绝闭包（`DAWN_K_CLO`）、可变缓冲（`DAWN_K_I64BUF`/`DAWN_K_F64BUF`）和续延（`DAWN_K_CTL`）。
3. **Erlang 式零拷贝二进制共享（`SharedBytes`）**：大块只读二进制数据通过堆外 `_Atomic int32_t refc` 缓冲跨核传递，经由通道转移仅增减原子引用计数，零字节拷贝。
4. **`eventfd` 协作式纤程通道（`Channel`）**：线程安全 MPMC 有界/无界环形队列，内置读写双 `eventfd`，作为 `DAWN_NET_KIND_EVENTFD` 接入调用域私有 `std/net` `epoll` 反应堆，在不改动 `effect Net` 与 `with_reactor` 签名的前提下支持 `ctl` 纤程无阻塞等待与 `with_timeout` 取消。

## 2. 运行时与原语契约

在 `runtime/c/dawn_rt.{h,c}`（严格位于 `DAWN_RT_GPU_BEGIN..DAWN_RT_GPU_END` 之外）新增 21 个 std-only `RtIo` 原语：

| 分组 | 原语 | 语义与安全边界 |
|---|---|---|
| 域生命周期（4） | `io_domain_cpu_count`, `io_domain_current_id`, `io_domain_spawn`, `io_domain_join` | 64 位代际句柄防 ABA/伪造/重复 join；子域独立 `dawn_domain_init`/`dawn_domain_destroy` 与 `setjmp` panic/fault 隔离屏障，异常折叠为 `Err(ForeignError { kind = "domain.panic" / "domain.fault" })`。 |
| 共享字节（6） | `io_domain_share_bytes`, `io_domain_shared_clone`, `io_domain_shared_len`, `io_domain_shared_to_bytes`, `io_domain_shared_slice`, `io_domain_shared_drop` | 堆外 `dawn_sb_buf`（`_Atomic int32_t refc`），读取/切片在锁外完成，末次 drop 自动释放。 |
| 通道与反应堆桥接（11） | `io_domain_chan_{new,clone,close,drop}`, `io_domain_chan_{send,recv}_{int,bytes,shared}`, `io_domain_chan_watch` | `cap == 0` 无界、`cap > 0` 有界；非阻塞路径满/空返回 `Err("domain.would_block")`，关闭写返回 `Ok(false)`、关闭读排空返回 `Ok(None)`；`chan_watch` 用 `fcntl(F_DUPFD_CLOEXEC)` 复制 `read_efd`/`write_efd` 并注册到调用域 `dawn_net_table`（`DAWN_NET_KIND_EVENTFD = 6`）。 |

JVM 与 `wasm32-wasi` 后端：`io_domain_cpu_count` 返回处理器数（WASI 返回 1），`io_domain_current_id` 返回 `0`，其余 19 个原语统一返回诚实的 `Err(ForeignError { kind = "io.unsupported_backend", ... })`。

## 3. `std/domain` 公共接口

- 不透明代际句柄：`DomainHandle`、`SharedBytes`、`Channel`（底层均为 64 位标量 `Int`，可零拷贝直接被子域入口闭包捕获）。
- 可测试效果：`pub effect Domain` 与生产 handler `with_domain_real`，以及基于 `bracket` 的结构化守卫 `with_domain`、`with_shared_bytes`、`with_channel`。
- 反应堆协作助手：`chan_recv_{int,bytes,shared}_async` 与 `chan_send_{int,bytes,shared}_async`，先走零系统调用非阻塞快路径，仅在 `domain.would_block` 时经 `bracket(chan_watch_*, net.net_close_stream)` 挂入当前域 `epoll` 反应堆。

## 4. 1 / 2 / 4 / 8 核 `SO_REUSEPORT` 多核 Web 线性扩展与 Sanitizer 实测

以下数据来自 Intel Xeon Platinum 8592+（x86_64，Linux 6.1，`clang 18.1.3 -O2`）上的多域 HTTP/1.1 Keep-Alive 原生服务器基准：每个 Dawn Domain 独立持有非原子 Perceus RC Slab、独立 `ctl` 纤程池与 `epoll` 反应堆，经 `SO_REUSEPORT` 共享同一端口，由 8 线程外部 C `epoll` Keep-Alive 压测器驱动（每点预热 0.5 s，实测 3.0 s，停机通过 `Channel` + `chan_recv_int_async` 触发优雅收尾）：

| 路由与并发连接 | 域数 | 吞吐（req/s） | 相对 1 域加速 | P50 延迟 | P99 延迟 | RSS | `fds`（压测前 -> 后） |
|---|---:|---:|---:|---:|---:|---:|---|
| `/ping`（64 连接） | 1 | 31,933 | 1.00x | 1.95 ms | 3.81 ms | 16.7 MiB | 14 -> 14 |
| `/ping`（64 连接） | 2 | 64,756 | 2.03x | 0.96 ms | 2.15 ms | 27.9 MiB | 19 -> 19 |
| `/ping`（64 连接） | 4 | 131,978 | 4.13x | 0.46 ms | 1.16 ms | 50.2 MiB | 29 -> 29 |
| `/ping`（64 连接） | 8 | 222,750 | 6.98x | 0.21 ms | 0.81 ms | 82.8 MiB | 49 -> 49 |
| `/ping`（256 连接） | 1 | 25,231 | 1.00x | 10.04 ms | 10.93 ms | 16.9 MiB | 14 -> 14 |
| `/ping`（256 连接） | 2 | 57,802 | 2.29x | 4.32 ms | 8.44 ms | 32.1 MiB | 19 -> 19 |
| `/ping`（256 连接） | 4 | 127,225 | 5.04x | 1.94 ms | 4.05 ms | 60.1 MiB | 29 -> 29 |
| `/ping`（256 连接） | 8 | 254,980 | 10.11x | 0.94 ms | 2.06 ms | 104.0 MiB | 49 -> 49 |
| `/ping`（512 连接） | 1 | 20,498 | 1.00x | 24.59 ms | 25.60 ms | 23.0 MiB | 14 -> 14 |
| `/ping`（512 连接） | 2 | 48,469 | 2.36x | 10.33 ms | 11.25 ms | 31.6 MiB | 19 -> 19 |
| `/ping`（512 连接） | 4 | 112,197 | 5.47x | 4.31 ms | 8.40 ms | 60.9 MiB | 29 -> 29 |
| `/ping`（512 连接） | 8 | 250,074 | 12.20x | 1.94 ms | 4.19 ms | 115.6 MiB | 49 -> 49 |
| `/shared` 零拷贝 `SharedBytes`（256 连接） | 1 | 24,025 | 1.00x | 10.56 ms | 11.38 ms | 17.1 MiB | 14 -> 14 |
| `/shared` 零拷贝 `SharedBytes`（256 连接） | 8 | 238,644 | 9.93x | 1.00 ms | 2.31 ms | 99.3 MiB | 49 -> 49 |

高并发（256 与 512 连接）下呈超线性扩展，原因是单域在数百并发下 `epoll` 与纤程就绪队列超出单核 L1/L2 工作集，拆至 8 个 Share-Nothing 域后每域仅承接约 32 至 64 连接，延迟同步下降 10 倍以上且全程 0 错误、句柄数严格归位。

Sanitizer 与跨工具链实测结果：
- 编译器 `-Wall -Wextra -Werror`：`gcc 13.3.0`、`clang 18.1.3`（常规 / ASan+UBSan / TSan）、`wasi-sdk-34` 全部零告警通过。
- `std/domain` 与全量 `std`（302 项测试）：常规 `-O2`、ASan+UBSan+LSan（`detect_leaks=1`）与 TSan 全部 302/302 通过，0 数据竞争、0 泄漏。
- 4 域 `SO_REUSEPORT` HTTP/1.1 Keep-Alive + `Channel` + `SharedBytes` 真实并发压测：ASan+UBSan+LSan（8,632 请求）与 TSan（6,075 请求）全程 0 错误、0 泄漏、0 数据竞争、句柄数 `29 -> 29` 归位。
- 静态逃逸拒绝：`I64Buf@s`、`F64Buf@s` 与 `!Mem[s]` 尝试被 `domain_spawn` 闭包捕获时均在编译期被 `^{}` 精确拒收。

## 5. 不做的（理由）

1. **不做跨核共享可变普通堆对象或全局原子 RC**：把 `dawn_hdr.rc` 改成原子会让全部单核与域内代码付出 15% 至 35% 吞吐税，违背 Dawn 原生后端零开销原则；明确用 `SharedBytes` 与 `Channel` 划分跨核边界更简单且零数据竞争。
2. **不做抢占式跨核工作窃取（Work-Stealing）纤程迁移**：纤程的 `ctl` 栈与 Perceus Slab 深度绑定在同一 `dawn_domain` 上；通过 `SO_REUSEPORT` 或 MPMC `Channel` 做多域分流即可实现近线性多核扩展，无需跨核迁栈和锁同步。
3. **不在本阶段实现泛型任意类型通道 `Channel[T]` 通用序列化**：`Int`、`Bytes` 与零拷贝 `SharedBytes` 已覆盖多核任务协调、控制面信号与大数据面传输的核心场景；通用 ADT 序列化通道留待后续按真实需求再评。
4. **不在 JVM 后端模拟 `std/domain`**：JVM 自身已有线程与内存模型，按仓库诚实拒绝原则返回 `io.unsupported_backend`，避免维护双套线程与信号语义。
