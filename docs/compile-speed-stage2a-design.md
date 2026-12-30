# 编译提速 Stage 2A：`lower` 前 TAST 可达性预剪枝、`dawn test --filter` 与内容哈希/瘦身 C 发射

> 状态：current（2026-12-30）

## 1. 背景与动机

在 Stage 1（96-TU 动态分片、`v1/test` 测试二进制缓存、`[native]` C stub 对象缓存与自适应 `DAWN_CC_JOBS`）落地后，大型纯 Dawn 包（以 417K LOC 的 `packages/llm_gpu` 为代表）的单行修改重构时间已压缩至 33.8s，但仍存在两类根因瓶颈：

1. **Stage 2A-1 解决的前端后半段冗余**：既有可达性分析 [`ir/reach.dawn`](../selfhost/src/ir/reach.dawn) 位于 Core IR 降级之后，单一入口 `build` 与定向测试必须先把所有模块的全部函数与测试块完整降级并做 RC 分析。
2. **Stage 2A-2 解决的跨 TU 缓存雪崩与 C 体积膨胀**：共享头 `dawn_prog.h` 集中堆放了全程序 `extern dawn_dict`、`dawn_const_<seq>`、`dawn_capsh_<seq>`、`DAWN_EXTERN` 声明以及 `pvec`/`hamt`/`simd` 内联体（`packages/llm_gpu` 高达 167.8 KB），且 `const_builder` 将内部临时变量计数器 `tmp` 写回外层状态。任意模块新增一个结构化 `const`、字典、捕获形状或 `extern c` 就会改动 `dawn_prog.h` 与全局序号，令全部 96 个 TU 的 `.o` 缓存一次性失效（0% 命中，回退至 ~159s 全量 `-O2` 重编）；同时内联重复的字符串字面量、逐元素 `dawn_array_push_own` 列表构造、多行小 ADT 赋值与纯 RC 冗余大括号使生成的 C 代码膨胀超过 320 万行。

## 2. 设计方案

### 2.1 `ir/reach_tast.dawn`：降级前 TAST 保守超集预剪枝

在 `c/cdriver.dawn` 的 `specialize_program` 之后、`lower.lower_module_selected` 之前，新增 TAST 级可达性遍历模块 [`selfhost/src/ir/reach_tast.dawn`](../selfhost/src/ir/reach_tast.dawn)：

- 三种根模式 `ReachMode`：
  - `RootEntry(owner, name)`：用于 `build` / `emitc` / `run`，仅从入口模块的 `main` 出发。
  - `RootTests(targets)`：用于 `test`（含 `--filter` 与 `--stdlib`），仅从筛选后的 `(module_class, orig_test_idx)` 出发。
  - `RootAll`：O(1) 旁路全部保留；当 `DAWN_CORE_LINT=1`（`lint.enabled()`）时强制切换为 `RootAll`，保证 Core lint 与 `fn-pairing` 覆盖范围不缩水。
- 严格作为既有 Core `ir/reach.dawn` 的**保守超集**，完整覆盖降级与发射期间所有隐式依赖边：
  1. 见证边（`WitRef`）：`WConcrete` / `WApply` / `WForward` 按 `core.subject_key` 标记 `impl` 方法，标记 trait 默认体，并递归遍历 `types.supertrait_closure` 与经关联类型规约后的 `witness_goals`。
  2. 语法糖与结构关系边：`XIndex`（含 `Map[K, V]` -> `std/hamt.index` 及键的 `Eq`/`Hash`/`Show`）、`XBinary`（含 `wit == None` 时的结构 `eq_at` / `cmp_at` 递归进入记录/ADT/元组字段类型）、`TSFor`（`Iter` 见证）、`TSPInterp`（`Show` / `Display` 见证与 `Float -> std/fmt.dtoa`）。
  3. 内建、断言与模式边：`XCallBuiltin` 与 `XFnValue(is_builtin = true)` 复用 `lower.parser_impl` / `lower.hamt_fn`；`TSAssert` 比较渲染追踪 `Float -> std/fmt.dtoa` 与 `Char -> std/pvec`；`XConstRef` / `XComptime` 按 `folded_may_hold_list` 触发 `reach.list_roots()`；`BytesView` 类型或字节模式触发 `std/view.{at, drop, slice, starts_with}` 与 `impl Len[BytesView]`。
  4. `XExtern` 后端一致边：与 [`ir/externs.dawn`](../selfhost/src/ir/externs.dawn) 严格对齐，native 模式只走 `args` 不走 `fallback`，非 native 模式同时走 `fallback`。
- 既有 Core `ir/reach.dawn` 完整保留作为第二阶段精确求精，继续产出 `TableUse`、`RtUnits`、`dict_owners` 与最终发射裁剪集合。

### 2.2 原始测试索引对齐（`orig_idx`）

`lower.lower_module_selected` 按 `Option[Set[Int]]` 过滤 `tm.fns` 与 `tm.tests`（空模块直接返回空 `LMod`，跳过 `DenseTab` 分配），并返回实际降级的测试块在 `tm.tests` 中的原始索引列表 `kept_test_idxs`。`cdriver.named_tests_at` 按 `kept_test_idxs` 精确命名为 `dawn$test$<orig_idx>` 并在数量不一致时 fail-closed panic，保证跳过前序测试后生成符号与 `runner_tests` 严格一致。

### 2.3 `dawn test --filter <pattern>` 与 `v1/test` 缓存隔离

Native（[`selfhost/src/nmain.dawn`](../selfhost/src/nmain.dawn)）与 JVM（[`selfhost/src/main.dawn`](../selfhost/src/main.dawn)）双驱动同步支持：

- 参数形态：`--filter <pattern>` 与 `--filter=<pattern>`，可重复传入，多个模式取并集（任意模式为完整展示标签子串即命中）。缺参或空串报错退出码 2。
- 标签稳定：`bearing` 在过滤前统计，展示标签与无 `--filter` 时完全一致。
- 零命中 fail-closed：指定了 `--filter` 但匹配数为 0 时输出明确错误并以退出码 2 结束，不产生假绿。
- 零 `Emit-Change`：未传 `--filter` 时行为、输出文本与退出码逐字节不变。
- 缓存隔离：[`selfhost/src/driver/cli_cache.dawn`](../selfhost/src/driver/cli_cache.dawn) 的 `test_dir_key` 与 `test_file_slot_key` 将去重排序后的规范化 `filters` 编入 SHA-256 键，`probe_native_test` 与 `store_clean_test` 全路径透传，不同过滤子集互不污染，同集合不同顺序/重复参数共享命中。

### 2.4 Stage 2A-2：内容哈希常量/形状、`< 1 KB` 共享头、`tu_globals.c` 与三刀瘦身 C 发射

在 Stage 2A-1 之上，对 [`selfhost/src/c/emitc.dawn`](../selfhost/src/c/emitc.dawn)、[`selfhost/src/c/rtti.dawn`](../selfhost/src/c/rtti.dawn) 与 [`runtime/c/dawn_rt.h`](../runtime/c/dawn_rt.h) / [`runtime/c/dawn_rt.c`](../runtime/c/dawn_rt.c) 实施四项零语义变更改造：

1. **内容哈希常量与闭包捕获形状 + `const_builder` 状态隔离**：
   - `const_builder` 使用独立子状态（`tmp = 0`、`in_const_builder = true`），绝不把内部 `tmp` 写回外层函数状态；符号由 `specialize.canonical_const_value(v) ++ "|" ++ c_type(ty)` 的 SHA-256 前 24 位十六进制命名为 `dawn_const_<hex24>`，辅以 `cmap` fail-closed 碰撞校验并按符号排序发射。
   - `rtti.closure_cap_shapes` 移除全局单调序号 `cap_shape_seq`，改为对捕获类型的 `ty_nominal_sig` 与 `ty_layout_sig` 规范串取 SHA-256 前 24 位十六进制命名为 `dawn_capsh_<hex24>`，跨模块去重、碰撞 fail-closed 并排序发射。
2. **`< 1 KB` 极简 `dawn_prog.h` + 独立 `tu_globals.c`（`tu00.c`）+ 按 TU 最小头文件**：
   - `dawn_prog.h` 仅保留 `#include "dawn_rt.h"`、`#include <math.h>` 以及至多 5 条跨 TU 慢路径 `extern` 原型（`dawn_str_concat_n`、`dawn_pvec_trie_slot_slow`、`dawn_pvec_cursor_oob`、`dawn_hamt_slot_str`、`dawn_hamt_slot_int`），总大小压缩至 **394 字节**（`< 1 KB`），对业务代码修改完全不变。
   - 多 TU 程序（`nfn_units > 1`）将全程序 Unicode 表、排序后的 `dawn_dict`、排序后的 `dawn_capsh_*`、排序后的 `dawn_const_*` 以及上述慢路径单一非 `static` 定义集中放入专用 `tu00.c`（零用户/标准库函数体）；业务函数分布于 `tu01.c .. tuNN.c`；单 TU 小程序保持 1 个 TU，不增加额外 `cc` 进程。
   - 每个业务 TU 仅在自身 `tu_marker` 之后按需声明实际引用的 `extern` FFI 签名、`extern dawn_dict`、`extern const dawn_shape`、`void* dawn_const_*`、跨 TU 函数原型（含 `std/pvec` 根符号）、`#include "dawn_rt_simd.h"`、以及带 `#ifndef DAWN_HAVE_{PVEC,HAMT}_FAST` / `#ifndef DAWN_HAVE_SIMD_<SYM>` 守卫的内联快路径，保证分片 TU 编译与整文件未分片 C 编译均零重定义、零警告且 `--map` 行号映射零漂移。
   - 同步按 `-11%` C 体积瘦身幅度微调 `tu_count` 顶部两档阈值（`112 MB -> 100 MB`、`152 MB -> 136 MB`），避免大包瘦身后跌落 64-TU 档导致单 TU 膨胀至 55K 行。
3. **三刀零语义漂移 C 发射瘦身**：
   - **TU 级字符串字面量池**：函数体内空串直接复用 `dawn_str_empty`，非空字符串按单趟 64 位双通道哈希命名为 `dawn_s_<hex16>`（配 `str_canon` 全程序精确碰撞校验）并在每个 TU 顶部去重定义一次；跨多 TU 共享的字面量包裹 `#ifndef DAWN_S_<sym>` 守卫兼容单文件未分片编译，单 TU 独占字面量仅占一行。
   - **异常/LSan 安全的批量列表构造**：在 `dawn_rt.h` / `dawn_rt.c` 新增 `dawn_array_from_n(int64_t n, void *const *items)`（并同步重生成 `embed/rtsrc.dawn` 与 `embed/manifest.dawn`）。`CListLit` 空列表直出 `dawn_array_new()`，非空列表严格先走 `emit_alloc_row` 将已求值拥有元素停泊进 `dawn_own` 槽位（保证任意后续元素 `panic` 被 `catch_panic` 捕获时 LSan 零泄漏），再单次调用 `dawn_array_from_n`；`CVList` 常量构造器同步采用该接口。
   - **1..4 字段紧凑 ADT 构造与纯 RC 冗余大括号清理**：在 `dawn_rt.h` 新增 `static inline dawn_adt_new1..4`（内部仍委托 `dawn_adt_new`，保持 `DAWN_RC_CONTRACT` 的 `adt_allocs` 精确计数，复用路径 `dawn_adt_reuse` 保持原样），配紧凑十六进制位掩码；在 `emit_stmt` 用步数封顶（`budget = 16`、严格 O(1)）的 `expr_declares_c_local` 替代粗粒度 `expr_has_block_stmts`，对仅操作 `dawn_own` 槽位的纯 RC 块省去冗余 `{ ... }` 包裹，同时对任何声明普通 C 局部变量的块保留作用域隔离。

## 3. 实测数据与验证

### 3.1 成对 A/B 编译性能实测

环境：AMD Ryzen 7 9700X（8 核 16 线程，独占计时租约 `host-lease.json`，`DAWN_CC_JOBS=6`，GCC 13.3.0，`-O2` 默认档，本机 GPU 0%）。对照基线 A 为 Stage 1（`eb6746638`），候选 B 为 Stage 2A-1（`reach_tast` + `--filter`），输入为同一独立临时副本（源码与缓存完全隔离）。

#### A. 全程序入口裁剪（`emitc` 与 `build -O2`）

| 场景 | Stage 1 (A) | Stage 2A-1 (B) | 变化 |
|---|---:|---:|---:|
| `selfhost/src/nmain.dawn` `emitc` 行数 / 大小 | 759,510 行（38.38 MB） | 742,959 行（37.60 MB） | -16,551 行（-2.2%） |
| `packages/llm_gpu` `emitc` 行数 / 大小 | 3,477,502 行（183.03 MB） | 3,210,393 行（168.91 MB） | -267,109 行（-7.7%） |
| `packages/llm_gpu` `build -O2` 冷编译 | 150.59s（`pre_cc` 25.36s / `cc` 124.12s） | 143.99s（`pre_cc` 24.08s / `cc` 118.82s） | -4.4%（-6.60s） |
| `packages/llm_gpu` `build -O2` 注释单行改动 | 26.28s（`pre_cc` 25.17s） | 25.20s（`pre_cc` 24.07s） | -4.1%（-1.08s） |

#### B. 大型包定向测试（`packages/llm_gpu test -O2`：Stage 1 全量 939 测 vs Stage 2A-1 `--filter`）

| 场景 | 冷编译 `-O2`（`cc` 单元数） | 注释单行改动（`.o` 命中，含 `check+lower+rc+emitc+ld+run`） | 暖复跑（`v1/test` 命中并实跑测试） |
|---|---:|---:|---:|
| Stage 1 全量（939 测） | 124.90s（`cc` 89.06s / 102 单元） | 36.68s | 7.18s |
| Stage 2A-1 `--filter simt/pilot_typed_launch`（4 测） | 12.44s（`cc` 3.57s / 7 单元，**10.04x**） | 8.79s（**4.17x**） | 0.33s（**21.8x**） |
| Stage 2A-1 `--filter models/dsv41_serve`（8 测） | 12.61s（`cc` 4.21s / 8 单元，**9.90x**） | 8.41s（**4.36x**） | 0.17s（**42.2x**） |
| Stage 2A-1 `--filter models/qwen4_tp2`（4 测） | 28.53s（`cc` 16.64s / 28 单元，**4.38x**） | 11.69s（**3.14x**） | 0.16s（**44.9x**） |

### 3.2 门禁与正确性验证

- 原生自举固定点 `scripts/native-fixpoint.sh`：`B == C` 逐字节一致，`A == B == C` 清单一致。
- 编译器测试：JVM `test selfhost` 1,544/1,544、原生 `scripts/native-selfhost-tests.sh` 1,179/1,179、双链 `test compiler-plan` 108/108、`--stdlib --filter "std/str"` 17/17。
- 差分与合约：`selfhost-run-diff.sh` 与 `selfhost-prev-diff.sh` 零 `Emit-Change`；`c-map/run.py --dawnc`（7/7 变异体全红）、`ffi-sources-contract`、`bootstrap-guards`、`bootstrap-input-manifest-contract`、`doc-check`（435 篇）、`pub-doc-check`、`method-size-gate`、`anchor-guard`、`gatemap --check` 全绿。

### 3.3 Stage 2A-2 成对 A/B 编译性能实测与门禁

环境：AMD Ryzen 7 9700X（8 核 16 线程，独占计时租约 `host-lease.json`，`DAWN_CC_JOBS=6`，GCC 13.3.0，`-O2` 默认档，本机 GPU 0%）。对照基线 A 为 Stage 2A-1（`f48da7ae6`），候选 B 为 Stage 2A-2，完整原始记录存档于本地 `gx-out/stage2a2-ab-bench.json`。

#### A. 静态产物与共享头尺寸

| 指标 | Stage 2A-1 (A) | Stage 2A-2 (B) | 变化 |
|---|---:|---:|---:|
| `selfhost` `dawn_prog.h` 大小 | 16,732 B | **394 B** | **-97.6%（42.5x 缩小）** |
| `packages/llm_gpu` `dawn_prog.h` 大小 | 167,781 B（163.8 KB） | **394 B** | **-99.8%（425.8x 缩小）** |
| `selfhost` `emitc` 行数 / 大小 | 748,121 行（37.87 MB） | 687,485 行（36.25 MB） | -60,636 行（-8.1%）/ -4.3% |
| `packages/llm_gpu` `emitc` 行数 / 大小 | 3,210,393 行（168.90 MB） | 2,848,952 行（162.85 MB） | -361,441 行（-11.3%）/ -3.6% |
| `dawnc` 原生 ELF 二进制大小 | 20.13 MB | 18.94 MB | -1.19 MB（-5.9%） |

#### B. 冷编译与真实代码单行编辑（`-O2`，`DAWN_CC_JOBS=6`）

| 场景 | Stage 2A-1 (A) | Stage 2A-2 (B) | 变化 |
|---|---:|---:|---:|
| `selfhost` 冷 `build -O2` | 62.78s（`cc` 52.88s / CPU 263.6s） | **50.08s**（`cc` 39.84s / CPU 207.4s） | **-20.2%**（CPU -21.3%） |
| `selfhost` 改 `version.dawn` 字符串 | 17.22s（重编 4/24 TU，命中 83.3%，CPU 29.1s） | 24.27s（重编 **2/25 TU**，命中 **92.0%**，CPU **18.9s**） | 重编 TU 减半，CPU **-35.0%** |
| `packages/llm_gpu` 冷 `build -O2` | 167.44s（`cc` 141.80s / CPU 840.1s / 最慢 TU 14.53s） | **161.04s**（`cc` **129.79s** / CPU **757.8s** / 最慢 TU **11.86s**） | **-3.8%**（`cc` **-8.5%**，最慢 TU **-18.4%**） |
| `packages/llm_gpu` 真实单行新增结构化 `const` + 字符串（`src/main.dawn`） | 158.58s（**0/96 命中 = 0.0%**，CPU 783.9s） | **36.94s**（**94/96 命中 = 97.9%**，仅重编 `tu00` + `main` TU，CPU **8.45s**） | **4.29x 加速（-121.64s，CPU 92.8x 缩减）** |
| `packages/llm_gpu` 真实单行纯字符串编辑（`src/main.dawn`） | 32.10s（95/96 命中 = 99.0%） | 36.60s（95/96 命中 = 99.0%，`pre_cc` +2.7s） | 保持 99.0% `.o` 命中；`pre_cc` 留待 Stage 2B-1 优化 |

#### C. Stage 2A-2 全量门禁与正确性验证

- 原生自举固定点 `scripts/native-fixpoint.sh`：`B == C` 逐字节一致，`A == B == C` 清单一致（`b1:60d5e585028b`）；双 C 编译器固定点 `scripts/dual-cc-fixpoint.sh`（Clang 18 vs GCC 13）4/4 不变式全绿（`emit_C` 逐字节一致）。
- 编译器测试：JVM `test selfhost` 1,552/1,552、原生 `scripts/native-selfhost-tests.sh` 1,187/1,187（含 Java 签名预言机 6,600 查询）、`std/simd` 5/5、`method-size-gate` 最大方法 6,968 B（`c/emitc.emit_units` 从 6,983 B 降至低于 6,968 B）。
- 运行时与发射合约：`c-map/run.py --dawnc`（7/7 变异体全红、零行号漂移）、`rc-contract`（34/34 变异体全红）、`adt-reuse-contract`（9/9 变异体全红、零额外分配）、`frame-contract`（5/5 泄漏变异体全红）、`ffi-sources-contract`、单文件未分片 `selfhost` C 编译（Clang & GCC `-Werror` 零重定义）、以及 `CListLit` 中途 `panic` + `catch_panic` 的 ASan+UBSan+LSan 端到端零泄漏实测全绿。
- 差分与卫生：`native-cli-diff.sh`（`CC=clang`）、`selfhost-run-diff.sh`、`selfhost-prev-diff.sh`（零 `Emit-Change`）、`mutation-anchor-preflight.py`（1,175 项）、`anchor-guard.py`（152 项）、`gen-embed-manifest.py --check`、`check-no-dbg`、`check-no-server-identity` 与 `TILE_PATHS` 零变动（`5c0d2bae0f6b`）全绿。

## 4. 不做的（及理由）

- **不做跨进程 TAST/Core 磁盘序列化**：Stage 2A 先通过零序列化、纯内存 TAST 预剪枝、`--filter` 与内容哈希/瘦身 C 发射消除无关模块的降级、RC、发射与 `.o` 失效；持久化模块级增量类型检查缓存留待独立阶段 Stage 2B-1 交付。
- **不在 JVM 后端接入 TAST 预剪枝**：JVM 侧 `collect_program` 与现有 `selfhost-prev-diff.sh` 逐字节契约绑定，JVM 驱动本阶段仅补齐 `--filter` 语义对等，不改动既有字节码发射。
- **不把 `--filter` 改为正则引擎**：子串并集匹配零新依赖、与模块前缀标签天然正交且双端语义完全一致。
- **不为 `dawn_s_<hex16>` 引入跨 TU 全局共享表**：将字符串池保留在各 TU 内（多 TU 共享仅加 `#ifndef DAWN_S_<sym>` 守卫）可使增删字符串字面量只触碰本 TU，绝不污染 `tu00.c`（`tu_globals.c`）或任何其他 TU 的 `.o` 缓存。
