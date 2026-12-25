# CPU 向量化 Tier-1a: `RtBytes` 字节块原语与 `std/bytes` 包装设计

> 状态: current. 本设计承接 CPU 向量化调研报告的阶段 Tier-1a 裁决, 在零语言语法变更、零自举种子阻塞的前提下, 为 `RtBytes` 与 `std/bytes` 引入 5 个不可约简的字节块原语, 消除高频扫描、掩码与校验路径上的逐字节边界检查开销.

---

## 1. 背景与动机

在 `Balanced` 全频 `AMD Ryzen 7 9700X` (Zen 5, 1T `5.2062 GHz`) 的 `clang-18 -Rpass-missed=loop-vectorize` 全量审计中, 294 个 Dawn 生产包循环里有 293 个 (`99.66%`) 无法被 C 编译器自动向量化. 字节处理热路径上的两大共性瓶颈非常清晰:

1. **逐字节越界分支与调用包装**: `bytes.at(b, i)` 每次迭代都展开边界检查早退分支, 将扫描吞吐锁死在约 `630 - 680 MiB/s` (`0.45%` L3 只读屋顶), 而 C `memchr` / AVX2 可直接触及 `120+ GiB/s`.
2. **缺失块级硬件原语**: RFC 6455 WebSocket 掩码 (`xor_repeating`) 与 IEEE 802.3 CRC-32 (`crc32_ieee`) 在纯 Dawn 下反复承担 `mem.from_bytes` / `mem.to_bytes` 复制与每字节 `mem.at` 边界检查, 在 `packages/web` 与 `packages/inflate` 中分别停留在 `1,345 MiB/s` (`3.69 cpb`) 与 `282.6 MiB/s` (`17.57 cpb`), 与硬件 AVX2 / PCLMULQDQ 屋顶相差 1 到 2 个数量级.

Tier-1a 以最小不可约简接口一次性收口这 5 项字节块操作, 覆盖搜索、纯 ASCII 校验、重复密钥异或与增量 CRC-32 校验, 双端 (Native C 与 JVM) 与编译期求值 (`ir/interp`) 保持 100% 逐比特一致.

---

## 2. 公开面 (`std/bytes`) 与内部原语 (`RtBytes`) 契约

全部 5 个底层原语归属 `check/types.dawn` 的 `RtBytes` 且标记 `internal = true` (`std`-only), 禁止用户源码绕过 `std/bytes` 直呼哨兵返回形.

| `std/bytes` 公开签名 | 底层 `RtBytes` 原语 | 语义与边界契约 |
| --- | --- | --- |
| `bytes.index_of_byte(b: Bytes, byte: Int, from: Int = 0) -> Option[Int]` | `bytes_index_of_byte(b, byte, from) -> Int` (`-1` 哨兵) | 在 `[max(from, 0), len(b))` 中找首个等于 `byte` 的字节偏移. `byte < 0 \|\| byte > 255` 必返 `None` (绝不静默截断); 负 `from` 夹紧为 `0`; `from >= len(b)` 返 `None`. |
| `bytes.index_of(b: Bytes, sub: Bytes, from: Int = 0) -> Option[Int]` | `bytes_index_of(b, sub, from) -> Int` (`-1` 哨兵) | 保留既有 `std/bytes.index_of` 全部签名与语义: 负 `from` 夹紧为 `0`; `from > len(b)` 恒返 `None` (含空 `sub`); 空 `sub` 且 `start <= len(b)` 返 `Some(start)`; 非空 `sub` 在 `[start, len(b)]` 找首个完整匹配. |
| `bytes.is_ascii(b: Bytes, from: Int = 0, to: Int = len(b)) -> Bool` | `bytes_is_ascii(b, from, to) -> Bool` | 与 `bytes.slice(b, from, to)` 采用同一夹紧规则: `from` 与 `to` 先夹紧至 `[0, len(b)]`, 若 `from >= to` (空区间) 返 `true`; 否则当且仅当区间内每字节均在 `0x00..0x7F` 时返 `true`. |
| `bytes.xor_repeating(b: Bytes, key: Bytes) -> Bytes` | `bytes_xor_repeating(b, key) -> Bytes` | 返回与 `b` 等长的新 `Bytes`, 满足 `out[i] == b[i] ^ key[i % len(key)]`. 空 `key` 采用全定义恒等契约: 返回与 `b` 逐字节相同的独立 `Bytes` (不 panic, 满足 `len(out) == len(b)`). |
| `bytes.crc32_ieee(b: Bytes, init: Int = 0) -> Int` | `bytes_crc32_ieee(b, init) -> Int` | 计算标准 IEEE 802.3 反射 CRC-32 (多项式 `0xEDB88320`), 返回无符号 32 位值 (`0..0xFFFFFFFF`). `init` 取低 32 位 (`init & 0xFFFFFFFF`), 严格满足增量流式结合律 `crc32_ieee(a ++ b, init) == crc32_ieee(b, crc32_ieee(a, init))`, 空输入返 `init & 0xFFFFFFFF`. |

同时 `std/bytes.decode_utf8_checked` 利用 `bytes_is_ascii(b, 0, bytes_len(b))` 作为无分支快速路径: 纯 ASCII 字节串无需逐字节走 `utf8_width`, 直接返回 `Ok(bytes_decode_utf8(b))`, 语义与原有逐码点扫描完全等价.

---

## 3. 双端与 Comptime 实现架构

### 3.1 Native C 后端 (`runtime/c/dawn_rt.{h,c}`)

严格遵守可移植红线: **默认编译产物 (`-std=c11 -O2`, 不带 `-mavx2`/`-mpclmul`) 绝不发射任何无运行期守卫的 AVX2 / AVX-512 / PCLMULQDQ 指令**, 确保同一份 C 源码无警告编过 Linux x86_64 (`gcc`/`clang`/ASan/UBSan)、aarch64 与 `wasm32-wasi`.

- **运行期能力探针**: 仅在 `#if defined(__x86_64__) && !defined(__wasi__) && !defined(__wasm__) && (defined(__GNUC__) || defined(__clang__))` 下, 通过 `pthread_once` 一次性初始化 CPU 特性标志 (`__builtin_cpu_supports("avx2")`、`__builtin_cpu_supports("pclmul") && __builtin_cpu_supports("sse4.1")`), 线程安全零数据竞争.
- **`dawn_bytes_index_of_byte`**: 直接委托 ISO C11 `memchr`, 在 Linux glibc 自动命中 AVX2/AVX-512 IFUNC, 在 arm64/musl/macOS/WASI 零条件宏可移植.
- **`dawn_bytes_index_of`**: 1 字节直走 `memchr`; `>= 2` 字节采用 ISO C11 可移植尾字节 `memchr` + 首字节快速拒绝 + 中间 `memcmp` 校验 (避开非标准 GNU `memmem` 移植问题, 同时在常见协议分隔符如 `\r\n\r\n` 与前缀重复模式上直接吃满 glibc AVX-512 `memchr`).
- **`dawn_bytes_is_ascii`**: `>= 32` 字节且运行期支持 AVX2 时进入 `__attribute__((target("avx2")))` 4 路展开 `128 B/iter` 扫描 (`_mm256_or_si256` + `_mm256_movemask_epi8`); 其余路径走可移植 8 字节 `uint64_t` SWAR (`0x8080808080808080ULL`) 与标量尾部.
- **`dawn_bytes_xor_repeating`**: 始终通过 `dawn_bytes_of` 分配独立拥有权对象, 满足 Perceus RC 与 ASan/LSan 零泄漏要求. 密钥长度整除 32 (`1, 2, 4, 8, 16, 32`, 覆盖 WebSocket 4 字节掩码) 时展开为 32 字节平铺掩码并走运行期守卫 AVX2 `128 B/iter` 异或或 8 字节 SWAR; 其余长度采用栈上平铺块 (`<= 64 B`) 或分块 `restrict` 循环异或.
- **`dawn_bytes_crc32_ieee`**: 长度 `>= 64` 字节且运行期支持 `pclmul + sse4.1` 时进入 `__attribute__((target("pclmul,sse4.1")))` Intel 4x128-bit (`64 B/iter`) 折叠与 Barrett 归约 (系数由 GF(2) 精确推导: `k1=0x154442bd4`, `k2=0x1c6e41596`, `k3=0x1751997d0`, `k4=0x0ccaa009e`, `k5=0x0ccaa009e`, `k6=0x163cd6124`, `mu=0x1f7011641`, `P=0x1db710641`); 其余情况与尾部走线程安全 `pthread_once` 初始化的 Slicing-by-8 查表 (纯字节移位拼字, 端序无关, 零 UB).

### 3.2 JVM 后端 (`selfhost/src/jvm/{ops,rtclasses}.dawn`)

全部 5 个方法发射进既有 `dawn/rt/Bytes` (V52 字节码, 零 JNI, 纯 JDK 21 公开 API, 每个生成器独立成小函数以守住 `method-size-gate.py`):

- `bytes_index_of_byte` / `bytes_index_of`: 零堆分配紧凑 `byte[]` 扫描 (首尾字节预过滤 + 中间段比对).
- `bytes_is_ascii`: 复用 `bytes_clamp`, 主循环 8 字节展开按位或 (`BALOAD` 符号扩展至 `int`, 任一字节 `>= 0x80` 即负值, 8 字节合并后一次 `IFLT` 判定), 零堆分配且对 HotSpot C2 自动向量化友好.
- `bytes_xor_repeating`: 对 `klen == 4` 走 4 路寄存器展开无取模循环; 一般密钥长度使用加法回绕索引 `j`, 循环内零除法.
- `bytes_crc32_ieee`: 直接调用 JDK 内建 `java.util.zip.CRC32` (HotSpot 原生 PCLMULQDQ intrinsic). 当 `init == 0` 时直接 `update(b, 0, n)`; 当 `init != 0 && n >= 4` 时利用 IEEE CRC-32 在 GF(2) 上的 4 字节初态线性恒等式, 仅分配 4 字节 `head = b[0..3] ^ le32(init)` 送入 `update(head, 0, 4)`, 随后对原数组零拷贝执行 `update(b, 4, n - 4)`, 无需整包复制即可在任意非零 `init` 下保持完整硬件加速; 当 `init != 0 && n < 4` 时走 0 至 3 字节内联逐位计算, 免去 256 项查表常量.

### 3.3 编译期求值 (`selfhost/src/ir/interp.dawn`) 与自举兼容性

- `ir/interp.dawn` 将 5 个原语加入 `interp_arms()` 并在 `call_bytes` 中基于种子已有的 `bytes.at` / `len` / `bytes.buf` / `bytes.put` / `bytes.freeze` 实现等价求值 (含 gas 与字节预算记账), 保证 `const` 编译期计算与运行期三端一致.
- **自举零阻塞**: `selfhost/src` 内部严禁调用任何新增 `std/bytes` 函数. Stage A (`v0.107.0` native 种子或 `v0.108.0` JAR 种子) 使用种子自带 `--std "$SEED_STD"` 编译 HEAD `selfhost`, 产出的 Stage A 编译器具备新 `RtBytes` 表与双后端代码生成; Stage B 使用 HEAD `--std std` 编译 HEAD `selfhost`, Stage C 与 Stage B 逐字节一致 (`A == B == C`), 无需推进种子即可直接合入主干.

---

## 4. Roofline 实测对比 (`AMD Ryzen 7 9700X`, `Balanced` 全频)

- **硬件基线**: `AMD Ryzen 7 9700X` 单核实测屋顶 (`Balanced` 电源计划, 1T 有效加速主频 `5.2062 GHz` = `4,965.02 cycles/MiB`; 单核实测屋顶: L3 `16 MiB` Copy `164.11 GB/s` / SAXPY `246.75 GB/s`, DDR5 `128 MiB` 1T Triad `45.64 GB/s` = `43,526 MiB/s`; 标量 C `byte_scan` `1,480.71 MiB/s`, 标量 C `ws_mask` `51,422.26 MiB/s`, Clang-18 AVX-512 `ws_mask` `69,605.30 MiB/s`, 标量 C `crc32_sb8` `2,848.11 MiB/s`, `zlib` PCLMUL `79,184.24 MiB/s`).
- **测量条件**: Native `dawnc 0.108.0 -O2` 静态 ELF, 进程内 `std/io.now()` / `elapsed_ns` 单调时钟, 1 次预热 + 3 轮正式采样取中位数, 所有对比项均校正确定性校验和 100% 一致; `objdump -d` 确认产物内仅 `dawn_is_ascii_avx2`、`dawn_xor_block32_avx2`、`dawn_xor_slice_avx2` 与 `dawn_crc32_pclmul` 含 AVX2/PCLMULQDQ 指令, 其余全部路径零未守卫扩展指令.

| 基准项 (载荷规模) | 优化前 Dawn (`MiB/s` / `cpb`) | Tier-1a 吞吐 (`MiB/s`) | 加速比 | Tier-1a `cpb` | 硬件/标杆上限 | 利用率 (%) | 瓶颈判定 |
| --- | ---: | ---: | ---: | ---: | --- | --- | --- |
| `bytes.index_of_byte` 稀疏扫描 (`4 MiB`) | `1,139.12` / `4.36` | **`124,165.86`** (`130.20 GB/s`) | **109.00x** | **0.040** | 标量 C 扫 `1,481` / L3 Copy `164.11 GB/s` | **8,386%** 标量 / **79.3%** L3 Copy | 逼近 L3 读带宽天花板 (`memchr` AVX-512 IFUNC) |
| `bytes.index_of_byte` 密集换行 (`1 MiB`, 每 64 B) | `810.81` / `6.12` | **`6,743.83`** | **8.32x** | **0.736** | 标量 C 扫 `1,481` / AVX-512 扫 `11,661 MiB/s` | **455%** 标量 / **57.8%** AVX-512 扫 | 每 64 B 一次 `Option[Int]` 包装与调用开销 |
| `bytes.index_of` 4B `\r\n\r\n` (`4 MiB`) | `534.02` / `9.30` | **`14,964.86`** (`15.69 GB/s`) | **28.02x** | **0.332** | 标量 C 扫 `1,481` / AVX-512 扫 `11,661 MiB/s` | **1,011%** 标量 / **128.3%** AVX-512 扫 | 尾字节 `memchr` + 首字节快速拒 + `memcmp` |
| `bytes.is_ascii` 全 ASCII (`4 MiB`) | `1,122.19` / `4.42` | **`123,662.51`** (`129.67 GB/s`) | **110.20x** | **0.040** | 标量 C 扫 `1,481` / L3 Copy `164.11 GB/s` | **8,352%** 标量 / **79.0%** L3 Copy | 逼近 L3 读带宽天花板 (守卫 AVX2 `128 B/iter`) |
| `bytes.xor_repeating` 4B 掩码 (`1 MiB`) | `2,051.38` / `2.42` (`mem` 8B) | **`67,990.91`** (`142.59 GB/s` R+W) | **33.14x** | **0.073** | 标量 64b `51,422` / AVX-512 `69,605 MiB/s` | **132.2%** 标量 / **97.7%** AVX-512 / **86.9%** L3 | 触达单核 L3 读写屋顶 (含 `dawn_alloc` 分配) |
| `bytes.xor_repeating` 64B 密钥 (`1 MiB`) | `2,051.38` / `2.42` (`mem` 8B) | **`50,863.37`** (`106.67 GB/s` R+W) | **24.79x** | **0.098** | 标量 64b `51,422` / AVX-512 `69,605 MiB/s` | **98.9%** 标量 / **73.1%** AVX-512 / **65.0%** L3 | 分块 AVX2 异或 + 64 B 循环切块开销 |
| `bytes.crc32_ieee` (`1 MiB`, `init=0`) | `452.27` / `10.98` (`mem` SB8) | **`20,641.38`** (`21.64 GB/s`) | **45.64x** | **0.241** | 标量 SB8 `2,848` / `zlib` PCLMUL `79,184 MiB/s` | **724.7%** 标量 / **26.1%** `zlib` 256/512b | 4x128-bit `PCLMULQDQ` (128 位吞吐上限; 零外部依赖) |

---

## 5. 不做的 (理由)

1. **不在本刀修改 `packages/json` / `packages/web` / `packages/inflate` / `packages/regex` 消费端源码**: 保持编译器运行时原语提交与生态包消费提交解耦, 避免与在途性能优化 PR 产生合并冲突, 便于独立审查双端逐比特语义与 `Emit-Change` 范围.
2. **不在默认编译参数开启 `-mavx2` / `-mpclmul` / `-march=native`**: 避免产出绑定宿主指令集代际的不可移植 ELF; 所有 x86_64 向量加速严格经 `__attribute__((target(...)))` 与运行期 `__builtin_cpu_supports` 守卫隔离.
3. **不在本刀引入 GNU 非标准 `memmem`**: `memmem` 并非 ISO C11 标准函数, 在 Windows 与部分精简 libc 上缺失; 尾字节 `memchr` + 首字节预检 + `memcmp` 100% ISO C11 可移植且已直接复用 glibc AVX-512 `memchr`.
4. **不引入平台相关 SIMD 类型或 `F64Buf`/`I64Buf` 自动向量化改造**: 分别归属后续 Tier-1b (`emitc` 边界提升 + `restrict`) 与 Tier-2 (`std/simd` `ext_vector_type`), 与本刀零耦合.
