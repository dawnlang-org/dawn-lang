# `packages/rsa` 纯 Dawn 零 C RFC 8017 RSA 密码基础包设计

> 状态：current

## 1. 背景与定位

JWT `RS256`/`PS256`、TLS 1.3 证书与握手验签、X.509 根证书链校验以及云 API 密钥封装都需要完整的 RFC 8017（PKCS#1 v2.2）RSA 能力。本包 `packages/rsa`（公开模块 `rsa/rsa`，仅依赖同仓本地 `sha2 = "../sha2"`）以 100% 纯 Dawn、零 C FFI 补齐最后一块现代互联网公钥密码拼图，支持 512 至 4096 位密钥（含 1024/2048/3072/4096 标准位数）在 Native、ASan 与 JVM 三端逐字节一致运行。

## 2. 核心设计取舍

### 2.1 16 位无符号肢 CIOS Montgomery 模幂与 CRT 加速（零 C UBSan 溢出）
- 所有多精度无符号大整数采用小端 16 位肢（`0..65535`）存放于 `std/mem.with_mem` 扁平工作区（零中途堆分配），单步乘加 `t[j] + a[i] * b[j] + carry <= 0xFFFFFFFF < 2^32 << 2^63`，彻底杜绝 C UBSan 有符号溢出。
- 模幂采用 4-bit 固定窗口 CIOS Montgomery 算法（对任意奇数模数通过 4 步 Newton 迭代求 `(-n0^-1) mod 2^16` 并用 `32*L` 次倍增模约简计算 `R^2 mod n`）；私钥含 CRT 参数（`p, q, dp, dq, qinv`）时自动走双半长 CRT 路径，使 2048 位签名/解密从 128 肢降至两次 64 肢计算，速度提升约 4 倍，单次 2048 位签验均在毫秒级完成。

### 2.2 严格 RFC 8017 三大方案与防攻击边界
- **RSASSA-PKCS1-v1_5（SHA-256）**：验签不解析恢复出的 ASN.1 结构，而是按目标长度 `k` 精确拼出 `0x00 || 0x01 || 0xFF... || 0x00 || SHA256_DIGEST_INFO || digest32` 并与 `sig^e mod n` 做全字节常数时间 `sha2/hmac.equal` 比对（同时严格校验 `len(sig) == k` 且 `sig < n`），从根源阻断 Bleichenbacher 伪造攻击。
- **RSASSA-PSS（SHA-256 / MGF1-SHA256）**：完整实现 `emBits = modBits - 1` 最高位掩码清零、`0xbc` 尾字节、`0x00...0x01` 分隔符与 `H == H'` 校验，显式传入 `salt` 便于确定性测试与外部 CSPRNG 接入。
- **RSAES-OAEP（SHA-256 / MGF1-SHA256）**：显式传入 32 字节 `seed`，解密端完成完整去掩码与填充扫描后对所有异常统一返回 `DecryptionFailed`，避免暴露细粒度错误构成 padding oracle。
- **严格 ASN.1 DER 编解码**：支持 PKCS#1 `RSAPublicKey`、SPKI `SubjectPublicKeyInfo`（校验 `rsaEncryption` OID `1.2.840.113549.1.1.1` + `NULL` + `BIT STRING` 零未用位）与 PKCS#1 `RSAPrivateKey`（校验 `version == 0` 与 `p * q == n`），拒绝非最短长度、负整数、多余前导零与尾随垃圾字节。

## 3. 验证与实测数据

- **内置向量与负控测试**：覆盖 1024/2048 位密钥的 PKCS#1 v1.5、PSS、OAEP 确定性往返、PKCS#1/SPKI DER 编解码往返，以及 1-bit 篡改、错误 label、Bleichenbacher 尾随垃圾、超长明文、`sig >= n`、非法 `e=2`/偶数 `n`、非规范 DER 全套负控。
- **OpenSSL 3.6.4 真实 RSA-2048 双向互操作**：验证 OpenSSL 生成的 2048 位 SPKI/PKCS#1 密钥、PKCS#1 v1.5 签名、PSS 签名与 OAEP-SHA256 密文均可由本包解析/验签/解密通过，且本包生成的三类产物均被 OpenSSL `dgst -verify`、`pkeyutl -verify` 与 `pkeyutl -decrypt` 逐字节验证通过。
- **三端门禁**：Native、JVM、ASan+UBSan+LSan（0 泄漏、0 UB）及 26 包 `doc_metadata.py` 逐字节对拍全绿。

## 4. 不做的（理由）

- **不内置大素数密钥生成器（`genrsa`）**：安全密钥生成需要操作系统熵源与多轮 Miller-Rabin/Lucas 素性检验及 FIPS 186-5 约束；密钥生成通常由外部 KMS/OpenSSL 或独立密码工具完成，本包保持纯确定性零 `!io` 契约。
- **不支持 SHA-1 / MD5 弱哈希变体与已淘汰 RSAES-PKCS1-v1_5 解密**：弱哈希与 PKCS#1 v1.5 加密存在已知碰撞与 Bleichenbacher 密文 oracle 风险，本包仅提供现代安全的 SHA-256 系列方案。
