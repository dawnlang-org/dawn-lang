# 原生 CLI 持久化检查缓存设计（Phase 1）

> 状态：**current**（2026-12-24 落地实现；对应 Phase 2 规划 P2-1，`selfhost/src/driver/cli_cache.dawn` 与 `selfhost/src/nmain.dawn`）

## 一、背景与动机

此前两刀优化已将 `dawnc check` 的冷启动开销压低了一截：`docs/check-cold-start-design.md` 跳过内嵌 `std` 的测试体，`docs/check-std-prune-design.md` 按导入裁剪内嵌 `std` 模块。但在真实项目迭代、提交前全量复验与重复检查场景下，原生 `dawnc check` 依然在每次退出时丢弃全部检查结果，再次调用仍需冷执行完整的词法、语法、`std` 检查、全模块类型检查与 `comptime` 求值。

在大型项目上，这一冷检查成本不可忽视：对 `selfhost`、`packages/llm_gpu`、`packages/web`、`site` 等多模块包，每次重复 `dawn check` 均需重新解析并检查数十至上百个文件以及全部传递 `[deps]` 模块。

Phase 1 的目标非常克制且明确：在不引入任何新 CLI 标志、不改动任何帮助文本与诊断文案（**零 `Emit-Change`**）、且保证 **100% 健全（零假阴性）** 的前提下，为原生 `dawnc check` 落地基于密码学内容哈希的持久化检查缓存（`.dawn/cache/v1/check/`），使无改动项目的二次检查跳过解析、`std` 加载与类型检查全流程，直接命中落盘结果。

## 二、缓存范围与环境变量控制

为避免改动既有命令行解析与 `scripts/selfhost-run-diff.sh` / `scripts/native-cli-contract/` 的帮助文本契约，Phase 1 完全沿用 `docs/native-incremental-cc-design.md` 的环境变量控制模型：

- **`DAWN_NO_CACHE`**：非空时完全关闭 CLI 检查缓存的读取与写入，强制走冷检查路径。
- **`DAWN_CACHE_DIR`**：非空时显式指定缓存根目录，检查条目写入 `<DAWN_CACHE_DIR>/v1/check/`。
- **默认位置**：当 `DAWN_NO_CACHE` 未设或为空，且 `DAWN_CACHE_DIR` 未设或为空时，对归属 `dawn.toml` 项目的目标使用 `<project_root>/.dawn/cache/v1/check/`；对无所属 `dawn.toml` 的孤立单文件不写入宿主 `$HOME` 或随机目录（返回 `None` 跳过缓存），确保隔离测试与单文件脚本不产生意外落盘副作用。

所有 CLI 参数校验（缺少目标、目标不存在、非 `.dawn` 后缀、非法 `--comptime-fuel`）均在读取环境变量之前完成，严格守住 `nmain.dawn` 既有 `cli_read` 契约（拒绝路径零环境变量查询、零子进程派生）。

## 三、缓存键密码学完备性证明（零假阴性）

`dawnc check` 对任意干净通过的目标仅输出一行 `ok` 并返回退出码 `0`。要证明缓存命中等价于冷检查返回干净 `ok`，缓存键必须密码学覆盖影响 `analyze_product` 判定结果的全部输入，不存在任何未覆盖的隐式依赖。

### 3.1 编译器与标准库身份

1. **编译器身份 `compiler_id`**：
   - `nmain.dawn` 读取自身可执行文件 `/proc/self/exe`：若携带构建清单（`binfo.read_manifest`），取 `"manifest:" ++ VERSION ++ ":" ++ sha256(manifest)`；否则直接取 `"exe:" ++ VERSION ++ ":" ++ sha256(exe_bytes)`。
   - 若无法读取 `/proc/self/exe`（非 Linux 或内存文件系统测试且未显式注入身份），`compiler_id` 为 `None`，缓存自动关闭（fail-closed）。
2. **标准库摘要 `std_digest`**：
   - 内嵌 `std`（`cli_std_choice(std_flag) == None`）：`stdsrc.dawn` 已编译进编译器镜像自身，由 `compiler_id` 唯一钉死，键中写入 `"std:embedded"`。
   - 外部目录 `std`（`--std <dir>` 或 `DAWN_STD=<dir>`）：读取并按序哈希规范化路径、`VERSION`（存在性及完整字节）、`modules.txt`（完整字节）以及 `modules.txt` 列出的每一个 `<mod>.dawn` 文件的完整字节；任一文件缺失或不可读即返回 `None`（fail-closed，交回冷路径报出精确 `load_or_die` 诊断）。
3. **命令与选项维度**：
   - 固定写入协议版本 `"dawn-cli-check-cache-v1"`、后端 `"native"`、模式 `"check-product"`、`companions:true` 与精确 `--comptime-fuel` 数值。

### 3.2 项目目录目标（`ProjectDirectory`）的完整封闭输入集

对包含 `src/` 目录的项目目标，我们在**零 `.dawn` 词法/语法解析**的前提下，仅调用 `analyze.project_plan_for_load(ProjectDirectory(target))` 解析清单与遍历源码树，并按以下规则构造输入指纹：

1. **前置 Fail-Closed 门卫**：若 `project_plan_for_load` 返回错误（如缺少 `src/` 或目标本身是外部 `std` 目录）、`plan.source.diags` 非空、`plan.modules.walk_diags` 非空、或 `native_java_problem(plan.source)` 非空，立即跳过缓存，交由标准冷路径输出精确诊断。
2. **根项目清单与源码全集**：
   - 哈希 `plan.source.project` 下的 `dawn.toml` 与 `dawn.lock`（存在性标记 + 长度前缀 + 原始字节）；
   - 将 `plan.modules.project_files`（含全部 `*.dawn` 及 `*.test.dawn` 伴生测试文件）按相对 `source_root` 的路径字典序排序，逐一读取原始字节并按长度前缀喂入 SHA-256。
3. **传递依赖 `[deps]` 全闭包**：
   - 从 `plan.source.pkgs` 出发，递归遍历每个依赖包 `pkg.deps` 的全部传递边，按字典序哈希每条边 `(parent_id, alias, pkg.name, pkg.origin, canon_root)`；
   - 对每个唯一传递依赖根目录 `canon_root`（按字典序去重排序），哈希其外层 `dawn.toml`、`dawn.lock`（存在性 + 原始字节）以及 `analyze.dawn_files_under(pkg.root)` 的全部排序 `.dawn` 文件的相对路径与原始字节。
4. **完备性结论**：
   - Dawn 的 `comptime` 求值器（`selfhost/src/ir/interp.dawn`）严格纯函数且禁止宿主文件系统 I/O；`cmd_check` 仅执行前端加载、类型检查与 `comptime`，不读取 C 源文件。
   - 因此，项目内任一清单、传递依赖边、任意 `.dawn` / `.test.dawn` 文件的增删改名或单字节改动，以及 `std` 目录或编译器自身的任意字节改动，均会改变 SHA-256 缓存键并立即触发缓存未命中。

### 3.3 单文件目标（`SourceFile`）的二次校验记录

孤立 `.dawn` 文件的传递 `use` 闭包无法在不解析的情况下预知（且不能对仓库根目录盲目遍历全目录）。因此对 `SourceFile(file)` 采用两段式记录校验：

- 槽位键为 `sha256(compiler_id || std_digest || fuel || "file" || canon_file_path)`，对应 `<cache_root>/file/<2-hex>/<slot_key>.dchk`；
- 冷检查干净通过后，将本次 `LoadedModule` 列表涉及的根 `dawn.toml`/`dawn.lock`、每个已加载模块及其伴生文件（含不存在伴生文件的缺席断言路径）的规范路径与精确 SHA-256 写入条目，并附整段正文 SHA-256 校验尾；
- 暖命中前必须逐条重新读取磁盘上每个记录文件，核实字节哈希完全一致且原缺席的伴生文件仍不存在，任一项变化即立刻退回冷检查。

## 四、落盘格式、原子写入与 Fail-Closed 回退

目录缓存条目路径为 `<cache_root>/dir/<2-hex>/<key>.dchk`，采用可读、严格定界的纯 ASCII 文本帧：

```text
dawn-check-cache 1
kind dir
key <64-hex>
status ok
digest <64-hex SHA-256 of lines 1..4 including trailing newlines>
```

写入与读取遵守三条硬性工程纪律：

1. **只缓存干净通过**：仅当该目标产出零诊断（`len(diags) == 0`）时写盘；含任何语法、类型或 `comptime` 诊断的目标绝不写入缓存，防止诊断输出漂移。
2. **同目录临时文件 + 原子 `rename`**：先在目标桶目录通过 `io.temp_file(bucket, "chk-")` 创建临时文件，完整写入字节后调用 `io.rename(tmp, final)` 发布；若中途失败则尽力删除 `tmp` 并静默忽略，防并发撕裂与残留垃圾文件。
3. **只读目录与损坏容错（Fail-Closed）**：
   - 读取时若魔数、版本、`kind`、`key`、`status` 或尾部 `digest` 任一项不符（截断、单比特翻转、篡改、空文件），静默判为未命中并执行冷检查，随后覆盖修复。
   - 写盘时若缓存目录只读、权限不足或磁盘不可写，静默跳过写盘，命令仍正常输出 `ok` 并退出 `0`，绝不因缓存故障中断编译检查。

## 五、冷自举隔离与 `A == B == C` 兼容

- `scripts/native_seed/cold.py` 在 `--clearenv` 沙箱内仅调用 `dawnc emitc`（不调用 `cmd_check`），且本实现默认仅写向被检查项目的 `.dawn/cache/v1/check/`，不写入编译器所在树或 `$HOME`。
- 环境变量 `DAWN_NO_CACHE=1` 提供了与 `DAWN_NO_CC_CACHE=1` 同构的显式总开关，可在基准对比、资格演练及只读沙箱中一键绕过缓存。
- 本改动未新增任何 CLI 标志、未修改任何帮助文案或诊断文本，与上一版本之间保持 **零 `Emit-Change`**。

## 六、配对 A/B 实测与 Roofline 分析

### 6.1 测试环境与硬件天花板

- **测试平台**：AMD Ryzen 7 9700X（Zen 5，8C/16T，单核加速 5.55 GHz，L1d 48 KiB/核，L2 1 MiB/核，L3 32 MiB，支持 AVX-512 / SHA-NI / VAES）。
- **测试二进制**：本分支自举产出的 `dawnc 0.108.0 (native) b1:14bfacee0bb0`（静态链接 ELF 体积 `16.41 MiB`）。
- **同机硬件天花板（实测屋顶）**：
  - OpenSSL SHA-NI 单核 SHA-256 吞吐：`2,510.9 MiB/s`（`2.11 cpb @ 5.55 GHz`）；
  - 同文件集裸 C/OpenSSL 读取并计算 SHA-256 基线时间：`selfhost` `4.90 ms`、`packages/llm_gpu` `2.04 ms`、`packages/web` `0.78 ms`、`site` `0.63 ms`。
- **采样方法**：每个工作负载使用同一 `dawnc` 二进制按配对方式执行 `DAWN_NO_CACHE=1`（3 次取中位数）、空缓存冷检查含落盘（3 次取中位数）、暖缓存命中（5 次取中位数），记录墙钟、`user`/`sys` CPU 时间、单核利用率 `(user+sys)/wall` 与 Peak RSS。注：`selfhost` 自身 `dawn.toml` 含 `[java-deps]`，按 `scripts/native-fixpoint.sh` 规范以去 `[java-deps]` 清单检查纯原生入口 `selfhost/src/nmain.dawn`（覆盖编译器全部 151 个原生模块及传递依赖）。

### 6.2 四组真实工作负载配对 A/B 实测

| 工作负载 | 源码规模（文件 / MiB） | `DAWN_NO_CACHE=1` 墙钟 / RSS | 冷检查落盘墙钟（额外开销）/ RSS | 暖命中墙钟 / RSS | 加速比（vs 无缓存 / vs 冷检查） | 暖命中核利用率 (`user/sys`) | 裸 C/OpenSSL 读哈希基线 | 相对基线效率 (%) | 主瓶颈判定 |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `selfhost` (`nmain.dawn`) | 151 / `8.09 MiB` | `2,744.0 ms` / `425.0 MiB` | `2,808.2 ms` (`+2.3%`) / `425.6 MiB` | **`58.9 ms`** / **`34.8 MiB`** | **`46.6x`** / `47.6x` | `84.8%` (`60%/40%`) | `4.90 ms` | `8.3%` | 标量 Dawn SHA-256（缺 SHA-NI）+ 整 ELF 读取 |
| `packages/llm_gpu` | 86 / `3.04 MiB` | `2,209.3 ms` / `371.5 MiB` | `2,401.9 ms` (`+8.7%`) / `372.2 MiB` | **`45.2 ms`** / **`34.8 MiB`** | **`48.9x`** / `53.1x` | `66.3%` (`67%/33%`) | `2.04 ms` | `4.5%` | 整 ELF 读取（`16.41 MiB`）+ 标量 SHA-256 |
| `packages/web` | 38 / `1.15 MiB` | `467.3 ms` / `101.7 MiB` | `526.3 ms` (`+12.6%`) / `101.9 MiB` | **`26.5 ms`** / **`34.8 MiB`** | **`17.6x`** / `19.9x` | `37.7%` (`0%/100%`) | `0.78 ms` | `2.9%` | 固定进程启动 + 整 ELF 读取（`16.41 MiB`） |
| `site` | 40 / `0.78 MiB` | `401.0 ms` / `89.6 MiB` | `428.3 ms` (`+6.8%`) / `89.9 MiB` | **`29.8 ms`** / **`34.8 MiB`** | **`13.5x`** / `14.4x` | `33.6%` (`0%/100%`) | `0.63 ms` | `2.1%` | 固定进程启动 + 整 ELF 读取（`16.41 MiB`） |

### 6.3 Roofline 瓶颈诊断与后续优化空间

1. **端到端收益**：暖缓存将四组真实项目的重复 `dawn check` 墙钟从 `401 - 2,744 ms` 压至 **`26.5 - 58.9 ms`**（提速 **`13.5x - 48.9x`**），峰值常驻内存从 `89.6 - 425.0 MiB` 骤降至恒定 **`34.8 MiB`**（`selfhost` 降低 `12.2x`，`llm_gpu` 降低 `10.7x`）；冷检查落盘开销控制在 `+2.3% - +12.6%`。
2. **第一性原理剩余瓶颈**：四组暖命中均呈现一致的 `34.8 MiB` RSS 与约 `20 ms` 固定底噪。根因是 `native_compiler_identity()` 经 `io.read_bytes("/proc/self/exe")` 整份读入 `16.41 MiB` 静态 ELF 以提取 `.dawn.buildinfo` 节（占去小项目 60% 以上暖耗时），大项目则叠加纯标量 Dawn SHA-256（约 `137 MiB/s` 有效扫描速率，为 OpenSSL SHA-NI 硬件屋顶的 `5.5%`）。后续只需在 `c/binfo` 改用 `io.read_range` 仅读取 ELF 节头表与 `.dawn.buildinfo` 节，或配合 RFC P2-5 移除 1.52 MB 内嵌源码瘦身二进制，即可进一步将小项目暖命中压至 `< 10 ms` 与 `< 10 MiB` RSS。

## 七、验证与负控矩阵

1. **白盒单元测试**（`selfhost/src/driver/cli_cache.dawn` 内联 `test` 块，双端 JVM + Native 执行）：
   - 缓存根目录决策（`DAWN_NO_CACHE=1`、`DAWN_CACHE_DIR`、项目 `dawn.toml`、无项目孤立文件）；
   - 项目目录与外部 `--std` 摘要确定性及 1 字节敏感度；
   - 目录条目与单文件条目编码、完整校验往返、截断/单字节篡改/版本错配 fail-closed 拒绝；
   - 只读或不可写目录静默降级不抛错。
2. **端到端真实二进制正负控测试**（使用本分支自举产出的 `dawnc`）：
   - 冷检查落盘 -> 二次暖检查直接命中且输出完全一致（`ok\n` / exit `0`）；
   - 修改任意下游/依赖模块 1 字节（包括改为非法类型）-> 立即失效并报精确诊断；
   - 修改外部 `--std` 目录下某文件 1 字节 -> 立即失效；
   - 截断与篡改 `.dchk` 缓存文件 -> fail-closed 静默回退冷检查并正常通过；
   - `chmod 555` 只读缓存目录 -> 不报错、正常返回 `ok`；
   - `DAWN_NO_CACHE=1` -> 彻底绕过读写，不创建任何缓存条目。

## 八、不做的（理由）

1. **不在 Phase 1 持久化 `ModExports` / `TypedMod` / `Core IR` 模块级快照**：
   - 将完整类型环境与 `Core IR` 序列化落盘需要独立二进制编解码器与跨阶段结构稳定性约束（RFC P2-1 后续迭代）。Phase 1 先以极低复杂度、零后端耦合的方式把「无改动项目重复 `dawn check`」压至纯 I/O + SHA-256 速度，并先行固化缓存目录布局、原子写盘、fail-closed 校验与冷隔离契约。
2. **不在 Phase 1 新增 `--no-cache` CLI 标志**：
   - 新增 CLI 标志会改动 `help.txt` 并触发 `selfhost-run-diff.sh` / `native-cli-contract` 差分；Phase 1 沿用 `DAWN_NO_CC_CACHE` / `DAWN_CC_CACHE_DIR` 先例，以 `DAWN_NO_CACHE` / `DAWN_CACHE_DIR` 实现零文案变更交付。
3. **不缓存含诊断的失败检查结果**：
   - 诊断输出携带调用方拼写的相对路径（`LocDiag.path`）且易受终端/路径拼写影响；失败路径本身处于开发者高频迭代中，始终走冷路径可保证 100% 诊断精确性。
4. **不在无 `dawn.toml` 且未设 `DAWN_CACHE_DIR` 时写向 `$HOME`**：
   - 避免在隔离测试、容器和临时脚本运行中污染用户主目录或引入隐式 `$HOME` 环境依赖（与 `nmain.dawn` `cc_cache_dir` 裁决一致）。

## 九、Phase 2 扩展：测试二进制缓存（`v1/test`）、原生 C 桩 `.o` 缓存与自适应并发

### 9.1 `v1/test` 已编译测试可执行文件缓存

- **只缓存编译产物，绝不缓存测试结果**：`dawnc test`（非 `--stdlib`）在解析前探测 `v1/test`（`DAWN_CACHE_DIR/v1/test`、`DAWN_CC_CACHE_DIR/test-v1` 或 `<project>/.dawn/cache/v1/test`），键控与 `v1/build` 隔离（独立 schema `dawn-cli-test-dir-v1` / `dawn-cli-test-file-v1`，强制 `inline_rc = false`），完整覆盖编译器身份、`std` 指纹、comptime fuel、C 工具链/优化级别/标志、全部源码与伴生 `*.test.dawn`（含单文件模式下缺失伴生测试文件的负记录）、传递依赖树、`[native]` C 源码/头文件与 URL 包完整性。
- 命中后经原子复制与 SHA-256 校验恢复测试 ELF 到临时目录并**完整执行真实测试二进制**，保留真实退出码与标准输出。任何源码/头文件/伴生文件变更或缓存篡改一律 fail-closed 回退冷编译。

### 9.2 `[native]` C 桩内容寻址 `.o` 缓存

- `compile_native_packages_cached` 将包内 `[native]` C 桩（如 `nccl_stub.c`、`cudax_stub.c`、`sqlite` 桩）纳入 `cc/v1` 内容寻址 `.o` 缓存。键控覆盖编译器指纹、编译标志、运行时/FFI 头文件摘要、包名、源路径与 `pkg/src/` 下全部非 `.dawn` 文件（所有 `.c`/`.h` 及同目录辅助头/源）的内容摘要；仅修改 `.dawn` 源码不会误使 C 桩 `.o` 失效，且全命中时跳过 `stage_native_headers` 与 `nativeplan.stage` 临时写盘。

### 9.3 自适应默认 `DAWN_CC_JOBS`

- 未显式设置 `DAWN_CC_JOBS`（或值非法）时，在 Linux 上读取 `/sys/devices/system/cpu/online` 并将默认并发设为 `min(online_cpus, 8)`（4 核 CI 仍保持 `4`，8C/16T 开发机自动提升至 `8`，非 Linux 或不可读时回退 `4`）。显式设置 `DAWN_CC_JOBS`（如 Playground 沙箱的 `DAWN_CC_JOBS=1`）始终优先且不触碰 `/sys`。

### 9.4 实测收益（Ryzen 7 9700X，GCC 13.3.0 `-O2`）

- `dawnc test packages/llm_gpu`（929 项测试）：
  - 冷测试：`165.30 s` -> **`111.90 s` (`-32.3%`, `1.48x`)**；
  - 零改动重跑：`35.31 s` -> **`7.10 s` (`-79.9%`, `4.97x`)**（`0` 次 `cc`、`0` 次 `ld`，纯恢复与真实运行 929 项测试）；
  - 改 1 行（`simt/emit_ptx.dawn`）：`59.25 s` -> **`40.11 s` (`-32.3%`, `1.48x`)**，其中 `cc` 由 `24.31 s`（3 单元）压至 **`4.18 s`**（仅 1 个脏 TU，C 桩 100% 命中）。
- `dawnc test selfhost` 原生图（1,173 项测试）：
  - 冷测试：`90.73 s` -> **`54.77 s` (`-39.6%`, `1.66x`)**；
  - 零改动重跑：`36.59 s` -> **`18.68 s` (`-49.0%`, `1.96x`)**（纯真实测试执行）。

### 9.5 不做的（理由）

- **不缓存测试通过/失败结果**：测试可能依赖工作目录、环境变量、时钟或外部服务状态，跳过执行会引入假绿；缓存编译后二进制已消除 `80%` 重复测试墙钟。
- **不为无 `dawn.toml` 独立单文件引入 `$HOME` 缓存**：`nmain.dawn` 已支持通过 `rt_prebuilt_dir()` 复用发行版 `lib/dawn/libdawn_rt_core.a`（以及显式 `DAWN_CACHE_DIR`/`DAWN_CC_CACHE_DIR`）；未设环境变量时继续禁止写 `$HOME`，守住 `native-install-contract.py` 的无副作用边界。
