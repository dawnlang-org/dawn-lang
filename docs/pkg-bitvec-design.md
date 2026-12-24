# `packages/bitvec` 纯 Dawn 零外部依赖位图、比特流、LEB128 与二进制游标设计

> 状态：current

## 1. 背景与定位

二进制协议编解码、WASM/ELF/DWARF 读写以及搜索引擎倒排位图都共用四类底层构件：动态位图集合、任意位宽比特流、WASM/DWARF `ULEB128`/`SLEB128` 变长整数，以及带越界检查的大小端二进制游标。

`packages/bitvec`（公开模块 `bitvec/bitvec`）以零外部依赖、纯不可变值语义与零 UBSan 有符号溢出方式提供这四类构件，确保 Native、JVM 与 WASI 三端逐位一致。

## 2. 核心设计取舍

### 2.1 尾零归一化 32 位无符号字 `BitSet`
- 使用 32 位无符号字（`0 .. 0xFFFFFFFF`）数组存储位图，并严格维护「尾部不含零字」不变量（`bs_normalize`）。
- 清零高位比特后自动裁去尾零字，使 `bs_eq`、`bs_is_empty` 与 `bs_len_bits` 在任意操作序列后均保持规范一致。
- `bs_count_ones` 采用 32 位无乘法 SWAR popcount，`bs_first_one`/`bs_next_one` 采用 5 步二分 `ctz32`，全程不触碰有符号第 63 位，在 C UBSan 下零未定义行为。

### 2.2 MSB-first / LSB-first 任意位宽比特流（`BitWriter` / `BitReader`）
- 同时支持 `MsbFirst` 与 `LsbFirst` 两种字节内打包序，读写位宽严格校验在 `1..56`（对非法位宽或 EOF 越界读取 fail-closed）。
- `bw_align_byte` 与 `bw_finish` 按对应打包序对不足 8 位的尾字节零填充（`MsbFirst` 补低位零，`LsbFirst` 补高位零），与 `br_align_byte` 精确对称。

### 2.3 零 UBSan 溢出的 WASM / DWARF `ULEB128` 与 `SLEB128`
- `encode_uleb128` 对负数 fail-closed；`decode_uleb128` 拒绝截断输入、超 10 字节序列以及第 10 字节溢出位非零。
- `decode_sleb128` 与 `rd_i64_be`/`rd_i64_le` 将 64 位整数拆入两个无符号 32 位半字 `(hi, lo)` 拼装，当符号位为 1 时通过 `-9223372036854775808 + pos_part` 还原，避免任何有符号左移触碰符号位带来的 C UBSan 风险，精确覆盖 `INT64_MIN` 与 `INT64_MAX` 边界。

### 2.4 大小端安全二进制游标（`ByteWriter` / `ByteReader`）
- 覆盖 `u8`/`u16`/`u32`/`i32`/`i64`/`f32`/`f64` 大小端读写、原始切片以及 `ULEB128` 长度前缀帧（`wr_len_prefixed_bytes`/`rd_len_prefixed_bytes`）。
- `f32`/`f64` 读写直接复用标准库 `std/bytes` 的 `pack_floats`/`unpack_floats`，零 C FFI 依赖并在两端保持精确 IEEE-754 偶舍入与 NaN/负零保真。

## 3. 验证与契约

包内 4 组完整单测覆盖 10,000 位稀疏/稠密位图集合交并差对称差与迭代器等价、MSB/LSB 混合 `1..56` 位宽比特流往返、DWARF 标准 `ULEB128`（`624485 -> E5 8E 26`）与 `SLEB128`（`-123456 -> C0 BB 78` 及 `INT64_MIN`/`INT64_MAX`）逐字节向量、全部大小端整型与 IEEE-754 浮点往返，以及全套越界/截断/超长 LEB128/非法位宽负控。Native、JVM、ASan+UBSan+LSan 三端与 26 包 `doc_metadata.py` 逐字节对拍全量通过。

## 4. 不做的（理由）

- **不做 Roaring / RLE 压缩位图**：压缩容器适合特定高稀疏倒排索引场景，会显著增加实现复杂度与分支成本；通用基础包聚焦简洁、可预测的密集字数组 `BitSet`，压缩位图可按需建于上层。
- **不做原地可变字节缓冲区写回**：保持不可变值与 `bytes.Buf` 构建器边界一致，避免引入别名与逃逸分析负担。
