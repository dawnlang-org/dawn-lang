# 编译器前端轻分片并行 Lex/Parse 设计（Stage 2C-1）

> 状态：current

- **关联模块**：`selfhost/src/driver/par.dawn`、`selfhost/src/driver/analyze.dawn`、`selfhost/src/nmain.dawn`、`scripts/cc-units.sh`、`scripts/native_seed/cold.py`、`scripts/native_seed/dependencies.py`、`playground/deploy/dawn-play-native@.service`、`playground/deploy/dawn-play-lsp.service`、`playground/sandbox/run-sandboxed.sh`、`playground/sandbox/run-lsp-sandboxed.sh`

## 1. 背景与为什么不做全程序冻结

在 Stage 2B-1（`v2/mod-check` 模块级持久化增量检查缓存）把 `packages/llm_gpu` 暖 `dawn check` 的类型检查耗时大幅削减之后，前端剩余的最大单核串行瓶颈变成对项目 `src/` 下约 200 个 `.dawn` 文件（约 9 至 14 MB）及其直接 `[deps]` 依赖文件的全量词法与语法分析（Lex/Parse）。

`std/shared` 与 `Chan[T]` 在跨域传递值时会执行深度镜像序列化并在目标域 Slab 中物化副本，同时在 `runtime/c/dawn_rt.h` 中实施不可放宽的结构硬限：

- `DAWN_SHARED_DEFAULT_MAX_BYTES = 64 MiB`
- `DAWN_SHARED_DEFAULT_MAX_DEPTH = 256`
- `DAWN_SHARED_DEFAULT_MAX_NODES = 1,048,576`
- `DAWN_SHARED_DEFAULT_MAX_EDGES = 4,194,304`

若试图冻结整个 `Program` 或全量 `EmitSharedCtx`，大型工程会直接撞破 `1,048,576` 节点与 `4,194,304` 边上限，并产生 `W` 倍全程序深拷贝。因此 Stage 2C-1 采用**只传 `1/W` 路径列表的轻量分片并行 Lex/Parse**：全部 `W` 个分片（`wi = 0..W-1`）派发到工作域，每个工作域只接收约 25 个 `(idx, path)` 短字符串对（`< 200` 节点），各自在本地 Slab 读取源码并执行 `parser.parse_module_marked`（不计算 `line_starts`），再按**单文件逐条**将 5 参数 `ParOk(idx, text, m, pdiags, marks)` 经单条共享无界通道 `domain.tchan_new(0)` 回传，由父线程并发解冻并在本地计算 `lexer.line_starts_of(text)`。

## 2. 架构与关键不变量

### 2.1 `1/W` LPT 贪心分片与小任务零开销短路

1. **环境变量与默认并发**：`par.compiler_jobs()` 解析 `DAWN_COMPILER_JOBS`：
   - 显式合法正整数优先，上限钳制在 `MAX_COMPILER_JOBS = 8`；
   - `DAWN_COMPILER_JOBS=1` 强制纯单线程，零 `domain.domain_spawn` 调用，且不探测宿主 CPU 核数；
   - 未设置或非法值自适应 `min(domain_cpu_count(), DEFAULT_COMPILER_JOBS_CAP)`（默认上限经本机配对实测校准，见 §4）。
2. **双阈值短路**：批量预解析仅在同时满足 `jobs > 1`、文件数 `>= MIN_PAR_FILES (16)` 且总字节数 `>= MIN_PAR_BYTES (262,144 B = 256 KB)` 时启动；单文件目标或小型项目直接原地单线程，零线程开销。
3. **确定性 LPT 分片**：按文件字节数降序（同字节按原始下标升序）贪心分配到 `W` 个负载最轻的桶，避免超大文件（如 300 KB+ 核模块）聚在同一工作域形成长尾拖尾。
4. **全 `W` 分片派发与父线程并发流水线解冻**：全部 `W` 个分片（`wi = 0..W-1`）均派发到工作域，共用一条共享无界通道 `domain.tchan_new(0)` 回传 5 参数 `ParOk(idx, text, m, pdiags, marks)`（不回传 `line_starts`）；父线程在工作域解析的同时并发执行 `tchan_recv` 解冻并本地计算 `lexer.line_starts_of(text)`。无界通道保证工作域绝不会因通道满阻塞，且借助 `bracket` 在退出或 panic 退栈时必发 `ParWorkerDone` 哨兵通知父线程计数结束（若某分片派生失败则留给父线程本地补跑），彻底杜绝死锁。

### 2.2 双层静默 Fail-Closed 回退与逐字节确定性

1. **后端不支持回退（JVM / `wasm32-wasi`）**：首个通道或工作域返回 `io.unsupported_backend` 时立即静默返回空预解析表，主线程无缝退回单线程解析。
2. **单文件深嵌套 AST 回退（`LimitExceeded`）**：工作域对每个文件调用 `domain.tchan_send(c, ParOk(idx, text, m, pdiags, marks))`；若某个极端深嵌套文件（如嵌套深度 `> 256`）触发 wire 限额错误，工作域捕获 `Err(_)` 并改发极小的 `ParFallback(idx)`，继续处理分片内其余文件，主线程仅对该单个文件执行串行 `fresh_parse`。
3. **严格下标重装与 `ParseMemo` 复用**：主线程严格按原始下标 `0..N-1` 将 `ParsedFile` 写入 `ParseMemo`，同时复用于常规模块加载（`resolve`）、直接 `[deps]` 依赖批次预解析与伴生 `.test.dawn` 文件（`attach_companions`）。`resolve` 仍按原拓扑顺序遍历并校验文本一致，确保诊断排序、模块拓扑、`doc` JSON、`emitc` C 源码与最终 ELF 二进制与 `DAWN_COMPILER_JOBS=1` 100% 逐字节一致。

### 2.3 Playground / LSP 沙箱护栏与自举运行时链接

- **LSP 严格单线程**：`dawnc lsp` 路径经 `run_lsp` 仅走 `load_entries_reusing`/`load_entries_snapshots`（固定 `jobs = 1`），绝不派生工作域，守住 `MemoryMax=256M / TasksMax=16` 预算。
- **Playground 显式钉死**：`playground/deploy/dawn-play-native@.service`、`playground/deploy/dawn-play-lsp.service` 与临时沙箱脚本 `playground/sandbox/run-sandboxed.sh`、`playground/sandbox/run-lsp-sandboxed.sh` 显式设置 `DAWN_COMPILER_JOBS=1`，守住 `MemoryMax=512M / TasksMax=64` 预算。
- **自举按需链接 `dawn_rt_net` / `dawn_rt_domain`**：`scripts/cc-units.sh` 按生成单元实际引用的符号按需追加 `dawn_rt_net_linux.c`（macOS 为 `dawn_rt_net_kqueue.c`）与 `dawn_rt_domain.c`，保持固定确定性链接顺序（`tu*.c` -> `dawn_rt.c` -> 可选运行时 -> 额外 `.c`）；不引用网络/域符号的单元与既有单测保持原编译集合一字不变。同步更新 `scripts/native_seed/cold.py` 与 `scripts/native_seed/dependencies.py` 的链接与 depfile 闭失败审计。

## 3. 正确性、回归与门禁验证

- **单元测试（`selfhost/src/driver/par.dawn`）**：覆盖 `DAWN_COMPILER_JOBS` 解析/钳制/单线程钉死、LPT 分片均衡与唯一性、小文件数/小字节数/`jobs=1` 短路，以及 20 文件并行解析叠加 300 层嵌套表达式触发 `LimitExceeded` 静默单文件回退并 100% 对拍串行结果（双链通过：native 实证并行命中与 `LimitExceeded` 回退，JVM 实证 `UnsupportedBackend` 静默回退）。
- **端到端确定性对拍（`DAWN_COMPILER_JOBS=1` vs `8`）**：对 `packages/llm_gpu`（`check`/`doc`）、`selfhost` 原生子集（`check`/`emitc`）、20 模块 `> 256 KB` 项目（`check`/`doc`/`build`）与 `site`（`doc`/`build`）验证退出码、输出文本与产物的 SHA-256 100% 逐字节一致。
- **全套门禁**：`native-fixpoint.sh`（`B == C`）、`native-selfhost-tests.sh`、JVM `dawn test selfhost` 与 `dawn test compiler-plan`、`bootstrap-guards/run.sh`、`bootstrap-input-manifest-contract/run.sh`、`mod-cache-contract/run.sh`、`selfhost-run-diff.sh`、`selfhost-prev-diff.sh`（零 `Emit-Change`）、`playground/test/lsp_contract.py`、`mutation-anchor-preflight.py`、`doc-check.py`。

## 4. 成对 A/B 实测数据与默认并发上限校准

在本机 Linux x86_64（`16` 逻辑核，独占计时租约，独立 Stage-B `dawnc 0.111.0 (native) b1:11f2835fc844`，无 `--std` 启动）上对 `packages/llm_gpu`（`197` 文件 / `13.65 MB`）与 `selfhost` 原生目录子集（`175` 文件 / `8.68 MB`）执行 3 轮交错（`jobs=1, 4, 8`）成对实测，原始数据记录于 `/home/dawn/workspace/gx-out/stage2c1-ab-bench.json`：

| 工作负载与模式 | `jobs=1` 中位数 | `jobs=4` 中位数（加速比） | `jobs=8` 中位数（加速比） |
| --- | --- | --- | --- |
| `packages/llm_gpu` 暖 `v2/mod-check` `check` | `2.401s` | **`1.873s` (`1.28x`, `-22.0%`)** | `1.852s` (`1.30x`, `-22.9%`) |
| `packages/llm_gpu` 冷 `check`（`DAWN_NO_CACHE=1`） | `9.750s` | **`8.576s` (`1.14x`, `-12.0%`)** | `8.512s` (`1.15x`, `-12.7%`) |
| `selfhost` 原生子集暖 `v2/mod-check` `check` | `1.447s` | **`1.360s` (`1.06x`, `-6.0%`)** | `1.573s` (`0.92x`) |
| `selfhost` 原生子集冷 `check`（`DAWN_NO_CACHE=1`） | `2.822s` | **`2.761s` (`1.02x`, `-2.2%`)** | `3.432s` (`0.82x`) |

关键实测发现与工程校准：

1. **剥离 `line_starts` + 父域并发流水线解冻**：首版在 `ParParseMsg` 中回传 `line_starts: List[Int]`（`packages/llm_gpu` 约 31.4 万个 `pvec` 整数节点）且先等父域分片 0 完成再串行解冻，导致 `warm_v2 jobs=8` 峰值 RSS 达 `1,092 MB`。改为通道仅传 `(idx, text, m, pdiags, marks)` 由父域本地扫描 `line_starts` 并通过单共享通道并发流水线解冻后，`warm_v2 jobs=8` 峰值 RSS 降至 `815 MB`（`-25.4%`），`jobs=4` 峰值 RSS 仅 `772 MB`。
2. **默认并发上限校准为 `DEFAULT_COMPILER_JOBS_CAP = 4`**：`jobs=4` 在全部 4 组工况均稳定正收益，在 `packages/llm_gpu` 上与 `jobs=8` 几乎持平（仅差 `21 ms`），同时避免了 `jobs=8` 在较小项目（`selfhost`）上因每域 Slab 分配与 L3 缓存争用引发的倒挂；显式设置 `DAWN_COMPILER_JOBS=8` 仍允许大核数宿主机使用最高 8 路并发。
3. **跨模块惰性常量域生命周期发现**：无 `--std` 独立运行 `dawnc` 时，`front/ast.dawn` 的 `EMPTY_SCOPE_SYNTAX`（`dawn_const_0`）原本会在工作域私有 Slab 中被首次初始化并在 `domain_join` 后悬垂。`par.dawn` 在派生工作域前于主域不朽 Slab 预热解析 1 行占位函数，彻底消除该悬垂风险（并同步记录给后端作为通用 `dawn_const_*` 跨线程安全后续加固项）。
4. **物理下界诚实评估**：`packages/llm_gpu` 暖 `v2/mod-check` 由 `2.401s` 压至 `1.873s`（单轮最低 `1.728s`），尚未单靠并行 Parse 压破 `1.0s`：在 `std/shared` 跨线程深拷贝/物化模型下，父域串行物化 197 份 `Module` AST + 197 份 `.dmc` 头解码与源码哈希构成剩余约 `1.7s` 物理底噪。若需进一步迈向亚秒级，后续应在 `v2/mod-check` 层探索跳过未变更模块 AST 全量重解析，而非堆高 `par.dawn` 线程数。

## 5. 不做的（理由）

- **不做全程序上下文冻结与并行 `check`**：Dawn 模块类型检查沿 `use` 图顺序依赖上游 `ModExports`、`impl_table` 与 `ct_world.payload`，且全程序 AST/TAST 图必然触发 `std/shared` 的 `1M` 节点硬限与 `W` 倍深拷贝税；模块级增量检查缓存（Stage 2B-1）已以确定性方式解决热迭代 `check` 瓶颈。
- **暂不做并行 `emitc`（Stage 2C-2）**：按 Stage 2 总设计裁决，待 Stage 2B-2（`v2/mod-ir`）落地并实测热/冷 `emitc` 剩余耗时后再决定是否需要基于 `SharedBytes` 紧凑字节分片立项。
- **不在 LSP 增量加载中启用并行解析**：LSP 单次编辑仅重解析变更文件（通常 1 个文件），已由 `ParseMemo` 复用其余模块，启域只会增加内存占用与进程数风险。
