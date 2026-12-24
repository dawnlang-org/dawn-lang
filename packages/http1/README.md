# http1

Pure-Dawn, zero-dependency Sans-I/O RFC 9112 / RFC 9110 HTTP/1.1 wire codec,
streaming chunked transfer encoding, anti-request-smuggling validator,
RFC 6265 Cookie/Set-Cookie, and RFC 9111 Cache-Control package.

## Highlights

- **Strict Anti-Request-Smuggling Parser (RFC 9112 section 6.3)**:
  - Strictly enforces `CRLF` line endings, rejects bare `CR`/`LF`, obsolete
    `obs-fold` continuation headers, and whitespace before `:` (`Host : a`).
  - Refuses simultaneous `Content-Length` and `Transfer-Encoding` (CL.TE /
    TE.CL smuggling), refuses duplicate `Content-Length`, refuses unknown or
    duplicate `chunked` transfer codings, and enforces exactly one `Host`
    header on HTTP/1.1 requests.
  - Encoder forbids `CR`/`LF` injection in methods, targets, reasons, header
    names, and header values (CRLF response splitting defense).
- **Streaming Incremental Framing (`decode_request`, `decode_response`, `decode_chunked`)**:
  - Byte-by-byte chunk-safe `DecodeOutcome[T]` (`Parsed` / `Incomplete` /
    `Invalid`), pipelined request splitting, `1xx`/`204`/`304` bodiless
    responses, chunk extensions, and chunked `Trailer` fields.
  - Configurable `HttpLimits` (`max_start_line_bytes`, `max_headers`,
    `max_header_bytes`, `max_body_bytes`).
- **Keep-Alive, RFC 6265 Cookie/Set-Cookie, and RFC 9111 Cache-Control**:
  - `should_keep_alive` handling HTTP/1.1 vs HTTP/1.0 defaults and
    `Connection` tokens.
  - `parse_cookie_header`, `parse_set_cookie`, `format_set_cookie` (with
    `SameSite`, `Secure`, `HttpOnly`, `Max-Age`, `Expires`, injection checks).
  - `parse_cache_control` and `format_cache_control`.

## Quick Example

```dawn
use std/bytes
use http1/http1

fn roundtrip_get() -> Result[Bool, http1.Http1Error] = {
  let req = http1.HttpRequest {
    method = "GET",
    target = "/health",
    version = http1.Http11,
    headers = [http1.HttpHeader { name = "Host", value = "example.com" }],
    body = bytes.utf8(""),
    trailers = [],
  }
  let wire = match http1.encode_request(req) {
    Err(e) -> { return Err(e) }
    Ok(b) -> b
  }
  match http1.decode_request(wire, 0, http1.default_limits()) {
    http1.Parsed(dec, consumed) -> Ok(consumed == len(wire) && dec.target == "/health")
    http1.Incomplete -> Ok(false)
    http1.Invalid(e) -> Err(e)
  }
}
```
