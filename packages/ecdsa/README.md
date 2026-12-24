# ecdsa

Pure-Dawn, zero-C NIST P-256 (`secp256r1`) elliptic-curve cryptography package providing RFC 6979 deterministic ECDSA (SHA-256), ECDH key agreement, SEC1 point serialization, and Raw ES256 / strict ASN.1 DER signature codecs.

## Overview

`ecdsa/ecdsa` uses 16-bit unsigned limbs (`0..65535`) with CIOS Montgomery multiplication and Renes-Costello-Batina (2015) complete projective addition formulas (`a = -3`), keeping all intermediate arithmetic within 32 bits (zero C UBSan signed-overflow UB) and bit-identical across Native, JVM, and WASI targets:

- **Keys & SEC1**: `SecretKey`, `PublicKey`, `EcdsaError`, `secret_key_from_bytes` / `secret_key_to_bytes`, `public_key_from_secret`, `public_key_from_sec1` (65-byte uncompressed and 33-byte compressed with square-root on-curve check), `public_key_to_sec1_uncompressed`, `public_key_to_sec1_compressed`.
- **ECDH**: `ecdh_shared_secret(sk, peer_pk)` returning the 32-byte shared `X` coordinate (RFC 5903 verified).
- **RFC 6979 Deterministic ECDSA**: `sign` / `sign_prehashed` (automatic low-S normalization), `sign_rfc6979` / `sign_rfc6979_prehashed` (exact RFC 6979 Appendix A.2.5 output), `signature_is_low_s`, `signature_normalize_low_s`, `verify` / `verify_prehashed`.
- **Signature Wire Formats**: `signature_from_raw` / `signature_to_raw` (64-byte `R || S` for JWT ES256 / WebCrypto) and strict `signature_from_der` / `signature_to_der` (minimal canonical ASN.1 DER rejecting non-minimal padding, negative integers, and trailing bytes).

## Security Boundaries

- Private keys are validated fail-closed (`1 <= d < n`); scalar multiplication runs a fixed 256-step constant-time double-and-add loop with branchless limb selection and complete addition formulas.
- Public keys are strictly validated on the P-256 curve (`y^2 == x^3 - 3x + b mod p`, `x < p`, `y < p`, not infinity) on every decode.
- Note that high-level garbage-collected or native runtimes cannot guarantee microarchitectural cache/power side-channel immunity; for HSM-grade physical threat models, use dedicated hardware security modules.

## Example

```dawn
use ecdsa/ecdsa
use std/bytes

let sk = ecdsa.secret_key_from_bytes(bytes.from_hex("c9afa9d845ba75166b5c215767b1d6934e50c3db36e89b127b8a622b120f6721").expect("hex")).expect("sk")
let pk = ecdsa.public_key_from_secret(sk)
let sig = ecdsa.sign(sk, bytes.utf8("sample"))
let ok = ecdsa.verify(pk, bytes.utf8("sample"), sig)
```
