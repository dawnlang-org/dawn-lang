# bitvec

Pure-Dawn, zero-dependency binary and bit-level data structures for protocols, WASM/ELF/DWARF codecs, and inverted-index bitmaps.

## Overview

`bitvec/bitvec` provides four composable, UB-free building blocks across Native, JVM, and WASI targets:

- **Dynamic `BitSet`**: normalized 32-bit unsigned word storage with O(1) SWAR popcount (`bs_count_ones`), fast bit iteration (`bs_first_one`, `bs_next_one`, `bs_to_indices`), and word-wise set operations (`bs_and`, `bs_or`, `bs_xor`, `bs_difference`, `bs_is_subset`, `bs_is_disjoint`, `bs_eq`).
- **MSB/LSB Bit Streams**: `BitWriter` and `BitReader` supporting `MsbFirst` and `LsbFirst` packing for arbitrary `1..56`-bit fields, byte alignment, and fail-closed bounds checks.
- **WASM / DWARF Varints**: `encode_uleb128`, `decode_uleb128`, `encode_sleb128`, and `decode_sleb128` covering the full signed 64-bit range (`INT64_MIN`..`INT64_MAX`) with strict 10-byte and overflow-bit validation.
- **Endian Binary Cursors**: `ByteWriter` and `ByteReader` for big-endian and little-endian integers (`u8`, `u16`, `u32`, `i32`, `i64`), IEEE-754 floats (`f32`, `f64`), raw slices, and ULEB128 length-prefixed byte frames.

## Example

```dawn
use bitvec/bitvec

let enc = bitvec.encode_sleb128(-123456)
let (val, next_off) = bitvec.decode_sleb128(enc, 0).expect("valid SLEB128")
```
