# rsa

Pure-Dawn, zero-C RFC 8017 (PKCS#1 v2.2) RSA cryptography package supporting 512 to 4096-bit keys (1024/2048/3072/4096 standard sizes), RSASSA-PKCS1-v1_5 (SHA-256 / JWT RS256 / X.509), RSASSA-PSS (SHA-256 / JWT PS256 / TLS 1.3), RSAES-OAEP (SHA-256), MGF1-SHA256, and strict PKCS#1 / SPKI ASN.1 DER key codecs.

## Overview

`rsa/rsa` implements unsigned 16-bit limb multi-precision arithmetic with CIOS Montgomery modular exponentiation (4-bit windowed) and CRT acceleration inside `std/mem` flat workspaces, keeping every inner product strictly below `2^32` (zero C UBSan signed-overflow UB) and bit-identical across Native, ASan/UBSan, and JVM targets:

- **Keys & Strict DER Codecs**: `RsaPublicKey`, `RsaPrivateKey`, `RsaError`, `public_key_from_components`, `public_key_from_pkcs1_der`, `public_key_to_pkcs1_der`, `public_key_from_spki_der`, `public_key_to_spki_der`, `private_key_from_components`, `private_key_from_crt_components`, `private_key_from_pkcs1_der`, `private_key_to_pkcs1_der`, plus key size and component accessors.
- **RSASSA-PKCS1-v1_5 (SHA-256)**: `sign_pkcs1v15_sha256`, `sign_pkcs1v15_prehashed`, `verify_pkcs1v15_sha256`, `verify_pkcs1v15_prehashed`. Verification builds the exact expected padded DigestInfo block and compares all `k` bytes in constant time (`sha2/hmac.equal`), preventing Bleichenbacher forgery.
- **RSASSA-PSS (SHA-256 / MGF1-SHA256)**: `mgf1_sha256`, `sign_pss_sha256`, `sign_pss_prehashed`, `verify_pss_sha256`, `verify_pss_prehashed` (explicit caller-supplied salt for deterministic testing and CSPRNG integration).
- **RSAES-OAEP (SHA-256 / MGF1-SHA256)**: `encrypt_oaep_sha256` (explicit 32-byte seed), `decrypt_oaep_sha256` (uniform `DecryptionFailed` error on any padding/hash mismatch to avoid padding oracles).

## Security Boundaries

- Public keys fail closed on even `n`, `e < 3`, even `e`, `e >= n`, or bit length outside `512..4096`. For production cryptography, use at least 2048-bit keys.
- ASN.1 DER parsing rejects indefinite lengths, non-minimal long-form lengths, negative integers, non-minimal leading zero padding, non-zero BIT STRING unused bits, and trailing garbage bytes.
- Pure software runtimes cannot eliminate microarchitectural cache or power side channels; use dedicated HSMs for hardware-grade secret custody.

## Example

```dawn
use rsa/rsa
use std/bytes

let sk = rsa.private_key_from_pkcs1_der(priv_der).expect("sk")
let pk = rsa.private_key_public(sk)
let sig = rsa.sign_pkcs1v15_sha256(sk, bytes.utf8("hello")).expect("sign")
let ok = rsa.verify_pkcs1v15_sha256(pk, bytes.utf8("hello"), sig)
```
