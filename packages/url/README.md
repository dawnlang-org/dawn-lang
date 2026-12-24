# packages/url

Pure-Dawn RFC 3986 URI/URL parser, normalizer, relative reference resolver,
percent-encoder/decoder, and query string library with strict IPv4 and IPv6
host validation. Zero external dependencies, zero C FFI, and identical behavior
across Native, JVM, and WASI backends.

## Features

- **RFC 3986 URI/URL parsing and formatting (`parse_url`, `parse_uri_ref`, `format_url`)**:
  - Typed `Host` (`HostDomain`, `HostIpv4`, `HostIpv6`), `Authority`, `Url`, and `UrlError`.
  - Strict scheme validation (`ALPHA *( ALPHA / DIGIT / "+" / "-" / "." )`), `0..65535` port validation, fail-closed rejection of ASCII control characters (including CRLF), whitespace, and malformed `%` escapes.
  - Strict 4-octet decimal IPv4 validation (rejecting leading zeros, out-of-range octets, and extra dots) and RFC 3986 / RFC 4291 / RFC 5952 bracketed IPv6 validation and canonical compression (including IPv4-mapped addresses such as `[::ffff:192.0.2.1]`).
- **Origin, default ports, and RFC 3986 normalization**:
  - `origin`, `default_port` (`http`/`ws`: 80, `https`/`wss`: 443, `ftp`: 21), `effective_port`, and `normalize` (lowercase scheme and domain, canonical IPv6, uppercase percent-encoding, decode safe unreserved characters, strip default port, remove dot segments).
- **RFC 3986 section 5.2 relative resolution**:
  - `remove_dot_segments` and `resolve(base, ref_str)` verified against all RFC 3986 section 5.4.1 normal and section 5.4.2 abnormal reference vectors plus empty-path authority merging.
- **Percent-encoding and query string helpers**:
  - `percent_encode`, `percent_encode_path_segment`, `percent_decode_bytes`, and strict UTF-8 `percent_decode`.
  - `QueryParams`, `parse_query`, `encode_query`, `query_get`, `query_get_all`, `with_query_param`, `set_query_param`, `remove_query_param`, and injection-safe `join_path`.

## Quick Example

```dawn
use url.{
  format_url, join_path, normalize, parse_url, resolve, set_query_param,
}

pub fn build_endpoint(base_str: String, user_seg: String) -> Result[String, url.UrlError] = {
  let base = parse_url(base_str)?
  let target = resolve(base, "../v2/items")?
  let with_seg = join_path(target, user_seg)
  let final_url = set_query_param(normalize(with_seg), "limit", "50")
  Ok(format_url(final_url))
}
```
