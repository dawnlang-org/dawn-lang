# 原生 C 后端跨架构与跨平台设计（Linux `aarch64` 与 macOS `arm64`）

> 状态：**proposed**（Phase A 的 AAPCS64 纤程汇编、Phase B 的 macOS `arm64` `kqueue` 后端与 Darwin 可移植性，以及 Phase C 的多架构平台注册表、ELF/Mach-O 容器校验与 schema 3 多目标种子锁协议均已于本地分支预实现并通过离线与交叉编译静态核验，待目标真机自举后转正）

## 1. 背景与目标

Dawn 原生 C 后端（Core IR 到 C11）已生成高度平台无关的标准 C 代码：移位语义已规避 ARM64 `lsl` 宽度差异（`selfhost/src/c/emitc.dawn`），编译驱动仅传递标准 `-std=c11 -O2 -ffp-contract=off -fwrapv -fexceptions -fno-strict-aliasing -pthread -lm`，未使用 `-rdynamic` 或 `-lrt`。结合模块化四块运行时拆分（[runtime-c-modular-design.md](runtime-c-modular-design.md)），跨平台扩展的唯一实质工作集中在 C 运行时底层汇编、网络事件多路复用与少量 OS 系统调用差异。

本设计覆盖三个阶段：

- **Phase A（Linux `aarch64`）**：补齐 AAPCS64 用户态 `ctl` 纤程上下文切换汇编、对齐弱内存序可见性边界，使 Linux `aarch64` 获得与 `x86_64` 完整的原生运行与自举能力。
- **Phase B（macOS `arm64` / Apple Silicon）**：新增独立的 `runtime/c/dawn_rt_net_kqueue.c` 承接全部 17 个 `std/net` 原语与 `dawn_rt_net_register()`，收口 Darwin/Mach-O 汇编前缀、随机熵、虚拟内存与 `std/domain` 通道自管道唤醒，并补齐 `packages/sqlite`、`packages/tls` 的 `.dylib` 加载路径。
- **Phase C（多架构种子锁与发布矩阵）**：将 `native-seed-lock.json` 演进为多目标 schema 3，在 `install-native.py`、`bin/dawn` 与 `release.yml` 引入 `dawnc-linux-aarch64` 与 `dawnc-darwin-arm64` 资产，并通过平台无关的 `dawn-selfhost.jar` 完成新平台首个原生种子冷启动。

## 2. Phase A：Linux `aarch64` 与 AAPCS64 `ctl` 纤程设计

### 2.1 `dawn_fiber_ctx` 寄存器布局（176 字节）

依据 ARM 官方 [AAPCS64 规范](https://github.com/ARM-software/abi-aa/blob/main/aapcs64/aapcs64.rst) 与 Apple [Writing ARM64 code for Apple platforms](https://developer.apple.com/documentation/xcode/writing-arm64-code-for-apple-platforms)，对比 Boost.Context（`jump_arm64_aapcs_elf_gas.S` / `macho_gas.S`）、Go runtime（`asm_arm64.s`）与 Koka `libmprompt` 的实践，AArch64 上下文精确保存全部被调用者保存状态：

| 偏移 | 字段 | 字节数 | 说明 |
| --- | --- | ---: | --- |
| `0..79` | `x19` 至 `x28` | 80 | 10 个通用被调用者保存寄存器 |
| `80..95` | `x29` (`fp`)、`x30` (`lr`) | 16 | 帧指针与返回链接寄存器 |
| `96..103` | `sp` | 8 | 栈指针，硬件强制保持 16 字节对齐 |
| `104..167` | `d8` 至 `d15` | 64 | 8 个被调用者保存浮点/SIMD 低 64 位寄存器 |
| `168..175` | `fpcr`、`fpsr` | 8 | 浮点控制与状态寄存器（对应 x86_64 的 `mxcsr`/`fcw`） |

关键安全约束：

1. **绝不触碰 `x18`**：Apple Silicon 将 `x18` 保留给内核与平台运行时；`dawn_fiber_swap` 全程仅使用 `x0`、`x1`、`x2`、`x3` 作为临时寄存器，确保一份指令序列兼容 Linux 与 Darwin。
2. **BTI 兼容**：在 `dawn_fiber_swap` 与 `dawn_fiber_trampoline` 入口均放置 `hint #34`（`bti c`），在 ARMv8.5+ `-mbranch-protection=standard` 下合法落点，在早期 ARMv8 CPU 上自动作为 `nop` 执行；ELF 目标同步发射 `.note.gnu.property` BTI 标记，防止链接器降级全程序 BTI 属性。
3. **符号与节格式抽象**：通过 `DAWN_ASM_SYM(name)` 宏在 ELF 下展开为 `name`、在 Mach-O（`__APPLE__`）下展开为 `_name`，分别配合 `.pushsection .text` / `.hidden` / `.type` / `.size`（ELF）与 `.section __TEXT,__text` / `.private_extern`（Mach-O）。
4. **栈对齐与异常退栈边界**：新纤程栈顶按 `~15` 对齐至 16 字节边界，初始 `x19` 存放 `dawn_carrier *`，`x20` 存放 `dawn_ctl_fiber_entry`，`x30` 指向 `dawn_fiber_trampoline`；跳板入口将 `x29` 清零以截断栈回溯链，以 `blr x20` 进入 C 入口，尾置 `brk #0` 不可达陷阱。

### 2.2 ARM64 弱内存序审定

逐站点核对 `runtime/c/` 原子操作：

- 普通 Perceus 引用计数 `dawn_hdr.rc` 严格遵守 Share-Nothing 单域隔离，永不跨线程共享，在 ARM64 保持非原子零开销。
- `SharedBytes` 与 `Channel` 释放采用 `__ATOMIC_ACQ_REL` 递减判 1，符合 C++ `shared_ptr` / Rust `Arc` 弱序发布契约。
- `dawn_active_domains` 在 `dawn_rt.c` 的两处跨核原子读已提升为 `__ATOMIC_ACQUIRE`，与 `dawn_domain_init`/`dawn_domain_destroy` 的 `__ATOMIC_RELEASE` 严格配对。

## 3. Phase B：macOS `arm64` `kqueue` 后端与 Darwin 适配

### 3.1 `runtime/c/dawn_rt_net_kqueue.c` 1:1 语义对齐

参考 libuv（`src/unix/kqueue.c`）、Rust `mio`（`kqueue.rs`）与 Zig `libxev`（`kqueue.zig`），新增对称于 `dawn_rt_net_linux.c` 的独立翻译单元 `runtime/c/dawn_rt_net_kqueue.c`，完整导出全部 17 个 `dawn_io_net_*` 原语与 `dawn_rt_net_register()`：

- **双过滤器差异更新（`poll_ctl`）**：`kqueue` 将读（`EVFILT_READ`）与写（`EVFILT_WRITE`）拆为两条独立过滤器。每个 `dawn_net_slot` 记录上次注册的兴趣掩码 `kqueue_mask`：`ADD`/`MOD` 仅对发生变化的过滤器提交 `EV_ADD | EV_ENABLE` 或 `EV_DELETE`，`DEL` 仅撤销已登记位并幂等忽略 `ENOENT`。
- **同句柄事件合并（`poll_wait`）**：`kevent()` 可能对同一句柄在同一批次内分别返回 `EVFILT_READ` 与 `EVFILT_WRITE` 两条记录；`poll_wait` 在输出至 Dawn `Array` 前按句柄（`udata`）合并位掩码（`1=IN, 2=OUT, 4=ERR, 8=HUP`），保持与 Linux `epoll_wait` 一致的唤醒次数与语义。
- **嵌套 `kqueue` 实现无竞态 `signal_watch`/`signal_read`**：`dawn_io_net_signal_watch` 屏蔽当前线程的 `SIGINT`/`SIGTERM` 后，创建一个专用子 `kqueue` fd（`kq_sig`）并在其上注册 `EVFILT_SIGNAL(SIGINT)` 与 `EVFILT_SIGNAL(SIGTERM)`。Darwin 的 `kqueue` fd 本身可被外层主 `kqueue` 以 `EVFILT_READ` 监听，使外层反应堆对待信号句柄与普通套接字完全一致；`dawn_io_net_signal_read` 对 `kq_sig` 执行零超时非阻塞 `kevent()` 直接读取信号编号，全程零异步信号处理器竞态。
- **非阻塞套接字与防 `SIGPIPE`**：macOS 无 `SOCK_NONBLOCK`/`SOCK_CLOEXEC`/`MSG_NOSIGNAL`，统一在 `socket()`/`accept()` 后调用 `dawn_net_set_nonblock_cloexec(fd)` 与 `setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, ...)`，`send()` 仅传 `MSG_DONTWAIT`。
- **域生命周期与通道唤醒解耦**：`dawn_rt_net_register()` 同样写入 `dawn_rt_net_cleanup_hook` 与 `dawn_rt_net_alloc_eventfd_hook`，零循环依赖。

### 3.2 Darwin 核心运行时、多核域通道与包动态库适配

1. **`runtime/c/dawn_rt_internal.h` 与 `runtime/c/dawn_rt.c`**：
   - 将 `DAWN_CTL_FIBER` 门控扩展至 `(defined(__x86_64__) || defined(__aarch64__)) && (defined(__linux__) || defined(__unix__) || defined(__APPLE__)) && !DAWN_TSAN`；
   - 将网络表字段、`dawn_domain_destroy` 清理钩子、主线程 `SIGINT`/`SIGTERM` 屏蔽与反应器栈分级条件扩展为 `defined(__linux__) || defined(__APPLE__)`；
   - `MAP_NORESERVE` 改为 `#ifdef MAP_NORESERVE` 守卫；
   - `dawn_sl_release` 页归还在 `__APPLE__` 使用 `MADV_FREE`（macOS `MADV_DONTNEED` 不释放物理页；Apple Silicon 16 KiB 页恰整除 64 KiB Slab 与 32 KiB 首批）；
   - `dawn_os_random` 在 `__APPLE__` 直接复用既有 `getentropy(2)` 256 字节分块实现，无需引入 Linux 专有 `getrandom(2)`。
2. **`runtime/c/dawn_rt_domain.c` 通道唤醒**：
   - Linux 继续使用 `eventfd(0/1)`；
   - `__APPLE__` 为 `dawn_chan` 懒初始化一对非阻塞 `O_NONBLOCK|FD_CLOEXEC` 自管道（`read_pipe[2]`、`write_pipe[2]`），仅在首次调用 `dawn_io_domain_chan_watch` 时按需创建，避免普通阻塞通道占用额外 fd；写入 1 字节置位、排空复位，精准保持与 `eventfd` 相同的电平触发就绪语义，并经 `F_DUPFD_CLOEXEC` 与 `dawn_rt_net_alloc_eventfd_hook` 接入 `kqueue` 反应堆。
3. **驱动嵌入与按宿主 OS 选择网络单元**：
   - `scripts/gen-rtsrc.py`、`selfhost/src/embed/rtsrc.dawn` 与 `selfhost/src/c/cdriver.dawn` 纳入 `dawn_rt_net_kqueue.c`（共 10 个嵌入运行时文件）；
   - `selfhost/src/nmain.dawn` 在 `rt_units.net` 为真时按宿主/目标选择 `dawn_rt_net_kqueue.c`（Darwin 原生）或 `dawn_rt_net_linux.c`（Linux 原生与 WASI），零额外子进程开销、保持 Linux 路径 0 回归。
4. **原生包动态库路径**：
   - `packages/sqlite/src/sqlite_stub.c`：`__APPLE__` 下加载系统自带的 `libsqlite3.dylib`；
   - `packages/tls/src/tls_shim.c`：`__APPLE__` 下按序探测 `DAWN_OPENSSL_DIR`、`/opt/homebrew/opt/openssl@3/lib/`、`/usr/local/opt/openssl@3/lib/` 与默认搜索路径的 `libcrypto.3.dylib` / `libssl.3.dylib`。

## 4. Phase C：多架构平台分派、容器校验与 schema 3 种子锁协议

- **统一平台注册表与容器校验（`scripts/native_seed/platforms.py`）**：
  - 集中声明三套受支持原生目标：`linux-x86_64`（`x86_64-unknown-linux-gnu` / `dawnc-linux-x86_64` / 静态 ELF64 `EM_X86_64`）、`linux-aarch64`（`aarch64-unknown-linux-gnu` / `dawnc-linux-aarch64` / 静态 ELF64 `EM_AARCH64`）与 `darwin-arm64`（`aarch64-apple-darwin` / `dawnc-darwin-arm64` / 64 位 Mach-O `MH_MAGIC_64` + `CPU_TYPE_ARM64` + `MH_EXECUTE`，拒绝通用 Fat 二进制与非 `/usr/lib/libSystem.B.dylib` 动态依赖）。
  - 在 `scripts/native_seed/{contract,lockchain,launcher}.py`、`scripts/native-seed-chain.py`、`scripts/advance-native-seed.py`、`scripts/install-native.py` 与 `bin/dawn` 中统一消费该注册表与容器校验，严格保持既有 `linux-x86_64` schema 2 `seq4` 锁 100% 向后兼容且不手改已发布校验和。
- **schema 3 多目标种子锁演进与 fail-closed 边界**：
  - `lockchain.py` 同时支持既有单目标 schema 2 与多目标 schema 3（`"targets": { "<triple>": <seed_obj>, ... }`，要求包含 Tier 1 `x86_64-unknown-linux-gnu` 锚点、各目标共享同一 `commit`/`tag` 且任一目标命中吊销列表即整体拒绝）。
  - 在当前仅锁定 `linux-x86_64` 的 schema 2 锁下，`linux-aarch64` 与 `darwin-arm64` 宿主调用原生链时以 `seed-platform` 显式 fail-closed，绝不尝试执行异构二进制、绝不隐式回退 JVM；`bin/dawn` 同时拦截错传入 `DAWN_SEED` 的 ELF（`7f454c46`）与 64 位 Mach-O（`cffaedfe`）。
  - `scripts/native_seed/platforms_test.py` 接入 `scripts/bootstrap-guards/run.sh`，覆盖三平台识别、跨架构/跨容器拒绝、schema 2 缺目标拒绝与 schema 3 晋级/吊销/配对校验（46 项离线断言）。
- **本机交叉编译静态实测（`clang-20` 20.1.2）**：
  - `runtime/c/{dawn_rt,dawn_rt_domain,dawn_rt_net_linux,dawn_rt_gpu_cuda}.c` 与 `packages/{sqlite/src/sqlite_stub,tls/src/tls_shim}.c` 通过 `clang-20 --target=aarch64-linux-gnu` 编译为真实 `ELF 64-bit LSB relocatable, ARM aarch64` 目标文件，0 错误 0 警告，`readelf -n` 确认 `.note.gnu.property` 携带 `AArch64 feature: BTI`，反汇编确认 `dawn_fiber_swap` / `dawn_fiber_trampoline` 严格零触碰 `x18`；
  - `runtime/c/dawn_rt.c` 的 `__APPLE__` ARM64 纤程汇编段通过 `clang-20 --target=arm64-apple-macos14` 汇编为真实 `Mach-O 64-bit arm64` 目标文件（`_dawn_fiber_swap` / `_dawn_fiber_trampoline`），且 `dawn_rt.c`、`dawn_rt_domain.c`、`dawn_rt_net_kqueue.c`、`sqlite_stub.c`、`tls_shim.c` 的 `-D__APPLE__` 宏分支全部通过 `-Wall -Wextra` 语法核验（0 错误 0 警告）。
- **冷启动与 `binfo.dawn` 边界**：
  - 任一新架构的首个原生种子均由平台无关的 `dawn-selfhost.jar`（JDK 21）在目标真机生成本地 C 源码并由宿主 `cc` 编出 A0，随后切入纯原生 `A0 -> B0 -> C0` 验 `B0 == C0`，不维护离线交叉 sysroot。
  - `selfhost/src/c/binfo.dawn` 的 Mach-O `__DATA,__dawn_binfo` 发射与 `LC_SEGMENT_64` 读取随真机自举阶段补齐。

## 5. 不做的（理由）

- **不做 Windows 原生 C 后端（MSVC / IOCP）**：Windows 缺失 POSIX `fork`/`posix_spawn`/Unix 域套接字/POSIX 信号模型，且 IOCP 为完成端口模型与当前 Reactor 原语不匹配，MSVC 亦不支持 GNU/Clang 内联汇编与 `musttail`。Windows 场景继续由 WSL2 与 JVM 链覆盖。
- **不做 32 位与大端架构**：原生运行时与 Core IR 统一假定 64 位指针与 64 位装箱槽位，以及小端布局和 `(idx << 32) | gen` 句柄打包。
- **不做 macOS Metal 或 CUDA 模拟后端**：Apple Silicon 无 NVIDIA CUDA 驱动，`std/gpu` 保持诚实返回 `gpu.no_driver` 即可。
- **不做 Intel macOS（`x86_64-apple-darwin`）与 Universal Fat Binary**：无目标硬件且维护双 Mach-O 验签成本高。
- **不在日常 PR `gates.yml` 强制加入 macOS / ARM64 阻断作业**：遵循 CI 预算纪律，跨架构实机验证安排在 `release.yml` 与独立按需/夜间工作流中执行。
