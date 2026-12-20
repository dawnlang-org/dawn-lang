# `std/net` DNS 解析与 Linux `signalfd` 优雅停机信号设计

> 状态: **current** (已实现, 面向原生常驻服务的域名解析与优雅停机原语)
> 日期: 2026-12-20

## 1. 背景与目标

`std/net` (见 `docs/reactor-net-design.md`) 已提供基于 Linux `epoll` 与用户态 `ctl` 纤程的非阻塞 TCP/Unix 监听与连接能力, 但原生常驻 HTTP/1.1 服务 (如 `dawnop-site` 与原生出站 `web/reactor_client`) 在生产上线前仍缺两项基础系统原语:

1. **DNS 主机名解析 (G1)**: 既有 `net_tcp_connect` 仅接受 IPv4/IPv6 字面量与 `localhost`, 出站客户端与服务发现需要将主机名解析为去重后的 IPv4/IPv6 地址列表。
2. **OS 优雅停机信号等待 (G2)**: 原生常驻服务器在收到 `SIGTERM` 或 `SIGINT` 时需要在不阻塞 `epoll` 主循环的前提下唤醒控制纤程, 调用 `web/reactor_server.stop_server` 排空并退出 0, 而非被默认信号动作硬杀导致连接中断或临时文件残留。
3. **超时堆懒删回归复核**: 复核基于 `fix/std-net-timeout-hardening` (`4523b3096`) 的 `wake_for_deadline` 修复 (校验 `active_deadline_ns(st, fid) <= now_ns`), 并确保 `signalfd` 与 `with_timeout` 组合在连续短长超时场景下无陈旧定时器误唤醒。

## 2. 架构与接口设计

### 2.1 三项 `RtIo` 底层内建原语 (`std`-only, `comptime` 拒绝)

新增三项仅对 `std/` 可见的内建原语, 全部归属 `RtIo` 并列入 `selfhost/src/ir/interp.dawn` 的 `comptime_rejects()`:

| 内建名 | 签名 | Native Linux 实现 | JVM / 非 Linux / WASI |
|---|---|---|---|
| `io_net_resolve` | `(host: String) -> Result[Array[String], ForeignError] !io` | `getaddrinfo(AF_UNSPEC, SOCK_STREAM)` + `inet_ntop` 去重, 必调 `freeaddrinfo` 零泄漏; 空串或含 NUL 返回 `net.invalid_addr`, 解析失败返回 `net.resolve_failed` | JVM 经 `java.net.InetAddress.getAllByName` + `LinkedHashSet` 去重 (语义与原生对齐); 非 Linux / WASI 返回 `io.unsupported_backend` |
| `io_net_signal_watch` | `() -> Result[Int, ForeignError] !io` | `pthread_sigmask(SIG_BLOCK, {SIGINT, SIGTERM}, &old_mask)` + `signalfd(-1, &mask, SFD_NONBLOCK \| SFD_CLOEXEC)`, 分配 `DAWN_NET_KIND_SIGNALFD = 7` 世代句柄并在槽位保存 `old_mask` | 诚实返回 `io.unsupported_backend` |
| `io_net_signal_read` | `(handle: Int) -> Result[Int, ForeignError] !io` | 非阻塞读 `struct signalfd_siginfo`: `EAGAIN` 返回 `Ok(0)`, 收到信号返回 `Ok(si.ssi_signo)` (`2` 或 `15`) | 诚实返回 `io.unsupported_backend` |

资源与信号掩码闭环:
- `dawn_io_net_poll_ctl` 将 `DAWN_NET_KIND_SIGNALFD` 纳入 `target_mask`, 直接复用既有 `epoll` 反应堆注册与取消路径。
- `dawn_io_net_close` 将 `DAWN_NET_KIND_SIGNALFD` 纳入 `all_mask`: 关闭 `signalfd` 文件描述符并按槽位保存的 `saved_sigmask` 调用 `pthread_sigmask(SIG_SETMASK, ...)` 还原线程信号掩码, 避免测试或多次调用后永久污染信号屏蔽集。
- `dawn_rt_main` (空闲等待子线程的 1 号主线程) 在 `pthread_create` 启动大栈工作线程 `dawn_stack_thread` 前先屏蔽 `SIGINT`/`SIGTERM`, 并在 `dawn_stack_thread` 入口第一行立即恢复进程原始掩码; 同时 `dawn_io_domain_spawn` 在 `pthread_create` 启动每个后台 `std/domain` 工作线程前后对称地临时屏蔽 `SIGINT`/`SIGTERM` 再恢复调用线程掩码 (零竞态窗口)。这样不调用 `net_wait_shutdown_signal` 的程序在主域保持原有 Ctrl-C / `SIGTERM` 立刻退出语义, 而调用 `io_net_signal_watch` 的程序在阻塞主域信号后使进程内全部线程 (1 号空闲线程 + 全部后台工作域 + 主域) 均屏蔽 `SIGINT`/`SIGTERM`, 确保进程级 `kill -TERM` / `kill -INT` 无论此前已派生多少后台 `std/domain` 工作域都 100% 确定性地送达主域 `signalfd`, 绝不会被工作域线程抢收击杀。
- `selfhost/src/check/types.dawn` 将全部 `io_net_*` 签名抽离至独立辅助函数 `net_sigs()` (与既有 `domain_sigs()` 对称), 防止 `builtins()` 逼近 HotSpot 8,000 字节 JIT 门限 (`scripts/method-size-gate.py`)。
- 全程零触碰 `runtime/c/dawn_rt.{h,c}` 中的 `DAWN_RT_GPU_BEGIN..END` 区间, 确保 GPU 台账输入摘要零漂移。

### 2.2 `std/net` 公开面

在 `std/net.dawn` 新增以下公开声明 (均附完整英文 `##` 文档注释):
- 常量 `pub const SIGINT: Int = 2` 与 `pub const SIGTERM: Int = 15`。
- 顶层 `!io` 函数 `pub fn resolve_host(host: String) -> Result[List[String], ForeignError] !io`, 供无反应堆环境 (含 JVM) 直接解析主机名。
- `pub effect Net` 新增两个操作:
  - `fn net_resolve(host: String) -> Result[List[String], ForeignError]` (在 `with_reactor` 中委托 `resolve_host`, 在假 `Net` 处理器单测中可注入)。
  - `fn net_wait_shutdown_signal() -> Result[Int, ForeignError]` (在 `with_reactor` 中通过 `bracket(io_net_signal_watch(), io_net_close)` + `sched_wait_read` 协作式挂起, 完整兼容 `with_timeout` 与 `fiber_cancel`, 退出必关 fd 且还原信号掩码)。

## 3. 实测验证结果

在 Linux `x86_64` 本机环境实测结果如下:

- **双后端测试**:
  - JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test selfhost`: 1,396/1,396 通过; `test --stdlib`: 309/309 通过 (`resolve_host` 在 JVM 走 `InetAddress.getAllByName` 实测通过); `test packages/web`: 121/121 通过。
  - Native `./bin/dawn test --stdlib`: 309/309 通过; `test packages/web`: 121/121 通过; `scripts/native-selfhost-tests.sh`: 1,049/1,049 通过 (含 67 项元数据用例、6,600 项 Java 签名对拍与原生 `comptime` 拒绝测试)。
- **真实 OS 信号优雅停机端到端验证 (`web/reactor_server` + `net_wait_shutdown_signal` + `stop_server`)**:
  - 普通 `-O2` 构建: 先响应 `GET /health -> 200 healthy`, 再分别发送 `kill -TERM` (`SHUTDOWN_SIG=15`, `rc=0`, `FDS_BEFORE=6 FDS_AFTER=6`) 与 `kill -INT` (`SHUTDOWN_SIG=2`, `rc=0`, `FDS_BEFORE=6 FDS_AFTER=6`)。
  - ASan + UBSan + LSan (`clang-18`) 构建: `kill -TERM` (`SHUTDOWN_SIG=15`, `rc=0`, `FDS_BEFORE=6 FDS_AFTER=6`) 与 `kill -INT` (`SHUTDOWN_SIG=2`, `rc=0`, `FDS_BEFORE=6 FDS_AFTER=6`), 零内存错误、零泄漏、零 fd 泄漏。
  - 多域 `domain_spawn` + `net_wait_shutdown_signal` 真实 `kill -TERM` 回归 (先派生存活后台工作域再在主域等待 `SIGTERM`): `-O2` 与 ASan + UBSan + LSan 双构建均确定性捕获 `sig=15`、优雅 join 后台域并以 `rc=0` 退出, 零 FD 泄漏、零内存泄漏。
- **内存安全与编译器静态门禁**:
  - `scripts/native-asan-tests.sh` (`std` 309/309 + `packages/web` 121/121): ASan + UBSan + LSan 零错误零泄漏。
  - `scripts/method-size-gate.py`: 22,511 个受检方法全部 `<= 8,000` 字节 (最大 `7,680` 字节 `lsp/lspq.walk_e`, 抽离 `net_sigs()` 后 `types.builtins()` 远离上限)。
  - `scripts/builtin-decl-contract/run.sh`: 207 项内建 (28 公开、179 `std`-only、145 `comptime` 拒绝) 及全部负控通过。
  - `scripts/tile-gpu-diff/inputs.py HEAD`: 与基线 `4523b3096` 逐字节一致 (`af6135e1ac10`), 零 GPU 摘要漂移。

## 4. 不做的（理由）

- **不做异步线程池版 `getaddrinfo_a` 或自研 UDP DNS 解析器**: `getaddrinfo_a` 为 glibc 非标准扩展且隐式拉起后台线程破坏单线程零原子 RC 约定, 自研 DNS 协议栈会绕过 `/etc/hosts`、NSS、mDNS 与 systemd-resolved; 生产服务可在启动或 TTL 缓存层解析, 或按需在独立 `std/domain` 中调用 `resolve_host`。
- **不做任意 POSIX 信号集合或异步信号处理器回调**: 仅收敛 `SIGINT` / `SIGTERM` 优雅停机最小原语, 避免把 `SIGCHLD`/`SIGPIPE`/`SIGALRM` 与 C 运行时或第三方库冲突的风险暴露到语言层。
- **不在 `net_tcp_connect` 内隐式同步解析主机名**: 保持 `net_tcp_connect` 零阻塞 IP 字面量契约, 由调用方显式调用 `net_resolve` / `resolve_host` 再选择 IPv4/IPv6 连接策略。
