# `packages/mime` 纯 Dawn RFC 9110 内容协商、魔数嗅探与 MIME 邮件包设计

> 状态：current（2026-12-24）

## 1. 背景与目标

Web 服务端、云盘与上传安全校验、反向代理压缩决策以及邮件通知系统均依赖 RFC 9110 Media-Type 解析与 `Accept*` 内容协商、基于原始字节魔数的文件类型嗅探、常用扩展名注册表以及 RFC 5322/2045/2047 MIME 编解码。此前仓内缺乏零外部依赖的统一 MIME 基础包。

`packages/mime`（模块 `mime/mime`）以 100% 纯 Dawn、零外部依赖、零 C FFI 实现上述全部能力，在 Native、JVM 与 WASI 三端语义完全一致。

## 2. 核心设计

### 2.1 RFC 9110 Media-Type 与 q-value 内容协商

- **`MediaType` 解析与格式化**：`parse_media_type` 严格按 RFC 9110 token 字符集校验 `kind`/`subtype` 与参数名、支持带转义引号值与非引号 token 值并拒绝控制字符与未闭合引号；`format_media_type` 对非 token 参数值自动加引号转义。
- **整数千分位质量值内容协商**：`parse_qvalue` 将合法 `q=0.000..1.000` 精确解析为整数 `0..1000` 消除浮点平局抖动。`negotiate_media_type` 严格按 `q` 降序与精确度优先级（`type/sub;param > type/sub > type/* > */*`）选优并执行 `q=0` 显式排除；`negotiate_encoding` 支持 `zstd`/`br`/`gzip`/`identity` 及 `*`/`q=0`；`negotiate_language` 支持 BCP 47 精确与前缀匹配。

### 2.2 WHATWG 魔数嗅探与 90+ 扩展名注册表

- **`sniff_bytes(data: Bytes)`**：直接按原始字节魔数识别 18 类常见二进制与文本格式（PNG、JPEG、GIF、WebP、WAV、BMP、PDF、ZIP、GZIP、Zstandard、TAR 偏移 257 `ustar`、WASM、ELF、SQLite3、FLAC、OGG、MP3/ID3、带 BOM 或无二进制控制符的合法 UTF-8 文本），其余回落 `application/octet-stream`，从根源上防御伪造后缀上传。
- **扩展名与压缩性判定**：`mime_from_extension` 覆盖 90+ 常见 Web/文档/媒体/归档/代码扩展名（大小写不敏感、自动提取末尾扩展名），配套 `default_extension_for_mime` 与 `is_compressible_mime`。

### 2.3 RFC 5322 / RFC 2045 / RFC 2047 邮件与防注入

- **`quoted_printable_encode` / `quoted_printable_decode`**：完整处理 `=XX`、行尾空白转义、76 列 `=\r\n` 软折行与解码还原，畸形 `=` 转义 fail-closed。
- **`encode_rfc2047_utf8_b` / `decode_rfc2047_header`**：按 UTF-8 码点边界安全切分 `<= 75` 字符 `=?UTF-8?B?...?=` 编码词；解码完整支持 `B`/`Q` 编码（含下划线转空格）与 RFC 2047 §6.2 相邻编码词间空白折叠。
- **`EmailAddress` 与 `MimeMessage`**：`parse_email_address`、`format_email_address` 与 `build_multipart_alternative` 严格拒绝任何 CR/LF 与控制字符防范 SMTP/MIME 头部注入；`parse_rfc5322_message` 支持多行 `obs-fold` 折叠头展开。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- Native `./bin/dawn test packages/mime`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/mime` 与 ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/mime`，0 泄漏 0 UB）全部通过；
- `./bin/dawn fmt packages/mime --check`、`./bin/dawn test site`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、26 包清单锁（`site/java-metadata.lock.json` 与 `scripts/native-cli-contract/doc_metadata.py`）与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不内置全量 IANA 数千条罕见媒体类型与 GBK/Shift_JIS 等遗留编码转换表**：保持零外部数据表膨胀，90+ 常见类型与 UTF-8/US-ASCII/ISO-8859-1 覆盖现代 Web 与邮件主干场景。
- **不内置 SMTP 网络传输客户端**：本包保持 100% 纯函数确定性，邮件投递由调用方通过 `std/net` 或 `packages/tls` 独立完成。
