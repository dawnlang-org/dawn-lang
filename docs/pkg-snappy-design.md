# `packages/snappy` 纯 Dawn Google Snappy 原始块与 Framing Format 编解码包设计

> 状态：current（2026-12-24）

包名：`packages/snappy`（导入路径 `snappy/snappy`），纯 Dawn 实现（Native / JVM / WASI 一致，零 C FFI，零外部依赖）。

## 1. 背景与目标

存储引擎（LevelDB / RocksDB）、列式数据格式（Parquet）、RPC 传输与流式日志广泛使用 Google Snappy 原始块格式与官方 Framing Format（`.sz`）。此前 Dawn 生态已有 `packages/inflate`（Deflate / Gzip / Zip / Zstd / Tar），补齐 `packages/snappy` 后即可在不引入任何外部 C 库的前提下提供完整的轻量高速无损压缩能力。

`packages/snappy` 达成以下目标：

1. **完整支持 Google Snappy Raw Block 双向编解码**：支持规范 LEB128 32 位无符号未压缩长度头（及 O(1) 的 `raw_uncompressed_length`）、短字面量（`len <= 60`）与 1/2/3/4 字节扩展字面量、Copy-1（`len 4..11, offset 1..2047`）、Copy-2（`len 1..64, offset 1..65535`）与 Copy-4（`len 1..64, offset <= 2^32 - 1`），并完整利用重叠拷贝（`offset < length`）实现高压缩率 RLE 编码与逐字节精确还原。
2. **标准 Castagnoli CRC-32C 与 Snappy Masked Checksum**：公开 `crc32c`（反转多项式 `0x82F63B78`，通过 `std/mem` 256 项查表计算）与 `mask_crc32c`（`(((crc >>> 15) | (crc << 17)) + 0xa282ead8) & 0xFFFFFFFF`），全部位运算与加法保持在 64 位 `Int` 的无符号 32 位非负范围内，在 C UBSan 下零有符号溢出。
3. **官方 Snappy Framing Format（`.sz`）流式封装**：严格校验 10 字节流标识头（`0xff 0x06 0x00 0x00` + `sNaPpY`）、单块上限 65,536 字节、每块 4 字节小端 masked CRC-32C；压缩端对不可压缩块自动回退为未压缩块（`0x01`）防止膨胀；解压端合法跳过填充块（`0xfe`）与可跳过保留块（`0x80..0xfd`），对不可跳过保留块（`0x02..0x7f`）严格 fail-closed 拒收。
4. **严格 Fail-Closed 防解压炸弹**：默认 `SnappyLimits` 设定 `max_uncompressed_bytes = 64 MiB`；在分配输出前即校验头部声明长度与累计块长度，同时解压输出流经 `std/bytes.Buf`（4 KiB 分块）按需增长，防止恶意短输入伪造超大声明长度触发巨额预分配。

## 2. 架构与关键取舍

### 2.1 压缩器哈希匹配与重叠 RLE

`compress_raw` 在 `std/mem.with_mem` 作用域内分配 14 位（16,384 槽）平面 `I64Buf@s` 哈希表，采用 Knuth 乘法哈希（`0x1E35A7BD`，乘积严格小于 $2^{61}$ 零溢出）查找 4 字节匹配。匹配扩展循环不阻断 `cand + mlen >= ip` 的重叠区间，因此全零或短周期重复流可一次命中极长匹配并拆分为 3 字节/64 字节的 Copy-2 序列，达到 `> 20x` 压缩率；短匹配（`4..11` 字节且 `offset <= 2047`）自动选择 2 字节 Copy-1，`offset > 65535` 时无缝退到 Copy-4。

### 2.2 解压器重叠拷贝与安全边界

`decompress_raw` 与 `decompress_framed` 将输出写入 `std/bytes.Buf`：字面量走 `bytes.put_bytes` 批量拷贝，回溯引用严格按逐字节循环从 `bytes.buf_at(out, out_pos - copy_offset)` 读取并追加，天然且无歧义地满足 `offset < length` 的重叠 RLE 语义。所有错误情况（空输入、超 5 字节或超 32 位 varint、`offset == 0`、`offset > out_pos`、声明长度失配、尾随垃圾字节、缺少或损坏的 `sNaPpY` 头、单比特翻转导致的 CRC-32C 失配、截断块与不可跳过保留块）均返回结构化 `SnappyError`。

## 3. 公开 API 概览（`snappy/snappy`）

- 类型：`SnappyLimits`、`SnappyError`
- 限额：`default_limits`
- 校验和：`crc32c`、`mask_crc32c`
- 原始块：`raw_uncompressed_length`、`compress_raw`、`decompress_raw`
- 流式封装：`compress_framed`、`decompress_framed`

## 4. 不做的（理由）

1. **不做多线程并发分块压缩**：`packages/snappy` 定位为零外部依赖纯函数基础包（无 IO / 域调度效果），保持纯计算函数签名即可直接用于任意同步、纤程、JVM 与 WASI 场景；调用方如需并行处理大文件，可在上层按 64 KiB 切片后拼接流标识与分块。
2. **不做 C FFI 包装 `libsnappy` 或硬件 SSE4.2/ARM CRC32C 指令绑定**：避免引入平台链接依赖与跨后端差异，确保 Native / JVM / WASI 三端产物与行为逐字节一致。
