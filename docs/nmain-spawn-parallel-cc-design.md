# `nmain.dawn` 接入 `effect Spawn` 多核并行 C 单元编译

> 状态：**current**（2026-12-22 随 `v0.108.0` `seq4` 种子落地）。本设计基于 `std/io` 的 `effect Spawn`（[io-spawn-design.md](io-spawn-design.md)）在 `selfhost/src/nmain.dawn` 实现多核并行 C 单元编译。

## 1. 背景与目标

[c-tu-split-design.md](c-tu-split-design.md) 已将原生后端发出的 C 代码切分为多个独立翻译单元，并在外部脚本 `scripts/cc-units.sh` 中完成了脚本侧并行编译。但在 `selfhost/src/nmain.dawn` 内，`dawnc build` / `dawnc run` / `dawnc test` 对缓存未命中的脏 `.c` 单元（以及无缓存原生构建）仍通过 `effect Proc` 逐个串行调用 `cc`，在冷构建或大改头文件时只能吃满单核。

随着 `std/io` 落地独立的 `effect Spawn`（`spawn` / `wait_any` / `wait_child` / `kill_child`）与不透明世代 `Child` 句柄，驱动层终于可以在零外部 shell 脚本依赖的前提下原生并行编译独立 `.c -> .o` 单元。

本设计的四项核心约束：

1. **有界并发与兼容开关**：由环境变量 `DAWN_CC_JOBS` 控制并发上限，默认安全并发度为 `4`（上限钳制为 `64`，空值或非法/非正整数回落默认 `4`）；`DAWN_CC_JOBS=1` 强制走既有串行 `Proc` 路径。仅当缓存构建脏 `.c` 单元数 `>= 2`（或无缓存构建的程序 TU 数 `len(sources) >= 2`）且 `jobs > 1` 时进入并行调度；无缓存单 TU 构建（如无 `dawn.toml` 的单文件目标 `tu00.c` + `dawn_rt.c` + `dawn_build_info.c`）保持原单次 `effect Proc`（`dawn_io_run`）调用路径，完整保留单进程组 `SIGINT`/`SIGTERM` 转发与单次 `cc` 调用契约。
2. **零破坏既有测试与缓存隔离**：既有 `cc_build_with` / `cc_build_packages` / `cc_build_packages_cached` 保持原有 `!Fs !Proc !Exit !Console !io` 签名与 `jobs = 1` 串行行为，不触动现有 `procmem` 表驱动单测；`DAWN_CC_CACHE_DIR`、`DAWN_NO_CC_CACHE` 与内容寻址缓存键格式保持 100% 不变。
3. **确定性诊断顺序与零僵尸收敛**：每个子进程将 `stdin` 重定向为 `Null`，将 `stdout`/`stderr` 重定向到各自独立暂存文件（`work/cc-<idx>.out` / `work/cc-<idx>.err`），避免并发输出交错。任意单元编译失败时立即停止派生后续单元，安全回收所有已派生子进程；若发生 `spawn` 失败或 `wait_any` 异常，立即对全部存活子进程执行 `kill_child` 后逐一 `wait_child` 回收，并清理未完成的缓存临时 `.o` 文件。全部子进程回收完毕后，按确定性单元顺序（`0 .. N-1`）统一刷新捕获的输出与诊断，并以首条失败单元返回非零退出码 `2`。
4. **产物等价性**：所有并行编译的 `.o` 文件按 `cdriver.split_bytes` 原始顺序送入最终链接命令；同一输入下缓存键集合与链接产物 ELF 与串行模式逐字节一致。

## 2. 架构与接口改动（仅限 `selfhost/src/nmain.dawn`）

改动严格收敛于 `selfhost/src/nmain.dawn` 单文件，不触碰 `selfhost/src/check/`、`std/`、`runtime/c/`、`packages/`：

1. **并发解析 (`parse_cc_jobs` / `cc_jobs`)**：读取 `DAWN_CC_JOBS`，按 ASCII 十进制解析正整数并钳制在 `[1, 64]`，缺失或非法值回落默认值 `4`。
2. **共享并行调度器 (`cc_compile_jobs_parallel`)**：
   - 输入待编译的 `List[CcJob]` 与并发上限 `max_jobs`；维护活跃句柄表 `active: List[(Int, Child)]` 与结果映射 `outcomes: Map[Int, CcJobOutcome]`。
   - 外层循环在未进入失败停止态时持续补齐并发窗口至 `min(max_jobs, remaining)`，每次经 `io.wait_any` 回收一个完工子进程。
   - 子进程返回 `Exited(0)` 时，对缓存模式执行原子 `io.rename(tmp_obj, cached)`（若并发竞争导致 rename 失败且目标已存在则复用 `cached`，否则回落本地编译）；返回非零退出码或信号时删除临时 `.o` 并置 `stop_launching = true`，安全排空当前活跃窗口后按单元顺序输出日志与报错。
   - 若 `io.spawn` 或 `io.wait_any` 返回错误，调用 `reap_remaining_children` 先全部发送 `io.kill_child` 再逐一 `io.wait_child` 回收，确保零僵尸进程与零残留临时 `.o`。
3. **缓存路径 (`cc_try_cached_native_jobs`)**：第一遍扫描全量单元区分命中与脏单元（首次未命中时按需暂存头文件与脏 `.c` 源码）；若脏单元数 `>= 2` 且 `jobs > 1` 走 `cc_compile_jobs_parallel`，否则走既有 `cc_compile_unit_miss` 串行路径；最终按 `0 .. len(units)-1` 固定顺序组装对象列表并链接。
4. **无缓存路径 (`cc_build_packages_cached_jobs`)**：对于非 Wasm 且 `jobs > 1` 且程序 TU 数 `len(sources) >= 2` 的无缓存多 TU 构建（如 `DAWN_NO_CC_CACHE=1` 编 `nmain.dawn`），同样将各单元并行编译到 `work/<name>.o` 后再统一链接；`jobs == 1` 或单 TU（`len(sources) < 2`，含单文件 `run`/`build`/`test`）保持原单命令 `effect Proc` 路径，确保单文件信号转发与单次 `cc` 参数合约不受影响。
5. **效应装配 (`cc_build_for`)**：读取 `cc_jobs()` 并在局部安装 `io.with_spawn_real`，不向 `dispatch` / `cmd_*` / `cli_read` 外泄 `!Spawn` 效应。

## 3. 自举验证与冷构建实测

冷构建对比环境：本机 Linux x86_64，在 `scripts/native-source-tree.py` 物化的可移植源码树上先通过全量内联单测，再自举编出并行驱动 `dawnc_parallel`，随后在 `v0.108.0` (`seq4`) 种子上通过双链固定点 `B == C` 与全量单测回归。

### 3.1 正确性、确定性与零僵尸验证

1. **内联单元测试**：`nmain.dawn` 全量内联测试全部通过，包含 5 条新增测试：
   - `DAWN_CC_JOBS` 解析、默认 `4`、非法回落与上限 `64` 钳制；
   - 伪造 `Spawn` 处理器下有界并发（峰值活跃数严格 `<= 2`）、乱序完工但链接参数严格按单元顺序排列、二次构建命中缓存零派生；
   - 乱序双单元失败（单元 1 先退、单元 0 后退）下停止派生后续单元、全部已派生子进程归零回收、诊断严格按单元 0 先于单元 1 输出且跳过链接；
   - `spawn` 返回 `EAGAIN` 错误时立即对已存活子进程执行 `kill_child` + `wait_child`，活跃子进程归零；
   - 无缓存单 TU 原生构建在 `jobs = 4` 下仍保持 `0` 次 `Spawn` 与 `1` 次 `Proc` 单命令调用。
2. **真实多单元构建与测试等价性**：使用 `dawnc_parallel` 分别在 `DAWN_CC_JOBS=1` 与 `DAWN_CC_JOBS=4` 下构建并测试 `site`（6 个 C 单元），两边缓存键集合 6/6 完全一致，产物 ELF 逐字节一致（SHA-256 `5005764ccc4f3b9b2fb30ab432fe95220063855f2e94bc1d18bfdeb16d4efe38`），`site` 测试套件均 291/291 通过；`DAWN_NO_CC_CACHE=1` 无缓存并串构建均通过。
3. **故障注入与零僵尸复核**：通过包装 `CC` 注入错误，使 `tu01.c` 立即以退出码 `1` 报错、而 `tu00.c` 延迟 250 ms 后以退出码 `1` 报错；在 `DAWN_CC_JOBS=4` 下实测返回退出码 `2`，`stderr` 仍严格先输出 `INJECTED_ERROR_TU00` 再输出 `INJECTED_ERROR_TU01` 与 `error: /tmp/fail-cc.sh failed (exit code 1)`，退出后进程表复核残余子进程与 `<defunct>` 僵尸数为 `0`。

### 3.2 冷构建墙钟对比（每轮清空 `.o` 缓存，交替测量 3 轮取中位数）

| 目标（C 单元数） | 优化级 | `DAWN_CC_JOBS=1` 3 轮 (s) | 串行中位数 | `DAWN_CC_JOBS=4` 3 轮 (s) | 并行中位数 | 加速比 | 净省时间 | 产物 ELF 逐字节一致 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `site`（6 单元） | `-O2` | 15.36 / 15.30 / 15.42 | **15.36 s** | 6.64 / 6.65 / 6.63 | **6.64 s** | **2.31x** | 8.72 s | 是（`5005764c...`） |
| `selfhost/src/nmain.dawn`（18 单元） | `-O0` | 27.21 / 27.99 / 28.40 | **27.99 s** | 15.78 / 15.82 / 16.93 | **15.82 s** | **1.77x** | 12.17 s | 是（`adda341a...`） |
| `selfhost/src/nmain.dawn`（18 单元） | `-O2` | 128.42 / 118.62 / 118.38 | **118.62 s** | 48.75 / 48.85 / 48.52 | **48.75 s** | **2.43x** | 69.87 s | 是（`4f87888e...`） |

注：上述墙钟包含前端词法/语法/检查/发射 C（`nmain.dawn` 约 11 至 12 s）与最终链接阶段；在 `nmain.dawn` `-O2` 全量冷构建中，C 编译阶段本身从约 106 s 压缩至约 36 s，且 `j=1` 与 `j=4` 产出的完整编译器 ELF 校验和完全相同（`4f87888e67437ae17e5786832d8a829e176feb890a569bc08e886fa53ae8518a`）。

## 4. 不做的（理由）

1. **不在 `std/io` 新增 `cpu_count` 原语**：当前 `std/io` 不暴露主机核数查询，不在本改动中扩充标准库与 C 运行时以保持改动收敛于 `nmain.dawn`。默认并发度 `4` 兼顾常见 4 核 CI 容器与本地开发机的内存开销，并允许调用方经 `DAWN_CC_JOBS` 显式调优。
2. **不并行化 Wasm 目标编译与第三方 C 包 stub 编译**：Wasm 仅包含固定 2 个极小辅助编译（`dawn_rt_wasi_eh.cc` 与 `dawn_rt_wasi_tag.c`）加 1 次主编译；原生 C 包 stub 数量极少且保持独立诊断顺序更简单。
