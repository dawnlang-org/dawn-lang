# 编译提速 Stage 2A-1：`lower` 前 TAST 级可达性预剪枝与 `dawn test --filter`

> 状态：current（2026-12-30）

## 1. 背景与动机

在 Stage 1（96-TU 动态分片、`v1/test` 测试二进制缓存、`[native]` C stub 对象缓存与自适应 `DAWN_CC_JOBS`）落地后，大型纯 Dawn 包（以 417K LOC 的 `packages/llm_gpu` 为代表）的单行修改重构时间已压缩至 33.8s，但前端后半段（`lower + unalias + infer + rc + emitc`）仍占 25s 以上，原因在于既有可达性分析 [`ir/reach.dawn`](../selfhost/src/ir/reach.dawn) 位于 Core IR 降级之后：

1. 编译单一入口二进制（`dawnc build` / `emitc` / `run`）时，项目内所有模块的所有顶层函数（含与入口无关的其他子系统）都先经历完整的 `lower_module_full`、`unalias`、`infer_modes` 与 `rc_module`，最后才在 `emitc` 阶段丢弃不可达的标准库函数，而不可达的用户函数更会一直被发射进 C 文件。
2. 跑大型包测试时缺乏单测过滤机制，开发者改一行代码也必须把全包数百个测试块连同其全部依赖模块降级、RC 分析并编译进同一个可执行文件。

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

## 4. 不做的（及理由）

- **不做跨进程 TAST/Core 磁盘序列化**：本阶段先通过零序列化、纯内存 TAST 预剪枝与 `--filter` 消除无关模块的降级/RC/发射工作；持久化模块级增量缓存留待后续独立阶段评估。
- **不在 JVM 后端接入 TAST 预剪枝**：JVM 侧 `collect_program` 与现有 `selfhost-prev-diff.sh` 逐字节契约绑定，JVM 驱动本阶段仅补齐 `--filter` 语义对等，不改动既有字节码发射。
- **不把 `--filter` 改为正则引擎**：子串并集匹配零新依赖、与模块前缀标签天然正交且双端语义完全一致。
