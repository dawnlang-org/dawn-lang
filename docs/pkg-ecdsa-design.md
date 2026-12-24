# `packages/ecdsa` 纯 Dawn 零 C NIST P-256 ECDSA / ECDH / RFC 6979 设计

> 状态：current

## 1. 背景与定位

TLS 1.3、JWT `ES256`（RFC 7515）、WebAuthn/FIDO2 与 X.509 P-256 证书验签都依赖 NIST P-256（`secp256r1`）椭圆曲线签名与密钥协商。此前主干已有 `packages/sha2`（SHA-256/512、HMAC、ChaCha20-Poly1305、X25519、Ed25519），本包 `packages/ecdsa`（公开模块 `ecdsa/ecdsa`，仅依赖同仓 `sha2 = "../sha2"`）以 100% 纯 Dawn、零 C FFI 补齐最后一块现代椭圆曲线密码拼图。

## 2. 核心设计取舍

### 2.1 16 位无符号肢与统一 CIOS Montgomery 乘（零 C UBSan 有符号溢出）
- 256 位有限域元素表示为 16 个小端无符号 16 位肢（`0..65535`），避免 32x32 位乘法超出有符号 `INT64_MAX` 触发 Native C UBSan 报错。
- 素域 `GF(p)`（`p = 2^256 - 2^224 + 2^192 + 2^96 - 1`，`(-p^-1) mod 2^16 = 0x0001`）与群阶域 `GF(n)`（`(-n^-1) mod 2^16 = 0xBC4F`）共用同一套 CIOS Montgomery 乘法（`R = 2^256`）；所有内层累加项严格不超过 `0xFFFFFFFF < 2^32`，在 Native 与 JVM 两端逐比特一致。
- 模逆元与 SEC1 压缩点平方根分别通过 Fermat 幂 `a^(p-2) mod p`、`a^(n-2) mod n` 与 `a^((p+1)/4) mod p`（因 `p == 3 mod 4`）在 Montgomery 域内固定步数完成。

### 2.2 Renes-Costello-Batina 完备射影点运算与固定步数常数时间标量乘
- 采用 Renes-Costello-Batina（2015, ePrint 2015/1060）面向 `a = -3` 短 Weierstrass 曲线的完备射影点加（Algorithm 4）与倍点（Algorithm 6），彻底消除无穷远点、倍点与互逆点等异常分支。
- 标量乘在单次 `std/mem.with_mem` 扁平工作区（512 `Int` 槽，零中途堆分配）内执行固定 256 步双倍加，并用无分支 16 位掩码 `bit * 0xFFFF` 选择累加器，杜绝秘密相关控制流分支。
- `public_key_from_sec1` 严格校验 65 字节未压缩点（`0x04 || X || Y`）与 33 字节压缩点（`0x02`/`0x03 || X`）满足 `x < p`、`y < p` 与 `y^2 == x^3 - 3x + b mod p`，拒绝无穷远点与非二次剩余。

### 2.3 RFC 6979 确定性签名与严格线格式
- 完整实现 RFC 6979 §3.2 `HMAC_DRBG(SHA-256)`（直接复用 `sha2/sha256` 与 `sha2/hmac`），提供与 RFC 6979 附录 A.2.5 逐字节一致的 `sign_rfc6979` / `sign_rfc6979_prehashed`，以及默认自动规范化 low-S（`s <= n / 2`）防延展攻击的 `sign` / `sign_prehashed`。
- 线格式同时支持 64 字节定长 `R || S`（JWT ES256 / WebCrypto）与严格规范 ASN.1 DER `SEQUENCE { INTEGER r, INTEGER s }`（拒绝负整数、非最小前导 `0x00` 填充、截断与尾随垃圾字节）。

## 3. 验证与实测数据

- **官方标准向量**：内嵌单测逐字节验证 RFC 6979 Appendix A.2.5（`"sample"` 与 `"test"` 的 `k`, `r`, `s` 与公钥 `Ux`/`Uy`）、RFC 5903 §8.1 P-256 ECDH 双方对称共享密钥 `Z.x`、SEC1 压缩/未压缩往返，以及 Wycheproof 风格全套非法标量/离曲线点/非规范 DER/1-bit 篡改负控。
- **OpenSSL 3.6.4 双向互通实测**：验证本包产出的 P-256 公钥与 DER 签名可被本机 `openssl pkeyutl -verify` 通过，且 OpenSSL 产出的签名与 ECDH 共享密钥与本包逐字节一致。
- **三端门禁**：Native、JVM、ASan+UBSan+LSan（0 泄漏、0 UB）及 26 包 `doc_metadata.py` 逐字节对拍全绿。

## 4. 不做的（理由）

- **不在此包实现 P-384 / P-521 / secp256k1**：本包聚焦 Web/TLS/FIDO2/JWT 最核心的 NIST P-256 曲线；扩展多曲线可在需要时作为独立模块增加，不提前引入未验证曲线常量表。
- **不声称硬件级抗侧信道防护**：纯软件高级语言运行于托管或通用原生运行时之上，无法屏蔽 CPU 缓存行或物理功耗侧信道；高安全密钥托管场景应结合 HSM。
