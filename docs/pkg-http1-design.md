# packages/http1 设计说明

> 状态：current。面向反向代理、网关、客户端与自包含测试的纯 Dawn 零外部依赖 Sans-I/O RFC 9112/9110 HTTP/1.1 线协议与防请求走私安全基础包设计。

## 定位与目标

`packages/http1` 与 `packages/http2` 共同构成 Dawn 纯值 Sans-I/O HTTP 线协议家族，不依赖任何套接字、TLS 或外部包，聚焦四个核心能力：

1. **RFC 9112 严格增量请求/响应线解析与防请求走私（Request Smuggling）**：
   - 使用统一 `DecodeOutcome[T]`（`Parsed(val, consumed)` / `Incomplete` / `Invalid(Http1Error)`）支持任意字节级分片流式喂入与管道化粘包拆包，并受 `HttpLimits`（起始行上限、头数量上限、总头字节上限、载荷字节上限）硬性约束。
   - **安全铁律（严格落实 RFC 9112 §6.3）**：
     - 严格要求 `\r\n` 行结束符，拒绝孤立 `\r`、孤立 `\n` 与已废弃的 `obs-fold`（以空格或制表符开头的续行头）。
     - 头名按 RFC 9110 `tchar` 字符集逐字节校验，严禁头名与冒号之间出现空格（如 `Host : a`、`Content-Length : 5` 一律拒绝）。
     - 严禁同时出现 `Content-Length` 与 `Transfer-Encoding`（根绝 CL.TE / TE.CL 请求走私）。
     - 严禁重复 `Content-Length`（不论值是否相同一律拒绝），`Content-Length` 须为纯 ASCII 非负十进制整数且零溢出。
     - `Transfer-Encoding` 仅接受单一规范 `chunked`（拒绝未知编码或重复 `chunked`）。
     - HTTP/1.1 请求强制要求恰好 1 条 `Host` 头（缺失或重复直接拒绝）；响应正确识别 `1xx`、`204`、`304` 为无 body 响应。
     - 编码器（`encode_request` / `encode_response`）严格禁止方法、请求目标、Reason Phrase、头名与头值中出现 `\r`、`\n` 或 `\0`，从源头阻断 CRLF 响应拆分注入。
2. **RFC 9112 §7.1 Chunked Transfer Encoding 独立流式编解码器**：
   - 提供 `encode_chunked(chunks, trailers)` 与 `decode_chunked(buf, offset, limits)`，支持跳过合法 `;chunk-ext` 扩展、严格校验十六进制块大小防溢出与超限、支持逐字节分片喂入、并完整解析终止块 `0\r\n` 与尾随 `trailers` 直到空行 `\r\n`。
3. **连接保活判定（`should_keep_alive`）**：
   - 精确区分 HTTP/1.1（默认保活，遇 `Connection: close` 关闭）与 HTTP/1.0（默认关闭，仅当显式含 `Connection: keep-alive` 且不含 `close` 时保活），支持逗号分隔多令牌解析。
4. **RFC 6265 Cookie / Set-Cookie 与 RFC 9111 Cache-Control 编解码**：
   - `parse_cookie_header`、`parse_set_cookie` 与 `format_set_cookie`（完整支持 `Path`、`Domain`、`Max-Age`、`Expires`、`Secure`、`HttpOnly`、`SameSite=Strict|Lax|None`，严格校验名称与属性值字符集防注入）。
   - `parse_cache_control` 与 `format_cache_control`（完整支持 `max-age`、`s-maxage`、`no-cache`、`no-store`、`must-revalidate`、`public`、`private`、`immutable`、`stale-while-revalidate`）。

## 关键取舍

- **零依赖纯值 Sans-I/O 边界**：不绑定 `std/net`、`packages/tls` 或特定异步运行时，既可嵌入反向代理与原生 HTTP 客户端，也可直接在单测中做逐字节模糊/分片验证。
- **响应解码明确区分无体状态码与无界 EOF**：对 `1xx`/`204`/`304` 响应直接以 0 字节体完成解码；对既无 `Content-Length` 也无 `Transfer-Encoding` 的响应按空载荷边界返回（由上层依据连接关闭或 `HEAD` 请求语义决定是否读至 EOF），绝不误把后续管道化字节吞入当前响应。
- **严格拒绝重复 `Content-Length` 而非宽松折叠**：即便两条 `Content-Length` 数值相同，在代理链中仍是高危歧义面；严格拒绝最符合最小惊讶与零走私原则。

## 不做的（理由）

- **不做网络套接字管理、连接池、DNS 与 TLS 握手**：传输层已由 `std/net`、`packages/tls` 与 `packages/web` 分层承载。
- **不做 HTTP/1.1 `Upgrade`（如 WebSocket 握手切换）与 `100-continue` 驱动循环**：状态切换属于连接反应器控制流，由调用方在解析到 `101` / `Expect: 100-continue` 后自行决策。
- **不做 `gzip` / `deflate` / `zstd` 内容解压**：`Content-Encoding` 应由上层按需组合 `packages/inflate` 解压，保持 `packages/http1` 零外部依赖。
