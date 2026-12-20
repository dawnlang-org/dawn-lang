# C 后端直接自尾调用循环化与 Perceus 槽位瘦身设计

> 状态：**current**，C 后端直接自尾调用（含 `CImpl` 特质实现方法）循环降级、Perceus `CSLoop`/`CSAssign` 槽位瘦身与 500 万层 512 KiB 栈验证设计。

## 1. 背景与现状审计

Dawn 语言规范 §12.4 承诺自递归尾调用编译为循环、不增长调用栈。实测审阅 `selfhost/src/ir/lower.dawn`、`selfhost/src/c/rc.dawn` 与 `selfhost/src/c/emitc.dawn` 后，当前链路存在三处具体缺口：

1. **特质实现方法（`CImpl`）未做自尾调用循环降级**：`ir/lower.dawn` 仅对 `f.impl_of == None && f.default_of == None` 的普通顶层函数与局部命名函数构造 `SelfCtx`；自尾递归的 `impl` 方法直接发射 C 递归调用，在 `ulimit -s 512`（512 KiB 栈）下深递归立即栈溢出崩溃。
2. **开放自尾循环末尾残留不可达死 `dawn_drop`**：`c/rc.dawn` 的 `completes` 未识别无 `CBreak` 的开放 `CSLoop`，将其视为可顺序流出，导致 `rc_fn` 的 `seal` 在每个自尾循环的 `L_end:` 之后追加永远不可达的 `dawn_drop(dawn_own[...]);`。
3. **自尾循环每次迭代对每个引用参数多占 1 个 `dawn_own` 槽位与 1 次 `dawn_take`**：`self_tail_jump` 将新参数先求值到临时变量 `CSLet(t, ty, v)` 再执行 `CSAssign(p, CLocal(t, ty))`；`c/rc.dawn` 的 `CSAssign` 分支对任何引用右值都无条件再分配第二个临时变量 `t2`，令每次迭代多走一次 `dawn_own[t2] = dawn_take(&dawn_own[t]); dawn_drop(p); p = dawn_take(&dawn_own[t2])`，同时膨胀 `DAWN_OWN_FRAME` 槽位数组体积。

本设计全部收敛在 C 后端（`selfhost/src/c/`），对非自尾递归函数的生成 C 代码与 JVM 后端字节码均零改动。

## 2. 降级范围与安全边界

在 `c/cdriver.dawn` 中，紧随 `unalias.elim_module` 之后、`infer.infer_modes` 与 `rc.rc_module` 之前运行 `rc.elim_self_tail_calls`：

### 2.1 函数级前置条件

仅当 `CFun` 满足以下全部条件且体内存在至少一处合法直接自尾调用时才改写，否则原样返回：

1. 非测试函数（`not f.is_test`）、无闭包捕获（`len(f.captures) == 0`）、非特质默认方法（`f.default_of == None`）；
2. 函数体不直接包含 `ctl` 运行时原语（`ctl_run`、`ctl_perform`、`ctl_resume`、`ctl_discard`、`ctl_enter`、`ctl_yield`）；
3. 支持两类静态直接目标：`f.impl_of == None` 时匹配 `CDirect(f.owner, f.name)`，`f.impl_of == Some((tid, subject))` 时匹配 `CImpl(f.owner, tid, subject, f.name)`。动态闭包调用（`CDynamic`）、字典槽分发（`CMethod`）与默认方法（`CDefault`）一律不参与。

### 2.2 调用点级前置条件

处于函数尾位置（函数体根、`CIf` 尾分支、`CBlock` 尾表达式或 `Unit` 末语句、`CReturn` 内层、尾位置 `match` 一次性循环的臂赋值加 `CBreak`）的 `CCall(callee, args, _, site)` 必须同时满足：

1. `callee` 精确匹配当前函数自身；
2. 实参数量等于 `len(f.params) + len(f.dicts) + len(f.evs)`；
3. 全部字典实参逐位等于 `CLocal(f.dicts[j].sym, _)`（不变字典，拒绝变字典多态递归）；
4. 全部效果证据实参逐位等于 `CLocal(f.evs[j].sym, _)`（不变证据，绝不跨越 `handle` / `try` 处理器边界）。

### 2.3 参数同步求值与跳转语义

对命中的自尾调用：

1. 先按源码顺序将全部发生变化的实参求值并绑定到新临时符号 `CSLet(t_i, p_i.ty, arg_i)`，确保 `f(b, a)` 等跨参交换在覆写任何形参前完成读取；
2. 对于原样传递自身的形参（`arg_i == CLocal(p_i.sym, _)`），跳过冗余临时变量与 `CSAssign`，允许 `infer.dawn` 在该形参全函数均未被重赋值时继续保持 `CBorrowed`；
3. 依次发出 `CSAssign(p_i.sym, CLocal(t_i, p_i.ty))` 更新形参；
4. 若原 `CCall` 带有源码位点 `CAt(...)`，发出零成本标记 `CSDiscard(CIntrinsic("__tail_site", ...))` 以保留 `.dawnmap` 映射；
5. 以 `CContinue(tail_lid)` 跳回外层 `CSLoop(tail_lid, CReturn(Some(body1)), None)` 的循环头。

## 3. Perceus RC、`DAWN_OWN_FRAME` 与 `.dawnmap` 契约

1. **所有权与借用自动对齐**：`elim_self_tail_calls` 运行在 `infer.infer_modes` 之前，凡在自尾循环中被 `CSAssign` 覆写的引用形参，均由 `infer.dawn` 的 `dm_stmt(CSAssign)` 自动标为 `COwned`，再由 `rc.rc_module` 统一插入精准的 `CSDrop`/`CDup` 并通过内置形式化校验 `rc_check`。
2. **循环内局部变量释放与异常退栈安全**：`rc.dawn` 对 `CContinue(tail_lid)` 调用 `unwind(st, tail_lid)`，在 `goto L_step;` 之前逐一释放当前迭代新创建的全部拥有局部并把对应 `dawn_own[idx]` 置 `NULL`。每次 `CSAssign` 的 `CSDrop(sym)` 同样同步清零 `dawn_own[idx_sym] = NULL`，再经 `dawn_take` 原子移入新值。当迭代中途触发 `raise` / `panic` 强制退栈时，`DAWN_OWN_FRAME` 清理函数仅释放当前存活迭代的形参与局部，绝不触碰已释放槽位，零双重释放、零泄漏。
3. **`completes(CSLoop)` 与 `CSAssign` 单槽直传**：
   - 在 `rc.dawn` 的 `completes` 中对 `CSLoop(lid, body, _)` 判定 `not jumps(body, lid, true, false)` 即返回 `false`，消除开放自尾循环末尾不可达的死 `dawn_drop`；
   - 在 `rc.dawn` 的 `CSAssign` 中，当重写后的右值 `v1` 已是独立拥有局部 `CLocal(src, _)`（`src != sym` 且 `src` 不在 `views`、`borrowed_syms`、`dict_syms`）时，直接发射 `[CSDrop(sym), CSAssign(sym, v1)]`（或在旧值已被消费时仅发射 `[CSAssign(sym, v1)]`），消除多余临时 `dawn_own` 槽位与额外 `dawn_take`。
4. **`.dawnmap` 与 `quiet` 保真**：`emitc.dawn` 将 `__tail_site` 渲染为单行注释 `/* tailcall <sym>() */` 并通过 `note_call` 登记语句级行号，满足 `scripts/c-map/check.py` 的 `same`/`paired`/`named`/`units` 全部规则；`quiet.dawn` 与 `null_ref` 并列豁免 `__tail_site`，确保纯自尾函数仍使用无清理扫描开销的 `DAWN_QUIET_FRAME`。

## 4. 实测验证数据

在本地 x86_64 Linux 上，将进程栈（`ulimit -s 512`）与 Dawn 运行时工作线程栈（`DAWN_STACK_BYTES = 512 KiB`）同时收紧至 512 KiB，运行包含以下 5 项场景的端到端程序，每项执行 **5,000,000 次迭代**（负控验证：同一 512 KiB 栈下普通非尾递归 20,000 层立即触发 `SIGSEGV`，`rc=139`）：

1. 纯数值累加器 `sum_acc(5_000_000, 0)` -> `12500002500000`；
2. 多参数跨参交换 `swap_args(5_000_000, "first", "second")` -> `"first"`（`DAWN_QUIET_FRAME` 槽位数由 7 降至 5，零死 `dawn_drop`）；
3. 堆分配 `String`/`List`/Record 构造并释放旧值 `alloc_loop(5_000_000, ...)` -> `5000001`；
4. 特质实现方法直接自尾调用 `Stepper[Counter].step(..., 5_000_000)` -> `5000000`（原为 C 递归调用，在 512 KiB 栈下崩溃，现降级为 `for (;;)` 与 `goto L0_step;` 循环）；
5. 递归中途（第 2,500,000 层）携活跃拥有局部触发 `ctl` 效果中止退栈 `raise_mid(...)` -> `"caught:boom_rxxxx_keep_2500000"`。

| 工具链与配置 | 迭代深度 | 栈上限 | 墙钟耗时 | 峰值 RSS | 结果 |
|---|---|---|---|---|---|
| `gcc -O0` | 5,000,000 | 512 KiB | 1.91 s | 2,140 KiB | PASS (`rc=0`) |
| `gcc -O2` | 500,000 | 512 KiB | 0.08 s | 2,472 KiB | PASS (`rc=0`) |
| `gcc -O2` | 5,000,000 | 512 KiB | 0.84 s | 2,356 KiB | PASS (`rc=0`, 10x 深度 RSS 零增长) |
| `clang-20 -O0` | 5,000,000 | 512 KiB | 3.05 s | 2,724 KiB | PASS (`rc=0`) |
| `clang-20 -O2` | 5,000,000 | 512 KiB | 1.38 s | 2,704 KiB | PASS (`rc=0`) |
| `clang-20 -O2` + ASan/UBSan/LSan | 5,000,000 | 512 KiB | 13.10 s | 667,852 KiB (含 ASan shadow) | PASS (`rc=0`, 0 泄漏/0 UAF/0 UB) |
| `gcc -O2` + ASan/UBSan/LSan | 5,000,000 | 512 KiB | 10.70 s | 656,192 KiB (含 ASan shadow) | PASS (`rc=0`, 0 泄漏/0 UAF/0 UB) |
| 负控非尾递归 (`gcc -O0`) | 20,000 | 512 KiB | < 0.05 s | N/A | 预期崩溃 (`SIGSEGV`, `rc=139`) |

## 5. 同签名互递归 `DAWN_MUSTTAIL` 渐进优化

在直接自尾调用循环化之上，本设计对满足严格 C 原型一致性的跨函数互递归尾调用提供渐进式 `DAWN_MUSTTAIL` 发射（不改变非互尾函数代码，不要求全局 ABI 擦除）：

### 5.1 可移植宏（`runtime/c/dawn_rt.h`）

在 `runtime/c/dawn_rt.h` 新增 fail-closed 宏 `DAWN_MUSTTAIL`：

- 非 Wasm 平台的 Clang 且 `__has_attribute(musttail)` 时展开为 `__attribute__((musttail))`；
- Wasm/WASI 仅当同时定义了 `__wasm_tail_call__`（显式开启 `-mtail-call`）且 `__has_attribute(musttail)` 时展开，默认 WASI 展开为空宏；
- GCC 15+ 且 `__has_attribute(musttail)` 时展开，GCC 14 及以下（含当前系统 GCC 13）展开为空宏，确保在 `gcc`、`clang-20` 与默认 WASI 下零编译错误、零告警。

### 5.2 编译器五项 fail-closed 判定条件

仅当以下五项条件同时成立时才发射 `DAWN_MUSTTAIL return ...`：

1. **尾位置直接跨函数调用**：目标为 `CDirect` 或 `CImpl` 且非自调用（自调用已降为循环）；排除 `CDynamic`、`CMethod`、`CDefault`、带闭包捕获的函数、测试函数、返回 `Never` 的函数及直接含 `ctl_*` 原语的函数；
2. **C 原型逐位严格一致**：在 `emit_units` 汇总全程序 `fn_shapes: Map[String, CFnShape]`，精确比对调用者与被调者发射后的返回 C 类型及全部参数 C 类型列表（覆盖值类型、指针、`dawn_unit`、`dawn_dict*` 与效果证据参数），任意不匹配立即拒绝；
3. **Perceus `drop-before-tail-call` 前置**：`c/rc.dawn` 仅对体内存在同签名互尾调用的函数开启 `tail_hoist`，将与尾调用借用实参无关的局部拥有变量 `CSDrop` 前置到尾调用之前（并支持穿透 `CIf` 尾分支与 `CReturn`）；若尾调用存在调用后借用临时释放（`intr_args` 产生的 `temps`）或借用参数依赖待释放符号，保守不标 `musttail`；
4. **零活动 `cleanup` 作用域（Quiet 直发与 T4b 内层块）**：
   - 无拥有槽位或 `DAWN_QUIET_FRAME`（无 `cleanup` 属性）函数在清零 `dawn_own[0] = 0`（并跑 `DAWN_OWN_ASSERT_CLEAR()`）后直接发射 `DAWN_MUSTTAIL return callee(...);`；
   - 非 `quiet` 函数（含 `DAWN_OWN_FRAME` 的 `__attribute__((cleanup(dawn_own_drop)))`）采用 T4b 内层块布局：在外层无 `cleanup` 作用域声明参数传递槽 `dawn_tc_a0..aK`，将 `DAWN_OWN_FRAME` 与函数体放入内层 `{ ... }` 块；尾调用前求值实参写入 `dawn_tc_a*`，执行 `DAWN_OWN_ASSERT_CLEAR(); dawn_own[0] = 0; goto dawn_tail_<id>;` 退出 `cleanup` 作用域后，在块外 `dawn_tail_<id>: ;` 处发射 `DAWN_MUSTTAIL return callee(dawn_tc_a0, ...);`。若实参求值或前序路径触发 `raise`，内层 `DAWN_OWN_FRAME` 正常退栈清理全部活跃拥有槽，零泄漏零双重释放；
5. **非互尾函数零变更**：无同签名互尾调用的函数完全走原路径，零字节变化，零 `Emit-Change`。

### 5.3 互递归 5,000,000 层 512 KiB 栈实测矩阵

在本地 x86_64 Linux 上，同样将 `ulimit -s 512` 与 `DAWN_STACK_BYTES = 512 KiB` 同时收紧至 512 KiB，运行包含以下 5 项场景的互递归测试程序（前 4 项均执行 5,000,000 次跨函数互尾跳）：

1. 2 参纯标量互递归 `even2`/`odd2`（5,000,000 层 -> `7500000`）；
2. 堆分配 `String`/Record 且含尾调用前释放旧拥有参数的互递归 `even_heap`/`odd_heap`（5,000,000 层 -> `k_1:5000000`，T4b 内层块 + `drop-before-tail-call`）；
3. 9 参数同签名含栈传参槽与轮转交换的互递归 `even9`/`odd9`（5,000,000 层 -> `36`）；
4. 非 `quiet` T4b 内层块 `DAWN_OWN_FRAME` 互递归 `even_raise`/`odd_raise`，在第 2,500,000 层携活跃拥有局部触发 `ctl` 效果中止退栈（-> `caught:boom_eoeoeoeoeoeoeo_keep_e_2500000_u_1`）；
5. 异签名互递归安全回退 `mismatch_a(2 参)`/`mismatch_b(3 参)`（验证零 `DAWN_MUSTTAIL` 发射，零编译错 -> `400`）。

| 工具链与配置 | 互递归深度 | 栈上限 | 墙钟耗时 | 峰值 RSS | 结果 |
|---|---|---|---|---|---|
| `clang-20 -O0` + `DAWN_OWN_CHECK` | 5,000,000 | 512 KiB | 1.54 s | 2,640 KiB | PASS (`rc=0`, 每次跳转零残留槽) |
| `clang-20 -O2` | 500,000 | 512 KiB | 0.06 s | 2,668 KiB | PASS (`rc=0`) |
| `clang-20 -O2` | 5,000,000 | 512 KiB | 0.69 s | 2,744 KiB | PASS (`rc=0`, 10x 深度 O(1) RSS) |
| `clang-20 -O2` + ASan/UBSan/LSan + `DAWN_OWN_CHECK` | 5,000,000 | 512 KiB | 5.75 s | 486,192 KiB (含 ASan shadow) | PASS (`rc=0`, 0 泄漏/0 UAF/0 UB) |
| `gcc -O2 -Wall -Werror`（`-Wno-unused-label`） | 500,000 | 默认栈 | < 0.1 s | 正常 | PASS (`DAWN_MUSTTAIL` 退化为空宏，零告警零报错) |

## 6. 不做的（理由）

1. **不做异签名互递归强行 ABI 擦除或 trampoline**：会破坏普通直调的寄存器传参与借用推断收益；异签名互递归在检测到原型不同时严格回退为普通调用。
2. **不做动态闭包（`CDynamic`）、字典槽（`CMethod`）与默认方法（`CDefault`）循环化或 `musttail`**：被调目标或擦除适配器边界在调用点静态未知。
3. **不改动 JVM 后端与 `ir/lower.dawn`**：本改动严格收敛在 C 后端与 `runtime/c/dawn_rt.h`，保证 JVM 字节码与现有非自尾/非互尾 C 函数输出零变动、零 `Emit-Change`；`lower.dawn:4084` 对变字典多态递归的独立守卫另案跟进。
4. **不做跨 `ctl` 挂起点或 `handle` 边界的尾调用合并**：跨越处理器安装或续延捕获点改变运行时控制栈语义，必须保留显式调用边界。
