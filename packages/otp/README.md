# packages/otp

Pure-Dawn RFC 4226 HOTP and RFC 6238 TOTP (SHA-1, SHA-256, and SHA-512)
one-time password library with RFC 4648 Base32 secret encoding, `otpauth://`
provisioning URI parsing/formatting, and constant-time anti-replay window
verification. Zero C FFI and identical behavior across Native, JVM, and WASI
backends (depends only on local `packages/sha2`).

## Features

- **RFC 4226 HOTP and RFC 6238 TOTP across SHA-1, SHA-256, and SHA-512**:
  - Built-in pure-Dawn UB-free HMAC-SHA1 plus `sha2/hmac` (HMAC-SHA256) and `sha2/aead` (HMAC-SHA512).
  - `OtpAlgorithm` (`Sha1`, `Sha256`, `Sha512`), `OtpKind`, `OtpError`, `TotpConfig`, `HotpConfig`, `OtpUri`.
  - `hotp_code`, `totp_code` (explicit logical clock `unix_secs`), `verify_totp` (constant-time comparison across `[step - skew, step + skew]`, returning `Some(matched_step)` for replay prevention), and `verify_hotp` (returning `Some(next_counter)`).
  - Verified bit-for-bit against all 10 RFC 4226 Appendix D HOTP vectors and all 18 RFC 6238 Appendix B 8-digit TOTP vectors.
- **Base32 secrets and `otpauth://` URIs**:
  - `encode_secret_base32` and `decode_secret_base32` (case-insensitive, ignores spaces/hyphens, optional `=` padding, fail-closed on invalid input).
  - `format_otpauth_uri` and `parse_otpauth_uri` supporting both `otpauth://totp/...` and `otpauth://hotp/...` with strict percent-decoding and parameter validation.

## Quick Example

```dawn
use otp.{
  default_totp_config, decode_secret_base32, totp_code, verify_totp,
}

pub fn check_login(b32_secret: String, user_code: String, now_secs: Int) -> Result[Option[Int], otp.OtpError] = {
  let secret = decode_secret_base32(b32_secret)?
  let cfg = default_totp_config(secret)
  verify_totp(cfg, user_code, now_secs, skew_steps = 1)
}
```
