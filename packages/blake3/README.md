# packages/blake3

Pure-Dawn implementation of the official BLAKE3 cryptographic hash function:
arbitrary-length Merkle tree hashing, 256-bit keyed MAC (`keyed_hash`),
context-separated key derivation (`derive_key`), arbitrary-length XOF output,
incremental streaming `Hasher`, and constant-time digest comparison. Zero
external dependencies, zero C FFI, and identical behavior across Native, JVM,
and WASI backends.

## Features

- **All three official BLAKE3 modes**:
  - `hash(data)`, `hash_hex(data)`, `hash_xof(data, output_len)`.
  - `keyed_hash(key32, data)`, `keyed_hash_xof(key32, data, output_len)` (fail-closed unless `len(key32) == 32`).
  - `derive_key(context, key_material)`, `derive_key_xof(context, key_material, output_len)`.
- **Incremental streaming `Hasher` and constant-time equality**:
  - `new_hasher`, `new_keyed_hasher`, `new_derive_key_hasher`, `hasher_update`, `hasher_finalize`, `hasher_finalize_xof`, and `constant_time_eq`.
  - Complete 7-round Quarter-Round `G`, 1,024-byte chunk state machine, and binary Merkle tree CV stack verified bit-for-bit against official BLAKE3 test vectors across 15 lengths (`0` through `10,240` bytes) and 131-byte XOF outputs.

## Quick Example

```dawn
use blake3.{
  constant_time_eq, derive_key, hash_hex, hasher_finalize, hasher_update,
  keyed_hash, new_hasher,
}
use std/bytes

pub fn example(key32: Bytes, data: Bytes) -> Result[(String, Bytes, Bytes), blake3.Blake3Error] = {
  let h = hasher_finalize(hasher_update(new_hasher(), data))
  let mac = keyed_hash(key32, data)?
  let subkey = derive_key("myapp 2026-12-24 session key", key32)
  assert constant_time_eq(h, blake3.hash(data))
  Ok((hash_hex(data), mac, subkey))
}
```
