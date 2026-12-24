# noise

Pure-Dawn, zero-C implementation of the Noise Protocol Framework (Revision 34)
over `25519_ChaChaPoly_SHA256`, built directly on `packages/sha2`.

## Highlights

- **Exact Noise Revision 34 Three-Layer Architecture**:
  - `CipherState`: ChaCha20-Poly1305 AEAD with `0x00000000 || LE64(n)` nonces,
    monotonic nonce progression (unchanged on failed decrypt), nonce-exhaustion
    guards, and section 4.2 `rekey()` (`maxnonce = 2^64 - 1`).
  - `SymmetricState`: `initialize_symmetric`, `mix_key` (2-output HKDF),
    `mix_hash`, `mix_key_and_hash` (3-output HKDF for PSK patterns),
    `encrypt_and_hash`, `decrypt_and_hash`, and `split`.
  - `HandshakeState` & `TransportSession`: all 12 fundamental interactive
    patterns (`NN`, `NK`, `NX`, `KN`, `KK`, `KX`, `XN`, `XK`, `XX`, `IN`,
    `IK`, `IX`) plus WireGuard-class PSK patterns `IKpsk2` and `XXpsk3`.
- **Fail-Closed Security Guarantees**:
  - Enforces the `65535`-byte Noise message cap (including 16-byte Poly1305
    tag), rejects all-zero X25519 low-order points per RFC 7748 section 6.1,
    enforces strict initiator/responder turn order, preserves handshake hash
    channel binding, and exposes `remote_static_public_key`.
- **Deterministic Vector Parity**:
  - Supports explicit ephemeral key injection for deterministic testing and is
    verified byte-for-byte against an independent OpenSSL-backed Python
    `cryptography` Noise Rev 34 oracle.

## Quick Example

```dawn
use std/bytes
use noise/noise

fn xx_roundtrip() -> Result[Bool, noise.NoiseError] = {
  let init_s = match bytes.from_hex("e61ef9919cde45dd5f82166404bd08e38bceb5dfdfded0a34c8df7ed542214d1") {
    None -> { return Err(noise.NoiseError { kind = noise.InvalidKey, message = "bad hex" }) }
    Some(b) -> b
  }
  let resp_s = match bytes.from_hex("4a3acbfdb163dec651dfa3194dece676d437029c62a408b4c5ea9114246e4893") {
    None -> { return Err(noise.NoiseError { kind = noise.InvalidKey, message = "bad hex" }) }
    Some(b) -> b
  }
  let init_e = match bytes.from_hex("893e28b9dc6ca8d611ab664754b8ceb7bac5117349a4439a6b0569da977c464a") {
    None -> { return Err(noise.NoiseError { kind = noise.InvalidKey, message = "bad hex" }) }
    Some(b) -> b
  }
  let resp_e = match bytes.from_hex("bbdb4cdbd309f1a1f2e1456967fe288cadd6f712d65dc7b7793d5e63da6b375b") {
    None -> { return Err(noise.NoiseError { kind = noise.InvalidKey, message = "bad hex" }) }
    Some(b) -> b
  }
  let i0 = match noise.handshake_init(noise.XX, true, bytes.utf8(""), Some(init_s), Some(init_e), None, None) {
    Err(e) -> { return Err(e) }
    Ok(h) -> h
  }
  let r0 = match noise.handshake_init(noise.XX, false, bytes.utf8(""), Some(resp_s), Some(resp_e), None, None) {
    Err(e) -> { return Err(e) }
    Ok(h) -> h
  }
  let (m1, i1) = match noise.write_message(i0, bytes.utf8("hi")) {
    Err(e) -> { return Err(e) }
    Ok(v) -> v
  }
  let (_, r1) = match noise.read_message(r0, m1) {
    Err(e) -> { return Err(e) }
    Ok(v) -> v
  }
  let (m2, r2) = match noise.write_message(r1, bytes.utf8("ack")) {
    Err(e) -> { return Err(e) }
    Ok(v) -> v
  }
  let (_, i2) = match noise.read_message(i1, m2) {
    Err(e) -> { return Err(e) }
    Ok(v) -> v
  }
  let (m3, i3) = match noise.write_message(i2, bytes.utf8("done")) {
    Err(e) -> { return Err(e) }
    Ok(v) -> v
  }
  let (_, r3) = match noise.read_message(r2, m3) {
    Err(e) -> { return Err(e) }
    Ok(v) -> v
  }
  let ti = match noise.into_transport(i3) {
    Err(e) -> { return Err(e) }
    Ok(t) -> t
  }
  let tr = match noise.into_transport(r3) {
    Err(e) -> { return Err(e) }
    Ok(t) -> t
  }
  Ok(noise.transport_handshake_hash(ti) == noise.transport_handshake_hash(tr))
}
```
