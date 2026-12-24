# 密码学与安全基础包设计文档索引

> 状态：current（纯 Dawn 密码学与安全基础包（aes、blake3、checksum、kdf、otp、asn1、ecdsa、rsa、noise）设计文档分片索引。）

| 文档 | 状态 | 说明 |
|---|---|---|
| [pkg-aes-design.md](../pkg-aes-design.md) | current | 纯 Dawn 零外部依赖对称密码包 `packages/aes`（`aes/aes`）：实现 FIPS 197 AES-128/192/256 分组密码、NIST SP 800-38D AES-GCM AEAD（$GF(2^{128})$ GHASH、96-bit 与任意非空 Nonce `J0` 推导、常量时间 16 字节标签校验）、NIST SP 800-38A AES-CTR 与 PKCS#7 AES-CBC，全量通过 FIPS 197 C.1/C.2/C.3 与 NIST GCM/CTR 官方向量，Native/JVM/ASan 全绿。 |
| [pkg-blake3-design.md](../pkg-blake3-design.md) | current | 纯 Dawn 零外部依赖官方 BLAKE3 密码哈希包 `packages/blake3`（`blake3/blake3`）：完整实现 7 轮压缩、1,024 字节 Chunk 状态机、二元 Merkle 树归并栈、`hash`/`keyed_hash`/`derive_key` 三模式、任意长度 XOF 流式 `Hasher` 与常量时间比较，逐比特通过 15 组官方长度向量与 131 字节 XOF 校验，Native/JVM/ASan 全绿。 |
| [pkg-checksum-design.md](../pkg-checksum-design.md) | current | `packages/checksum` 纯 Dawn 零外部依赖校验和与非加密哈希包设计。 |
| [pkg-kdf-design.md](../pkg-kdf-design.md) | current | 纯 Dawn 零外部依赖内存困难口令哈希与密钥派生包 `packages/kdf`（`kdf/kdf`）：双 32 位无符号半字零 UBSan 溢出实现 RFC 7693 BLAKE2b、RFC 9106 Argon2id/Argon2i/Argon2d（含标准 PHC 字符串编解码与常量时间 `verify_password_phc`）以及 RFC 7914 scrypt（Salsa20/8 + BlockMix + ROMix + PBKDF2-HMAC-SHA256），全量通过 RFC 7693/9106/7914 官方向量，Native/JVM/ASan 全绿。 |
| [pkg-otp-design.md](../pkg-otp-design.md) | current | 纯 Dawn 零 C 双因素认证包 `packages/otp`（`otp/otp`，仅依赖 `sha2`）：完整实现 RFC 4226 HOTP、RFC 6238 TOTP（SHA-1/SHA-256/SHA-512）、RFC 4648 Base32 密钥编解码、`otpauth://` 扫码 URI 与常量时间防重放窗口校验，逐比特通过 RFC 4226 Appendix D 全部 10 组与 RFC 6238 Appendix B 全部 18 组共 28 组官方向量，Native/JVM/ASan 全绿。 |
| [pkg-asn1-design.md](../pkg-asn1-design.md) | current | 纯 Dawn 零 C 严格 ASN.1 DER、RFC 7468 PEM 与 X.509 v3 证书包 `packages/asn1`（`asn1/asn1`，仅依赖 `sha2`）：严格按 X.690 DER 拒绝非规范 BER 歧义，支持多块 PEM 链、X.509 v3 DN/Validity/SAN/BasicConstraints/KeyUsage 解析，并串联 `sha2/ed25519` 实现 RFC 8410 Ed25519 自签发与密码学验签闭环（含真实 OpenSSL 3.6.4 Ed25519 证书跨实现验签通过），Native/JVM/ASan 全绿。 |
| [pkg-ecdsa-design.md](../pkg-ecdsa-design.md) | current | `packages/ecdsa` 纯 Dawn 零 C NIST P-256 ECDSA / ECDH / RFC 6979 设计。 |
| [pkg-rsa-design.md](../pkg-rsa-design.md) | current | `packages/rsa` 纯 Dawn 零 C RFC 8017 RSA（RS256/PS256/OAEP-SHA256）CIOS Montgomery CRT 模幂与严格 PKCS#1/SPKI DER 编解码设计。 |
| [pkg-noise-design.md](../pkg-noise-design.md) | current | `packages/noise` 纯 Dawn 零 C Noise Protocol Framework Revision 34（`25519_ChaChaPoly_SHA256`、12 基础模式与 `IKpsk2`/`XXpsk3`）加密握手与安全传输设计。 |
