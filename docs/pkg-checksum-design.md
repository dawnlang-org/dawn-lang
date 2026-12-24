# `packages/checksum` 纯 Dawn 零外部依赖校验和与非加密哈希包设计

> 状态：current

## 1. 背景与定位

存储引擎页校验、预写日志（WAL）、网络帧完整性、抗 Hash-Flooding 哈希表与分布式分片路由都需要一组标准、可复现的校验和与非加密哈希原语。若依赖宿主库或直接使用有符号 64 位乘法回绕，不仅会破坏跨后端逐比特一致性，也会触发 Native C UBSan 报错。

`packages/checksum`（公开模块 `checksum/checksum`）提供零外部依赖、全 32 位无符号分肢 64 位算术实现的校验和、高速非加密哈希、抗 DoS 键控哈希（SipHash-2-4）与一致性哈希（Jump Consistent Hash），保证 Native、JVM 与 WASI 三端逐比特一致。

## 2. 核心设计取舍

### 2.1 全 32 位无符号分肢 64 位算术（零 UBSan 有符号溢出）
- 64 位无符号整数拆分为 `U64 { hi, lo }`（各占 `0 .. 0xFFFFFFFF`），64 位乘法拆分为 16 位子肢，所有中间项非负且远小于 `2^63`。
- 返回给调用方的 64 位整型结果通过 `u64_to_signed` 转为标准补码 `Int`（高位为 1 时以 `-9223372036854775808 + pos_part` 拼装），杜绝 C UBSan 有符号移位或溢出未定义行为。

### 2.2 一次性与流式增量校验和
- **CRC-32 IEEE**（`0xEDB88320`）、**CRC-32C Castagnoli**（`0x82F63B78`）与 **CRC-64-XZ**（`0xC96C5795D7870F42`）均同时提供一次性与 `_update` 流式接口，满足任意分片组合律 `update(hash(a), b) == hash(a ++ b)`。
- **Adler-32**（RFC 1950）同样提供 `adler32` 与 `adler32_update`，初始态为 `1`。

### 2.3 FNV-1a、MurmurHash3、SipHash-2-4 与 Jump Consistent Hash
- **FNV-1a 32/64** 与 **MurmurHash3 x86_32 / x64_128** 严格对齐官方参考实现与混合常数。
- **SipHash-2-4**（Aumasson & Bernstein）提供 `siphash24(k0, k1, data)` 与对非 16 字节密钥 fail-closed 的 `siphash24_key16(key16, data)`。
- **Jump Consistent Hash**（Lamping & Veach 2014）使用无符号 64 位线性同余步进 `key * 2862933555777941757 + 1` 与单调跳跃公式，对 `num_buckets <= 0` fail-closed，扩容时严格只向新增桶迁移约 `1 / N` 比例的键。

## 3. 验证与契约

包内 4 组完整单测逐比特核验：
- CRC-32 IEEE（`"123456789" -> 0xCBF43926`）、CRC-32C（`"123456789" -> 0xE3069283`）、CRC-64-XZ（`"123456789" -> 0x995DC9BBDF1939FA`）、Adler-32（`"Wikipedia" -> 0x11E60398`、`"123456789" -> 0x091E01DE`）及分片增量一致性；
- FNV-1a 32/64（`""`/`"a"`/`"foobar"`）与 MurmurHash3 x86_32 / x64_128 官方向量；
- SipHash-2-4 在 `key = 00 01 .. 0f` 下长度 `0, 1, 7, 8, 15, 16, 31, 63` 官方向量、`0..63` 双入口一致与非法密钥长度负控；
- Jump Consistent Hash 1,000 键从 `10 -> 11` 桶单调迁移与非法桶数负控。
Native、JVM、ASan+UBSan+LSan 三端及 26 包 `doc_metadata.py` 逐字节对拍全绿。

## 4. 不做的（理由）

- **不在此包重复实现加密哈希或 XXH64**：SHA-256/SHA-512/HMAC/ChaCha20-Poly1305 已归属 `packages/sha2`，XXH64 已随 Zstandard 归属 `packages/inflate/src/zstd.dawn`，本包专注通用校验和、非加密哈希、SipHash-2-4 与一致性哈希。
- **不做硬件 SIMD/CRC32C 内联汇编**：纯 Dawn 实现保持 Native/JVM/WASI 三端零平台依赖与零 C FFI；若未来热路径有实测瓶颈，再按单点基准论证底层加速。
