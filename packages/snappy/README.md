# snappy

Pure-Dawn, zero-dependency implementation of the Google Snappy raw block format
and official Snappy Framing Format (`.sz`) with Castagnoli CRC-32C masked
checksums and fail-closed decompression limits.

Why this package exists. Snappy is widely used across storage engines
(LevelDB, RocksDB, Parquet), RPC transports, and streaming logs where fast,
bounded compression with streaming framing and per-chunk integrity checks is
needed without linking native C libraries. `packages/snappy` implements both the
raw block codec and the framed stream codec in 100% pure Dawn with identical
behavior across Native, JVM, and WASI targets.

## Features

- **Raw Block Format**: `compress_raw`, `decompress_raw`, and O(1)
  `raw_uncompressed_length` supporting LEB128 varint lengths, short and extended
  (1/2/3/4-byte) literals, Copy-1 / Copy-2 / Copy-4 back-references, and
  byte-by-byte overlapping RLE copies (`offset < length`).
- **Castagnoli CRC-32C**: `crc32c` (reversed polynomial `0x82F63B78`) and
  `mask_crc32c` (`(((crc >>> 15) | (crc << 17)) + 0xa282ead8) & 0xFFFFFFFF`),
  keeping all arithmetic in unsigned 32-bit range within 64-bit `Int`.
- **Snappy Framing Format (`.sz`)**: `compress_framed` and `decompress_framed`
  with the canonical 10-byte Stream Identifier (`sNaPpY`), 64 KiB chunking,
  automatic fallback to uncompressed chunks (`0x01`) on incompressible data,
  masked CRC-32C verification per chunk, skipping of padding (`0xfe`) and
  skippable reserved chunks (`0x80..0xfd`), and strict fail-closed rejection of
  unskippable reserved chunks (`0x02..0x7f`).
- **Fail-Closed Safety**: `SnappyLimits` defaults to a 64 MiB uncompressed cap
  enforced before allocation, rejecting decompression bombs, `offset == 0`,
  out-of-bounds offsets, truncated inputs, mismatched declared lengths,
  trailing bytes, missing stream identifiers, and checksum mismatches.

## Quick Example

```dawn
use std/bytes
use snappy/snappy.{
  SnappyError,
  compress_framed,
  compress_raw,
  crc32c,
  decompress_framed,
  decompress_raw,
  default_limits,
}

pub fn round_trip_demo() -> Result[String, SnappyError] = {
  let payload = bytes.utf8("hello snappy hello snappy hello snappy!")
  let raw = compress_raw(payload)
  let plain_raw = decompress_raw(raw, default_limits())?
  let framed = compress_framed(payload)
  let plain_framed = decompress_framed(framed, default_limits())?
  let c = crc32c(plain_framed)
  Ok("${len(plain_raw)} ${len(plain_framed)} ${c}")
}
```

## Non-Goals

Multi-threaded parallel chunk compression and C FFI bindings to `libsnappy` are
intentionally excluded so the package remains zero-dependency, deterministic,
and identical across Native, JVM, and WASI backends.
