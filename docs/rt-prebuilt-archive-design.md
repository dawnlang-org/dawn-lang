# 原生模块化 C 运行时预编译归档与校验清单设计（Stage 1）

> 状态：**current**（Stage 1 过渡实现：按四能力域预编译 `libdawn_rt_{core,net,domain,gpu}.a` 并经 `manifest.txt` 严格校验直连，保留 `stdsrc.dawn` / `rtsrc.dawn` 内嵌后备直至下一轮种子晋级）

## 1. 背景与问题

在 PR `#1305` 完成 `runtime/c/` 按 `Rt` 能力域四块拆分（`dawn_rt.c`、`dawn_rt_net_linux.c`、`dawn_rt_domain.c`、`dawn_rt_gpu_cuda.c`）与按需编译链接之后，小规模单文件编译、冷项目构建与冷包测试仍存在一笔重复编译税：

1. **单文件目标无项目 `.o` 缓存**：`nmain.dawn` 中的 `cc_cache_dir` 仅在目标存在祖先 `dawn.toml` 时才启用 `<project>/.dawn/cache/cc`。单文件构建（如 `dawn build examples/data/shapes.dawn`、`dawn run`）每次都从零写出并编译整份 274 KB 的 `dawn_rt.c`。
2. **冷项目与冷包测试首次构建重复编译运行时**：每个新项目或清理后的包目录（如 `examples/projects/hello_mod`、`packages/time`）首次执行 `dawn build` / `dawn test` 时，虽然 C 运行时源码与编译参数完全相同，仍需各自独立执行一次 `clang -c dawn_rt.c`。
3. **Stage 1 与种子推进的兼容约束**：根据 `docs/bootstrap.md` 与 `scripts/native_seed/qualification.py` 的现有资格检查（`Q2` / `Q6`），在下一轮新种子发版晋级之前，不能删除 `selfhost/src/embed/stdsrc.dawn` 与 `selfhost/src/embed/rtsrc.dawn`；所有预编译归档消费必须做到 fail-closed，任何不匹配或缺失都无感回退到既有内嵌源码编译路径。

## 2. 架构与校验协议

### 2.1 目录布局与寻址顺序

预编译运行时目录同时支持多变体键控布局（默认，同目录并存 `dawn build`/`dawn run` 所用的 `-O2` inline-RC 变体与 `dawn test` 所用的 `-O2` plain-RC 变体，两套合计约 640 KB）与扁平单变体布局（`--single`）：

```text
<prefix>/lib/dawn/
  index.txt                            # 多变体索引标记（dawn-rt-archive-index-v1）
  <flags_key>/
    manifest.txt                       # ~0.9 KB 纯 ASCII 校验清单（schema v1）
    libdawn_rt_core.a                  # dawn_rt.c 经 ar rcsD 打包的确定性归档
    libdawn_rt_net.a                   # dawn_rt_net_linux.c（可选能力域）
    libdawn_rt_domain.a                # dawn_rt_domain.c（可选能力域）
    libdawn_rt_gpu.a                   # dawn_rt_gpu_cuda.c（可选能力域）
```

`nmain.dawn` 的 `rt_prebuilt_dir()` 按以下严格顺序寻址，绝不读取 `HOME`：

1. 若环境变量 `DAWN_NO_PREBUILT_RT` 非空，直接返回 `None`（冷构建、A/B 基准、自举与负控可显式关闭）；
2. 若环境变量 `DAWN_RT_LIB_DIR` 非空，使用该显式路径；
3. 否则通过 `/proc/self/exe` 解析 `dawnc` 真实路径 `<exe_dir>`，依次探测 `<exe_dir>/../lib/dawn/{manifest.txt,index.txt}`（标准 `<prefix>/bin/dawn` + `<prefix>/lib/dawn` 安装布局）与 `<exe_dir>/lib/dawn/{manifest.txt,index.txt}`（开发代次目录布局）；
4. 目标为 `wasm`（WASI）时始终跳过原生预编译归档寻址，返回 `None`。

解析阶段优先查找 `<dir>/<flags_key>/manifest.txt`，若不存在则回退查找扁平 `<dir>/manifest.txt`。

### 2.2 `manifest.txt` 校验格式与 Fail-Closed 不变量

清单采用确定性逐行键值对格式（首行版本头 `dawn-rt-archive-manifest-v1`）：

```text
dawn-rt-archive-manifest-v1
target=native-linux-x86_64
cc_fp=<64位小写十六进制 SHA-256>
flags_key=<64位小写十六进制 SHA-256>
headers_sha256=<64位小写十六进制 SHA-256>
unit core <unit_sha256> <archive_sha256> libdawn_rt_core.a
unit net <unit_sha256> <archive_sha256> libdawn_rt_net.a
unit domain <unit_sha256> <archive_sha256> libdawn_rt_domain.a
unit gpu <unit_sha256> <archive_sha256> libdawn_rt_gpu.a
```

`selfhost/src/c/rtarchive.dawn` 在接受任意一个 `.a` 归档前强制核验全部 7 项条件，任意一项失败立即 fail-closed 回退源码编译或项目 `.o` 缓存：

1. **格式严格性**：首行必须为 `dawn-rt-archive-manifest-v1`，拒绝重复键、缺失必填键、未知行、非 64 位小写十六进制摘要、未知能力域及重复能力域。
2. **目标平台隔离**：`target` 必须精确等于 `native-linux-x86_64`（WASI 在更早阶段已短路跳过）。
3. **编译器身份隔离（`cc_fp`）**：必须等于当前 `cc_fingerprint(cc, work)`（即 `SHA-256("cc-v1\n" + cc + "\n" + <cc --version>)`）。这天然隔离不同编译器（`clang-18` vs `gcc`）以及 Sanitizer 包装脚本（如 `scripts/native-asan-tests.sh` 生成的 `sancc` 包装器），保证 ASan/UBSan/LSan 永远重新编译插桩版 `dawn_rt.c`，绝不误连未插桩 `.a`。
4. **编译参数与内联模式隔离（`flags_key`）**：必须等于当前完整 `native_compile_flags` 列表的 SHA-256，精确绑定 `-std=c11`、优化等级（`-O0`/`-O1`/`-O2`）、`-ffp-contract=off`、`-fwrapv`、`-fexceptions`、`-fno-strict-aliasing`、`-pthread`、`-DDAWN_RT_INLINE_RC` 开关及一切附加标志。
5. **头文件与单元源码新鲜度（`headers_sha256` 与 `unit_sha256`）**：实时比对当前内嵌 `dawn_rt.h`、`dawn_rt_internal.h`、`dawn_ffi.h` 的聚合 SHA-256 与各单元 `.c` 源码 SHA-256；一旦运行时源码或头文件变动，陈旧 `.a` 自动失效。
6. **文件名防路径穿越**：`<filename>` 仅允许安全 ASCII 字符 `[A-Za-z0-9._-]`、以 `.a` 结尾，拒绝 `/`、`\` 与 `..`。
7. **归档完整性与魔数校验**：读取 `<dir>/<filename>` 原字节，验证前 8 字节为标准 Unix `ar` 魔数 `!<arch>\n` 且全文 SHA-256 与 `archive_sha256` 逐字节一致。

### 2.3 静态归档链接顺序保证

GNU `ld` 单遍从左到右扫描静态 `.a` 归档。由于 `dawn_rt_net_linux.c`、`dawn_rt_domain.c`、`dawn_rt_gpu_cuda.c` 与 FFI 包 C 桩（`pkg_objs`）均调用 `dawn_rt.c`（`core`）中的符号，且 `dawn_rt.c` 不反向直接引用这三个可选域（零循环依赖、无 constructor 属性），当本次构建命中任意预编译 `.a` 时，链接顺序固定为：

```text
<用户 TU .o / .c> -> <未命中回退的运行时 .o / .c> -> <dawn_build_info> -> <pkg_objs> -> <可选域 .a: net, domain, gpu> -> <libdawn_rt_core.a> -> -lm
```

当没有任何单元命中预编译归档（或 `prebuilt_dir == None`）时，命令行参数与原有逻辑逐项完全一致，保持全部既有白盒契约测试零回归。

### 2.4 生成工具（`scripts/build-rt-archives.py`）

新增纯 Python 标准库脚本 `scripts/build-rt-archives.py`，使用同一组编译标志编译四个运行时单元，经 `ar rcsD`（确定性归档模式，时间戳与 uid/gid 归零）打包为 `libdawn_rt_{core,net,domain,gpu}.a`，并以原子临时文件替换写入 `manifest.txt`；支持 `--check` 离线核验现存归档目录是否仍与当前 `runtime/c/` 与编译器完全匹配。

## 3. 实测数据（A/B 配对基准）

- **测试环境与电源档位**：AMD Ryzen 7 9700X（8 核 16 线程，标称基频 `3,800 MHz`），`Balanced` 全频电源计划，编译器 `clang-18`，Stage-B 原生 `dawnc 0.108.0 (native) b1:c5e9c4999097`，`DAWN_NO_CC_CACHE=1` 强制冷编译，5 轮成对交错中位数。
- **行为逐比特等价**：三项工作负载在「冷编译 `dawn_rt.c`」与「命中预编译 `.a`」两种模式下的产物执行输出与退出码均 100% 一致；三项分别稳定省去约 `714 - 755 ms` 的 `dawn_rt.c` 重复编译耗时。

| 工作负载（5 轮交错中位数） | 冷编译 `dawn_rt.c`（墙钟 / CPU / 核利用率 / RSS） | 命中预编译 `.a`（墙钟 / CPU / 核利用率 / RSS） | 墙钟加速比 | CPU 加速比 | 产出等价 |
| :--- | :--- | :--- | ---: | ---: | :---: |
| `dawn build examples/data/shapes.dawn`（单文件） | 1,660.9 ms / 1,640.0 ms / 0.99 核 (12.3% 8C) / 111.7 MiB | **905.9 ms** / 890.0 ms / 0.98 核 (12.3% 8C) / 111.8 MiB | **1.83x** | **1.84x** | 一致 |
| `dawn build examples/projects/hello_mod`（冷项目） | 1,187.5 ms / 1,180.0 ms / 0.99 核 (12.4% 8C) / 111.1 MiB | **450.6 ms** / 430.0 ms / 0.95 核 (11.9% 8C) / 100.7 MiB | **2.64x** | **2.74x** | 一致 |
| `dawn test packages/time`（冷包测试） | 2,320.8 ms / 2,310.0 ms / 1.00 核 (12.4% 8C) / 124.2 MiB | **1,607.1 ms** / 1,600.0 ms / 1.00 核 (12.4% 8C) / 124.2 MiB | **1.44x** | **1.44x** | 一致 |

端到端跨包与负控实测结果：
- 多能力域与 FFI 静态链接：`packages/web`（174/174 通过，链接 `net + core`）与 `packages/sqlite`（7/7 通过，链接 FFI `pkg_objs + core`）全部在 `DAWN_RT_LIB_DIR` 命中下通过；
- 正控日志实证：`dawn build` 命中 inline-RC 变体 `libdawn_rt_core.a`、`dawn test` 命中 plain-RC 变体 `libdawn_rt_core.a`，`cc` 调用均不包含 `dawn_rt.c`；
- 负控 fail-closed 实证：篡改 `libdawn_rt_core.a` 末字节、切换 `-O0`、或切换 Sanitizer 包装器 `CC=sancc`（`-fsanitize=address,undefined`）均精确拒绝 `.a` 并回退源码编译 `dawn_rt.c`。

## 4. 验收与负控矩阵

1. **白盒正控（`selfhost/src/c/rtarchive.dawn` 与 `selfhost/src/nmain.dawn`）**：
   - 单文件无 `.o` 缓存模式（`cache_dir = None`）命中 `libdawn_rt_core.a`，验证 `dawn_rt.c` 未写出且未编译，链接器直接接收 `libdawn_rt_core.a`；
   - 项目缓存模式（`cache_dir = Some(...)`）与多能力域（`core + net`）命中，验证 `libdawn_rt_net.a` 排在 `libdawn_rt_core.a` 之前且跳过对应 `.c` 编译。
2. **白盒与端到端负控（Fail-Closed）**：
   - 篡改 `.a` 单字节、伪造非 `!<arch>\n` 魔数、路径穿越文件名 `../evil.a`；
   - 切换优化等级（`-O2` -> `-O0`）、切换 `DAWN_NO_INLINE_RC=1`、切换 Sanitizer 包装器 `CC=/tmp/.../sancc`、修改运行时源码/头摘要、`wasm = true` 目标；
   - 以上全部场景均验证未命中预编译 `.a` 并安全回退源码编译。
3. **跨仓与门禁边界**：
   - 不修改 `runtime/c/dawn_rt_gpu_cuda.c` 或 `std/{bytes,gpu,narrow}.dawn`，`scripts/tile-gpu-diff/inputs.py HEAD` 保持零漂移且 `66/66 PASS`；
   - `native-fixpoint.sh`（`A == B == C`）、`selfhost-prev-diff.sh`（零新增 `Emit-Change`）、`method-size-gate.py`、`native-selfhost-tests.sh`、`dawn test selfhost`、`doc-check.py` 全绿。

## 5. 不做的（理由）

1. **Stage 1 不删除 `selfhost/src/embed/stdsrc.dawn` 与 `selfhost/src/embed/rtsrc.dawn`**：当前自举种子仍为 `v0.107.0` native `seq3`，`scripts/native_seed/qualification.py` 的 `Q2`/`Q6` 与独立二进制冒烟仍依赖内嵌后备；彻底移除 1.52 MB 内嵌属于 P2-5，须等待新种子发版晋级后执行。
2. **不在 `dawnc` 内部调用 `ar` 动态构造 `.a`**：项目级增量复用已有成熟的 `<project>/.dawn/cache/cc/v1/<key>.o` 缓存，`.a` 预编译归档面向工具链前缀与多项目共享场景，由独立构建脚本 `scripts/build-rt-archives.py` 确定性生成，避免在 `dawnc` 运行期引入对 `ar` 二进制的新外部依赖。
3. **不对 `wasm32-wasi` 启用本机制**：WASI 构建涉及 `--target` 三元组探测、C++ 异常垫片（`dawn_rt_wasi_eh.cc`）与异常标签单元（`dawn_rt_wasi_tag.c`），且运行频率远低于本地 native 开发循环，暂保持独立源码路径以避免跨目标 ABI 复杂度。
4. **不将预编译归档混入 `scripts/native_seed/builder.py` 的 `S -> A -> B -> C` 冷自举链**：冷自举链由 `scripts/cc-units.sh` 从源码直接编译以确保确定性固定点与资格可复现性，绝不引入外部预编二进制依赖。
