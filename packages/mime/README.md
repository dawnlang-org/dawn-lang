# packages/mime

Pure-Dawn RFC 9110 Media-Type parser and content negotiation (`Accept`,
`Accept-Encoding`, `Accept-Language`), WHATWG-style magic-byte file sniffing,
75+ extension MIME registry, and RFC 5322 / RFC 2045 / RFC 2047 MIME email and
transfer-encoding utilities. Zero external dependencies, zero C FFI, and
identical behavior across Native, JVM, and WASI backends.

## Features

- **RFC 9110 Media-Type and content negotiation**:
  - `MediaType`, `MimeError`, `parse_media_type`, `format_media_type`, `media_type_essence`, `media_type_param`.
  - `negotiate_media_type(accept, available)` with integer milliquality `q=0..1000` ranking, specificity precedence (`type/sub;param > type/sub > type/* > */*`), and explicit `q=0` exclusion.
  - `negotiate_encoding(accept_encoding, available)` and `negotiate_language(accept_language, available)` (BCP 47 prefix matching).
- **Magic-byte file sniffing and 75+ extension registry**:
  - `sniff_bytes(data)` identifies PNG, JPEG, GIF, WebP, BMP, PDF, ZIP, GZIP, Zstandard, TAR (`ustar` at offset 257), WebAssembly (`\0asm`), ELF (`\x7fELF`), SQLite3, WAV, FLAC, OGG, MP3/ID3, valid UTF-8 text, and `application/octet-stream` fallback without trusting filenames.
  - `mime_from_extension`, `default_extension_for_mime`, and `is_compressible_mime`.
- **RFC 5322 / RFC 2045 / RFC 2047 email and transfer encodings**:
  - `quoted_printable_encode` (76-column soft wraps and trailing whitespace escaping) and `quoted_printable_decode`.
  - `encode_rfc2047_utf8_b` and `decode_rfc2047_header` (`B` and `Q` encodings with adjacent encoded-word whitespace folding).
  - `EmailAddress`, `parse_email_address`, `format_email_address` (fail-closed against CRLF header injection), `MimeMessage`, `parse_rfc5322_message` (`obs-fold` unfolding), and `build_multipart_alternative`.

## Quick Example

```dawn
use mime.{negotiate_media_type, parse_media_type, sniff_bytes}

pub fn classify(accept: String, payload: Bytes) -> (Option[String], String) = {
  let chosen = negotiate_media_type(accept, ["application/json", "text/html"])
  let detected = sniff_bytes(payload)
  (chosen, detected)
}
```
