# `packages/url` 纯 Dawn RFC 3986 URI/URL 解析、规范化与查询参数包设计

> 状态：current（2026-12-24）

## 1. 背景与目标

HTTP 客户端、Web 服务端、WebDAV、OAuth 回调与包拉取器均需要一套无外部依赖、行为跨后端一致的 URI/URL 解析、相对路径解析、规范化与查询参数处理基础库。此前仓内缺乏独立的通用 URL 包，各调用方需自行切分路径与查询串。

`packages/url`（模块 `url/url`）以 100% 纯 Dawn、零外部依赖、零 C FFI 实现 RFC 3986 URI/URL 解析器、规范化器、相对引用解析器、严格 IPv4/IPv6 主机校验与压缩、百分号编解码及 `application/x-www-form-urlencoded` 查询参数操作，在 Native、JVM 与 WASI 三端保持完全一致的语义。

## 2. 核心设计

### 2.1 类型模型与 Fail-Closed 校验

- **公开类型**：
  - `Host`（`HostDomain(String)`、`HostIpv4(Int, Int, Int, Int)`、`HostIpv6(String)`）
  - `Authority`（`userinfo: Option[String]`、`host: Host`、`port: Option[Int]`）
  - `Url`（`scheme`、`authority`、`path`、`query`、`fragment`）
  - `UrlError`（携带 `message` 与出错字节偏移 `offset`）与 `QueryParams`（`List[(String, String)]`）
- **严格输入防线**：
  - 入口统一拦截 ASCII 控制字符（含 `\r`/`\n`/`\t`/`\0` 防 CRLF 注入）、未编码空白及不安全字符，并校验每一处 `%XX` 转义均为合法十六进制；
  - `parse_url` 要求合法 `scheme`（`ALPHA *( ALPHA / DIGIT / "+" / "-" / "." )`），`parse_uri_ref` 额外支持相对引用与协议相对 `//host/path`；
  - 端口严格校验 `0..65535`，拒绝非数字、负号与超范围值；
  - **IPv4 与 IPv6 严格主机分类**：对全数字点分或末段全数字主机严格执行 4 段十进制 `0..255` 校验（拒绝前导零、越界与多余点）；对括号内 IPv6 严格按 RFC 3986 / RFC 4291 校验（支持 `::` 压缩、全 8 组 hex 与 `::ffff:192.0.2.1` 内嵌 IPv4，拒绝双 `::`、`:::`、超组数、缺 `]` 与非法字符）并按 RFC 5952 压缩输出规范形式。

### 2.2 RFC 3986 相对引用解析与规范化

- **`remove_dot_segments` 与 `resolve(base, ref_str)`**：严格实现 RFC 3986 §5.2.2 至 §5.2.4 规范算法（含严格解析器语义及空路径 authority 合并），单元测试逐条覆盖 RFC 3986 §5.4.1（23 组 Normal）与 §5.4.2（19 组 Abnormal）全部 42 组官方标准向量及 §5.2.3 空路径合并共 43 组向量。
- **`default_port`、`effective_port`、`origin` 与 `normalize`**：内置 `http`/`ws`（80）、`https`/`wss`（443）、`ftp`（21）默认端口映射；`normalize` 执行 RFC 3986 §6.2.2/§6.2.3 规范化（小写 scheme 与域名、规范 IPv6、大写百分号 hex、解码安全 unreserved 字节、剥离默认端口、消除 `.`/`..` 段并将已知分层协议的空路径规范为 `/`）。

### 2.3 百分号编解码与查询参数操作

- `percent_encode`（仅保留 unreserved `A-Za-z0-9-._~`）、`percent_encode_path_segment`（保留 RFC 3986 `pchar`，转义 `/`、`?`、`#`、`%`、空白与多字节 UTF-8）、`percent_decode_bytes` 与 `percent_decode`（经 `bytes.decode_utf8_checked` 严格拒绝非法 UTF-8 字节序列）。
- `parse_query` / `encode_query` 实现 `application/x-www-form-urlencoded`（`+` 与空格双向映射），并提供 `query_get`、`query_get_all`、`with_query_param`、`set_query_param`、`remove_query_param` 与防路径注入的 `join_path`。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- Native `./bin/dawn test packages/url`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/url` 与 ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/url`，0 泄漏 0 UB）全部通过；
- `./bin/dawn fmt packages/url --check`、`./bin/dawn test site`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、25 包清单锁（`site/java-metadata.lock.json` 与 `scripts/native-cli-contract/doc_metadata.py`）与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不内置 IDNA / Punycode 国际化域名转换表**：Unicode IDNA 映射表体积庞大且随 Unicode 版本演进，核心 RFC 3986 包保持纯 ASCII 域名与百分号编码语义，避免膨胀标准基础设施体积；需要国际化域名时由调用方先做 Punycode 转换。
- **不接受 WHATWG 宽松容错补全（如反斜杠自动转斜杠、非法端口截断、自动吞并控制字符）**：安全边界组件必须 fail-closed，宽松容错容易在代理与后端之间制造 URL 解析差异与 SSRF/CRLF 注入面。
