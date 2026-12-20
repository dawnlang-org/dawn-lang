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
- `tls/https`：`HttpsConfig`、`default_https_config`、`https_request`、`https_get`、`https_stream_sse`（复用 `web/reactor_client` 的 `ClientRequest` / `ClientResponse` / `ClientConfig` 与 `web/sse` 的 `SseEvent` / `SseParser`）。

## 4. 实测性能与安全负控

在 Linux 6.1 x86_64（OpenSSL `3.0.13`，`clang-18 -O2`，零 `-lssl/-lcrypto`）上实测与回归验收：

- **ELF 依赖验证**：`readelf -d` 显示 `NEEDED` 仅含 `libc.so.6`；`gcc-13` 与 `clang-18` 在 `-std=c11 -Wall -Wextra -Werror` 下零告警编译。
- **单核 Memory-BIO 性能（2026-12-20 探针实测）**：200 次完整 TLS 1.3 ECDSA P-256 握手耗时 `0.148 s`（`738.9 us/hs`，`1,353 hs/s`）；64 MiB 批量回环加解密耗时 `0.041 s`（`1,579.8 MiB/s`，约 `12.6 Gbps`）。
- **功能与极端分片测试**：TLS 1.3 握手、SNI、ALPN `http/1.1`、文件证书与内存 PEM 双路径、7 字节极端分片 32 KiB 载荷逐字节一致、回环 `https_get` 与 chunked `https_stream_sse` 全部通过。
- **安全负控全部强拒**：空 `server_name`（`tls.invalid_config`）、错主机名（`tls.hostname_mismatch`）、非信任自签 CA（`tls.cert_verify_failed`）、握手半途 EOF（`tls.eof`）、缺失共享库（`tls.no_library`）、JVM 后端（`tls.unsupported_backend`）。
- **内存安全**：`native-asan-tests.sh`（ASan + UBSan + LSan `detect_leaks=1`）全套通过，0 报错、0 字节泄漏。

## 5. 不做的（理由）

- **不在纯 Dawn 中重造 TLS 1.3 密码学与 X.509 解析器**：恒定时间密码实现、侧信道防护与 CVE 响应代价极高，通过 `dlopen("libssl.so.3")` 自动继承发行版安全更新是最优边界。
- **不将 OpenSSL 引入 `runtime/c/dawn_rt.c`、`std/net` 或 `packages/web`**：保持核心运行时零外部加密库耦合、GPU 输入摘要零变动，以及 `packages/web` 100% 纯 Dawn 跨后端通用。
- **不在本阶段改造 `compiler-plan/src/pkgfetch.dawn` 替换 `curl`**：`compiler-plan` 需保持零 C 依赖以支持 JVM/Native 双链，且企业代理（`https_proxy`/`NO_PROXY`）与重定向策略已有 `curl` 稳定覆盖。
- **不用本包替代生产公网 443 边缘 Nginx / HAProxy**：边缘反代承担多服务 SNI 分流、ACME 自动续期与 HTTP/2-HTTP/3 终结，本包服务端能力定位于内网 mTLS、端到端测试与轻量独立部署。
