# packages/aes

Pure-Dawn zero-dependency symmetric cryptography package (`aes/aes`) providing
FIPS 197 AES-128 / AES-192 / AES-256 block encryption and decryption, NIST
SP 800-38D AES-GCM authenticated encryption (AEAD) with constant-time tag
verification, NIST SP 800-38A AES-CTR stream mode, and PKCS#7 AES-CBC mode.
Zero C FFI, zero external dependencies, zero UBSan signed overflow, and
bit-identical results across Native, JVM, and WASI targets.

## Features

- **FIPS 197 AES-128 / AES-192 / AES-256 block cipher**:
  - `AesKey` opaque pre-expanded round keys (`aes_key_new` accepts only 16, 24,
    or 32 bytes; all other lengths fail closed).
  - `aes_encrypt_block` and `aes_decrypt_block` over exact 16-byte blocks,
    verified against FIPS 197 Appendix C.1, C.2, and C.3 official vectors.
- **NIST SP 800-38D AES-GCM AEAD**:
  - Full `GF(2^128)` `GHASH` (`x^128 + x^7 + x^2 + x + 1`), 32-bit big-endian
    `GCTR` counter increment, and `J0` derivation supporting both standard
    96-bit (12-byte) and arbitrary non-empty nonces.
  - `aes_gcm_seal`, `aes_gcm_seal_combined`, `aes_gcm_open`,
    `aes_gcm_open_combined`, and `constant_time_eq`.
  - Constant-time 16-byte tag verification; authentication failures never leak
    partial plaintext. Verified against NIST SP 800-38D / McGrew-Viega
    AES-128-GCM and AES-256-GCM test vectors.
- **NIST SP 800-38A AES-CTR and PKCS#7 AES-CBC**:
  - `aes_ctr_xor` with strict 16-byte initial counter block (verified against
    NIST SP 800-38A F.5 vectors).
  - `aes_cbc_encrypt_pkcs7` and `aes_cbc_decrypt_pkcs7` with strict PKCS#7
    padding validation (`1..16` range and uniform pad byte check).
