# 原生 C 运行时按 `Rt` 能力域四块拆分与按需编译链接设计

> 状态：**proposed**（Phase 1 物理四块拆分与 Phase 2 按需编译链接、ARM64 内存序加固及 `inputs.py` 直哈希收口均已实现于本地分支，待全量实测与 22 家族台账刷新窗口合入后转正）

## 1. 背景与问题

原生 C 后端的运行时长期集中在单一翻译单元 `runtime/c/dawn_rt.c` 中。随着非阻塞 Linux `epoll` 网络与信号（`std/net`）、CUDA Driver 动态加载与多卡 Stream/Graph 原语（`std/gpu`）、以及 Share-Nothing 多核域与通道（`std/domain`）相继落地，`runtime/c/dawn_rt.c` 已膨胀至 **11,095 行**（配套公开头 `runtime/c/dawn_rt.h` 为 **1,588 行**，实测基于主干 `12c7229e5`）：

| 逻辑能力域 | 拆分前位置 | 原生行数 | 占比 | 说明 |
| --- | --- | ---: | ---: | --- |
| 核心运行时（`rt_core`） | `dawn_rt.c` `L1-L7360` + `L9607-L9751` | 7,505 | 67.6% | `dawn_domain` 生命周期与 TLS、Slab 分配器、Perceus RC、哈希/比较、handler 与 `ctl` 纤程、Unicode、String/Bytes/Array/Buf、基础 `io`（文件/进程/Spawn/时钟/终端） |
| Linux 网络与信号（`rt_net_linux`） | `dawn_rt.c` `L7361-L8137` | 777 | 7.0% | `epoll` 反应器、TCP/Unix 套接字、DNS `getaddrinfo`、`signalfd` 与非 Linux/WASI 拒收桩 |
| CUDA GPU 宿主驱动（`rt_gpu_cuda`） | `dawn_rt.c` `L8138-L9606` | 1,469 | 13.2% | `dlopen("libcuda.so.1")`、显存/拷贝/核函数启动/事件/Stream/Graph/多卡 Primary Context 与 WASI 拒收桩 |
| 多核域与通道（`rt_domain`） | `dawn_rt.c` `L9752-L11095` | 1,344 | 12.1% | `Domain` 线程派生/汇合、Wire 深拷贝、`SharedBytes`、`eventfd` 集成 MPMC `Channel` 与 WASI 拒收桩 |

单一巨型翻译单元带来四个具体工程痛点：

1. **无效编译开销**：无论目标程序是否触及网络、多核域或 GPU（例如编译器自身 `nmain.dawn`、纯计算 CLI、静态站 WASI 搜索模块），每次冷编译都必须解析、优化并代码生成全部 11,095 行；上述三个可选域合计占 **3,590 行（32.4%）**。
2. **缓存粒度过粗**：`DAWN_CC_CACHE_DIR` 以 `.c` 翻译单元为单位缓存 `.o`。改动任意一行 CUDA 原语或网络逻辑，都会令整份 `dawn_rt.c.o` 缓存失效并触发全量重编。
3. **跨模块边界模糊**：`scripts/tile-gpu-diff/inputs.py` 与 `scripts/tileir-docs/check.py` 被迫在 11,095 行文件中用注释定界符 `=== DAWN_RT_GPU_BEGIN ===` / `=== DAWN_RT_GPU_END ===` 硬切子串；未来新增 macOS `kqueue` 后端若继续堆砌在单文件中，条件编译将迅速失控。
4. **WASI 携带无用拒收桩**：常规 `wasm32-wasi` 程序并不使用 `net` / `domain` / `gpu`，却始终要解析这三块的 `#else` 拒收桩。

## 2. 他山之石与架构选型

对比四门代表性系统语言的运行时分层方案：

- **Rust**（[`core`/`alloc`/`std` 与 crate linkage](https://doc.rust-lang.org/reference/linkage.html)）：在编译单元与 crate 边界上显式切分无 OS 依赖核心与 OS 能力，避免 `no_std`/WASI 编译无关平台代码，同时在核心 crate 内部维持粗粒度 CGU 以保留跨函数内联。
- **Zig**（[Lazy Semantic Analysis](https://ziglang.org/documentation/master/)）：编译器依据可达性图只令实际触达的声明进入后端代码生成，在前端/后端交界处剪枝，比链接器事后 `--gc-sections` 更早节省解析与缓存成本。
- **Go**（[`internal/runtime/syscall`](https://cs.opensource.google/go/go/+/master:src/internal/runtime/syscall/) 与 [`runtime/netpoll`](https://cs.opensource.google/go/go/+/master:src/runtime/netpoll.go)）：用内部隔离层消除循环依赖，并将 `epoll`/`kqueue`/Windows 反应器拆为独立平台源文件在构建期择一编入。
- **OCaml 5**（[`runtime/domain.c`](https://github.com/ocaml/ocaml/blob/trunk/runtime/domain.c) 与 [`otherlibs/systhreads`](https://ocaml.org/manual/5.2/threads.html)）：仅把每域极薄结构头与生命周期钩子留在主运行时内核，厚重的扩展 IO 与并发绑定留在独立单元按需链接。

据此选定 **粗粒度 4 块 `.c` 翻译单元 + 1 个内部契约头** 方案：

- **保留 `runtime/c/dawn_rt.c` 作为 `rt_core`**：全仓 55 个以上直接调用 `$CC ... runtime/c/dawn_rt.c` 的纯核心契约脚本与单测无需改动文件名即可天然兼容，同时 Slab、Perceus RC、String/Array、one-shot `ctl` 纤程全部留在同一翻译单元内，保持 `-O2` 跨函数内联零损失。
- **独立三个可选能力单元**：`runtime/c/dawn_rt_net_linux.c`、`runtime/c/dawn_rt_gpu_cuda.c`、`runtime/c/dawn_rt_domain.c`。它们本身位于系统调用/CUDA 驱动/线程边界，跨翻译单元调用零热路径损耗，并能在 `DAWN_CC_CACHE_DIR` 与并行 `cc` 调度下独立缓存和并发编译。
- **严格单向依赖 DAG**：三个可选单元仅包含 `"dawn_rt_internal.h"` 并消费 `rt_core` 导出的最小内部辅助符号；`rt_core` 不依赖任何可选单元，三个可选单元之间互不直接调用符号。

```mermaid
flowchart BT
    core["runtime/c/dawn_rt.c (rt_core)<br/>核心运行时 + 2 个默认 NULL 钩子指针"]
    ih["runtime/c/dawn_rt_internal.h<br/>struct dawn_domain + 最小内部符号声明 + 钩子类型"]
    net["runtime/c/dawn_rt_net_linux.c (rt_net_linux)<br/>dawn_rt_net_register() 注入钩子"]
    dom["runtime/c/dawn_rt_domain.c (rt_domain)<br/>经钩子注册 eventfd，零直接 net 符号引用"]
    gpu["runtime/c/dawn_rt_gpu_cuda.c (rt_gpu_cuda)<br/>仅使用 5 个核心内部辅助符号"]

    ih --> core
    net --> ih
    dom --> ih
    gpu --> ih
```

## 3. `dawn_rt_internal.h` 契约与零循环解耦设计

### 3.1 最小跨单元内部符号面

逐符号扫描表明，三个可选单元仅依赖 `rt_core` 的极少数内部符号：

1. **每域热布局与原始分配器**：`struct dawn_domain` 完整定义、`DAWN_DOM()`、网络句柄表字段访问宏以及 `dawn_sys_malloc`/`dawn_sys_calloc`/`dawn_sys_realloc`/`dawn_sys_free` 移入 `dawn_rt_internal.h`。`dawn_rt.h` 对用户生成代码继续维持不透明前向声明 `typedef struct dawn_domain dawn_domain;`。`dawn_domain` 中的 `net_table` 改为不透明前向指针 `struct dawn_net_slot *net_table;`，其余标量字段原位不动，100% 保持既有 L1 缓存行与 4 KiB 页局部性。
2. **分配器配对纪律**：`dawn_rt.c` 内部通过宏把 `malloc`/`realloc`/`free` 重定向到 Slab 分配器，而拆分后的可选单元不包含该重定向宏。因此可选单元遵循严格显式规则：由 `dawn_alloc` 分配的临时或堆对象一律配对 `dawn_free`（或交由 `dawn_drop`），由系统堆分配的全局或跨线程表一律配对 `dawn_sys_malloc`/`dawn_sys_realloc`/`dawn_sys_calloc`/`dawn_sys_free`，绝不混用裸 `free`。
3. **10 个提升为内部非 `static` 的核心辅助符号**：`dawn_alloc`、`dawn_bytes_of`、`dawn_ok`、`dawn_err`、`dawn_has_nul`、`dawn_io_foreign_err`、`dawn_str_from_os`、`dawn_mask_bit`，以及供 `rt_domain` 异常隔离使用的 `dawn_handler_landing`（非 WASI）与非纤程回退下的 `dawn_handlers`/`dawn_inflight`。其中 `rt_gpu_cuda` 仅消费 5 个基础构造辅助函数，与 `rt_net_linux`/`rt_domain` 零交集。

### 3.2 两个显式注册钩子（零循环依赖、零 `__attribute__((constructor))`）

原始单文件存在两处隐式跨块符号耦合：

1. `rt_core` 的 `dawn_domain_destroy` 直接遍历 `d->net_table` 关闭残留 `fd` 并释放表内存；
2. `rt_domain` 的 `dawn_io_domain_chan_watch` 直接调用 `rt_net_linux` 的 `static` 函数 `dawn_net_alloc_slot`。

为消除循环依赖且拒绝平台相关的 ELF `.init_array`（`__attribute__((constructor))`）初始化顺序魔法，在 `dawn_rt.c` 定义两个默认为 `NULL` 的函数指针，在 `dawn_rt_internal.h` 声明：

```c
typedef void (*dawn_net_domain_cleanup_fn)(dawn_domain *d);
typedef int64_t (*dawn_net_alloc_eventfd_fn)(int dup_fd);

extern dawn_net_domain_cleanup_fn dawn_rt_net_cleanup_hook;
extern dawn_net_alloc_eventfd_fn dawn_rt_net_alloc_eventfd_hook;
```

- `dawn_domain_destroy` 检查 `d->net_table != NULL && dawn_rt_net_cleanup_hook != NULL` 后委托回调清理，不再直接解引用 `struct dawn_net_slot`。
- `dawn_io_domain_chan_watch` 检查 `dawn_rt_net_alloc_eventfd_hook`；若未注册则关闭 `dup_fd` 并诚实返回 `ForeignError { kind = "net.not_linked" }`。
- `dawn_rt_net_linux.c` 导出 `void dawn_rt_net_register(void)`（公开声明位于 `dawn_rt.h`，非 Linux/WASI 下为空操作），一次性写入两个钩子指针；`dawn_net_alloc_slot` 首次分配句柄时亦做一次空指针兜底检查，确保脱离 `main()` 的独立 C 测试桩也能正常释放域内网络表。
- `emitc.dawn` 在程序引用任何 `io_net_*` 或 `io_domain_chan_watch` 原语时，于生成 `main()` 调用 `dawn_rt_main` 之前发射 `dawn_rt_net_register();`；`ctestrun.dawn` 在测试入口 `main()` 启动前调用 `dawn_rt_net_register();`。不触及网络的普通程序生成 C 保持 0 字节变化，单链 `dawn_rt.c` 零未定义符号。

## 4. 编译器、嵌入层与构建链适配

### 4.1 嵌入运行时与缓存键

- `scripts/gen-rtsrc.py`：`FILES` 扩展为 9 个文件（`dawn_rt.c`、`dawn_rt_internal.h`、`dawn_rt_net_linux.c`、`dawn_rt_gpu_cuda.c`、`dawn_rt_domain.c`、`dawn_rt.h`、`dawn_ffi.h`、`dawn_rt_wasi_eh.cc`、`dawn_rt_wasi_tag.c`），并新增 `--check` 模式供离线门禁校验 `selfhost/src/embed/rtsrc.dawn` 未陈旧。
- `selfhost/src/c/cdriver.dawn`：同步更新内联陈旧性测试文件列表至上述 9 个文件。
- `selfhost/src/nmain.dawn`：`stage_native_headers` 同步落盘 `dawn_rt_internal.h`；`cc_unit_key` 仅将 `h_rt_internal` 混入运行时单元（`needs_prog_h == false`），修改内部头不会令任何用户 `tu*.c.o` 缓存失效。
- `scripts/native_seed/inputs.py`：既有过滤规则 `(p.startswith("runtime/c/") and p.endswith((".c", ".h", ".cc")))` 自动覆盖全部新增 `.c`/`.h` 文件，零改动即可维持自举输入闭包完整性。

### 4.2 直接引用 `runtime/c/dawn_rt.c` 的脚本边界

- **55 个以上纯核心契约脚本与单测**：因 `rt_core` 保留 `runtime/c/dawn_rt.c` 文件名且零外部未定义符号，一行不改即可继续编译通过，并直接减少 32.4% 的 C 编译行数。
- **需同步适配的非核心消费者**：
  - `scripts/fp-contract-contract/run.py`：将过滤运行时源文件的白名单扩展为跳过全部 `dawn_rt*.c`；
  - `scripts/imm-contract/`：`imm_test.c` 额外 `#include <dawn_rt_gpu_cuda.c>`，`mutate.py` 将 `gpu-launch-reads-the-box` 锚点指向 `dawn_rt_gpu_cuda.c`，`run.sh` 同步拷贝 `dawn_rt_internal.h` 与 `dawn_rt_gpu_cuda.c`；
  - `scripts/tileir-docs/check.py`：`RUNTIME_C` 指向 `runtime/c/dawn_rt_gpu_cuda.c`；
  - `scripts/tile-gpu-diff/inputs.py` 与 `scripts/tile-gpu-diff/families/core.sh`：属于 GPU 22 家族台账哈希范围，严格留待 Phase 2 在计划内台账刷新窗口统一切换（将 `_gpu_rt_slice` 的注释切片替换为 `runtime/c/dawn_rt_gpu_cuda.c` 整文件哈希，并将 `core.sh` 的 `grid-y-ignored` 变异目标切换至 `dawn_rt_gpu_cuda.c`）。

## 5. 分期落地计划

### Phase 1：物理四块拆分与等价性验收（本阶段）

- 新增 `runtime/c/dawn_rt_internal.h`，将 `runtime/c/dawn_rt.c` 精确拆分为 4 个翻译单元（100% 保留原有全部逻辑、导出符号、ABI、WASI 拒收桩与 PR #1259 CUDA Stream/Graph/多卡原语）。
- 更新 `scripts/gen-rtsrc.py`（含 `--check`）、重生 `selfhost/src/embed/rtsrc.dawn`，同步更新 `cdriver.dawn`、`emitc.dawn`、`ctestrun.dawn`、`nmain.dawn`（Phase 1 全量编译链接 4 个运行时单元以保证 100% 行为等价）、`scripts/fp-contract-contract/run.py`、`scripts/imm-contract/*` 与 `scripts/tileir-docs/check.py`。
- 验证所有核心脚本与全量双链自举/门禁无回归。

### Phase 2：按 `Rt` 可达性按需编译链接、ARM64 内存序加固与 GPU 摘要直哈希（已同步实现）

- 在 `runtime/c/dawn_rt.c` 将 `dawn_active_domains` 的两处跨核原子读从 `__ATOMIC_RELAXED` 提升为 `__ATOMIC_ACQUIRE`，与增减端的 `__ATOMIC_RELEASE` 严格配对，保证 ARM64 等弱内存序架构上的可见性。
- 在 `selfhost/src/check/types.dawn` 的 `Rt` 枚举新增 `RtNet`、`RtDomain`（17 个网络/信号原语归 `RtNet`，21 个多核域/通道/SharedBytes 原语归 `RtDomain`；JVM `emit.dawn` 映射回 `IO_CLASS`，保持 JVM 0 字节差异）。
- 在 `selfhost/src/ir/reach.dawn` 的 `Live` 中汇总 `rt_units: RtUnits { net, domain, gpu }`（遇 `io_domain_chan_watch` 同时置 `net = true`），并由 `cdriver.dawn` 通过 `c_text_with_rt` / `c_text_mapped_with_rt` / `c_test_text_with_rt` 传递给驱动与测试运行器；`ctestrun.dawn` 按 `uses_net` 条件决定是否发射 `dawn_rt_net_register();`。
- 在 `selfhost/src/nmain.dawn` 按 `rt_units` 仅编译并链接命中的运行时 `.c` 单元（原生缓存、并行、串行与 `wasm32-wasi` 四条构建路径同步生效），纯核心程序与自举编译器自身彻底跳过 `net`/`gpu`/`domain` 三个可选单元。
- 更新 `scripts/tile-gpu-diff/inputs.py`：目标版本存在 `runtime/c/dawn_rt_gpu_cuda.c` 时整文件直哈希该文件，旧版本自动回退读取 `dawn_rt.c` 的 `DAWN_RT_GPU_BEGIN..END` 切片（保证历史对比兼容），同步更新 `scripts/tile-gpu-diff/families/core.sh` 与 `scripts/anchor-readers.txt`（66 份三卡台账留待计划内刷新窗口统一重录）。
- 为后续 macOS 端口预留 `runtime/c/dawn_rt_net_kqueue.c` 构建期二选一接入点。

## 6. 不做的（理由）

- **不做 30+ 个微型 `.c` 文件的细粒度拆分**：`rt_core` 内的 Slab、Perceus RC、String/Array、one-shot `ctl` 纤程存在密集跨函数热路径，拆散会破坏 `-O2` 内联（除非开启高成本 LTO），且显著放大 `cc` 进程调度与头文件重复解析开销。
- **不使用 `__attribute__((constructor))` 自动注册网络钩子**：ELF `.init_array` 构造顺序在静态链接、sanitizer 与不同链接器间隐式脆弱；在 `emitc.dawn`/`ctestrun.dawn` 的 `main()` 中显式调用 `dawn_rt_net_register()` 更简单、可读且 100% 确定。
- **不在单一 `dawn_rt.c` 上依赖 `-ffunction-sections -Wl,--gc-sections` 替代物理拆分**：链接期剪段无法避免 C 编译器每次冷编解析优化全部 11,095 行，也无法隔离 `DAWN_CC_CACHE_DIR` 的逐域缓存失效与 `tile-gpu-diff` 的整文件哈希边界。
- **不在 Phase 1 顺带修改 `scripts/tile-gpu-diff/inputs.py` 或重刷 22 家族三卡台账**：台账刷新涉及多卡实机验证，必须与物理拆分解耦并在专门窗口中一次性完成。
