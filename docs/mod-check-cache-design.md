# 模块级持久化增量检查缓存设计（`v2/mod-check`）

> 状态：current

## 1. 背景与目标

`v1/check`（见 [cli-incremental-cache-design.md](cli-incremental-cache-design.md)）以整个项目源码树为粒度做内容寻址，重复无修改 `dawn check` 可在数十毫秒内返回 `ok`；但只要改动单个模块的一行代码，整树哈希即失效，全项目 100+ 模块不得不重新执行全量类型检查与 `comptime` 求值。

在 `packages/llm_gpu`（约 194 模块）与 `selfhost`（约 140+ 模块）这类多模块工程中，修改一个叶子或中层模块的一行实现时，绝大部分未改模块以及接口未变时的下游消费者都不应重新走完类型检查。

Stage 2B-1 在不改语言语义、不新增 CLI 标志、不破坏 `B_cold == B_warm` 产物逐字节一致性的前提下，落地按模块粒度的持久化检查缓存 `v2/mod-check`：

1. **双层内容寻址与接口早截断（Early Cutoff）**：仅改函数体不改公开接口时，只重查改动模块本身，直接导入它的非 `comptime` 下游模块继续命中缓存。
2. **双段 `.dmc` 存储布局**：`dawn check` 命中时只解码轻量 Header 段（跳过 `TModule` 反序列化），仅在下游冷查模块执行跨模块 `comptime` 或进入 `build`/`test`/`run`/`emitc` 时按需解码 Body 段。
3. **伴生测试隔离**：修改 `foo.test.dawn` 时主模块 `foo.dawn` 保持缓存命中，不触发主模块重查。
4. **严格 Fail-Closed**：只缓存零诊断模块；任何文件损坏、截断、校验和不符、版本不匹配或隐式全局依赖冲突（`impl` 一致性、`identities` 哈希碰撞、`ct_world.payload` / `CtOut.reads` 变化）一律静默回退冷检查。

## 2. 架构与模块划分

全部实现位于 `selfhost/src/driver/` 与原生驱动入口 `selfhost/src/nmain.dawn`，不触碰 `ir/`、`c/`、`jvm/` 与 `main.dawn`：

- `selfhost/src/driver/mod_codec.dawn`：无外部依赖的紧凑二进制编解码器（基于 `std/bytes` 的 `Buf` 与严格边界检查游标），覆盖全部语义导出类型、`CtOut`、`TModule` 与伴生白盒作用域快照。
- `selfhost/src/driver/mod_cache.dawn`：双层指纹计算（`iface_hash`、`sym_hashes`、`id_table_slice_hash`、`body_hash`、`comp_body_hash`、`impl_table_hash`）、`.dmc` 原子读写、`CtOut` 与全局一致性校验、`CheckedMod` 重建与惰性 `ct_world` 水合。
- `selfhost/src/driver/analyze.dawn`：在 `analyze_observed` 旁提供带可选缓存配置的 `analyze_cached` 入口，保留 `analyze_program` / `analyze_product` 的既有签名与行为。
- `selfhost/src/nmain.dawn`：将 `v2/mod-check` 接入 `cmd_check`（`need_bodies = false`，挂在 `v1/check` 未命中之后）以及 `analyzed_loaded`（供 `build` / `test` / `run` / `emitc` 使用，`need_bodies = true`）。

## 3. 双层指纹与零假阴性契约

### 3.1 `iface_hash(M)` 与按符号 `sym_hash(M, name)`

当模块 `M` 洁净检查完毕（`len(cx.diags) == 0 && len(ct.diags) == 0`），对其对外可见语义面计算规范 SHA-256 摘要：

1. **导出符号与签名**：`ModExports.{fns, types_by_name, aliases, alias_resolved, ctors, consts, all_names, traits_by_name, effects, package, pkg_only}`。
   - `Sig` 完整包含参数/返回类型、效果行、约束、`assoc_rules`、`caller_params`、`comptime_params`、`calls`、**`param_defaults`** 以及 **`freeze_summary`**（捕获/效果冻结摘要）。
   - 每个带默认参数的导出函数同时哈希其合成的 `f$default$k` 函数的完整 `TFun`（或 `TDefault`）体，防止默认参数表达式变化但类型不变时漏失效。
   - `alias_resolved` 中的 `TyOpaque` 完整递归哈希其底层 `target` 类型与 `AliasE.derives`，确保 `check/sendable.dawn` 穿透 `opaque type` 检查 `Sendable`/`Snapshotable` 时零假阴性。
2. **ID 表切片 `id_table_slice_hash(M)`**：涵盖本模块新增的 `adt_delta`（含私有 ADT 字段，防止 `pub opaque type Outer = PrivateInner` 穿透漏检）、`trait_delta`、`effect_delta`、`own_impls`（去 span 后的 `exported_impl`）与 `minted_rows`。
3. **导出常量值**：对 `ModExports.consts` 中每个名字，将 `ct.consts[name]` 经 `specialize.canonical_const_value`（IEEE-754 位精确编码）计入 `iface_hash(M)` 与 `sym_hash(M, name)`。
4. **选择性导入按符号哈希 `sym_hashes`**：为每个导出符号单独生成 `sym_hash(M, name)`（合并该函数/类型/别名/构造器/常量/trait 及其注入方法/effect 及其操作 + 可见性标签），让下游 `use P.{a, b}` 只依赖 `id_table_slice_hash(P)` 与被导入符号的 `sym_hash`，向 `P` 新增无关导出函数时下游仍可命中。

### 3.2 `body_hash(M)` 与 `comp_body_hash(M$test)`

`body_hash(M)` 作为 `.dmc` 的存储键（路径 `<cache_root>/v2/mod-check/<key[0..2]>/<key>.dmc`），覆盖模块编译的全部输入：

- 缓存模式版本号（`dmc2-v1`）
- `compiler_id`（构建清单 `b1:` 或自身可执行文件 SHA-256）
- `std_fp`（与 `driver/cli_cache.dawn` 同源的标准库指纹，含 `share/dawn` 校验摘要或外部 `--std` 全树摘要）
- `CtOpts` 全部限额（`fuel`、`depth`、`nodes`、`payload`）
- 模块身份与模式：`mod_path`、`class_name`、`site_path`、`entry`、`is_std`、`dep_package`、`tests`（区分 `analyze_product` 与 `analyze_program` 对 `[deps]` 测试块的处理）
- 源码字节 SHA-256（`mf.text`）
- 直接导入列表（按 `module_uses(mf.m)` 顺序）：std 模块记路径；整模块导入 `use P` 记 `iface_hash(P)`；选择性导入 `use P.{a, b}` 记 `id_table_slice_hash(P)` 与各 `sym_hash(P, name)`
- 进入模块时的规范 `carry.impl_table` 指纹 `impl_table_hash`（按 `(trait_id, head_key)` 排序后哈希每条 `exported_impl`，并在拓扑序中仅在模块新增 `impl` 时增量重算）

伴生测试文件 `foo.test.dawn` 使用独立键 `comp_body_hash`（依赖主模块 `body_hash`、伴生源码 SHA-256、伴生自身直接导入、全程序最终 `impl_table_hash` 与 `main_comptime_ok`）。编辑 `foo.test.dawn` 不会改变主模块的 `body_hash`，主模块直接命中缓存；若伴生未命中，仅从主模块 `.dmc` Body 段恢复白盒局部作用域 `MainCompanionScope` 即可独立重查伴生文件。

### 3.3 `CtOut`、`ct_world.payload` 与跨模块 `comptime` 不变量

即使 `body_hash(M)` 命中，命中确认前还必须通过四道强守卫：

1. **预算初值一致**：若模块包含任何 `comptime` 节点、常量、断言或读记录（`ct_has_work == true`），必须满足 `before.ct_world.payload == hdr.ct_payload_in`，否则强制未命中。
2. **跨模块读取校验**：`hdr.ct_reads_hashes` 记录 `ct.reads` 中每个程序模块 `Q` 在缓存写入时的 `body_hash(Q)`；若当前拓扑前缀中任一 `Q` 的 `body_hash(Q)` 发生变化，强制未命中（从而精准捕获跨模块 `comptime` 读取上游函数体或私有 `const` 的修改）。
3. **查找失败保守失效**：若 `hdr.ct.missed == true`，则核验写入时全部前置模块 `(mod_path, body_hash)` 的汇总哈希 `missed_upstream_hash`；上游任一模块变更即强制未命中。
4. **全局 `identities` 与 `impl` 一致性重放**：逐条检查 `hdr.minted_rows` 是否与 `before.identities` 冲突、`hdr.own_impls` 是否与 `before.impls` 冲突；任一冲突即回退冷检查以发出精确诊断。

## 4. 双段 `.dmc` 文件格式与 Delta 编码

文件二进制帧结构：

```
[0..4)                      magic = "DMC2"
[4..8)                      schema_ver (u32 LE = 1)
[8..12)                     header_len (u32 LE)
[12..12+header_len)         header_payload (DmcHeader)
[+0..+64)                   header_sha256 (ASCII hex of [0..12+header_len))
[+64..+68)                  body_len (u32 LE)
[+68..+68+body_len)         body_payload (DmcBody)
[+68+body_len..+132+body_len) file_sha256 (ASCII hex of everything preceding)
```

关键工程优化：

- **Delta 编码 ID 表**：`ModExports.{adt_infos, trait_infos, effect_infos}` 在冷路径中是全量表（含 prelude 与所有传递导入，常达数百项）。写缓存时以 `graft(prelude, direct_imports)` 为基线仅存本模块新增/差异条目；命中时按冷路径 `pass_imports` 相同的 `map.entries` 顺序重放嫁接并叠加 delta，体积缩小一个数量级且键序 100% 一致。
- **`decl_spans` 永不落盘**：每次加载均由最新解析出的 `mf.m` 经 `identity.declaration_spans(mf.m)` 现算，注释与空行改动绝不漂移诊断行号。
- **惰性 `ct_world` 水合**：`dawn check`（`need_bodies = false`）命中时只解码 `DmcHeader`，通过 `hdr.direct_fn_sigs` / `hdr.ct.consts` / `hdr.const_scope` 推进轻量 `ct_world`；仅当后续某个冷查模块需要执行 `eval_comptime_in` 时，才按需解码前面已命中模块的 `DmcBody` 并补全 `ct_world.owners` / `impl_fns` / `syms`。

## 5. Fail-Closed 与旁路规则

- 仅当 `len(mf.pdiags) == 0 && len(cx.diags) == 0 && len(ct.diags) == 0 && not is_std` 时写入 `.dmc`；含任何诊断或错误恢复的模块从不落盘。
- 写入使用同目录 `io.temp_file` + `io.write_bytes` + `io.rename` 原子替换；目录不可写或重命名失败时静默忽略并清理临时文件。
- 凡以下任一环境变量非空时整体旁路 `v2/mod-check`：`DAWN_NO_CACHE`、`DAWN_CORE_LINT`、`DAWN_RC_MODE_FLIPS`、`DAWN_FRAME_QUIET_MUTANT`。

## 6. 正确性门禁（8 项变异负控）

契约脚本 `scripts/mod-cache-contract/run.sh` 覆盖冷暖产物逐字节一致（`cmp B_cold B_warm`）及全部 8 项变异负控：

1. 修改上游 `pub fn` 签名，验证下游立即失效并报类型错误。
2. 修改上游函数体改变 `FreezeSummary`（返回/捕获外部 effect 证据），验证下游立即失效并报冻结违例。
3. 修改被下游 `comptime` 读取的上游函数体（接口不变），验证下游 `comptime` 结果刷新。
4. 修改被下游 `comptime` 读取的上游私有 `const`，验证下游 `comptime` 结果刷新。
5. 修改上游函数默认参数表达式（`$default$k`），验证调用方运行结果更新。
6. 修改上游 `pub opaque type` 的底层 `target` 类型（`Int` 改为非 `Sendable` 类型），验证下游 `Sendable` 契约检查失效并报错。
7. 新增冲突 `impl`，验证即使既有模块已命中缓存，全局一致性检查仍拒绝编译。
8. 截断或篡改磁盘 `.dmc` 文件，验证缓存静默 fail-closed 回退并输出逐字节相同产物。

## 7. 实测数据（配对 A/B）

> 硬件与口径：2026-12-30 本机独占计时租约（`host-lease.json`），Stage B 原生 `dawnc`（单路 `nice -n 15 ionice -c 3 DAWN_CC_JOBS=4`，零 GPU），冷/暖交替配对采样取中位数（`check` 各 3 轮、`test -O0` 各 2 轮）。`v2/mod-check` 全命中场景每轮先清除 `v1/check` 以单独测出模块级缓存本体耗时。

### 7.1 `packages/llm_gpu`（252 个 `.dmc` 模块，缓存总计 `119.24 MiB`）

| 场景 | Cold (`DAWN_NO_CACHE=1`) 中位数 | Warm (`v2/mod-check`) 中位数 | 加速比 |
|---|---|---|---|
| `dawn check` 全量冷 vs 暖全命中（清 `v1/check` 留 `v2/mod-check`） | `7.020 s` (`[7.041, 6.967, 7.020]`) | `1.878 s` (`[1.878, 1.858, 1.888]`) | `3.74x` |
| `dawn check` 小模块 `bootstrap.dawn` 改 1 行 | `7.000 s` (`[6.965, 7.000, 7.073]`) | `1.898 s` (`[1.893, 1.898, 1.952]`) | `3.69x` |
| `dawn check` 重模块 `tileops/qwen4_tp2_simt.dawn` 改 1 行 | `7.147 s` (`[7.147, 7.188, 7.044]`) | `2.224 s` (`[2.247, 2.224, 2.170]`) | `3.21x` |
| `dawn test -O0` 伴生 `.test.dawn` 改 1 行（全量 252 模块未过滤，暖 `.o` 缓存） | `57.905 s` (`[57.931, 57.880]`) | `61.437 s` (`[60.622, 62.251]`) | `0.94x` |

> 说明：`dawn check` 走 Header-only 快路径（含按传递依赖闭包与含 `impl` 模块收窄的惰性 `comptime` 水合），全命中与单文件编辑稳定提速 `3.21x` 到 `3.74x`；编辑 `bootstrap.dawn` 仅比全命中多 `+20 ms`。在未叠加 Stage 2A-1（`--filter` 可达剪枝）的整包 `dawn test -O0` 场景下，全量反序列化并校验 252 个 GPU 内核模块的 `119.24 MiB` `DmcBody`（`TModule`）比原生冷检查慢约 `3.5 s`（占整次 60 秒测试总墙钟的 `5.7%`）；待与 Stage 2A-1 合流后，按需仅解码可达模块的 `DmcBody` 即可彻底消除全量体解码税。

### 7.2 `selfhost`（原生无 Java 源树，124 个 `.dmc` 模块，缓存总计 `17.45 MiB`）

| 场景 | Cold (`DAWN_NO_CACHE=1`) 中位数 | Warm (`v2/mod-check`) 中位数 | 加速比 |
|---|---|---|---|
| `dawn check` 全量冷 vs 暖全命中（清 `v1/check` 留 `v2/mod-check`） | `3.760 s` (`[3.770, 3.760, 3.663]`) | `1.837 s` (`[1.878, 1.837, 1.836]`) | `2.05x` |
| `dawn check` 小模块 `front/lexdump.dawn` 改 1 行 | `3.589 s` (`[3.610, 3.589, 3.572]`) | `2.217 s` (`[2.219, 2.213, 2.217]`) | `1.62x` |
| `dawn check` 核心模块 `check/checker.dawn` 改 1 行 | `3.517 s` (`[3.123, 3.517, 3.562]`) | `2.333 s` (`[2.349, 2.301, 2.333]`) | `1.51x` |

> 说明：`selfhost` 冷检查约 `3.6 s`，暖全命中剩余 `1.84 s` 中主要包含 `--std` 外部目录加载检查与 124 个 `.dawn` 文件的词法/语法解析，模块检查本体耗时已基本消除。

## 8. 不做的（理由）

- **不做 JVM 驱动（`main.dawn`）接线**：按仓库策略（[jvm-retirement-policy.md](jvm-retirement-policy.md)），JVM 后端已冻结，仅维持既有测试与对比，不向 `main.dawn` 新增缓存复杂度。
- **不做缓存自动 LRU 驱逐守护进程**：`.dawn/cache/v2/mod-check/` 为纯内容寻址目录，可随时安全整体删除，避免引入跨进程锁与后台清理复杂度。
- **不做带诊断（错误）模块缓存**：错误模块涉及恢复树、多路径诊断与源码 span，不值得以正确性风险换取错误路径缓存。
- **不做 Core IR / C 级持久化缓存**：Core IR 剪枝与过滤归属 Stage 2A-1，C `.o` 缓存已由 Stage 1 覆盖，分层解耦更易验证且零冲突。
