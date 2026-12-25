# `dawnc` 原生目标微架构（`--cpu=native`）与 ThinLTO（`--lto=thin`）构建调优设计

> 状态：**current**（已落地；实测数据见 §4）

## 1. 背景与问题

当前原生驱动 `selfhost/src/nmain.dawn` 的 `build` / `run` / `test` 仅暴露 `-O0`、`-O1`、`-O2` 三个优化级别开关（[native-opt-level-design.md](native-opt-level-design.md)），编译行始终面向最宽泛的可移植基线（无 `-march`、无 LTO），并且自多 TU 拆分（[c-tu-split-design.md](c-tu-split-design.md)）落地后，不同模块落在不同 `.c` 翻译单元中：

1. **硬件指令集红利受限于便携基线**：在 x86_64 便携基线下，标准库 `std/pvec` 与 `std/hamt` 的位图计数（`popcount`）退化为约 18 条 SWAR 指令序列而非单条硬件 `popcnt` 指令；`std/simd` 与密集数值内核无法发射宿主 AVX2 / AVX-512 / FMA 指令与本机指令调度。
2. **分 TU 边界阻断跨模块热路径内联**：`dawnc` 自身与高频包（`packages/json`、`packages/web`、`std/pvec`、`std/hamt`）存在数千处跨 TU 的短函数调用；不开 LTO 时 C 编译器无法跨越 `.c` 边界内联 `pvec` / `hamt` 访问器与字符串/字节扫描辅助函数。
3. **既有默认构建与缓存隔离不可破坏**：默认便携 `-O2` 构建（以及 `-O0`/`-O1`/`-O2` 白名单与拒绝 `-O3` 的现有契约）必须保持 100% 逐字节不变；同时本地内容寻址 `.o` 缓存（`<project>/.dawn/cache/cc/v1/`）与预编译运行时归档（[rt-prebuilt-archive-design.md](rt-prebuilt-archive-design.md)）绝不允许将便携 ELF `.o`、`-march=native` `.o` 与 ThinLTO LLVM bitcode `.o` 混用污染。

## 2. CLI 与语义契约

### 2.1 两个正交显式标志

在 `dawnc build` 与 `dawnc run`（位于 `<target>` 之前的编译器选项区；`--` 之后原样透传给目标程序）新增两个正交白名单标志，支持 `--flag=value` 与 `--flag value` 两种拼法，同命令多次出现时后者覆盖前者（与 `-O<n>` 一致）：

| 标志 | 合法取值 | 默认值 | 传给宿主 C 编译器的标志 | 语义与适用范围 |
| :--- | :--- | :--- | :--- | :--- |
| `--cpu` | `portable`、`native` | `portable` | `portable`：无；`native`：`-march=native` | 启用宿主本机微架构指令集与调度，仅限宿主 native 构建 |
| `--lto` | `off`、`thin` | `off` | `off`：无；`thin`：编译与链接均传 `-flto=thin`（探测到 `lld` 时链接阶段自动附加 `-fuse-ld=lld`） | 启用并行 ThinLTO 跨 TU 内联与死代码消除，仅限宿主 native 构建 |

- **默认完全等价**：不传 `--cpu` / `--lto`（或显式传入 `--cpu=portable --lto=off`）时，拼装的 `cc` 命令列、`flags_key` 与产物行为与改动前逐字节一致。
- **不修改既有 `-O0`/`-O1`/`-O2` 白名单与 `usage()` 帮助契约**：`-O3` 等非法级别继续按原诊断退出 2；`scripts/native-cli-contract/help.txt` 保持不变。
- **`dawnc test` / `check` / `emitc` / `fmt` / `doc` / `lsp` 不接收 `--cpu`/`--lto`**：`test` 保持与发布便携基线一致的门禁语义，其余子命令传入时按未知选项退出 2。

### 2.2 Fail-Closed 拒绝矩阵

以下组合在启动任何编译任务之前即报英文错误并退出 2，绝不静默忽略：

1. **非法取值或缺失值**：`--cpu=avx2`、`--cpu=`、`--cpu` 缺值、`--lto=full`、`--lto=`、`--lto` 缺值 -> 明确列出允许取值（`portable, native` 或 `off, thin`）。
2. **交叉目标 / WASI 拒绝**：`--target wasm` 搭配 `--cpu=native` 或 `--lto=thin` -> 拒绝并说明二者仅适用于宿主 native 构建。
3. **`--lto=thin` 搭配 `-O0`**：`-O0` 与 ThinLTO 语义冲突且只增加链接成本 -> 拒绝并提示搭配 `-O1` 或 `-O2`。
4. **编译器不兼容 `--lto=thin`**：
   - `--lto=off` 时编译器选择保持不变（`CC` 非空则用 `CC`，否则 `"cc"`），`--cpu=native` 对 GCC 与 Clang 均原生生效；
   - `--lto=thin` 时，若用户未设 `CC`（或设为空），默认选用 `"clang"`（与 `--target wasm` 默认选用 `"clang"` 同理，因 GCC 不支持 `-flto=thin`）；若用户显式设置了 `CC`（如 `CC=gcc`），通过 `[cc, "--version"]` 探测版本输出，不含 `clang`（区分大小写无关）时 fail-closed 退出 2 并提示改设 `CC=clang` 或取消 `CC`。
   - 链接器自动探测：当 `--lto=thin` 生效时，在链接阶段前以 `[cc, "-fuse-ld=lld", "-Wl,--version"]` 探测 `lld` 可用性；返回 0 则在链接命令（位于 `-o <out>` 之后，不进入 `compile_native_packages` 的 `-c` 标志切片）附加 `-fuse-ld=lld`，否则平滑回退到该 `clang` 的默认链接器（例如系统 `ld` + `LLVMgold.so`）。

## 3. 缓存与预编译归档隔离

在 `selfhost/src/nmain.dawn` 中，`-march=native` 与 `-flto=thin` 直接进入 `native_compile_flags`：

```text
native_compile_flags = [cc, "-std=c11", opt, "-ffp-contract=off", "-fwrapv",
                        "-fexceptions", "-fno-strict-aliasing", "-pthread"]
                       ++ rc ++ cpu_flags ++ lto_flags ++ ["-Wno-parentheses-equality"]
flags_key = sha256(join(native_compile_flags, "\n"))
```

由此自动保证四组完全正交的哈希命名空间，零共享污染：

1. **项目 `.o` 内容寻址缓存（`<project>/.dawn/cache/cc/v1/`）**：`cc_unit_key` 纳入 `cc_fp` 与 `flags_key`，因此 `(portable, off)`、`(native, off)`、`(portable, thin)`、`(native, thin)` 四种模式生成互不冲突的 `.o` 文件键；便携 ELF `.o` 绝不会被 ThinLTO LLVM bitcode `.o` 错用，反之亦然。
2. **预编译运行时归档（`rtarchive.dawn`）**：`rtarchive.resolve_units` 严格校验 `manifest.txt` 中的 `cc_fp` 与 `flags_key`。便携基线预编译的 `libdawn_rt_{core,net,domain,gpu}.a` 在 `--cpu=native` 或 `--lto=thin` 下必然 `flags_key` 不匹配而 fail-closed，自动回退为以相同 `-march=native` / `-flto=thin` 标志编译嵌入式 `dawn_rt*.c`（从而使运行时热函数也能参与宿主指令集优化与 ThinLTO 跨 TU 内联）。
3. **原生 C 依赖包（`compile_native_packages`）**：同样继承包含 `cpu_flags` 与 `lto_flags`（但不含 `-fuse-ld=lld`）的编译标志，保证 FFI 桩与主程序位码及 ABI 一致。

## 4. 实测数据（Balanced 全频 5.2062 GHz，4 模式对比）

- **测试环境与电源档位**：AMD Ryzen 7 9700X（Zen 5，8 物理核 / 16 线程，Balanced 全频单核实测有效主频 `5.2062 GHz`，对应 `4,965.02 cycles/MiB`），编译器 `Ubuntu clang 18.1.3` + `Ubuntu LLD 18.1.3`，Stage-B 原生 `dawnc 0.108.0 (native) b1:4043445af2d3`。
- **公平对比口径**：4 模式统一使用 `CC=clang-18`（隔离 GCC vs Clang 差异，仅检验 `--cpu=native` 与 `--lto=thin` 本身贡献），冷构建强制 `DAWN_NO_CC_CACHE=1 DAWN_NO_PREBUILT_RT=1 DAWN_CC_JOBS=8`；运行时均采用独占租约下 `1w + 5r` 正反交错采样（报告中位数与 IQR），并校验 4 模式产物输出与校验和 100% 逐字节一致。

### 4.1 自举 `dawnc`（16 TU，`selfhost` 编译自身）

| 构建模式 | 冷构建墙钟 / CPU | 构建 Peak RSS | ELF 体积 | `selfhost check`（墙钟 / CPU / IQR / 加速 / RSS） | `selfhost emitc --split`（墙钟 / CPU / IQR / 加速 / RSS） |
| :--- | :---: | ---: | ---: | :--- | :--- |
| 默认 `-O2`（便携基准） | 40.78 s / 218.43 s | 588.2 MiB | 16.12 MiB | 3,072.8 ms / 3,060.0 ms (IQR 222.1, 1.00x, 338.0 MiB) | 7,010.0 ms / 6,980.0 ms (IQR 399.0, 1.00x, 620.4 MiB) |
| `-O2 --cpu=native` | 42.85 s / 235.70 s | 608.6 MiB | 16.17 MiB | 3,066.2 ms / 3,050.0 ms (IQR 145.1, 1.00x, 337.7 MiB) | 7,080.5 ms / 7,060.0 ms (IQR 532.6, 0.99x, 620.3 MiB) |
| `-O2 --lto=thin` | 47.40 - 80.24 s | 1,336.9 MiB | 18.42 MiB | **2,849.5 ms** / 2,840.0 ms (IQR 131.4, **1.08x**, 338.0 MiB) | **6,689.5 ms** / 6,670.0 ms (IQR 394.0, **1.05x**, 599.3 MiB) |
| `-O2 --cpu=native --lto=thin` | 54.65 s / 341.35 s | 1,369.2 MiB | 18.54 MiB | **2,902.0 ms** / 2,880.0 ms (IQR 165.8, **1.06x**, 338.1 MiB) | **6,745.9 ms** / 6,720.0 ms (IQR 285.8, **1.04x**, 621.9 MiB) |

### 4.2 核心包应用（`packages/json` 60 KiB 解析/渲染 + `packages/web` 72 路由派发与查询解析）

| 构建模式 | 冷构建墙钟 / Peak RSS | ELF 体积 | `json` 解析 60 KiB（`MiB/s` / `cpb`） | `json` 渲染 60 KiB（`MiB/s` / `cpb`） | `web` 72 路由派发（`req/s` / `kcycles/req`） | 运行 RSS |
| :--- | :---: | ---: | :--- | :--- | :--- | ---: |
| 默认 `-O2`（便携基准） | 1.71 s / 123.2 MiB | 406.4 KiB | 214.96 (`1.00x`, 23.10 cpb) | 194.49 (`1.00x`, 25.53 cpb) | 148,736 (`1.00x`, 35.00 kc/req) | 3.8 MiB |
| `-O2 --cpu=native` | 1.74 s / 122.5 MiB | 414.4 KiB | 214.88 (`1.00x`, 23.11 cpb) | 185.67 (`0.95x`, 26.74 cpb) | 147,030 (`0.99x`, 35.41 kc/req) | 3.9 MiB |
| `-O2 --lto=thin` | 2.22 s / 130.9 MiB | **327.7 KiB** (`-19.4%`) | **328.51** (**1.53x**, 15.11 cpb) | **244.03** (**1.25x**, 20.35 cpb) | **242,237** (**1.63x**, 21.49 kc/req) | 3.8 MiB |
| `-O2 --cpu=native --lto=thin` | 2.37 s / 132.6 MiB | **334.2 KiB** (`-17.8%`) | **316.64** (**1.47x**, 15.68 cpb) | **247.96** (**1.27x**, 20.02 cpb) | **250,304** (**1.68x**, 20.80 kc/req) | 3.9 MiB |

结论摘要：
- **跨 TU 短函数密集路径收益显著**：`--lto=thin` 配合 `lld` 在 `packages/web` + `packages/json` 上仅增加 `+0.51 s` 至 `+0.66 s` 冷构建成本，即令二进制体积缩减 `17.8% - 19.4%`、72 路由派发提速 **1.63x - 1.68x**（`250.3k req/s` / `20.80 kcycles/req`）、JSON 解析提速 **1.47x - 1.53x**（`328.5 MiB/s`，达 Python C 扩展 `_json` `360.28 MiB/s` 的 **91.2%**）、JSON 渲染提速 **1.25x - 1.27x**；在 16 TU 的 `dawnc` 自身上同样带来 `check` **1.06x - 1.08x** 与 `emitc --split` **1.04x - 1.05x** 的稳定净收益（`+13.9 s` 构建成本，远低于旧 FullLTO 的 `4x+`）。
- **微架构标志的正交分工**：分支与指针追踪主导的编译器/常规 JSON 路径主要受跨 TU 内联（`--lto=thin`）驱动；在 `std/simd` 向量化与密码/数值计算路径上，`--cpu=native` 则直接解锁宿主 AVX2/AVX-512 与硬件 `popcnt`，两者保持正交可按部署场景独立或叠加开启。

## 5. 不做的（理由）

1. **不开放任意 `--cpu=<arch>`（如 `x86-64-v3`、`znver5`）或 `--ccflags` 透传**：Dawn 原生后端将 C 编译器标志视为 codegen 契约的一部分，白名单只收纳经过端到端验真的两个最小原语（`portable` / `native`）；交叉发布精确架构选型仍可通过显式 `CC` 包装脚本完成，待真正需要多微架构发布矩阵时再按需扩展白名单。
2. **不开放 `--lto=full` 或 GCC `-flto=auto`**：单核全程序 FullLTO 在大程序（如 16 TU 的 `dawnc` 自身）上链接墙钟暴涨数倍且内存占用剧增（[native-inline-design.md](native-inline-design.md) 已测 `-flto` 4 核 `11 -> 48 s`），而 Clang ThinLTO 配合 `lld` 在并行编译与链接墙钟间取得最佳平衡，语义统一清晰。
3. **不把 `--cpu` / `--lto` 写入 `dawn.toml` 或 `dawnc version -m` 构建清单**：微架构与 LTO 属于单次构建部署的宿主策略（同一源码在 CI 编便携包、在生产机编 `native+thin`），不是包源码属性；`version -m` 清单记录源码与依赖身份，改变清单格式需单独协议升级。
4. **不将 `--cpu=native` / `--lto=thin` 引入冷自举固定点链（`native-fixpoint.sh`）**：自举固定点验证 `B == C` 的确定性字节等价（ThinLTO 目标字节随路径变化，见 [c-tu-split-design.md](c-tu-split-design.md)），故自举链与默认 `dawnc build` 始终保持确定性便携基线。
