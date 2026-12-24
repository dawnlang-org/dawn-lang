# `packages/email` 纯 Dawn 零依赖 RFC 5322 / MIME 与 Sans-I/O SMTP 设计

> 状态：current

## 1. 背景与定位

Web 服务通知邮件、账户校验邮件、监控告警投递与邮件归档解析都需要可靠的 RFC 5322 / MIME 编解码与 RFC 5321 SMTP 协议原语。本包 `packages/email`（公开模块 `email/email`，零外部依赖）以纯函数式与 Sans-I/O 方式实现邮箱地址校验、防头注入的 RFC 5322/2047 头编解码、Quoted-Printable/Base64 传输编码、嵌套 MIME 邮件树构建与解析，以及 RFC 5321 SMTP 点填充、命令编码与多行响应增量解析，在 Native、ASan 与 JVM 三端逐字节一致。

## 2. 核心设计取舍

### 2.1 RFC 5322 地址校验、折叠与零头注入红线
- `validate_addr_spec` 严格检验 `local@domain` 格式，拒绝空白、控制字符、`\r`/`\n`、首尾点与连续点。
- 所有头名、头值与 SMTP 命令参数在编码前一律执行零 `\r`/`\n`/NUL 校验（`HeaderInjection`），从根源阻断 `\r\nBcc: evil@example.com` 等邮件头或 SMTP 命令走私攻击。
- `encode_header_value` 对含非 ASCII 字节的显示名或主题自动产出 RFC 2047 `=?UTF-8?B?...?=` 或 `=?UTF-8?Q?...?=` 编码字，并按 78 列安全折叠；`parse_message` 按 RFC 5322 §2.2.3 规则将 `\r\n ` / `\r\n\t` 折叠行完整展开（unfolding）后再解码。
- `build_message` 严格不将 `EmailMessage.bcc` 写入任何输出邮件头（`Bcc` 仅由外层 SMTP 信封 `RCPT TO` 投递）。

### 2.2 RFC 2045 传输编码与深度受限 MIME 解析树
- `encode_qp` 严格遵守 76 字节行宽软换行（`=\r\n`）并将行尾空格/Tab 编码为 `=20`/`=09`；`encode_mime_base64` 按 76 列 CRLF 折行。
- `build_message(msg, boundary_seed)` 按内容自动选择最优结构：纯文本单段 `text/plain`、文本加 HTML 的 `multipart/alternative`，或携带附件的 `multipart/mixed`（内嵌 `multipart/alternative` + Base64 附件），支持显式确定性 `boundary_seed` 保证测试与签名可复现。
- `parse_message(raw, max_depth)` 强制最大递归嵌套深度上限（默认 16 层），拦截恶意深层嵌套 MIME 炸弹与未闭合/畸形边界。

### 2.3 Sans-I/O RFC 5321 SMTP 状态原语
- `smtp_dot_stuff` / `smtp_dot_unstuff` 精确实现 RFC 5321 §4.5.2 透明点填充（行首 `.` 双写为 `..`，规范 `\r\n.\r\n` 终结符）且满足任意内容逐字节无损往返。
- `parse_smtp_reply(buf, offset)` 支持单字节级增量分片解析多行回复（严格校验所有续行 `XYZ-` 与终行 `XYZ ` 持有相同 3 位数字状态码），并由 `parse_ehlo_capabilities` 结构化提取 `STARTTLS`、`SIZE`、`8BITMIME`、`SMTPUTF8` 与 `AUTH` 机制列表。
- `smtp_cmd_auth_plain` 遵循 RFC 4616 将 `\0user\0pass` Base64 编码，并拒绝含 NUL/CR/LF 的凭据。

## 3. 验证与实测数据

- **完整 MIME 往返与安全红线单测**：验证纯文本 + HTML + UTF-8 主题 + 二进制附件的 `build_message -> parse_message` 往返（确认 `Bcc` 零泄露、附件逐字节一致）、RFC 2047 B/Q 编码往返、Quoted-Printable 76 字节软换行与行尾空白转义、SMTP 多行 `250-` 逐字节分片解析、Dot-Stuffing 裸 `.`/`..` 往返、`AUTH PLAIN` 精确编码，以及头注入、非法邮箱、深层嵌套 MIME、坏边界与无效 SMTP 状态码全套负控。
- **外部 `[deps]` 冒烟验证**：在临时项目直接引用 `email = "..."` 运行 README Quick Example 验证通过。
- **三端门禁**：Native、JVM、ASan+UBSan+LSan（0 泄漏、0 UB）及 26 包 `doc_metadata.py` 逐字节对拍全绿。

## 4. 不做的（理由）

- **不内置 TCP / STARTTLS 套接字连接循环**：保持 Sans-I/O 零 `!io` 契约，由调用方按需对接 `std/net` 与 `packages/tls`。
- **不实现 DKIM / SPF / DMARC 验签与 S/MIME 加密**：密钥签名可按需组合 `packages/rsa`、`packages/sha2` 与 `packages/asn1` 在上层实现，避免给基础邮件包引入密码学依赖。
