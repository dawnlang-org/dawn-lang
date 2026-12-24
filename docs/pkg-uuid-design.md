# `packages/uuid` 纯 Dawn 零依赖 RFC 9562 UUID、ULID 与通用二进制文本编码设计

> 状态：current（2026-12-24）

## 1. 背景与目标

分布式主键、请求追踪 ID、Web 令牌编码、数据库存储与协议消息普遍需要 RFC 9562 UUID（特别是时间有序的 UUIDv7 与确定性命名空间 UUIDv5）、ULID 以及严格的 RFC 4648 Base64/Base64url/Base32、Base58 与 Hex 编解码能力。此前仓库缺少独立、零 C 依赖且面向纯函数确定性测试的通用标识符与编码基础包。

`packages/uuid`（模块 `uuid/uuid`）以 100% 纯 Dawn、零外部依赖、零 C FFI 提供完整 RFC 9562 UUID、ULID 与二进制文本编码套件，在 Native、JVM 与 WASI 三端逐字节一致。

## 2. 核心设计

### 2.1 RFC 9562 UUID（v4 / v5 / v7 / Nil / Max）

- **数据结构**：`Uuid` 以 16 字节确定性 `Bytes` 封装，`UuidVersion` 区分 `Nil`、`Max`、`V4`、`V5`、`V7` 与 `Other(Int)`，`UuidError` 统一报告 fail-closed 诊断。
- **确定性构造与标准常量**：
  - 提供 `nil_uuid`、`max_uuid` 及 RFC 9562 标准命名空间 `ns_dns`、`ns_url`、`ns_oid`、`ns_x500`；
  - `uuid_v4_from_random(rand16)` 写入版本 4（`0100`）与 RFC 9562 变体（`10xx`）位；
  - `uuid_v5(namespace, name)` 内置零依赖纯 Dawn SHA-1 实现，严格按 RFC 9562 §5.5 拼接命名空间 16 字节与名称 UTF-8 字节并取前 16 字节覆写版本 5 与变体位，逐比特对齐 §A.4 标准向量；
  - `uuid_v7_from_parts(unix_ms, rand10)` 严格按 RFC 9562 §5.7 组装 48 位大端毫秒时间戳、版本 7 位与 74 位随机位（拒绝负数与超 48 位时间戳），支持 `uuid_v7_timestamp_ms` 提取与无符号大端字节序 `compare_uuid`。
- **解析与格式化**：`parse_uuid` 兼容 36 字符连字符、32 字符紧凑 hex、`urn:uuid:...` 与 `{...}`，大小写不敏感，严格拦截长度、连字符位置与非十六进制字符错误；提供 `format_uuid`、`format_uuid_upper`、`format_uuid_simple`、`format_uuid_urn`。

### 2.2 ULID（Crockford Base32 时间有序 128 位 ID）

- `ulid_from_parts(unix_ms, rand10)` 与 `ulid_timestamp_ms` 处理 48 位大端毫秒时间戳加 80 位随机负载；`ulid_increment` 在同毫秒内执行 80 位大端加一并在全 `0xFF` 溢出时 fail-closed 报错。
- `format_ulid` 输出 26 字符大写 Crockford Base32；`parse_ulid` 大小写不敏感，按 Crockford 规范将 `I`/`L` 折合为 `1`、`O` 折合为 `0`，拒绝非法字符 `U` 与首字符大于 `7` 的 128 位溢出；`ulid_to_uuid` 与 `uuid_to_ulid` 提供无损 16 字节互转。

### 2.3 通用二进制文本编码套件（Hex / Base64 / Base64url / Base32 / Base58）

- **RFC 4648 严格解码**：`base64_decode`、`base64url_decode` 与 `base32_decode` 除校验字符集、长度与填充位位置外，严格执行 RFC 4648 §3.5 规范性检查，拒绝任何非零填充尾比特（杜绝非规范多义编码）。
- **Bitcoin Base58**：`base58_encode` 与 `base58_decode` 采用标准 58 字符表（排除 `0`/`O`/`I`/`l`），以精确大端基数转换保留全部前导零字节（`0x00 <-> '1'`）。
- **Hex**：`hex_encode`、`hex_encode_upper` 与 `hex_decode` 拒绝奇数长度与非法十六进制字符。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- Native `./bin/dawn test packages/uuid`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/uuid` 与 ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/uuid`，0 泄漏）全部通过，完整覆盖 RFC 9562 Appendix A 与 RFC 4648 §10 官方向量及全部负控；
- `./bin/dawn fmt packages/uuid --check`、`./bin/dawn test site`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、25 包清单锁（`site/java-metadata.lock.json` 与 `scripts/native-cli-contract/doc_metadata.py`）与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不内置系统时钟或操作系统随机数熵源调用**：将熵与时间戳作为显式参数传入（`uuid_v4_from_random`、`uuid_v7_from_parts`、`ulid_from_parts`），保持包内 100% 纯函数、跨 Native/JVM/WASI 零 FFI 且可完全复现 RFC 标准向量；调用方可在应用边界注入 CSPRNG 与时钟。
- **不实现已废弃的基于 MAC 地址的 UUIDv1 / v2 或 MD5 UUIDv3**：RFC 9562 明确推荐以 UUIDv7 替代 v1、以 SHA-1 UUIDv5 替代 v3，减少不必要的过时哈希与隐私泄露面。
- **不提供宽松忽略空白或非法尾比特的解码模式**：安全令牌与主键解析必须保持唯一规范表示，默认 fail-closed 符合 RFC 4648 §3.5。
