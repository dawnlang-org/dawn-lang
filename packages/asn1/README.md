# packages/asn1

Pure-Dawn strict X.690 ASN.1 DER encoder/decoder, RFC 7468 PEM encoder/decoder,
and RFC 5280 / RFC 8410 X.509 v3 certificate parser with pure-Dawn Ed25519
certificate signing and cryptographic verification (via `packages/sha2`). Zero C
FFI and identical behavior across Native, JVM, and WASI backends.

## Features

- **Strict X.690 ASN.1 DER TLV codec (`parse_der`, `parse_der_with`, `encode_der`)**:
  - Fail-closed rejection of non-canonical BER encodings: indefinite length (`0x80`), non-minimal length encodings (`0x81 0x05`), non-minimal `INTEGER` padding, non-canonical `BOOLEAN` values (anything other than `0x00`/`0xFF`), non-zero trailing `BIT STRING` padding bits, non-minimal `0x80`-prefixed OID arcs, trailing bytes, and excessive nesting/node counts (`DerLimits`).
  - Helpers: `der_bool`, `der_int_bytes`, `der_int`, `der_bit_string`, `der_octet_string`, `der_null`, `der_oid`, `parse_oid`, `format_oid`, `der_utf8_string`, `der_printable_string`, `der_ia5_string`, `der_utc_time`, `der_generalized_time`, `der_sequence`, `der_set`, `der_context_explicit`, `der_context_implicit`.
- **RFC 7468 PEM codec (`parse_pem_blocks`, `encode_pem`)**:
  - Multi-block certificate chain parsing with CRLF/LF normalization, comment skipping, exact `BEGIN`/`END` label validation, strict Base64 decoding, and standard 64-column wrapping.
- **RFC 5280 + RFC 8410 X.509 v3 parser and Ed25519 cryptographic loop**:
  - `parse_x509_der`, `parse_x509_pem`, `parse_x509_chain_pem` extracting `DistinguishedName` (`cn`/`org`/`ou`/`country`/RDNs), `Validity`, `PublicKeyInfo`, `BasicConstraints`, `KeyUsage`, `SanEntry` (DNS, IP, URI, Email), exact raw `tbs_der`, and `signature_bytes`.
  - `build_self_signed_ed25519_cert` and `verify_x509_ed25519` backed by `sha2/ed25519`, cross-verified against real OpenSSL 3.6.4 Ed25519 X.509 v3 certificates.

## Quick Example

```dawn
use asn1.{
  build_self_signed_ed25519_cert, encode_pem, parse_x509_pem,
  verify_x509_ed25519,
}
use sha2/ed25519

pub fn issue_and_verify(seed32: Bytes) -> Result[Bool, asn1.Asn1Error] = {
  let der = build_self_signed_ed25519_cert(
    seed32,
    "api.example.com",
    ["api.example.com", "*.example.com"],
    "261224000000Z",
    "271224000000Z",
  )?
  let pem = encode_pem("CERTIFICATE", der)
  let cert = parse_x509_pem(pem)?
  verify_x509_ed25519(cert, cert.public_key.key_bytes)
}
```
