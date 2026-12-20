# tls

Non-blocking native TLS 1.3 and 1.2 streams and cooperative `https://` client
helpers built over OpenSSL 3 Memory-BIO (`BIO_s_mem()`) and runtime
`dlopen("libssl.so.3")`.

Why this package exists. Dawn's core runtime (`runtime/c/dawn_rt.c`) and
`std/net` stay free of third-party TLS link dependencies, while `packages/web`
remains 100% pure Dawn for JVM, native, and WASI targets. This package loads
the system `libcrypto.so.3` and `libssl.so.3` dynamically with
`RTLD_NOW | RTLD_LOCAL` (requiring Linux with glibc 2.34 or newer) and drives
OpenSSL's in-memory state machine directly over `std/net.TcpStream` inside
`std/net.with_reactor` using `ctl` fibers and `bracket` cleanup guards. No
`-lssl` or `-lcrypto` link flag and no OpenSSL header package is required at
compile time. JVM and WASI targets return `tls.unsupported_backend`.

## Modules

- `tls/tls`: Non-blocking `TlsStream`, `TlsClientConfig`, `TlsServerConfig`,
  `tls_connect`, `tls_accept`, `with_tls_connect`, `tls_read`, `tls_write_all`,
  `tls_shutdown`, `tls_close`, protocol/ALPN/SNI inspection, and an ephemeral
  self-signed ECDSA P-256 certificate generator (`generate_self_signed_pem`) for
  offline loopback tests.
- `tls/https`: Cooperative `https://` HTTP/1.1 client (`https_get`,
  `https_request`, `https_stream_sse`) reusing `web/reactor_client` request and
  response types plus `web/sse` incremental EventSource parsing.

## Example

```dawn
use std/net.{with_reactor}
use web/reactor_client.{client_body_text}
use tls/https.{https_get, default_https_config}

pub fn fetch_status() -> Result[Int, ForeignError] !io =
  with_reactor(() => {
    let resp = https_get("example.com", 443, "/", default_https_config())?
    let _ = client_body_text(resp)
    Ok(resp.status)
  })
```

## Verification and Security Defaults

`default_client_config()` enables peer certificate verification
(`verify_peer = true`), loads system trust anchors via
`SSL_CTX_set_default_verify_paths`, sets TLS SNI, and enforces strict hostname
validation via `X509_VERIFY_PARAM_set1_host`. Passing an empty `server_name`
while `verify_peer = true` is rejected with `tls.invalid_config`.

Recoverable failures use `ForeignError.kind` with the `tls.` prefix:
`tls.unsupported_backend`, `tls.no_library`, `tls.no_symbol`,
`tls.invalid_handle`, `tls.invalid_config`, `tls.embedded_nul`, `tls.range`,
`tls.no_memory`, `tls.hostname_mismatch`, `tls.cert_verify_failed`,
`tls.handshake_failed`, `tls.protocol_error`, `tls.eof`, `tls.cert_gen_failed`,
and `tls.http_error`.

## Non-Goals

This package does not bundle OpenSSL, link `-lssl` statically, expose raw OS
file descriptors to OpenSSL (`SSL_set_fd`), or replace reverse proxies such as
Nginx or HAProxy for public port 443 termination.
