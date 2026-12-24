# 密码学与安全基础包设计文档索引

> 状态：current（纯 Dawn 密码学与安全基础包（aes、blake3、checksum、kdf、otp、asn1、ecdsa、rsa、noise）设计文档分片索引。）

| 文档 | 状态 | 说明 |
|---|---|---|
| [pkg-aes-design.md](../pkg-aes-design.md) | current | 纯 Dawn 零外部依赖对称密码包 `packages/aes`（`aes/aes`）：实现 FIPS 197 AES-128/192/256 分组密码、NIST SP 800-38D AES-GCM AEAD（$GF(2^{128})$ GHASH、96-bit 与任意非空 Nonce `J0` 推导、常量时间 16 字节标签校验）、NIST SP 800-38A AES-CTR 与 PKCS#7 AES-CBC，全量通过 FIPS 197 C.1/C.2/C.3 与 NIST GCM/CTR 官方向量，Native/JVM/ASan 全绿。 |
