# 原生 `ctl` 纤程虚拟栈分级与可配上限设计

> 状态：current
> 日期：2026-12-20
> 关联前置设计：[fiber-runtime-design.md](fiber-runtime-design.md)、[reactor-net-design.md](reactor-net-design.md)

## 一、背景与问题

原生运行时在 `runtime/c/dawn_rt.c` 中已将 Linux `x86_64` 下的 `ctl` 载体升级为用户态纤程（`dawn_fiber_swap`），并通过 `MAP_NORESERVE` 按 4 KiB 惰性提交物理页，但在实现初期仍将所有 `ctl` 载体的虚拟栈预订硬绑为主线程大栈 `DAWN_CTL_STACK_BYTES = DAWN_STACK_BYTES`（`512 MiB`）。

这带来两面相互制约的现实约束：

1. **高并发反应堆纤程在虚址受限环境下迅速耗尽地址空间**：
   - 在 `std/net.with_reactor` 与 `packages/web` 场景中，每个并发连接或任务对应一个存活 `ctl` 纤程。若单纤程预订 `512 MiB` 虚址，仅 `20` 个并发纤程即消耗约 `10 GiB` 虚拟地址空间（外加基础进程与 1 GiB slab 约 `1.7 GiB`），在 `ulimit -v 10485760`（`10 GiB`）等常见容器或测试虚址上限下不到 `17` 个纤程即 `mmap` 失败退出；`2,000` 个并发纤程则需约 `1 TiB` 虚址。
2. **编译器与深递归 `ctl` 契约仍依赖 `512 MiB` 通用载体栈**：
   - 原生编译器 `dawnc`（`selfhost/src/nmain.dawn`）将整个执行包裹在 `io.with_exit_real` 这一 `ctl` 处理器内。`scripts/native-cli-diff.sh` 第 11 路（15,000 层嵌套调用检查实耗约 `195 MiB` 栈）、第 10 路（统一 `MAX_CALL_DEPTH` 标定）以及 `scripts/spike-native/ctl_deep_stack.dawn`（`ctl` 载体内 8,000,000 层非尾递归）在 `64 MiB` 栈下即段错误崩溃；
   - `scripts/ctl-live-contract/refuse.dawn` 在 `ulimit -v 4000000` 下持有 8 个普通 `ctl` 续延，精确断言 `512 MiB` 虚址拒绝文案与退出码 1。

因此，**直接将全局 `DAWN_CTL_STACK_BYTES` 一刀切降为 `2 MiB` 会直接击穿 `dawnc` 自身与上述三项核心契约**；正确的解耦方案是「两级自动默认 + 进程级只读缓存环境变量覆盖」。

## 二、设计方案

### 2.1 `dawn_ctl_stack_bytes()` 两级策略与 `DAWN_CTL_STACK_MB` 覆盖

在 `runtime/c/dawn_rt.c` 中引入 `dawn_ctl_stack_bytes()`（同时覆盖 `DAWN_CTL_FIBER == 1` 用户态纤程与 `!DAWN_CTL_FIBER` `pthread` 回退路径），主线程启动栈 `DAWN_STACK_BYTES`（`512 MiB`）完全不变：

1. **显式环境变量覆盖 `DAWN_CTL_STACK_MB`（最高优先级）**：
   - 进程首次分配 `ctl` 载体时通过原子缓存函数 `dawn_ctl_stack_mb_override()` 解析一次 `getenv("DAWN_CTL_STACK_MB")`（后续每次载体创建仅一次 relaxed 原子读，避免每次分配调用 `getenv`）。
   - 严格校验纯十进制无符号整数且落在合法区间 `[1, 512]`（单位 `MiB`）。空串、负数、含非数字尾缀或越界值（如 `0`、`513`、`abc`、`2m`）一律安全回退到自动默认策略，不崩溃、不静默截断。
   - 显式设置后，所有 `ctl` 载体均统一按 `(size_t)mb << 20` 预订栈空间（用于容器内非 `std/net` 自定义协程缩容，或在 `std/net` 纤程中执行异常深递归时按需扩容）。
2. **未设环境变量时的两级自动默认**：
   - **反应堆纤程级（`DAWN_CTL_REACTOR_STACK_BYTES = 2 MiB`）**：在 Linux 原生目标上，当当前域存在活跃 `std/net` 反应堆或网络句柄（`dawn_net_high > dawn_net_free_top`，仅两次热 `dawn_domain` 标量读，`O(1)` 零额外字段，不触碰 `DAWN_NET` 实现）时，自动按 `2 MiB` 预订可用栈空间。`std/net.with_reactor` 在启动首个纤程前即调用 `io_net_poll_create()`，确保根纤程与所有 `spawn` 出的并发纤程全部自动获得 `2 MiB` 虚拟栈；`with_reactor` 关闭清理后自动恢复。
   - **通用 / 根 `ctl` 级（`DAWN_CTL_STACK_BYTES = 512 MiB`）**：无活跃反应堆时保留 `512 MiB`，完整守护 `dawnc`（`io.with_exit_real`）、`ctl_deep_stack.dawn`、`native-cli-diff.sh` 第 10/11 路及 `ctl-live-contract/refuse.dawn`。

### 2.2 保护页、栈池与拒绝文案

- **保护页与栈溢出防护**：用户态纤程仍按 `total = usable + page`（默认反应堆纤程为 `2 MiB + 4 KiB`）执行 `mmap(..., MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, ...)`，并对最低 1 页施加 `mprotect(map, page, PROT_NONE)`。栈溢出时立即触发硬件 `SIGSEGV`，绝不静默踩坏堆或相邻映射。
- **混合尺寸纤程栈池安全复用**：`dawn_ctl_carrier_new` 从 `dawn_fiber_pool`（上限 `64` 槽）自顶向下匹配首个 `map_size == total` 的缓存槽并移出复用，避免同域交替使用 `512 MiB` 与 `2 MiB` 载体时出现尺寸错配或缓存失效。
- **ASan/LSan 与 `dawn_fiber_swap` 零改动**：`c->stack_bottom = (const char *)map + page`、`c->stack_size = usable` 精确传入 `__sanitizer_start_switch_fiber`，`dawn_fiber_swap` 16 指令路径与 `scripts/ctl-live-contract/mutate.py` 全部 6 处变异锚点保持逐字不变。
- **拒绝文案诚实反映实际预订大小**：`mmap` 或 `pthread_create` 失败时按 `usable >> 20` 格式化提示 `": each live continuation reserves %zu MiB of address space (is \`ulimit -v\` set?)"`，在通用 `512 MiB` 路径下与 `ctl-live-contract` 期望文本逐字节一致，在 `2 MiB` 或自定义覆盖下报告真实 MiB 值。

## 三、实测数据

本机 Linux `x86_64`（`cc -O2`）对同一份 2,000 并发存活 `std/net` 纤程程序（全部 2,000 个纤程先 `sleep_ms(120)` 同时驻留，主纤程在 `sleep_ms(30)` 时读取 `/proc/self/status` 的 `VmPeak`/`VmSize`/`VmRSS`，随后全部 `fiber_join` 汇合）进行旧/新运行时配对实测：

| 场景 | `ulimit -v` | `DAWN_CTL_STACK_MB` | `VmSize` / `VmPeak` | `VmRSS` | 结果 |
| --- | ---: | --- | ---: | ---: | --- |
| 旧运行时（统一 `512 MiB`） | `10,485,760 KiB` (`10 GiB`) | 未设置 | `mmap` 拒绝 | N/A | **失败 (`exit 1`)**，提示单续延预订 `512 MiB` |
| 旧运行时（统一 `512 MiB`） | 无限制 | 未设置 | `1,050,750,392 KiB` (`1,002.07 GiB`) | `23,352 KiB` (`22.80 MiB`) | `OK fibers=2000` |
| 新运行时（自动 `2 MiB` 反应堆级） | `10,485,760 KiB` (`10 GiB`) | 未设置 | `5,748,152 KiB` (`5.48 GiB`，**缩小 `182.8x`**) | `23,356 KiB` (`22.81 MiB`) | **`OK fibers=2000`** |
| 新运行时（显式覆盖 `1 MiB`） | `10,485,760 KiB` (`10 GiB`) | `1` | `3,699,128 KiB` (`3.53 GiB`) | `23,348 KiB` (`22.80 MiB`) | **`OK fibers=2000`** |
| 新运行时（显式覆盖 `4 MiB`） | `12,582,912 KiB` (`12 GiB`) | `4` | `9,846,200 KiB` (`9.39 GiB`) | `23,352 KiB` (`22.80 MiB`) | **`OK fibers=2000`** |
| 新运行时（6 组非法/越界值回退） | `10,485,760 KiB` (`10 GiB`) | `""`/`0`/`513`/`-5`/`abc`/`2mb` | 全部精确 `5,748,152 KiB` (`5.48 GiB`) | `23,304` 至 `23,356 KiB` | **6/6 回退默认 `2 MiB` 并通过** |

额外正负控与回归实证：

- **通用 `ctl` 深递归零退化**：`scripts/spike-native/ctl_deep_stack.dawn`（8,000,000 层非尾递归）在未设环境变量时保持 `512 MiB`，`main stack 536752` / `carrier 536752` 全通。
- **非反应堆 `ctl` 显式缩容与诚实拒绝**：`scripts/ctl-live-contract/refuse.dawn` 在 `ulimit -v 4000000` 下设置 `DAWN_CTL_STACK_MB=2` 可顺利跑过（`holding 8` / `sum 16`）；在 `ulimit -v 2097152` 下设置 `DAWN_CTL_STACK_MB=64` 以 `exit 1` 拒绝并精确报告 `each live continuation reserves 64 MiB of address space`。
- **保护页硬拦截栈溢出**：在 `2 MiB` 反应堆纤程中运行 `down(500000)` 立即触发 `PROT_NONE` 保护页硬件 `SIGSEGV`（`exit 139`），绝不静默踩坏堆。
- **`ctl-live-contract` 全绿**：7/7 基线断言（含 `refusal_by_name` 与 ASan/LSan `no_leaks`）与 6/6 变异体全部通过。

## 四、不做的（理由）

1. **不把全局无反应堆 `ctl` 默认栈直接砍到 `2 MiB`**：在通用尾调用与自尾递归降级落地前，`dawnc`（经 `io.with_exit_real` 跑在 `ctl` 载体上）编译 15,000 层嵌套源（`native-cli-diff.sh` 第 11 路，实耗 `195 MiB`）与 `ctl_deep_stack.dawn`（800 万层递归）必须使用 `512 MiB` 虚拟槽。
2. **不新增 `std/net` 或 `std/io` 显式栈大小 API 参数**：反应堆纤程场景可由域内活跃网络句柄状态 `O(1)` 精确判定，特殊负载已有 `DAWN_CTL_STACK_MB` 覆盖；避免在 `v0.108.0` 冻结前扩大标准库公开签名面。
3. **不改变主线程 `DAWN_STACK_BYTES`（`512 MiB`）与 JVM `-Xss512m`**：主线程每进程仅 1 个栈，按需分页零 RSS 税，且承担编译期与非 `ctl` 深递归统一契约。
4. **不在 `runtime/c/dawn_rt.c` 外部或 `DAWN_RT_GPU_BEGIN..END` 区域做任何修改**：保持 GPU 层 2 账本摘要零漂移，零跨目录耦合。
