# 原生运行时 `dawn_drop_slow` 热路径优化与无硬顶柔性 `dawn_dict` 设计

> 状态：current（基于 `origin/feat/runtime-domain-tls` `39b5a9b26`；热点实测出处见主干后 PR #1190 剖面与运行时上限审计）

## 1. 背景与目标

基于 `origin/main` 的 `1,000 Hz` `SIGPROF` 符号级剖面与运行时硬上限审计暴露了两项高回报、低侵入的 C 运行时问题：

1. **`dawn_drop_slow` 与 `dawn_ws_push` 合计占纯编译器 CPU `31.54%`**（`dawn_drop_slow` `23.79%` + `dawn_ws_push` `7.75%`）：
   - 既有 `dawn_drop_slow` 即使遇到 `rc == 1` 的无子指针叶对象（`DAWN_K_STR`、`DAWN_K_BOX`、`DAWN_K_BYTES`、`DAWN_K_I64BUF`、`DAWN_K_F64BUF`、空指针位掩码的 `DAWN_K_ADT`/`DAWN_K_CLO`）以及仅引用共享缓冲的 `DAWN_K_ARRAY` 外壳，也完整初始化 `dawn_ws`（32 槽栈数组）并经历入栈、出栈与二次分派；
   - 扫描容器子节点时，对每一个共享子节点（`child->rc > 1` 或 `DAWN_IMMORTAL`）都无条件执行非内联 `dawn_ws_push` 入栈、下一轮出栈后再减 1 跳过；
   - `DAWN_K_ADT` 与 `DAWN_K_CLO` 使用逐字段循环调用 `dawn_mask_bit`，无法跳过连续非指针标量槽。
2. **`DAWN_DICT_MAX = 16` 静默溢出隐患与 `272 B` 固定膨胀**：
   - `runtime/c/dawn_rt.h` 中 `struct dawn_dict` 内联定长 `void *slots[16]` 与 `struct dawn_dict *args[16]`，使单个字典体积高达 `272 B`（x86_64）；
   - `runtime/c/dawn_rt.c` 的 `dawn_dict_new` 声明定长栈数组 `dawn_dict *args[DAWN_DICT_MAX]` 且未检查 `nargs > 16`，在超过 16 个条件 `impl` 子字典时直接触发 C 栈/堆缓冲溢出，超过 16 个方法的 trait 则无法通过 C 静态初始化编译，阻塞大记录 `derive Product` 与后续多参数泛型路径。

## 2. `dawn_drop_slow` 热路径优化设计

在保持 `dawn_hdr.rc` 100% 非原子、零改动 ASan/LSan 账本与全部 `imm-contract` / `rc-contract` 变异锚点的前提下，对 `runtime/c/dawn_rt.c` 做三处精确优化：

1. **叶对象与共享缓冲数组外壳零工作列表直释**：
   - 在 `dawn_drop_slow` 通过既有 `h0->rc > 1` 递减快路径后，对 `h0->rc == 1` 的 `DAWN_K_STR`、`DAWN_K_BOX`、`DAWN_K_I64BUF`、`DAWN_K_F64BUF`、`DAWN_K_BYTES`、空掩码 `DAWN_K_ADT` / `DAWN_K_CLO` 直接记账并释放回 Slab，零 `dawn_ws` 栈帧开销；
   - 对 `DAWN_K_ARRAY` 外壳，先释放外壳并直接检查其 `buf`：若 `buf->h.rc > 1` 则原地递减（非 `DAWN_IMMORTAL`）后立即返回；仅当 `buf->h.rc <= 1` 时将 `p = buf` 交由下方工作列表回收，消除持久向量 / HAMT 短命数组外壳的绝大部分工作列表建立开销。
2. **拆分 `dawn_ws_grow` 冷路径并让 `dawn_ws_push` 在释放模式下内联快减共享子节点**：
   - 将极少触发的堆扩容抽离为冷辅助函数 `dawn_ws_grow`，保持 `dawn_ws_push` 函数头与 `if ((p == NULL) | dawn_is_imm(p))` 守卫逐字不变（完整保留 `imm-contract` P5 变异锚点及全部 4 项矩阵红灯）；
   - 在 `dawn_ws` 中增加编译期常量 `bool drop`（`dawn_immortal` 置 `false`，`dawn_drop_slow` 置 `true`）：释放模式下，若非空非立即数子节点的 `rc > 1`，直接原地递减（非 `DAWN_IMMORTAL`）并返回，仅当 `rc <= 1`（真正待释放或触发误用诊断）时才压入 `s->items`。在 `-O2` 下编译器对静态 `dawn_ws_push` 执行常量传播与内联，彻底消除共享子节点的入栈/出栈与跨函数调用开销。
   - 首个待释放根节点直接作为循环首项 `q = p` 处理，省去根节点自身的一次入栈与出栈。
3. **`__builtin_ctzll`（带可移植 C11 回退）位掩码迭代**：
   - 新增内联辅助 `dawn_ctz64`，对 `DAWN_K_ADT`（窄掩码 `<= 64` 与宽掩码 `> 64`）与 `DAWN_K_CLO` 使用 `m &= m - 1` 仅迭代置位指针槽，彻底跳过所有标量字段与未置位槽（同时按 `nfields`/`ncap` 截断掩码上界，杜绝越界读）。

## 3. 无硬顶柔性 `dawn_dict` 设计

彻底移除 `DAWN_DICT_MAX` 硬上限并将 `sizeof(dawn_dict)` 从 `272 B` 缩至 `32 B`（x86_64，精确缩容 `8.5x`；wasm32 从 `136 B` 缩至 `16 B`，同样 `8.5x`）：

1. **数据结构与构造接口（`runtime/c/dawn_rt.h`）**：
   ```c
   typedef struct dawn_dict {
     int32_t nslots;
     void *const *slots;
     int32_t nargs;
     struct dawn_dict *const *args;
   } dawn_dict;

   dawn_dict *dawn_dict_new(const dawn_dict *tmpl, int32_t nargs,
                            dawn_dict *const *args);
   ```
   并在 `runtime/c/dawn_rt.c` 加入 `_Static_assert(sizeof(dawn_dict) <= 32, ...)` 锁定体积回退。
2. **连续尾部分配与零 `va_list`（`runtime/c/dawn_rt.c`）**：
   - `dawn_dict_hash` 与 `dawn_dict_same` 保持逐字不变（100% 保留 `rc-contract` 全部字典驻留变异锚点）；
   - `dawn_dict_new` 校验 `nargs >= 0` 后直接用调用方传入的 `args` 数组查询驻留表，未命中时单次连续分配 `sizeof(dawn_dict) + (size_t)nargs * sizeof(dawn_dict *)`，将 `d->args` 指向 `d + 1` 并 `memcpy` 实参指针，兼顾任意 `nargs`（含 `> 16`）与 `dawn_domain_destroy` 的单次 `dawn_free` 回收，零泄漏、零缓冲溢出。
3. **最小 C 发射对齐（`selfhost/src/c/emitc.dawn` 两处，共约 15 行）**：
   - `dict_line`（`L1891-1906`）：静态字典定义改为单行 C11 文件作用域复合字面量 `dawn_dict <sym> = { N, (void *const[]){ ... }, 0, NULL };`（0 槽发射 `{ 0, NULL, 0, NULL }`），完整保留 `scripts/dict-owner-contract/run.sh` 对 `^dawn_dict ` 行的归属校验；
   - `CDictApply`（`L1095-1104`）：改为 `dawn_dict_new(&<sym>, N, (dawn_dict *const[]){ d0, ... })`（0 参传 `NULL`）；`CMethod` 的 `->slots[idx]` 与 `CDictArg` 的 `->args[idx]` 零改动。

## 4. 固定单核配对 A/B 实测与门禁验证

在 Linux x86_64 固定空闲单核（`taskset -c 17`，100.0% 空闲）上，以同一 `clang 18.1.3`（`-std=c11 -O2 -DDAWN_RT_INLINE_RC`）构建精确基线 `39b5a9b26` 与本分支配对二进制，交替顺序执行 5 至 7 轮取中位数：

| 工作负载 | 配对轮次 | 基线 `39b5a9b26`（Wall / User） | 本分支（Wall / User） | Wall 加速比 | User CPU 加速比 | 输出等价性 |
| :--- | :---: | :--- | :--- | ---: | ---: | :--- |
| `dawnc emitc selfhost/src/nmain.dawn` | 5 | `19,873.1 ms` / `19,230.7 ms` | `16,735.8 ms` / `16,152.7 ms` | **1.1875x（-15.79%）** | **1.1906x（-16.01%）** | 572,362 行 C 中仅 139 行 `dawn_dict` 语法变动，二次运行逐字节一致 |
| `rbtree`（`slab-bench` 3 轮） | 7 | `123.40 ms` / `117.68 ms` | `108.22 ms` / `100.91 ms` | **1.1402x（-12.30%）** | **1.1661x（-14.25%）** | 校验和完全一致 |
| `binarytrees`（深度 16） | 7 | `285.14 ms` / `279.15 ms` | `264.36 ms` / `258.97 ms` | **1.0786x（-7.29%）** | **1.0779x（-7.23%）** | 校验和完全一致 |
| `packages/web` Keep-Alive（64 纤程 x 200 请求） | 7 | `613.59 ms`（20,861 req/s） / `446.62 ms` | `585.06 ms`（21,878 req/s） / `427.99 ms` | **1.0488x（-4.65%）** | **1.0435x（-4.17%）** | 12,800/12,800 请求全部 200 OK |

全套多工具链、消毒器、自举固定点与运行时契约结果：

- **三工具链 `-Wall -Wextra -Werror`**：`gcc 13.3.0`、`clang 18.1.3`（普通 + `-DDAWN_RT_INLINE_RC` + `rc_test.c`）与 `wasi-sdk-34` 零告警编译通过。
- **跨上限回归与内存安全**：`rc_test.c` 与 `domain_tls_test.c` 新增 24 槽/24 参（`> 16`）字典驻留与尾槽独立键控测试，在普通、ASan+UBSan+LSan 与 TSan 下全绿；端到端 20 方法 Dawn trait（`Wide20`，调用槽 0、16、19）在原生 ASan+UBSan+LSan 下零溢出零泄漏通过。
- **六大运行时契约与自举**：`rc-contract`（全部 34 变异体）、`rc-mode-contract`、`ctl-live-contract`、`imm-contract`（16 运行时 + 1 发射器变异体，含 `ws-push-ignores-imm` 全部 8 项红灯）、`adt-reuse-contract`、`dict-owner-contract`、`wasm-dom-contract/retained.sh`（JVM + wasm + 全变异击杀）与 `native-fixpoint.sh`（`A == B == C` 逐字节固定点）全部通过。
- **编译器与标准库测试**：`native-selfhost-tests.sh`（1,041/1,041）、`native-asan-tests.sh`（`std` 301/301 + `packages/web` 117/117，零泄漏）、`pub-doc-check`（19/19）、`doc-check`、`gatemap --check`、`steps_lock`、`anchor-guard`、`mutation-anchor-preflight`（1,034 处）与 GPU 台账摘要 `3e193be15c00`（30/30 PASS）全绿。

## 5. 不做的（理由）

1. **不将 `dawn_hdr.rc` 改为原子引用计数或引入跨核共享普通堆对象**：普通对象 RC 100% 保持非原子，跨核通信继续由 Share-Nothing Domain + 显式 `SharedBytes` 承担，确保零单线程原子 RC 税。
2. **不改动 `dawn_adt_reset_masked`、`dawn_sl_put` 与 `dawn_dict_hash`/`dawn_dict_same` 的契约锚点代码**：上述区域承载 `rc-contract` 与 `adt-reuse-contract` 全部变异体锚点；本次优化聚焦收益最大的 `dawn_drop_slow` 与 `dawn_dict` 布局，避免无谓漂移锚点。
3. **不在 `dawn_dict_new` 保留旧版变参兼容垫片**：仓库严守零兼容层纪律，全仓仅有 `emitc.dawn`、`rc_test.c` 与 `domain_tls_test.c` 三处调用点，一次性切换到强类型数组参数更干净且彻底消除 `va_list` 寄存器保存开销。
4. **不更改 `DAWN_CTL_MAX_ARGS = 7`**：该上限已在 `passes.dawn` 编译期与 `dawn_rt.c` 运行期双层防御并与 JVM `Fn0..Fn9` 对称，无需扩容。
