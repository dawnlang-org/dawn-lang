# `packages/otp` 纯 Dawn RFC 4226/6238 HOTP/TOTP 与 `otpauth://` 包设计

> 状态：current（2026-12-24）

## 1. 背景与目标

服务端登录、后台运维与敏感操作二次确认均需要标准双因素认证（2FA）原语：RFC 4226 HOTP、RFC 6238 TOTP（SHA-1 / SHA-256 / SHA-512）、RFC 4648 Base32 密钥编解码、`otpauth://` 扫码 URI 与防重放时钟偏移校验。

`packages/otp`（模块 `otp/otp`）仅依赖本地纯 Dawn `packages/sha2`（复用 `sha2/hmac` 的 HMAC-SHA256 与常量时间比对 `hmac.equal`、以及 `sha2/aead` 的 `hmac_sha512`），内置零 UBSan 溢出的纯 Dawn HMAC-SHA1，在 Native、JVM 与 WASI 三端语义完全一致。

## 2. 核心设计

### 2.1 全算法 HOTP / TOTP 与防重放窗口校验

- **算法与配置类型**：`OtpAlgorithm`（`Sha1`/`Sha256`/`Sha512`）、`OtpKind`（`OtpTotp`/`OtpHotp`）、`OtpError`、`TotpConfig`、`HotpConfig`、`OtpUri`、`default_totp_config` 与 `default_hotp_config`。
- **纯逻辑时钟与常量时间校验**：
  - `hotp_code` 与 `totp_code` 显式接收 `counter` / `unix_secs`，支持 `6..8` 位前导零补齐，严格拒绝空密钥、负计数器、非法位数与非正步长周期；
  - `verify_totp(cfg, code, unix_secs, skew_steps = 1)` 在 `[step - skew, step + skew]` 窗口内对所有候选时间步执行常量时间比对（限制 `skew_steps <= 10` 防误配），命中时返回 `Some(matched_step)` 供调用方持久化 `last_accepted_step` 防同窗重放；
  - `verify_hotp(cfg, code, counter, lookahead = 5)` 命中时返回 `Some(matched_counter + 1)` 供调用方推进服务端计数器。

### 2.2 Base32 密钥与 `otpauth://` URI

- **`encode_secret_base32` / `decode_secret_base32`**：遵循 RFC 4648，编码输出标准无填充大写 Base32；解码大小写不敏感、忽略空格与连字符、兼容合法 `=` 填充，严格拒绝非法字符、非法长度与非零尾部填充位。
- **`format_otpauth_uri` / `parse_otpauth_uri`**：支持 `otpauth://totp/...` 与 `otpauth://hotp/...`，严格百分号编解码并校验路径 `issuer` 与查询 `issuer` 一致性（防范钓鱼签发方混淆）以及 HOTP 必填 `counter`。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零 C FFI 下完成：

- 逐比特通过 **RFC 4226 Appendix D 全部 10 组 HOTP 向量**（`counter = 0..9`）与 **RFC 6238 Appendix B 全部 18 组 8 位 TOTP 向量**（6 个时间戳 x SHA-1/SHA-256/SHA-512）共 28 组官方向量，以及时钟偏移防重放、HOTP lookahead、`otpauth://` 往返与 9 项 fail-closed 负控；
- Native `./bin/dawn test packages/otp`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/otp` 与 ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/otp`，0 泄漏 0 UB）全部通过；
- `./bin/dawn fmt packages/otp --check`、`./bin/dawn test site`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、26 包清单锁（`site/java-metadata.lock.json` 与 `scripts/native-cli-contract/doc_metadata.py`）与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不隐式读取系统墙钟或持久化重放状态**：显式传入 `unix_secs` 与返回 `Some(matched_step)` 使验证核心保持 100% 纯函数确定性，重放账本由上层数据库或缓存管理。
- **不内置二维码位图渲染**：`format_otpauth_uri` 输出标准 `otpauth://` 字符串，二维码绘制交由前端或独立图形包处理。
