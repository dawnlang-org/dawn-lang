# packages/ssh 设计说明

> 状态：current。基于 `packages/sha2` 的纯 Dawn 零 C OpenSSH 密钥、SSHSIG 签名与 SSH-2.0 Sans-I/O 线协议基础包设计。

## 定位与目标

`packages/ssh` 复用主干 `packages/sha2` 中现成的 `sha256`、`aead`（SHA-512）、`ed25519`（Ed25519 与 X25519）与常量时间比较，零 C FFI、零子进程地提供四个高频 SSH 基础设施能力：

1. **RFC 4251 二进制线类型编解码器（`SshWriter` / `SshReader`）**：完整支持 `byte`、`boolean`、`uint32`、`uint64`、`string`、规范二补码 `mpint`（RFC 4251 §5：剥离冗余前导 `0x00`、最高位为 1 时补前导 `0x00`、零编码为空串）与逗号分隔 `name-list`，严格边界检查并杜绝有符号溢出。
2. **OpenSSH `ssh-ed25519` 公钥、指纹、`authorized_keys` 与 `known_hosts`**：
   - 支持规范二进制公钥 blob（`string "ssh-ed25519" || string pub32`，拒绝非 32 字节或尾随垃圾）、单行 `ssh-ed25519 <base64> [comment]` 编解码，以及精确匹配 `ssh-keygen -lf` 的 `SHA256:<无尾=标准Base64(SHA-256(blob))>` 指纹。
   - 支持 `authorized_keys`（跳过空行与 `#` 注释，保留可选前缀选项）与 `known_hosts`（逗号分隔多主机名与 `[host]:port` 精确匹配）。
3. **OpenSSH `SSHSIG`（`PROTOCOL.sshsig` v1）签名与验签**：
   - `sign_sshsig_ed25519` 严格按 `"SSHSIG" || string namespace || string "" || string "sha512" || string SHA512(message)` 构造签名原文，使用 `sha2/ed25519` 签名并打包为标准 70 列换行 PEM Armor（`-----BEGIN SSH SIGNATURE-----`）。
   - `verify_sshsig_ed25519` 支持 `sha512` 与 `sha256` 两种摘要算法，严格校验魔数、版本 `1`、公钥匹配、`namespace` 匹配与签名有效性，任何 1 bit 篡改均 fail-closed 拒绝。
   - 已通过本机真实 OpenSSH `ssh-keygen` 双向互操作实测：`ssh-keygen -lf` 指纹逐字符一致、`ssh-keygen -Y sign` 产出由纯 Dawn 验签通过、纯 Dawn 产出由 `ssh-keygen -Y verify` 验签通过。
4. **RFC 4253 SSH-2.0 Sans-I/O 线帧与 `curve25519-sha256` 密钥派生**：
   - 版本交换横幅编解码（支持跳过服务端前置文本行、强制 `SSH-2.0-` 与 255 字节行上限）。
   - 明文二进制包编解码（满足 `>= 4` 字节随机/确定填充且总长对齐 `max(8, block_size)`），增量解码 `decode_binary_packet` 支持逐字节分片返回 `SshPktIncomplete`，严格拒绝超长包与 `< 4` 填充。
   - `KexInit`（`SSH_MSG_KEXINIT = 20`）编解码、`negotiate_algorithms` 客户端优先算法协商与 RFC 4253 §7.2 `derive_session_keys`（`SHA-256(K || H || 'A'..'F' || session_id)` 迭代扩展至所需长度，可直接搭配 `sha2/ed25519.x25519` 完成无 C 的 `curve25519-sha256` 密钥派生）。

## 关键取舍

- **复用 `packages/sha2` 而非重复实现密码原语**：仅声明 `sha2 = "../sha2"` 一个本地依赖，共享已经过 RFC 8032 / RFC 7748 向量与 ASan/UBSan 验真的 Ed25519/X25519/SHA-256/SHA-512 实现。
- **纯值 Sans-I/O 与确定性测试**：不包含套接字、伪终端或进程调度代码；明文包填充长度遵循协议约束，同时允许调用方组合 `std/net` 实现上层传输。
- **内置极简标准 Base64**：仅实现 RFC 4648 标准 Base64（带严格字符/填充校验与 PEM 70 列折行），避免引入额外包依赖。

## 不做的（理由）

- **不做完整加密传输状态机（`chacha20-poly1305@openssh.com` 在线重协商、通道多路复用、SFTP/exec 子系统与代理转发）**：完整 SSH 会话状态机涉及 TCP 长连接、重密钥窗口、流量窗口与交互认证流，应在 `packages/ssh` 提供的线帧、KEX 派生与密钥原语之上由独立传输层实现。
- **不做 RSA / ECDSA / DSA 旧密钥格式与 bcrypt 加密私钥（`openssh-key-v1`）解密**：聚焦现代默认推荐且在纯 Dawn 中可零 C 恒定时间实现的 `ssh-ed25519` 与 `curve25519-sha256` 套件。
- **不做 `known_hosts` HMAC-SHA1 哈希主机名（`|1|salt|hash`）**：本包聚焦明文主机名与 `[host]:port` 精确匹配，避免为旧式 SHA-1 主机名哈希额外引入密码分支。
