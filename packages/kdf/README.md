# packages/kdf

Pure-Dawn zero-dependency memory-hard password hashing and key derivation
package (`kdf/kdf`) implementing RFC 7693 BLAKE2b, RFC 9106 Argon2id / Argon2i
/ Argon2d with standard PHC string encoding and constant-time verification,
and RFC 7914 scrypt (Salsa20/8 + BlockMix + ROMix + PBKDF2-HMAC-SHA256). Zero
C FFI, zero external dependencies, zero UBSan signed overflow via split 32-bit
unsigned arithmetic, and bit-identical output across Native, JVM, and WASI.

## Features

- **RFC 7693 BLAKE2b**:
  - `blake2b(data, key, out_len)` supporting 1..64-byte digests and 0..64-byte
    keys, verified against RFC 7693 Appendix A official vectors.
- **RFC 9106 Argon2id / Argon2i / Argon2d and PHC strings**:
  - `Argon2Variant` (`Argon2d`, `Argon2i`, `Argon2id`), `Argon2Params`,
    `argon2_hash(password, salt, secret, ad, params)` verified bit-for-bit
    against all three RFC 9106 Section 5 official test vectors.
  - Standard PHC codec and constant-time verification: `format_argon2_phc`,
    `parse_argon2_phc`, `hash_password_phc`, `verify_password_phc`, and
    `constant_time_eq`.
- **RFC 7914 scrypt**:
  - `ScryptParams` and `scrypt(password, salt, params)` with strict power-of-two
    `N`, positive `r`/`p`, and memory-bomb cap guards, verified against RFC 7914
    Section 12 official vectors.
