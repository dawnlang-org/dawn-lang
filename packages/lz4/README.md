# lz4

Pure-Dawn, zero-dependency implementation of the official LZ4 Block format,
LZ4 Frame Format v1.6.4, and XXH32 checksums. Runs identically on both the
Native and JVM backends with zero C FFI and bounded memory/output limits.

## Capabilities

- **XXH32 (`xxhash32`)**: Official 32-bit xxHash using explicit unsigned
  16-bit/32-bit limb arithmetic (zero signed 64-bit overflow UB under UBSan).
- **LZ4 Block (`compress_block`, `decompress_block`)**: Fast 4-byte hash table
  compressor enforcing the official LZ4 last-5-literals / last-12-match-limit
  rules, paired with a bounds-checked decompressor supporting overlapping RLE
  matches and strict output caps.
- **LZ4 Frame v1.6.4 (`compress_frame`, `compress_frame_with`,
  `decompress_frame`, `decompress_frame_with`, `inspect_frame`)**:
  Interoperable with the official `lz4` CLI. Supports independent and linked
  (64 KiB history) blocks, automatic uncompressed raw-block fallback for
  incompressible chunks, optional block and content XXH32 checksums, optional
  8-byte content size headers, skippable frames (`0x184D2A50..0x184D2A5F`),
  and concatenated multi-frame streams.

## Example

```dawn
use lz4/lz4
use std/bytes

let payload = bytes.utf8("hello lz4 hello lz4 hello lz4!")
let frame = lz4.compress_frame(payload)
let restored = lz4.decompress_frame(frame)
```
