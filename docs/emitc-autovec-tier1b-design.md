# Native C 后端 Tier-1b：`F64Buf`/`I64Buf` 循环边界外提与 `restrict` 自动向量化设计

> 状态：**current**，对应 `selfhost/src/c/emitc.dawn` 对 `F64Buf@s` 与 `I64Buf@s` 规范计数循环的自动向量化友好代码生成改造，零语言语法变更、零 `runtime/c/` 改动、零新 `Emit-Change`。

## 1. 背景与 `-Rpass-missed` 实测诊断

在 AMD Ryzen 7 9700X（Zen 5 8C/16T，AVX-512，L2 Copy 实测屋顶 `321.97 GB/s`，L3 4 MiB 只读实测屋顶 `145.90 GB/s`，DRAM Copy 实测屋顶 `35.15 GB/s`）上，用 `clang-18 -O2 -march=native -fwrapv -fno-strict-aliasing -ffp-contract=off -Rpass=loop-vectorize -Rpass-missed=loop-vectorize -Rpass-analysis=loop-vectorize` 审计 7 类代表性 Dawn 程序的生成 C 代码（`sha2`、`json`、`web/wire`、`safetensors`、`inflate`、`regex` 以及 `F64Buf@s`/`I64Buf@s` 数值核探针），结果显示：

- **294 条热循环中仅 1 条向量化（`0.34%`），293 条未向量化（`99.66%`）**。
- 687 条 `-Rpass-analysis` 失败归因中，前两大根因合计占 **`66.8%`**：
  1. **非归约循环携带值 / 指针别名不明确（`38.3%`，263 条）**：缓冲以擦除 `void*` 传递，经 `buf->data` 二级间接寻址，加上全局 `-fno-strict-aliasing` 与缺少 `restrict` 修饰，C 编译器无法证明读写缓冲的数据区互不重叠，也无法证明写入不会覆盖 `buf->len`。
  2. **循环迭代次数不确定（`28.5%`，196 条）**：每次 `std/mem` 访问都在循环体内展开 `if ((uint64_t)i >= (uint64_t)b->len) dawn_f64buf_oob(i, b->len);`，形成逐迭代早退分支；此外在 `mem.with_mem` 闭包体内，每次 `mem.f64_at`/`mem.f64_set`/`mem.at`/`mem.set` 还伴随一次临时 `dawn_dup`/`dawn_ev_get_scoped`/`dawn_drop` 块包装（尽管 `std/mem` 读写函数在运行时从不使用该证据参数）。
  3. 其余归因依次为：不可向量化指令（RC/panic/整数除法，13.7%）、不可 if-convert 的控制流（8.9%）、循环内 `switch`（7.0%）及不可向量化调用（3.6%）。

## 2. Tier-1b 三项精准 `emitc.dawn` 改造

本阶段仅修改 `selfhost/src/c/emitc.dawn`，不改变任何语言语法、类型规则、Core IR 节点或 `runtime/c/` 头文件，且严格保持全部安全编译选项（`-fwrapv -fno-strict-aliasing -ffp-contract=off`）。

### 2.1 规范计数循环识别与缓冲载荷指针外提

在 `emit_stmt` 处理 `CSLoop(id, body, step)` 时，识别两类由 `ir/lower.dawn` 产生的规范计数循环（步长固定为 `+1`）：

1. **`while i < end { ...; i = i + 1 }` 形态**：`step == None`，循环体首句为 `CSIf(CUnary(CNot, CBinary(CLt, CLocal(iv, TyInt), end_expr, TyBool), TyBool), CBreak(id), None)`，尾句为 `CSAssign(iv, CBinary(CAdd, CLocal(iv, TyInt), CInt(1), TyInt))`（支持加法交换律）。
2. **`for x in lo..hi { ... }` 形态**：`step == Some(CBlock([CSAssign(iv, CBinary(CAdd, CLocal(iv, TyInt), CInt(1), TyInt))], None, TyUnit))`，循环体首句为同形退出条件，可选第二句为不可变归纳别名 `CSLet(alias, TyInt, CLocal(iv, TyInt))`。

上界 `end_expr` 必须为循环不变的纯标量（`CInt(_)` 或循环体内未改写的 `CLocal(end_sym, TyInt)`）。循环体内通过严格白名单校验，至少包含 1 处对循环不变 `F64Buf`/`I64Buf` 局部变量的索引访问（索引必须精确为 `iv` 或 `alias`），支持以下两种 Core IR 形态：

- **直接调用 / 内建形态**：`CCall(CDirect("std/mem", "f64_at" | "f64_set" | "at" | "set"), ...)` 与 `CIntrinsic("f64buf_at" | "f64buf_set" | "i64buf_at" | "i64buf_set", ...)`。
- **`with_mem` 内 RC 包装块形态**：`rc.dawn` 在 `mem.with_mem` 闭包内为 `std/mem` 读写调用生成的临时 `CBlock`（先 `CDup(buf)` 与 `ev_get_scoped`，调用 `std/mem` 读写函数，再对称 `CSDrop` 证据与临时缓冲槽）。因为 `std/mem.{at,set,f64_at,f64_set}` 在运行时从不读取其作用域键与证据参数，且缓冲指针在循环外已被持有，快路径中直接改写为缓存指针下标读写，同时完全消除每次迭代的 RC 引用计数与证据查表流量。

### 2.2 `no_overlap` 别名守卫与 `__restrict` 快路径 / 保守回退双分支

对通过全部安全白名单检查的循环，发射双分支 C 结构：

```c
{
  int64_t t_end = <end_expr>;
  if ((v_iv < t_end) && (v_iv >= INT64_C(0)) &&
      (t_end <= ((const dawn_f64buf*)(buf_0))->len) && ... &&
      ((void*)(w_i) != (void*)(b_j)) /* 写缓冲与任意其他不同缓冲符号成对判异 */) {
    const double * __restrict p_0 = ((const dawn_f64buf*)(buf_0))->data;
    double * __restrict p_1 = ((dawn_f64buf*)(buf_1))->data;
    for (; v_iv < t_end; v_iv = (v_iv + INT64_C(1))) {
      /* 纯标量与缓存指针直接读写，零边界分支、零 RC、零 note_call */
    }
  } else {
    /* 原样发射未优化的原始 CSLoop 循环体 */
  }
}
```

对只读缓冲符号发射 `const double * __restrict` / `const int64_t * __restrict`；对写入（含先读后写，如 `saxpy` 中的 `y`）缓冲符号发射单个 `double * __restrict` / `int64_t * __restrict`。同一缓冲符号在循环内既读又写时共享同一根 `__restrict` 指针。

### 2.3 白盒与端到端正负控验证

在 `selfhost/src/c/emitc.dawn` 内联测试与端到端契约测试中覆盖：

- 合法数值核：`saxpy`、`dot`、`isum`、`scale`、`copy`（覆盖 `while` 与 `for i in lo..hi`，覆盖独立函数与 `mem.with_mem` 内联闭包）。
- 边界与负控：空范围（`start >= end`，含 `start < 0` 或 `end > len` 时的空范围不 panic）、负起点（`start < 0` 且 `start < end` 精确 panic 且消息逐字一致）、上界越界（`end > len` 精确在首个越界下标 panic，并保留越界前已发生的部分写入供 `catch_panic` 观测）。
- 自重叠与多缓冲别名：`saxpy(a, x, x, n)` 与 `copy(x, x, n)` 命中 `else` 保守分支，零 C11 `restrict` UB 且结果逐比特一致；`dot(x, x, n)` 无写入，允许直接进入只读快路径。

## 3. 精确越界 panic 等价性与安全不变量证明

本优化遵守以下 5 条严格安全不变量，任一条件不满足即退回原样发射：

1. **数组越界与归纳变量无溢出不变量**：进入快路径前已检查 `0 <= v_iv < t_end <= buf_k->len`。由于所有 Dawn 缓冲长度均满足 `0 <= len <= 2^31 - 9 < INT64_MAX`，循环内 `v_iv` 始终严格落在 `[0, buf_k->len)` 内，既无越界访存，且 `v_iv + 1` 永不溢出 `int64_t`。
2. **精确越界 panic 与部分写入等价不变量**：若任意一次迭代存在越界（`v_iv < 0` 或 `t_end > buf_k->len`），外提守卫在执行任何写入之前即求值为 `false`，直接进入 `else` 原始循环分支按迭代逐一执行。因此首个越界下标、panic 报错文案以及 `catch_panic` 捕获异常后观测到的部分写入状态，与未优化版本 100% 逐比特一致。
3. **空范围零副作用不变量**：当 `v_iv >= t_end` 时，守卫首项 `(v_iv < t_end)` 短路为 `false`，直接走 `else` 分支并在 0 次迭代后退出，不会误触发越界检查。
4. **C11 6.7.3.1 `restrict` 零未定义行为不变量**：在 Dawn C 运行时中，每个 `dawn_f64buf` 与 `dawn_i64buf` 均为独立堆分配对象（柔性数组成员 `data[]` 内嵌于对象尾部，无子切片或内部指针）。因此任意写入缓冲 `w_i` 与另一不同缓冲符号 `b_j` 满足 `(void*)w_i != (void*)b_j` 时，二者的数据区间严格不相交；同一缓冲符号的读写共用同一根 `__restrict` 指针；纯只读循环无写入，故多个 `const T * __restrict` 允许指向同一对象。任何潜在写别名（`w_i == b_j`）均退回无 `restrict` 的 `else` 分支，彻底杜绝 C UB。
5. **纯度、数值语义与 `--map` 源码映射守恒不变量**：
   - 循环体白名单拒绝一切可抛异常、可分配、可修改外部状态或可提前跳转的构造（拒绝任意未列明 `CCall`/`CExtern`/`CIntrinsic`、拒绝 `TyInt` 的 `CDiv`/`CMod`、拒绝任何引用类型绑定与 `CReturn`/`CBreak`/`CContinue`/嵌套 `CSLoop`）。
   - `BufWrite` 仅允许作为顶层 `CSDiscard` 语句出现（确保 C 序列点分离，不与同表达式内读操作产生未指定求值序）。
   - 保持 `-fwrapv -fno-strict-aliasing -ffp-contract=off`，绝不对浮点归约插入 `#pragma clang loop vectorize(enable)` 或 `-ffast-math`，确保所有浮点与整数结果与未优化原生及 JVM 后端逐比特一致。
   - 快路径发射器从不调用 `note_call` / `note_intrinsic` / `note_fn_ref`，原始 `CSLoop` 完整保留在 `else` 分支中，因此 `scripts/c-map/check.py` 的 `same`、`paired`、`named`、`one-place`、`ordered`、`nested` 与 `units` 七条不变量全部天然满足。

## 4. 真实 Stage-B `dawnc` 编译产物 A/B 与 Roofline 实测

以下数据全部来自同机 AMD Ryzen 7 9700X（Zen 5 8C/16T，AVX-512，实测屋顶：L2 Copy `321.97 GB/s`、L3 `4 MiB` 只读 `145.90 GB/s`、DRAM Copy `35.15 GB/s`）上，用 `origin/main`（`880e290d0`）基线 Stage-B `dawnc` 与本分支 Stage-B `dawnc`（`b1:761c49d91cd9`）在统一 `clang-18 -O2 -march=native -fwrapv -fno-strict-aliasing -ffp-contract=off` 下编译同一份纯 Dawn 基准程序（取 3 次运行最优值，15 组 64-bit 校验和全部逐比特一致）的实测结果。

### 4.1 真实 Dawn 用户 TU `-Rpass=loop-vectorize` 命中统计

- **基线 Stage-B `dawnc`（`880e290d0`）**：用户 TU 仅 **1 / 5** 个核向量化（仅单缓冲只读 `isum` 在内联常量长度下偶然命中；`saxpy`、`scale`、`copy`、`dot` 全部 `loop not vectorized`）。
- **Tier-1b Stage-B `dawnc`（`b1:761c49d91cd9`）**：用户 TU **4 / 4** 个可向量化数值核（`saxpy`、`scale`、`copy`、`isum`）**100% 自动向量化为 AVX-512（`vectorization width: 8, interleaved count: 4`）**，跨内联调用点共 10 个向量化循环实例；`dot` 按设计严格保留 IEEE-754 从左到右加法顺序，零浮点重排。

### 4.2 三层内存 Roofline A/B 对照表

| 层级 / 算子 | 形态 | 基线速率 / 带宽 | Tier-1b 速率 / 带宽 | 加速比 | 硬件屋顶参照 | Tier-1b 屋顶利用率 | 瓶颈判定 |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| `L2 256 KiB` / `scale` | `for 0..n` | `2.26 GF` / `36.19 GB/s` | **`15.18 GF` / `242.92 GB/s`** | **`6.71x`** | L2 Copy `321.97 GB/s` | **`75.4%`** | AVX-512 `w=8, ic=4`，L2 访存受限 |
| `L2 256 KiB` / `saxpy` | `while` | `3.91 GF` / `46.91 GB/s` | **`22.76 GF` / `273.16 GB/s`** | **`5.82x`** | L2 Copy `321.97 GB/s` | **`84.8%`** | AVX-512 `w=8, ic=4`，L2 读写饱和 |
| `L2 256 KiB` / `copy` | `while` | `49.71 GB/s` | **`199.51 GB/s`** | **`4.01x`** | L2 Copy `321.97 GB/s` | **`62.0%`** | AVX-512 `w=8, ic=4`，L2 带宽受限 |
| `L2 256 KiB` / `isum` | `for 0..n` | `24.67 Ge/s` / `197.39 GB/s` | **`27.14 Ge/s` / `217.15 GB/s`** | **`1.10x`** | L2 Copy `321.97 GB/s` | **`67.4%`** | 双方均 AVX-512，Tier-1b 省去内联前提 |
| `L2 256 KiB` / `dot` | `while` | `4.45 GF` / `35.64 GB/s` | `4.59 GF` / `36.71 GB/s` | `1.03x` | L2 Copy `321.97 GB/s` | `11.4%` | 严格 IEEE-754 串行 `vaddsd` 延迟受限 |
| `L3 4 MiB` / `scale` | `for 0..n` | `2.38 GF` / `38.08 GB/s` | **`12.86 GF` / `205.80 GB/s`** | **`5.40x`** | L3 只读 `145.90 GB/s` | **L3 读写双工饱和** | AVX-512 `w=8, ic=4`，L3 带宽受限 |
| `L3 4 MiB` / `saxpy` | `while` | `3.61 GF` / `43.30 GB/s` | **`12.69 GF` / `152.24 GB/s`** | **`3.52x`** | L3 只读 `145.90 GB/s` | **`104.3%`** | AVX-512 `w=8, ic=4`，L3 带宽受限 |
| `L3 4 MiB` / `copy` | `while` | `52.86 GB/s` | **`102.20 GB/s`** | **`1.93x`** | L3 只读 `145.90 GB/s` | **`70.0%`** | AVX-512 `w=8, ic=4`，L3 带宽受限 |
| `L3 4 MiB` / `isum` | `for 0..n` | `12.98 Ge/s` / `103.84 GB/s` | `13.37 Ge/s` / `106.97 GB/s` | `1.03x` | L3 只读 `145.90 GB/s` | **`73.3%`** | L3 只读带宽受限 |
| `L3 4 MiB` / `dot` | `while` | `4.15 GF` / `33.18 GB/s` | `4.19 GF` / `33.52 GB/s` | `1.01x` | L3 只读 `145.90 GB/s` | `23.0%` | 严格 IEEE-754 串行加法链受限 |
| `DRAM 32 MiB` / `scale` | `for 0..n` | `1.77 GF` / `28.39 GB/s` | **`2.32 GF` / `37.14 GB/s`** | **`1.31x`** | DRAM Copy `35.15 GB/s` | **`105.7%`** | 打满 DDR5 内存带宽 |
| `DRAM 32 MiB` / `saxpy` | `while` | `2.93 GF` / `35.19 GB/s` | `3.06 GF` / `36.70 GB/s` | `1.04x` | DRAM Copy `35.15 GB/s` | **`104.4%`** | 打满 DDR5 内存带宽 |
| `DRAM 32 MiB` / `copy` | `while` | `29.80 GB/s` | `30.43 GB/s` | `1.02x` | DRAM Copy `35.15 GB/s` | **`86.6%`** | DDR5 带宽受限 |
| `DRAM 32 MiB` / `dot` | `while` | `3.34 GF` / `26.72 GB/s` | `3.56 GF` / `28.51 GB/s` | `1.07x` | DRAM Copy `35.15 GB/s` | **`81.1%`** | DDR5 带宽受限 |
| `DRAM 32 MiB` / `isum` | `for 0..n` | `4.95 Ge/s` / `39.63 GB/s` | `4.86 Ge/s` / `38.90 GB/s` | `0.98x` | DRAM Copy `35.15 GB/s` | **`110.7%`** | DDR5 只读带宽受限 |

端到端 4 路对拍（JVM、基线 Native `-O2`、Tier-1b Native `-O2`、Tier-1b ASan+UBSan+LSan）全部逐字节一致且零泄漏零 UB，完整覆盖合法核、`mem.with_mem` 内联 RC 解包、空范围（含越界端点不 panic）、负起点精确 panic、`end > len` 精确 panic 且保留 `0..len-1` 部分写入可见性，以及 `saxpy(a, x, x)` / `copy(x, x)` 自重叠回退。

## 5. 不做的（理由）

1. **不做浮点归约重排（如为 `dot` 强制 `#pragma clang loop vectorize(enable)` 或 `-ffast-math`）**：Dawn 的浮点语义要求与 JVM 及 IEEE-754 严格一致（`-ffp-contract=off`），静默改变浮点加法结合序会破坏确定性与逐比特等价；需要重排的数值归约应由后续 Tier-2 `std/simd` 以显式库原语方式提供，由调用方显式选择。
2. **不修改语言语法、类型系统或 `runtime/c/` 头文件**：Tier-1b 定位为零语言变更、零种子约束、零运行时改动、零新 `Emit-Change` 的纯 `emitc.dawn` 后端优化。
3. **不在本阶段处理复杂仿射下标（如 `a * i + b`）或跨函数/多维间接索引**：单变量步长 `+1` 精确下标 `i` 已覆盖全部核心流式数组核，且外提条件 `0 <= i < end <= len` 绝对无整数溢出风险；更复杂索引模式留待按需评估。
4. **不在本阶段引入 `std/simd` 显式向量类型或运行时字节块原语**：二者分别属于独立排期的 Tier-2 与 Tier-1a，不与本分支耦合。
5. **不修改 `emit_intrinsic_values` 的名称分派表**：保持 `scripts/intrinsic-parity.py` 静态扫描与 JVM 后端内建奇偶表零扰动。
