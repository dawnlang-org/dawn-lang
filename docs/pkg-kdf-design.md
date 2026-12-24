# packages/kdf 设计文档

> 状态：current（2026-12-24，纯 Dawn 零外部依赖 RFC 7693 BLAKE2b、RFC 9106 Argon2id/Argon2i/Argon2d + PHC 串与 RFC 7914 scrypt 密钥派生包）

## 1. 目标与边界

`packages/kdf`（模块路径 `kdf/kdf`）提供纯 Dawn 零外部依赖的内存困难口令哈希与密钥派生套件，覆盖 RFC 7693 BLAKE2b、RFC 9106 Argon2d / Argon2i / Argon2id（含标准 PHC 字符串编解码与常量时间验密）以及 RFC 7914 scrypt（PBKDF2-HMAC-SHA256 + Salsa20/8 + BlockMix + ROMix），在 Native、JVM 与 WASI 三后端逐比特一致。

## 2. 零 UBSan 溢出与安全设计

- **全 64 位算术拆双 32 位无符号半字**：Dawn 的 `Int` 为有符号 64 位整数，而 BLAKE2b 与 Argon2 的压缩函数 `G` 频繁涉及 64 位模 $2^{64}$ 加法、64 位循环右移与 `2 * lo32(x) * lo32(y)` 乘法。本包将全部 64 位状态表示为成对非负 32 位半字 `(lo, hi)`（`0 <= lo, hi < 2^32`），所有加/乘/移位中间值严格 `< 2^62 << 2^63 - 1`，从根源杜绝 C UBSan 有符号溢出与移位未定义行为，且 Native 与 JVM 逐比特同值。
- **RFC 9106 Argon2**：完整实现初始摘要 `H0`、可变长哈希 `H'`、Blake2b 风格置换 `P` 与压缩函数 `G`、4-slice 内存矩阵索引（`Argon2d` 数据相关索引、`Argon2i` 数据无关块生成、`Argon2id` 首 pass 前半 slice 数据无关 + 其余数据相关）以及多 pass XOR 覆写；严格校验 `parallelism >= 1`、`time_cost >= 1`、`memory_kib >= 8 * parallelism`、`tag_len >= 4`、`len(salt) >= 8` 并设置内存上限防 OOM 炸弹。
- **PHC 编解码与常量时间验密**：`format_argon2_phc` / `parse_argon2_phc` 遵循标准 `$argon2id$v=19$m=...,t=...,p=...$<b64_nopad_salt>$<b64_nopad_hash>` 格式（严格校验无填充 Base64 与参数合法性）；`verify_password_phc` 采用无短路 `constant_time_eq` 比对标签，篡改返回 `Ok(false)`、畸形串返回 `Err`。
- **RFC 7914 scrypt**：内置标准 SHA-256 / HMAC-SHA256 / PBKDF2-HMAC-SHA256、Salsa20/8 核心、BlockMix 与 ROMix（纯 `std/mem` 平面 `I64Buf` 零堆碎片），严格校验 `N >= 2` 且为 2 的幂次、`r >= 1`、`p >= 1` 及总工作内存上限（防内存炸弹 fail-closed）。

## 3. 不做的（理由）

- 不内置多线程 lane 并行调度：`packages/kdf` 保持零副作用纯函数（无 `!Domain` 效果要求），确保在任意纯上下文与 WASI 上可用；多线程并发哈希可由上层应用在 `std/domain` 层按请求并发。
- 不依赖外部 `packages/sha2`：`packages/kdf` 仅需极简内部 SHA-256/HMAC/PBKDF2 与 BLAKE2b，保持零包依赖以便任何包独立引用。
