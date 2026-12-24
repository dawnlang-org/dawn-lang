# packages/aes 设计文档

> 状态：current（2026-12-24，纯 Dawn 零外部依赖 FIPS 197 AES-128/192/256、NIST SP 800-38D AES-GCM AEAD、AES-CTR 与 PKCS#7 AES-CBC 包）

## 1. 目标与边界

`packages/aes`（模块路径 `aes/aes`）提供纯 Dawn 零外部依赖的对称密码核心，服务 TLS 1.3、JWE、云存储信封加密与跨平台工具链，涵盖 FIPS 197（AES-128/192/256）、NIST SP 800-38D（AES-GCM AEAD）、NIST SP 800-38A（AES-CTR）与 PKCS#7 AES-CBC，在 Native、JVM 与 WASI 后端逐位一致且零 UBSan 有符号溢出。

## 2. 算法与安全设计

- **FIPS 197 轮密钥扩展与块加解密**：`AesKey` 为不透明预扩展轮密钥类型，`aes_key_new` 严格只收 `16 / 24 / 32` 字节（10 / 12 / 14 轮），其余长度 fail-closed。S-Box 与逆 S-Box、行移位、$GF(2^8)$ `MixColumns`/`InvMixColumns` 均在 `std/mem` 平面 `I64Buf` 中以纯无符号字节（`0..255`）执行，不依赖任何有符号左移或平台字长行为。
- **NIST SP 800-38D AES-GCM AEAD**：
  - 完整实现 $GF(2^{128})$ 有限域乘法（约化多项式 $x^{128} + x^7 + x^2 + x + 1$，以 16 字节状态逐位右移并按最低位条件异或 `0xe1` 常量）与 `GHASH`。
  - 支持标准 12 字节（96-bit）Nonce 直接拼接 `0x00000001` 构造 `J0`，也支持任意非零长度 Nonce 经 `GHASH(H, nonce || pad || 0^64 || [len(nonce)*8]_64)` 推导 `J0`；空 Nonce 一律 fail-closed。
  - `GCTR` 仅递增 16 字节计数器末 4 字节（32 位大端回绕），符合 SP 800-38D §6.2；`aes_gcm_open` / `aes_gcm_open_combined` 先完成完整 `GHASH` 计算再以 `constant_time_eq` 逐字节常量时间比对 16 字节标签，验签失败时不返回任何明文分片。
- **AES-CTR 与 PKCS#7 AES-CBC**：`aes_ctr_xor` 采用 128 位大端全块计数递增（匹配 NIST SP 800-38A F.5）；`aes_cbc_decrypt_pkcs7` 校验密文非空且为 16 字节整数倍，全遍历检查最后一块填充字节均等于 `pad_len`（`1..16`），畸形填充 fail-closed。

## 3. 不做的（理由）

- 不在纯 Dawn 软件实现中声称硬件级抗缓存时序侧信道（如 AES-NI）：本包定位为跨三后端可移植零依赖参考与通用软件加密库，并保证标签比对与填充检查采用全遍历无短路写法。
- 不暴露无填充裸 ECB 批量加密接口：单块原语 `aes_encrypt_block`/`aes_decrypt_block` 仅接收精确 16 字节，防止调用方误用不安全的 ECB 模式加密任意长消息。
