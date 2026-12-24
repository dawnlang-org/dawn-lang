# checksum

Pure-Dawn, zero-dependency checksums, fast non-cryptographic hashes, DoS-resistant keyed hashing, and consistent hashing with bit-identical results across Native, JVM, and WASI.

## Overview

`checksum/checksum` uses explicit 32-bit-limb unsigned 64-bit arithmetic so every algorithm is completely free of signed-overflow undefined behavior under C UBSan:

- **Cyclic Redundancy & Rolling Checksums** (one-shot and streaming `_update`):
  - `crc32_ieee` / `crc32_ieee_update` (IEEE 802.3 polynomial `0xEDB88320`)
  - `crc32c` / `crc32c_update` (Castagnoli polynomial `0x82F63B78` used by RocksDB, NVMe, and gRPC)
  - `crc64_xz` / `crc64_xz_update` (ECMA-182 reflected polynomial `0xC96C5795D7870F42`)
  - `adler32` / `adler32_update` (RFC 1950 zlib checksum)
- **Fast Non-Cryptographic Hashes**:
  - `fnv1a_32`, `fnv1a_64`
  - `murmur3_32` (x86 32-bit) and `murmur3_128` (x64 128-bit)
- **Hash-Flooding Resistant Keyed Hash**:
  - `siphash24` and fail-closed `siphash24_key16` (Aumasson & Bernstein SipHash-2-4)
- **Consistent Hashing**:
  - `jump_consistent_hash` (Lamping & Veach 2014)

## Example

```dawn
use checksum/checksum
use std/bytes

let c = checksum.crc32c(bytes.utf8("123456789"))
let bucket = checksum.jump_consistent_hash(42, 16).expect("valid bucket count")
```
