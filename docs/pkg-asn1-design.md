# `packages/asn1` 纯 Dawn 严格 ASN.1 DER、PEM 与 X.509 v3 Ed25519 证书包设计

> 状态：current（2026-12-24）

## 1. 背景与目标

TLS 证书解析、JWT 公钥信任链校验与安全审计工具均依赖严格的 ASN.1 DER 编解码、RFC 7468 PEM 封装以及 X.509 v3 证书解析与密码学验签能力。此前仓内仅通过 `packages/tls` 经 `dlopen` 委托 OpenSSL 处理 TLS 握手，缺乏可在 Native、JVM 与 WASI 三端零 C 依赖运行的纯 Dawn ASN.1/X.509 基础包。

`packages/asn1`（模块 `asn1/asn1`）仅依赖本地纯 Dawn `packages/sha2`（复用 `sha2/ed25519`），实现严格 X.690 DER 编解码、RFC 7468 PEM 编解码、RFC 5280 X.509 v3 证书解析以及 RFC 8410 Ed25519 证书签发与验签完整闭环。

## 2. 核心设计

### 2.1 严格 X.690 ASN.1 DER TLV 编解码（Fail-Closed）

- **类型模型**：`TagClass`（`Universal`/`Application`/`ContextSpecific`/`Private`）、`DerTag`、`DerNode(tag, raw_value, children)`、`DerLimits(max_depth, max_nodes, max_bytes)`、`default_limits` 与 `Asn1Error(message, offset)`。
- **拒绝一切非规范 BER 歧义**：
  - 拒绝不定长 `0x80`、保留长度字节 `0xFF` 与非最短长度编码（如 `0x81 0x05` 或前导 `0x00` 长度字节）；
  - 拒绝非最小 `INTEGER`（多余前导 `0x00`/`0xFF`）、非规范 `BOOLEAN`（除 `0x00`/`0xFF` 外任何字节）、`BIT STRING` 非法未使用位数或末尾非零填充位、非最小 `0x80` 前导 OID 弧与单弧 OID、顶层尾随字节及超限嵌套/节点数；
  - 提供完整原语与构造助手：`der_bool`、`der_int_bytes`、`der_int`、`der_bit_string`、`der_octet_string`、`der_null`、`der_oid` / `parse_oid` / `format_oid`、`der_utf8_string`、`der_printable_string`、`der_ia5_string`、`der_utc_time`、`der_generalized_time`、`der_sequence`、`der_set`、`der_context_explicit` 与 `der_context_implicit`。

### 2.2 RFC 7468 PEM 与 RFC 5280 / RFC 8410 X.509 v3

- **PEM**：`PemBlock(label, der)`、`parse_pem_blocks(text)` 支持单文件多证书链、CRLF/LF 换行、跳过前导/块间注释，严格校验 `BEGIN`/`END` 标签精确一致与 Base64 合法性；`encode_pem(label, der)` 按标准 64 列折行。
- **X.509 v3 解析**：`parse_x509_der`、`parse_x509_pem`、`parse_x509_chain_pem` 解析版本号、序列号、签名算法（校验内外 OID 一致）、`DistinguishedName`（`cn`/`org`/`ou`/`country`/RDNs）、`Validity`、`PublicKeyInfo`、`BasicConstraints`、`KeyUsage` 与 `SanEntry`（DNS/IP/URI/Email），并从原始 DER 直接切片保留未重编码的 `tbs_der` 与 `signature_bytes`。
- **纯 Dawn Ed25519 签发与验签闭环**：
  - `build_self_signed_ed25519_cert` 按 RFC 8410 §3（Ed25519 `AlgorithmIdentifier` 省略参数、不附 `NULL`）构造标准 X.509 v3 `TBSCertificate`，经 `ed25519.ed25519_sign` 签名封装；
  - `verify_x509_ed25519` 经 `ed25519.ed25519_verify` 对 `cert.tbs_der` 直接验签，不仅覆盖自签往返与单比特篡改拒收，还内嵌真实 OpenSSL 3.6.4 签发的 512 字节 Ed25519 X.509 v3 证书 DER 完成跨实现解析与验签实测。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零 C FFI 下完成：

- Native `./bin/dawn test packages/asn1`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/asn1` 与 ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/asn1`，0 泄漏 0 UB）全部通过；
- `./bin/dawn fmt packages/asn1 --check`、`./bin/dawn test site`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、26 包清单锁（`site/java-metadata.lock.json` 与 `scripts/native-cli-contract/doc_metadata.py`）与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不内置 RSA/ECDSA 大数签名实现与完整 X.509 路径吊销状态机（CRL/OCSP）**：Ed25519 由仓内已有的纯 Dawn `packages/sha2` 直接提供零依赖闭环；RSA/P-256 证书仍可完整解析全部字段与 OID，避免在本包引入额外大数密码原语或网络 I/O 依赖。
- **不接受宽松 BER 解析模式**：允许不定长、非最小整数或非零填充位是历史上多起证书伪造漏洞的直接根因，统一按 X.690 DER fail-closed 执行。
