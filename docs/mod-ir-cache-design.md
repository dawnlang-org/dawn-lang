# 模块级持久化 Core IR 与预发射缓存设计（`v2/mod-ir`）

> 状态：current

## 1. 背景与目标

Stage 2B-1（[mod-check-cache-design.md](mod-check-cache-design.md)）把单文件改动后的类型检查压缩到了单模块级别，Stage 2A-1（[compile-speed-stage2a-design.md](compile-speed-stage2a-design.md)）与 Stage 2A-2 完成了 TAST 可达性预剪枝与极简 `dawn_prog.h` + TU 稳定分片；但在 `packages/llm_gpu`（约 420K LOC）与 `selfhost` 上改一行后重新执行 `build -O2`，原生后端仍要对全部未改模块重新执行 `.dmc` Body 反序列化、`lower`、`unalias`、`elim_self_tail_calls`、全程序 `infer` / `quiet` 迭代、`rc` 插入与 C 函数体文本发射。

Stage 2B-2 落地第二层模块级持久化缓存 `v2/mod-ir`，在不改变语言语义、不新增 CLI 标志、保持 `B_cold == B_warm` 且 `A == B == C` 逐字节一致的前提下，将未改模块的后端工作压缩到轻量摘要读取与预发射片段拼装：

1. **双段 `.dmi`（`DMI2`）**：每个模块（以及跨模块 `$ct$` 特化独立单元）按程序无关的内容键缓存两段式 Core IR。Header 段保存函数级可达摘要、`BorrowFnSummary`、`QuietFnSummary`、C 签名/shape/快路径元数据与字典槽定义；Body 段保存 `unalias + elim_self_tail_calls` 后的 `CModule`、合并常量表与 `comptime` 块结果。两段各自带独立 SHA-256，命中 `.dme` 时完全不反序列化 `.dmi` Body 与 `.dmc` Body。
2. **摘要级全程序不动点**：`infer.solve_borrow_summaries` 与 `quiet.solve_quiet_summaries` 直接在活跃函数的 `DmiHeader` 摘要上求解借用模式 `modes` 与无清理帧集合 `qset`，无需加载任何未改模块的 `CModule` 或 `TModule`。
3. **模块级预发射片段 `.dme`（`DME2`）**：在活跃函数集合、被调方借用模式、调用点 C shape、`quiet` 标志、快路径配置指纹与引用 ADT 布局均未变化时，直接复用该模块预发射的 `EmittedBody` 列表与局部常量/字符串/捕获结构定义，由 `emitc.assemble_from_dme` 完成 Stage 2A-2 同款 TU 分片拼装。
4. **跨模块 `$ct$` 特化隔离**：来自 `specialize.collect_program_specs` 的跨模块特化函数拆分为独立缓存单元 `spec_uid(owner, spec_name)`，内部提升闭包重命名为 `lambda$<spec_name>$<n>`，既保留 `emitc.is_lifted` 识别，又不污染宿主模块基础 `.dmi` 键。

## 2. 模块划分与目录分层

全部实现严守 `selfhost/src/` 的单向目录拓扑（`driver/` 仅依赖 `ir/`、`check/` 与 `driver/`，`c/` 向下消费 `driver/`）：

- `selfhost/src/driver/mod_codec.dawn`：将底层二进制流原语与基础类型编解码器以 `pub(pkg)` 导出复用，避免重复实现。
- `selfhost/src/driver/ir_codec.dawn`：实现双段 `.dmi`（`DMI2`，头尾独立 SHA-256）与 `.dme`（`DME2`，尾部 SHA-256）编解码器、完整 `CModule` / `CFun` / `CExpr` / `CStmt` / `CDictDef` 序列化、摘要结构编解码，以及往返与损坏截断内联单测。
- `selfhost/src/driver/ir_cache.dawn`：实现缓存根目录解析（`DAWN_CACHE_DIR -> DAWN_CC_CACHE_DIR -> <project>/.dawn/cache/v2/mod-ir`）、旁路判定、`impl_table_digest` / `adts_subset_digest` / `ct_out_digest`、三类 `.dmi` 键（用户模块、std 模块、跨模块 `$ct$` 特化单元）、`.dme` 键、原子写入、单函数可达摘要提取与两阶段精确 Core 可达性 `live_from_headers`。
- `selfhost/src/driver/mod_cache.dawn`：新增 `ModCacheRef` / `ModCacheMeta`、`analyze_cached_with_meta(..., lazy_bodies)` 与 `hydrate_checked_mod`；当 `v2/mod-ir` 启用且 `.dmc` 命中时，仅解码 Header 并在 `snap_opt == None` 时由 `hdr.direct_fn_sigs` 补齐 `cx.fns`，完全跳过 `.dmc` Body 反序列化。
- `selfhost/src/c/infer.dawn` 与 `selfhost/src/c/quiet.dawn`：分别提供 `extract_borrow_summary` / `solve_borrow_summaries` 与 `extract_quiet_summary` / `solve_quiet_summaries`，与全量 `CModule` 求解保持等价。
- `selfhost/src/c/emitc.dawn`：新增 `fn_emit_meta`、`configure_fast_paths_from_headers`、`emit_module_dme`、`build_dict_table_from_headers` 与 `assemble_from_dme`。
- `selfhost/src/c/cdriver.dawn`：落地 `plan_cached_pipeline`、`emit_cached_pipeline`、`emit_cached_mapped`、`c_text_with_rt_cached` 与 `c_test_text_with_rt_cached`。同时将 `c_text_with_rt`、`c_test_text_with_rt` 与 `c_text_mapped_with_rt` 统一收敛到同一按需流水线（无磁盘缓存时经 `memfs.with_fs` 传 `ir_cfg = None`），确保 JVM Stage A `__emitc`、原生 Stages B/C `emitc`、`--map` 与缓存暖编四条路径产出严格逐字节一致的 C 文本。
- `selfhost/src/nmain.dawn`：将 `v2/mod-ir` 接入 `build`、`run`、`test` 与带 `DAWN_CACHE_DIR` 的 `emitc`；`cmd_test` 改由已解析 AST 的 `module_tests(cm.m)` 发现用户测试名（零 `.dmc` Body 解码），`hydrate_extern_modules` 仅对 AST 含顶层 `EExtern` 的缓存模块按需水合，保证 `natives.collect` 对 FFI C 签名的全量校验零漏检。

## 3. 缓存键与不变量

### 3.1 `.dmi` 键（模块级 Core IR）

- **用户模块键 `dmi_key_user`**：与 `ir_cache.dawn` 逐字对齐，覆盖 `dom`（`DMI_USER_DOMAIN`）、`ver`（`DMI_SCHEMA_VER`）、`cid`（`cfg.compiler_id`）、`std`（`cfg.std_fp`）、`cls`（`class_name`）、`bh`（`mod_body_hash`）、`ct`（`ct_out_digest(cm.ct)`）、`tst`（`with_tests` 布尔）与 `imp`（`impls_digest`）。其中 `mod_body_hash` 在 `v2/mod-check` 层已传递覆盖全部导入模块的 `iface_hash`、`sym_hashes` 与 `id_table_slice_hash`，因而自动锁定本模块可见的 `adts`、`prog_fns` 与导入常量签名；纳入 `ct_out_digest` 保证了跨模块 `comptime` 读取上游私有实现或常量发生变化时，即便预求值 `mod_body_hash` 未变也能精准失效；对伴生测试 `.test.dawn`，其 `comp_body_hash` 进一步纳入主模块求值后的 `ct.consts` 规范摘要（`main-ct-consts`），使伴生测试的 `.dmt` 与 `dmi_key_user` 在主模块跨模块 `comptime` 常量变化时同步失效。
- **Std 模块键 `dmi_key_std`**：与 `ir_cache.dawn` 逐字对齐，覆盖 `dom`（`DMI_STD_DOMAIN`）、`ver`（`DMI_SCHEMA_VER`）、`cid`（`cfg.compiler_id`）、`std`（`cfg.std_fp`）、`cls`（模块名）、`tst`（`with_tests` 布尔）与 `imp`（`impls_digest`）。由于标准库只依赖自身与全局 `impl_table`，同一工具链和标准库下的 std 模块在跨项目共享 `DAWN_CACHE_DIR` 时可持续命中。
- **跨模块 `$ct$` 特化键 `dmi_key_spec`**：覆盖 `compiler_id`、`std_fp`、属主模块 `callee_body_hash`、`callee_ct_digest`、`spec_name`、`CtSpec` 规范签名/参数摘要与 `impls_digest`，与属主基础 `.dmi` 完全解耦。

### 3.2 `.dme` 键（模块级预发射 C 片段）

`dme_key` 对每个存在活跃函数的单元独立计算，绑定：

1. 该单元的 `dmi_key`；
2. 本单元在本次编译中保活的有序 `fn_key` 列表；
3. 本单元内候选函数及所有直接/impl/list 根被调方的最终借用模式 `modes`；
4. 所有相关调用点与自身的 `fn_shapes`（`musttail` 判定输入）；
5. 本单元函数及其直接被调方的 `quiet` 布尔表；
6. 全局快路径配置指纹 `fast_paths_fp`（`need_simd`、`pvec_fast_*`、`hamt_fast_lookup` 与各 ADT 槽/tag 编号）；
7. 本单元活跃函数引用的 `adts` 布局子集摘要 `adts_subset_digest`。

任何一项跨模块全局分析结果（借用模式翻转、`quiet` 翻转、`fn_shapes` 翻转或快路径开关变化）变动，都只使受影响的调用方单元 `.dme` 失效，其余模块继续命中。

### 3.3 旁路与 Fail-Closed 契约

- 当 `DAWN_NO_CACHE` 非空、`DAWN_CORE_LINT=1`、`DAWN_RC_MODE_FLIPS` 非空、`DAWN_FRAME_QUIET_MUTANT` 非空、`--stdlib` 或 `--map` 生效时，自动旁路磁盘读写。
- `.dmi` Header、`.dmi` Body 与 `.dme` 均采用同目录临时文件写盘加原子 `rename`；读取时严格校验魔数、版本、边界长度与 SHA-256，任意字节损坏或截断立即按 miss 处理并回退到按需水合与冷降级/冷发射。
- 契约套件 `scripts/mod-cache-contract/run.sh` 扩展至 20 项（新增 Cases 12 至 19），实证覆盖：`B_cold == B_warm == B_revert`、跨模块借用模式翻转、跨模块 `quiet` 标志翻转、跨模块 `fn_shapes` / `musttail` 翻转、跨模块 `$ct$` 特化隔离、`.dmi`（Header/Body）/ `.dme` / `.dmc` Body 损坏截断 fail-closed 冷恢复，以及伴生 `.test.dawn` 读取主模块跨模块 `comptime` 常量联动失效。

## 4. 实测数据（独占租约成对 A/B 基准）

实测环境：本机 Linux x86_64，独占计时租约 `/home/dawn/workspace/gx-out/host-lease.json`，`nice -n 15 ionice -c 3`，`DAWN_CC_JOBS=4`，编译产物为本分支 Stage B 原生编译器（generation `a707b7ea`），原始 JSON 留档于 `/home/dawn/workspace/gx-out/stage2b2-ab-bench.json`。

### 4.1 冷热 C 文本逐字节一致与全命中加速

| 目标 | 冷编 `emitc` (s) | `v2/mod-ir` 全命中 `emitc` (s) | 加速比 | SHA-256 一致 |
| --- | ---: | ---: | ---: | --- |
| `selfhost` (`nmain.dawn`) | 12.805 | 2.493 | 5.14x | 是 (`b7462105...`) |
| `packages/llm_gpu` (420K LOC) | 33.349 | 8.508 | 3.92x | 是 (`f8a45bf6...`) |

### 4.2 单行改动成对 A/B（`Pre-2B-2` = 仅 `v2/mod-check` + `.o` 预热，`Stage 2B-2` = 含 `v2/mod-ir`）

| 场景（`-O2`，`DAWN_CC_JOBS=4`） | 冷编 `build` (s) | `Pre-2B-2` `emitc` / `build` (s) | `Stage 2B-2` `emitc` / `build` (s) | `emitc` 加速（vs `Pre-2B-2` / vs 冷编） | `build` 加速（vs `Pre-2B-2` / vs 冷编） |
| --- | ---: | ---: | ---: | ---: | ---: |
| `selfhost` 改 1 行 `check/checker.dawn` | 77.441 | 12.893 / 13.639 | 3.169 / 3.860 | 4.07x / 4.04x | 3.53x / 20.06x |
| `selfhost` 改 1 行 `version.dawn` (`pub const`) | 77.441 | 12.876 / 25.739 | 4.799 / 16.782 | 2.68x / 2.67x | 1.53x / 4.61x |
| `packages/llm_gpu` 改 1 行 `main.dawn` | 262.438 | 49.766 / 63.807 | 8.651 / 22.541 | 5.75x / 3.85x | 2.83x / 11.64x |
| `packages/llm_gpu` 改 1 行 `qwen4_tp2_simt.dawn` (359 KB) | 262.438 | 48.834 / 72.328 | 11.962 / 38.221 | 4.08x / 2.79x | 1.89x / 6.87x |
| `packages/llm_gpu` `test -O2 --filter` 改 1 行 | 18.516 | 8.300 (total) | 7.808 (total) | N/A | 1.06x / 2.37x |

观察说明：

1. `selfhost` 修改核心模块 `checker.dawn` 一行实现后，端到端 `build -O2` 降至 `3.860s`（其中 `cc + link` 仅 `0.691s`），跨模块 `comptime` 常量 `version.dawn` 改动后 `emitc` 的 `lower + rc + emitc` 部分从 `8.568s` 降至 `0.613s`（14.0x），剩余耗时主要为 `nmain.dawn` 单 TU 的 `-O2` C 编译与链接（`11.983s`）。
2. `packages/llm_gpu`（约 420K LOC）修改小模块 `main.dawn` 一行后，`emitc` 压缩至 `8.651s`（`lower + rc + emitc` 为 `5.628s`），全量 `build -O2` 从冷编 `262.438s` 降至 `22.541s`（其中约 `13.89s` 为单 TU 重编与大二进制链接，已非 Dawn 前端/后端瓶颈）。
3. `Pre-2B-2` 行在 `packages/llm_gpu` 上 `emitc` 为 `49.766s`（高于冷编 `33.349s`），是因为测该对照时删除了 `v2/mod-ir` 但保留了 `v2/mod-check`，单次运行同时支付了惰性 `.dmc` Body 水合与首次落盘写入全部 `.dmi` / `.dme` 的成本；一旦缓存预热完成，后续每次单行改动均稳定落在 `8.65s` 到 `11.96s` 的 `emitc` 区间。

## 5. 不做的（理由）

- **不把 JVM 后端接入 `v2/mod-ir`**：JVM 后端属于 `DAWN_SEED_CHAIN=jar` 兼容链，不是日常主力增量构建路径，且字节码发射不经过 `c/infer` / `c/quiet` / `c/emitc`；保持 `jvm/` 零侵入可避免维护两套序列化格式。
- **不在 `.dme` 层缓存 `--map` 源码映射行号**：`--map` 仅在诊断/验证场景启用，行号强依赖最终单文件拼装后的绝对行偏移；复用同一 `plan_cached_pipeline` 直接走 `emitc.emit_program_mapped` 即可保证 100% 字节一致，无需为低频选项增加 `.dme` 体积与复杂度。
- **不做细粒度单函数 `.dmi` 磁盘文件**：按模块落盘一个 `.dmi`（含独立 Header / Body 段）已将文件数控制在百级，避免在大型工程中制造数万小文件拖慢 WSL2/ext4 元数据操作；模块内函数级剪枝由 Header 摘要和 `.dme` 键中的活跃函数列表保证。
- **不在编译器内常驻守护进程（daemon）**：常驻内存状态会引入跨命令隐式可变状态与生命周期清理负担；双段内容寻址文件缓存无状态、天然 fail-closed、支持跨工作树共享 `DAWN_CACHE_DIR`，且已将核心后端时间压至秒级。
