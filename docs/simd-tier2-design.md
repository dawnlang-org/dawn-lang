# CPU SIMD Tier-2（`std/simd`）设计

> 状态：current（Cut 1 编译器、Core IR、按需 C 运行时、JVM 阶段 1 值类与标准库底座已落地）

## 1. 背景与定位

`std/bytes` 块原语（Tier-1a）与 `emitc` 对 `F64Buf@s`/`I64Buf@s` 的循环边界外提和 `restrict` 自动向量化（Tier-1b）覆盖了常见字节扫描与规则数组循环，但仍有三类生产级 CPU 热路径需要显式可移植向量抽象：

1. **多路数据并行密码学**（ChaCha20 4 路 / 8 路、BLAKE3、多流哈希）：需要在多个 32 位向量状态寄存器间执行显式轮换与异或；
2. **位掩码驱动的解析器与词法器**（JSON / HTTP / TOML / UTF-8）：需要 16/32 字节查表（`swizzle_u8x16`）与比较位掩码（`eq_mask` / `lt_mask`）压缩；
3. **无 GPU 环境的 AI 推理与数值计算回退**（W4A16 / FP8 块反量化点积、小规模矩阵与音频处理）：需要显式 `fma`、`widen`、`bitcast` 与固定二叉树顺序归约。

核心设计原则：
- **零新语言关键字**：全部通过标准库模块 `std/simd`、`RtSimd` intrinsic 契约与 `CVec` 类型表示交付；
- **固定宽度可移植值类型**：提供 9 个 128-bit / 256-bit 不透明值类型，绝不暴露平台指令名；
- **零堆分配与零 Perceus RC 税**：`is_ref_ty(TyVec(_)) == false`，向量在局部变量、形参、返回值与循环累加器中全程驻留寄存器或栈，仅在跨越泛型擦除、ADT 字段或闭包捕获槽位时经由 `DAWN_K_BOX` 装箱（`memcpy` 免对齐 UB，由 `dawn_drop` 自动回收）；
- **跨后端逐比特确定性**：整数严格二补码回绕、移位计数按通道位宽取模（零 UB）、位掩码统一约定 bit 0（LSB）对应 lane 0、`swizzle_u8x16` 越界索引（`>= 16`）清零、`fma` 遵循 IEEE 754 单次舍入、`reduce_add` 采用固定二叉树结合顺序、`reduce_min`/`reduce_max` 传播 NaN 且满足 `-0.0 < +0.0`。

## 2. 公开类型与最小正交 API（`std/simd`）

### 2.1 九个固定宽度值类型（均实现 `Eq`、`Hash` 与 `Show`）

| Dawn 类型 | 位宽 | 通道布局 | Native C (`vector_size`) | x86_64 SSE2 基线 | x86_64 AVX2/FMA | aarch64 NEON | wasm32-wasi `-msimd128` | JVM 阶段 1 |
| :--- | :---: | :---: | :--- | :--- | :--- | :--- | :--- | :--- |
| `U8x16` | 128-bit | `16 x u8` | `dawn_u8x16` | `1x xmm` | `1x xmm` | `1x v (16B)` | `1x v128` | `dawn/rt/Simd$U8x16` |
| `I32x4` | 128-bit | `4 x i32` | `dawn_i32x4` | `1x xmm` | `1x xmm` | `1x v (4S)` | `1x v128` | `dawn/rt/Simd$I32x4` |
| `U32x4` | 128-bit | `4 x u32` | `dawn_u32x4` | `1x xmm` | `1x xmm` | `1x v (4S)` | `1x v128` | `dawn/rt/Simd$U32x4` |
| `F32x4` | 128-bit | `4 x f32` | `dawn_f32x4` | `1x xmm` | `1x xmm` | `1x v (4S)` | `1x v128` | `dawn/rt/Simd$F32x4` |
| `F64x2` | 128-bit | `2 x f64` | `dawn_f64x2` | `1x xmm` | `1x xmm` | `1x v (2D)` | `1x v128` | `dawn/rt/Simd$F64x2` |
| `U8x32` | 256-bit | `32 x u8` | `dawn_u8x32` | `2x xmm` | `1x ymm` | `2x v` | `2x v128` | `dawn/rt/Simd$U8x32` |
| `U32x8` | 256-bit | `8 x u32` | `dawn_u32x8` | `2x xmm` | `1x ymm` | `2x v` | `2x v128` | `dawn/rt/Simd$U32x8` |
| `F32x8` | 256-bit | `8 x f32` | `dawn_f32x8` | `2x xmm` | `1x ymm` | `2x v` | `2x v128` | `dawn/rt/Simd$F32x8` |
| `F64x4` | 256-bit | `4 x f64` | `dawn_f64x4` | `2x xmm` | `1x ymm` | `2x v` | `2x v128` | `dawn/rt/Simd$F64x4` |

### 2.2 最小正交原语族（140 项 `RtSimd` intrinsic，仅 `std/simd` 可见）

1. **构造与通道读写**：9 组 `splat_*`、`extract_*`、`replace_*`（越界通道索引 panic）；
2. **单次块边界检查访存（小端、支持非对齐）**：9 组 `Bytes` 加载 `load_*`；14 组受控内存缓冲读写 `load_*_buf` / `store_*_buf`（`F64Buf@s` 负责 `F64x2`/`F64x4`，`I64Buf@s` 以 8 字节小端槽负责 `U32x4`/`U32x8`/`U8x16`/`U8x32`/`F32x8`，均带 `!Mem[s]` 效果）；
3. **算术与 FMA**：9 组 `add_*`/`sub_*`/`mul_*`、4 组浮点 `div_*` 与单次舍入 `fma_*`；
4. **位运算、移位与循环移位**：5 组整数 `bit_and_*`/`bit_or_*`/`bit_xor_*`/`bit_not_*`/`shl_*`/`shr_*`（`I32x4` 算术右移，`U8`/`U32` 逻辑右移），以及 `rotl_u32x4`/`rotl_u32x8`；
5. **位掩码与字节查表**：`eq_mask_u8x16`、`lt_mask_u8x16`、`eq_mask_u8x32`、`lt_mask_u8x32`（无符号比较，LSB = lane 0）、`swizzle_u8x16`（越界索引清零）；
6. **宽窄转换、位重解释与能力查询**：`widen_u8x8_to_u32x8`、`u32x8_to_f32x8`、`i32x4_to_f32x4`、`bitcast_u32x8_to_f32x8`、`bitcast_f32x8_to_u32x8`、`has_avx2_fma`；
7. **固定二叉树顺序归约**：4 组浮点 `reduce_add_*`（`F32x8` 为 `((v0+v4)+(v1+v5))+((v2+v6)+(v3+v7))`，`F32x4`/`F64x4` 为 `(v0+v2)+(v1+v3)`）、`reduce_min_*`、`reduce_max_*`。

## 3. 编译器、按需运行时与三端一致性架构

1. **类型与 Core IR**：`selfhost/src/check/types.dawn` 新增 `CVecLane`、`CVec`、`TyVec(vec: CVec)` 与 `RtSimd`，在 `builtin_type_inventory()` 以 `BtStdOnly` 注册 `SimdU8x16` 至 `SimdF64x4`，不污染用户命名空间且不改变 13 个基础 `std` 模块集；`reach.RtUnits` 新增 `simd: Bool`，仅在程序可达 `RtSimd` 或 `TyVec` 时开启。
2. **Native C 后端与按需头文件**：新增 `runtime/c/dawn_rt_simd.h`（由 `scripts/gen-rtsrc.py` 嵌入 `rtsrc.dawn`），`emitc.dawn` 依据 `live.rt_units.simd` 按需输出 `#include "dawn_rt_simd.h"`（零新增 `CSt` 字段，维持 `31 < 32` 构造参数上限），`nmain.dawn` 按需落盘该头文件。默认 x86_64 构建仅生成 SSE2 基线指令（`objdump` 零未守卫 AVX2/AVX-512/SSSE3），开启 `-mavx2 -mfma` 或 `-march=native` 时自动解锁 YMM、`vfmadd`、`vprold` 与 `pshufb`；`aarch64` 直通 NEON `tbl`/`cmeq+addp`/`fmla`；`wasm32-wasi` 兼容 `-msimd128` 与纯标量回退。
3. **JVM 后端（阶段 1）**：`selfhost/src/jvm/rtsimd.dawn` 生成 `dawn/rt/Simd` 及 9 个不可变值类，仅当 `live.rt_units.simd` 为真时写入 JAR，非 SIMD 程序零字节膨胀且零 `--add-modules` 旗标。
4. **编译期求值**：`selfhost/src/ir/interp.dawn` 以 `VVec(kind, bits)` 支持全部 125 项纯 `simd_*` 原语的逐比特标量求值（14 项 `!Mem[s]` 缓冲原语与 `simd_has_avx2_fma` 显式拒绝编译期求值），向量本身作为工作值不允许直接作为顶层 `const` 逃逸。

## 4. 真实 Dawn `std/simd` Roofline 实测（Ryzen 7 9700X Zen 5，Balanced `5.2062 GHz`）

以下数据由本机 Balanced 全频（`AMD Ryzen 7 9700X`，1T 有效加速主频 `5.2062 GHz`，独占 `host-lease.json`、1 次预热 + 5 轮配对 A/B/B/A 中位数）下真实 Dawn 源码调用 `std/simd` 测得（`clang-18 -O2` 便携 SSE2 与 `clang-18 -O2 -march=native` Zen 5 AVX2/FMA），全部内核均与标量 Dawn 参考实现通过逐比特或精度对拍校验：

| 内核与对拍校验 | 标量 Dawn | `std/simd` 便携 SSE2（`-O2`） | `std/simd` Zen 5（`-march=native`） | 硬件/标杆上限（Balanced） | 利用率（native）与瓶颈判定 |
| :--- | ---: | ---: | ---: | :--- | :--- |
| ChaCha20 4 路 `U32x4`（32 MiB，逐比特校验 `chk=3862056781`） | `959.49 MiB/s`（`5.17 cpb`） | `1,773.50 MiB/s`（`2.80 cpb`，`1.86x`） | `2,448.82 MiB/s`（`2.03 cpb`，`2.55x`） | `6,202.62 MiB/s`（OpenSSL AVX-512） | `39.5%` OpenSSL AVX-512（128-bit ALU 宽度受限） |
| ChaCha20 8 路 `U32x8`（32 MiB，逐比特校验 `chk=3862056781`） | `959.49 MiB/s`（`5.17 cpb`） | `1,897.37 MiB/s`（`2.62 cpb`，`1.99x`） | **`4,584.60 MiB/s`**（`1.08 cpb`，**`4.78x`**） | `6,202.62 MiB/s`（OpenSSL AVX-512） | **`73.9%`** OpenSSL AVX-512（256-bit YMM 接近满载，距 512-bit 仅差位宽） |
| JSON 结构字符扫描 `U8x16` + `swizzle` + `eq_mask`（114.0 MiB，精确 `2,949,120 / 65,536`） | `833.81 MiB/s`（`5.95 cpb`） | `1,422.13 MiB/s`（`3.49 cpb`，`1.44x`） | **`9,149.43 MiB/s`**（`0.54 cpb`，**`10.97x`**） | `11,661.37 MiB/s`（AVX-512 4 字符扫描） / `156,507 MiB/s`（L3 读） | **`78.5%`** AVX-512 扫描（`5.8%` L3；`vpshufb` 16B/iter ALU 受限） |
| JSON 结构字符扫描 `U8x32` + `eq_mask`（114.0 MiB，精确 `2,949,120 / 65,536`） | `833.81 MiB/s`（`5.95 cpb`） | **`7,795.93 MiB/s`**（`0.64 cpb`，**`7.91x`**） | **`10,377.56 MiB/s`**（`0.48 cpb`，**`12.45x`**） | `11,661.37 MiB/s`（AVX-512 4 字符扫描） / `156,507 MiB/s`（L3 读） | **`89.0%`** AVX-512 扫描（`6.6%` L3；32B/iter 掩码与 SWAR popcount 受限） |
| W4A16 `F32x8` 反量化 GEMV（`N=512, K=4096 x 32`，`134.22M` FLOPs，精确 `diff=0.0`） | `3.50 GFLOPS`（`0.87 GB/s` W4） | `2.09 GFLOPS`（`0.36x`，见注 1） | **`48.41 GFLOPS`**（`12.10 GB/s` W4，**`13.85x`**） | `166.6 GFLOPS`（AVX2 1T FP32 FMA 峰值） | **`29.1%`** 1T AVX2 FP32 峰值（含 INT4 拆半字节、零点减法与块反量化） |

- **反汇编审计（`objdump -d`，Zen 5 `-march=native` 二进制）**：
  - `run_simd8`（ChaCha20）：热循环内 `0` 次 `dawn_retain`/`dawn_drop`/`dawn_box_*` 调用，直接生成 `vpaddd`、`vpxor`/`vpxord` 与 `vprold`；
  - `scan_simd16`（JSON 扫描）：热循环内 `0` 次 RC/装箱调用（仅函数入口出口对 `Bytes` 形参各 1 次），直接生成 `vpand`、`vpshufb` 与 `vpxor`；
  - `w4a16_simd8`（W4A16 点积）：热循环内 `0` 次 RC/装箱调用，直接生成 `vpmovzxbd`、`vpsrld`、`vpand`、`vcvtdq2ps`、`vmulps` 与 `vfmadd231ps`。
- **注 1（便携 SSE2 下的显式 `fma_f32x8` 取舍）**：为守住跨后端逐比特单次舍入契约，无硬件 FMA 的便携 SSE2 路径对 `fma_f32x8` 调用 8 次标准库 `fmaf()`，导致在 SSE2 目标上慢于标量乘加。调用方若不要求单次舍入，可通过 `simd.has_avx2_fma()` 或在非 FMA 构建中选用 `add_f32x8(mul_f32x8(a, b), c)` 规避软件 `fmaf` 开销。
- **跨架构 C 编译审计**：`runtime/c/dawn_rt_simd.h` 在 `-O2 -std=c11 -Wall -Wextra -Werror -fwrapv -fno-strict-aliasing -ffp-contract=off` 下 7/7 目标零警告通过（GCC 与 Clang 的 x86_64 便携 SSE2 与 AVX2+FMA、`aarch64-linux-gnu` NEON、`wasm32-wasi -msimd128` 与 `wasm32-wasi` 纯标量），且 GCC/Clang 便携 SSE2 目标经 `objdump -d` 核验零未守卫 SSSE3/AVX2/AVX-512 指令。

## 5. 不做的（理由）

1. **不暴露可变长向量（ARM SVE / RISC-V RVV）与动态 `vl`**：可变长向量无法表示为固定大小值类型，会迫使类型系统引入依赖长度并在 x86_64/NEON/Wasm/JVM 四端失去统一抽象。
2. **不暴露平台绑定内建函数（`_mm256_*`、`vaddq_u8`、`wasm_i8x16_*`）**：会破坏 Dawn 单源码跨架构承诺，所有指令选择均封装在 `dawn_rt_simd.h` 之下。
3. **不启用 `-ffast-math`，不放宽 `-fwrapv` 与 `-ffp-contract=off`**：避免破坏 NaN/`-0.0` 及双端逐比特一致性；融合乘加与树归约仅通过显式 `fma_*` 与 `reduce_add_*` 提供。
4. **v1 不引入硬件 `gather`/`scatter` 与 512-bit 向量类型**：实测 Zen 5 上 `vpgatherdd` 仅 `1.01x` 且 NEON/Wasm 无对应硬件指令；FP8/W4A16 改用 `widen` + `U32x8` 位运算 + `bitcast` 纯 ALU 路径实现跨架构高性能。
5. **不面向 `List`/`Map`/`Set` 持久化树提供 SIMD 接口**：持久化树受限于指针追逐而非 ALU 宽度，`std/simd` 严格服务于连续平铺内存（`Bytes`、`I64Buf@s`、`F64Buf@s`）。
