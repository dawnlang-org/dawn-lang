# Changelog

## 0.1.0

Add non-blocking native TLS 1.3 and 1.2 streams over OpenSSL 3 Memory-BIO and
runtime `dlopen("libssl.so.3")`, optional server accept support, ephemeral
self-signed ECDSA P-256 test certificate generation, and cooperative `https://`
HTTP/1.1 and SSE client helpers in `tls/https`. JVM and WASI return
`tls.unsupported_backend`.
