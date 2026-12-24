# packages/uuid

Pure-Dawn RFC 9562 UUID (v4, v5, v7, Nil, Max), ULID (Crockford Base32
time-sortable 128-bit IDs), and general-purpose binary-to-text encodings
(Hex, RFC 4648 Base64, Base64url, Base32, and Bitcoin Base58). Zero external
dependencies, zero C FFI, and identical behavior across Native, JVM, and WASI
backends.

## Features

- **RFC 9562 UUID (`Uuid`, `UuidVersion`, `UuidError`)**:
  - Constants: `nil_uuid`, `max_uuid`, `ns_dns`, `ns_url`, `ns_oid`, `ns_x500`.
  - Constructors: `uuid_from_bytes`, `uuid_to_bytes`, `uuid_v4_from_random`,
    `uuid_v5` (built-in pure-Dawn SHA-1 matching RFC 9562 Section A.4), and
    `uuid_v7_from_parts` (48-bit big-endian Unix millisecond timestamp +
    version/variant bits + 74-bit randomness matching RFC 9562 Section A.6),
    plus `uuid_v7_timestamp_ms` and lexicographical `compare_uuid`.
  - Parsing and formatting: `parse_uuid` (36-char hyphenated, 32-char simple
    hex, `urn:uuid:...`, `{...}`, case-insensitive, fail-closed on malformed
    input), `format_uuid`, `format_uuid_upper`, `format_uuid_simple`,
    `format_uuid_urn`, `uuid_version`, `uuid_is_rfc9562_variant`.
- **ULID (`Ulid`)**:
  - `ulid_from_parts`, `ulid_timestamp_ms`, `ulid_increment` (strict same-ms
    monotonicity with fail-closed 80-bit overflow rejection), `format_ulid`,
    `parse_ulid` (Crockford Base32 with `I/L -> 1`, `O -> 0`, rejecting 128-bit
    overflow when leading symbol exceeds `7`), and lossless `ulid_to_uuid` /
    `uuid_to_ulid`.
- **Binary-to-text encodings**:
  - `hex_encode`, `hex_encode_upper`, `hex_decode`.
  - `base64_encode`, `base64_decode`, `base64url_encode`, `base64url_decode`,
    `base32_encode`, `base32_decode` (RFC 4648 Section 10 vectors + strict
    non-zero trailing-bit rejection per Section 3.5).
  - `base58_encode`, `base58_decode` (Bitcoin alphabet preserving leading zero
    bytes `0x00 <-> '1'`).

## Quick Example

```dawn
use uuid.{ns_dns, uuid_v5, format_uuid, base64url_encode, base64url_decode}
use std/bytes

pub fn demo() -> String = {
  let id = uuid_v5(ns_dns(), "www.example.com")
  format_uuid(id)
}
```
