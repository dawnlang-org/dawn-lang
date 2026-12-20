# `packages/tls` 原生非阻塞 TLS 1.3/1.2 与协作式 HTTPS 客户端设计

> 状态：current（2026-12-20）

## 1. 背景与架构边界

Dawn 原生运行时已具备轻量用户态 `ctl` 纤程（`docs/fiber-runtime-design.md`）、`epoll` 反应堆（`docs/reactor-net-design.md`）与 `packages/web` 流式 HTTP/1.1 客户端（`docs/web-sse-and-client-design.md`）。在实际工程拓扑中，服务端与客户端对 TLS 的需求存在清晰边界：

1. **公网入口服务端**：生产站点与 Playground 统一由边缘 Nginx 或 HAProxy 终结 443 端口 TLS（承担多域名 SNI 分流、ACME 证书热重载、HTTP/2-HTTP/3 与静态缓存），后端只监听回环地址或 Unix 套接字。
2. **出站 HTTPS 客户端（核心需求）**：原生协程服务需要直接调用外部 `https://` API（OAuth、GitHub API、Cloudflare API、远程 OpenAI 兼容 SSE 流式服务等），且必须与 `std/net.with_reactor`、`with_timeout` 及 `bracket` 清理守卫完全协作，绝不能阻塞 OS 线程。
3. **包依赖隔离**：
   - `runtime/c/dawn_rt.c` 与 `std/net` 严禁引入任何第三方加密库硬依赖；
   - `packages/web` 保持 100% 纯 Dawn（零 C FFI），确保 JVM、Native 与 WASI 三端通用；
   - 因此 TLS 独立成源码包 `packages/tls`（`[native] sources = ["src/tls_shim.c"]`），单向依赖 `packages/web` 以复用 `ClientRequest`、`ClientResponse`、`ClientConfig`、`SseEvent`、`SseParser` 与 `chunk_size`。

## 2. 零硬依赖动态加载与 Memory-BIO 状态机

### 2.1 参照 `packages/sqlite` 的 `dlopen` 契约

`packages/tls/src/tls_shim.c` 严格通过 `dawn_ffi.h`（`DAWN_FFI_REQUIRE(1)`）接入原生编译器，**零 `<openssl/*.h>` 头文件依赖、零 `-lssl` / `-lcrypto` 链接参数**，编译产出二进制的 `ELF NEEDED` 仅依赖 `libc.so.6`：

- 首次调用时在互斥锁保护下执行 `dlopen("libcrypto.so.3", RTLD_NOW | RTLD_LOCAL)` 与 `dlopen("libssl.so.3", RTLD_NOW | RTLD_LOCAL)`，通过 `dlsym` 解析 OpenSSL 3 稳定 ABI 符号；
- 缺库或缺失符号返回确定性 `ForeignError`（`tls.no_library` / `tls.no_symbol`），未加载时不触发空指针调用；
- JVM 与 WASI 目标经 `extern c ... else Err(...)` 与 `#ifdef __wasi__` 统一返回 `tls.unsupported_backend`。

### 2.2 非阻塞 `BIO_s_mem()` 驱动模型

OpenSSL 严禁接管 OS 套接字（不使用 `SSL_set_fd`）。每个会话在 C 层创建 `rbio = BIO_new(BIO_s_mem())` 与 `wbio = BIO_new(BIO_s_mem())` 并经 `SSL_set_bio(ssl, rbio, wbio)` 将两个 `BIO` 的所有权移交 `SSL`：

1. 每次 `SSL_do_handshake` / `SSL_read` / `SSL_write` / `SSL_shutdown` 后，Dawn 侧循环调用 `tls_drain` 抽干 `wbio` 密文，经 `std/net.write_all` 非阻塞写出；
2. 遇到 `SSL_ERROR_WANT_READ` 时，Dawn 侧调用 `std/net.net_read`（挂起当前 `ctl` 纤程让出反应堆线程），将收到的密文经 `tls_feed` 写入 `rbio` 后重入状态机；
3. 每个活跃会话由单调递增正整数不透明句柄表持有（受互斥锁保护，兼容 `std/domain` 多核并发），`tls_close` 或握手失败立即调用 `SSL_free` + `SSL_CTX_free` 并移出句柄表，确保 LeakSanitizer 零残留根。

### 2.3 默认安全策略（Fail-Closed）

- `default_client_config()` 默认开启 `verify_peer = true`、调用 `SSL_CTX_set_default_verify_paths` 加载操作系统根证书池，默认提供 ALPN `["http/1.1"]`；
- `tls_connect(tcp, server_name, cfg)` 强制校验 `verify_peer == true` 时 `server_name` 不可为空（否则返回 `tls.invalid_config`），并同步设置 SNI（`SSL_CTRL_SET_TLSEXT_HOSTNAME`）与严格主机名匹配（`X509_VERIFY_PARAM_set1_host`）；
- 主机名不匹配映射为精确错误码 `tls.hostname_mismatch`（`X509_V_ERR_HOSTNAME_MISMATCH = 62`），证书链校验失败映射为 `tls.cert_verify_failed`，握手半途断连映射为 `tls.eof`；
- 提供内存自签 ECDSA P-256 证书生成辅助 `generate_self_signed_pem(cn, san)`（经 `libcrypto.so.3` `EVP_EC_gen("P-256")` + `X509_sign` 即时生成），使离线回环单测零外部 `openssl` CLI 依赖、零静态私钥入库、永不过期。

## 3. 公开 API 概览

- `tls/tls`：`TlsClientConfig`、`TlsServerConfig`、`SelfSignedPem`、`TlsStream`（opaque）、`default_client_config`、`default_server_config`、`pem_server_config`、`tls_openssl_version`、`tls_connect`、`tls_accept`、`with_tls_connect`、`tls_read`、`tls_write_all`、`tls_shutdown`、`tls_close`、`tls_protocol_version`、`tls_alpn_selected`、`tls_peer_sni`、`generate_self_signed_pem`。
- `tls/https`：`HttpsConfig`、`default_https_config`、`HttpsBody`（`BodyBytes` / `BodyFileSpan`）、`HttpsResponseHead`、`https_head_header`、`HttpsBodyReader`（opaque）、`HttpsPoolConfig`、`HttpsPoolStats`、`default_https_pool_config`、`HttpsPoolKey`（opaque）、`PooledTlsConn`（opaque）、`HttpsPool`、`with_https_pool`、`https_request`、`https_get`、`https_request_body`、`https_request_file`、`https_request_stream`、`https_request_stream_body`、`https_body_next`、`https_body_close`、`with_https_stream`、`with_https_stream_body`、`https_stream_chunks`、`https_stream_sse`、`pool_https_request`、`pool_https_get`、`pool_https_request_body`、`pool_https_request_file`、`pool_https_stream_chunks`、`HttpsBatchItem`、`https_batch_item`、`https_batch`。

### 3.1 流式拉读响应、`BodyFileSpan` 分块上传、Keep-Alive 连接池与并发批处理

为满足网盘/WebDAV 大体量代理与高频外部 HTTPS API 调用（恒定内存与连接复用），`tls/https` 在纯 Dawn 协议层扩展四项能力，并保持既有 `https_request` / `https_get` / `https_stream_sse` 100% 兼容：

1. **拉式流式响应（`HttpsBodyReader` / `with_https_stream`）**：解析响应状态行与响应头后立即返回 `(HttpsResponseHead, HttpsBodyReader)`，调用方经 `https_body_next(reader, max_bytes)` 按块增量拉读，统一覆盖 `Content-Length`、`Transfer-Encoding: chunked`（完整消费尾部 trailer 以保障 Keep-Alive 边界清洁）、无正文状态（`HEAD`/1xx/204/304）与 EOF 结束流；`with_https_stream` / `with_https_stream_body` 经 `bracket` 绑定 `https_body_close`，确保正常结束、提前中止、错误或超时取消均零泄漏释放 `SSL*` 与 FD。
2. **文件切片零整包缓冲上传（`BodyFileSpan` / `https_request_file`）**：写请求头前先通过 `std/io.file_size` 校验 `[offset, offset + length)` 范围合法性（越界在发包前直接返回 `tls.invalid_request`），随后以 64 KiB 固定步长经 `std/io.read_range` 流式写入 `tls_write_all`，避免将大文件整块读入堆内存。
3. **单域合作式 HTTPS Keep-Alive 连接池（`HttpsPool` / `with_https_pool`）**：对齐 `web/reactor_client.ClientPool` 代数效果形态，采用结构化不透明键 `HttpsPoolKey`（严格包含 `host`、`port`、`server_name`、`verify_peer`、`min_tls_1_3`、`alpn`、`ca_file`、`ca_pem`），杜绝跨主机、跨 SNI 或跨验证策略混用 TLS 会话；支持单键上限、总空闲上限、基于单调时钟（`std/io.now` / `elapsed_ns`）的 `idle_ttl_ms` 淘汰、`Connection: close` 自动丢弃、空闲断连单次透明重试，以及 `bracket` 退出全量关闭。
4. **单反应堆并发批处理（`https_batch`）**：在同一单线程 `std/net.with_reactor` `epoll` 循环内按 `max_concurrency` 派生协作纤程，每条工作纤程各自安装 `with_https_pool` 复用 Keep-Alive 会话；原生端通过 `tls_shim.c` 中受互斥锁保护、经 `bracket` 释放的有界字节槽（`tls_slot_*`，零临时文件、零额外 FD）按原输入顺序回收任意二进制响应，非原生后端自动退化为顺序池化执行。
5. **自动原生 DNS 解析与 SNI 严格隔离**：`open_live_tls` 对 IPv4/IPv6 字面量直连 `std/net.net_tcp_connect`（零 DNS 快路径），对非 IP 域名经 `std/net.net_resolve` 解析并按返回地址顺序尝试建连，解析失败或返回空列表均 fail-closed 报错；无论是否经由 DNS 解析，TLS SNI（`SSL_CTRL_SET_TLSEXT_HOSTNAME`）、证书主机名校验（`X509_VERIFY_PARAM_set1_host`）、HTTP `Host` 头与 `HttpsPoolKey` 始终严格绑定调用方传入的原始域名（或显式 `server_name`），绝不退化为解析后的 IP 地址。

## 4. 实测性能与安全负控

在 Linux 6.1 x86_64（OpenSSL `3.0.13`，`clang-18 -O2`，零 `-lssl/-lcrypto`）上实测与回归验收：

- **ELF 依赖验证**：`readelf -d` 显示 `NEEDED` 仅含 `libc.so.6`；`gcc-13` 与 `clang-18` 在 `-std=c11 -Wall -Wextra -Werror` 下零告警编译。
- **单核 Memory-BIO 性能（2026-12-20 探针实测）**：200 次完整 TLS 1.3 ECDSA P-256 握手耗时 `0.148 s`（`738.9 us/hs`，`1,353 hs/s`）；64 MiB 批量回环加解密耗时 `0.041 s`（`1,579.8 MiB/s`，约 `12.6 Gbps`）。
- **功能与极端分片测试**：TLS 1.3 握手、SNI、ALPN `http/1.1`、文件证书与内存 PEM 双路径、7 字节极端分片 32 KiB 载荷逐字节一致、回环 `https_get` 与 chunked `https_stream_sse` 全部通过。
- **安全负控全部强拒**：空 `server_name`（`tls.invalid_config`）、错主机名（`tls.hostname_mismatch`）、非信任自签 CA（`tls.cert_verify_failed`）、握手半途 EOF（`tls.eof`）、缺失共享库（`tls.no_library`）、JVM 后端（`tls.unsupported_backend`）。
- **流式/连接池/并发批处理实测（2026-12-20，对本机真实 Python `ssl` TLS 1.3 服务器）**：
  - `HttpsPool` 50 次顺序请求：仅 1 次 TLS 1.3 握手（`hits=49`、`misses=1`，命中率 `98.0%`，耗时 `70 ms`，约 `714 req/s`）；`Connection: close` 即时丢弃（`idle_count=0`）；`idle_ttl_ms=40` 经 60 ms 静默后准确淘汰重建（`evictions=1`）。
  - 4 MiB 随机二进制拉式 chunked 流式下载耗时 `24 ms`（约 `166.7 MiB/s`），4 MiB 随机二进制 `BodyFileSpan`（偏移 `1024`）分块上传耗时 `25 ms`（约 `160.0 MiB/s`），双端逐字节 SHA-256 完全一致；整轮进程峰值 RSS 仅 `10,632 KiB`（约 `10.4 MiB`）。
  - `https_batch` 对 80 ms 慢接口并发 8 路请求耗时 `88 ms`（8/8 成功，相对 640 ms 串行提速约 `7.3x`）。
  - 池安全隔离负控实测：同一 `(127.0.0.1, port)` 在同一 `with_https_pool` 内先以 `verify_peer=false` 预热缓存后，后续 `verify_peer=true`（系统默认 CA）与错误 SNI（`wrong.test.local`）均未命中缓存并分别被精确拒收为 `tls.cert_verify_failed` 与 `tls.hostname_mismatch`。
- **内存安全**：`native-asan-tests.sh`（ASan + UBSan + LSan `detect_leaks=1`）全套 104/104 通过，0 报错、0 字节泄漏；JVM `test packages/tls` 104/104 与 Native `test packages/tls` 104/104 全绿。

## 5. 不做的（理由）

- **不在纯 Dawn 中重造 TLS 1.3 密码学与 X.509 解析器**：恒定时间密码实现、侧信道防护与 CVE 响应代价极高，通过 `dlopen("libssl.so.3")` 自动继承发行版安全更新是最优边界。
- **不将 OpenSSL 引入 `runtime/c/dawn_rt.c`、`std/net` 或 `packages/web`**：保持核心运行时零外部加密库耦合、GPU 输入摘要零变动，以及 `packages/web` 100% 纯 Dawn 跨后端通用。
- **不在本阶段改造 `compiler-plan/src/pkgfetch.dawn` 替换 `curl`**：`compiler-plan` 需保持零 C 依赖以支持 JVM/Native 双链，且企业代理（`https_proxy`/`NO_PROXY`）与重定向策略已有 `curl` 稳定覆盖。
- **不用本包替代生产公网 443 边缘 Nginx / HAProxy**：边缘反代承担多服务 SNI 分流、ACME 自动续期与 HTTP/2-HTTP/3 终结，本包服务端能力定位于内网 mTLS、端到端测试与轻量独立部署。
