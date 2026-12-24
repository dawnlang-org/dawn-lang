# packages/msgpack

Pure-Dawn zero-C implementation of the MessagePack binary serialization
specification (`msgpack/msgpack`), including all three canonical Timestamp
Extension (`type = -1`) formats, lossless `Json` conversion, and zero-macro
`Product` / `TypeProxy[R]` typed record serialization. Identical behavior
across Native, JVM, and WASI backends with zero UBSan signed overflow.

## Features

- **Complete canonical MessagePack codec**:
  - Value model `MsgPack`: `MpNil`, `MpBool`, `MpInt`, `MpFloat`, `MpStr`,
    `MpBin`, `MpArray`, `MpMap`, `MpExt`, and `MpTimestamp`.
  - Shortest canonical encoding (`encode_msgpack`): positive/negative fixint,
    `uint8/16/32/64`, `int8/16/32/64`, lossless `float32`/`float64`,
    `fixstr/str8/16/32`, `bin8/16/32`, `fixarray/array16/32`,
    `fixmap/map16/32`, `fixext1/2/4/8/16`, `ext8/16/32`, and all three
    Timestamp Extension (`-1`) encodings (32-bit, 64-bit, and signed 96-bit).
  - Fail-closed decoding (`decode_msgpack`, `decode_msgpack_with`) with
    configurable `MpLimits`: rejects `0xc1`, invalid UTF-8 strings, truncated
    streams, trailing bytes, depth/item/byte bombs, `uint64 > INT64_MAX`,
    invalid Timestamp lengths or `nanos >= 1_000_000_000`, and optional
    duplicate map keys.
- **JSON interop and zero-macro `Product` record codec**:
  - `json_to_msgpack` and `msgpack_to_json` (fail-closed on `MpBin`, `MpExt`,
    `MpTimestamp`, non-finite floats, and non-string map keys).
  - `encode_msgpack_record`, `decode_msgpack_record`, and
    `decode_msgpack_record_with` delegating to `json/codec` so nested
    `derive Product` records serialize compactly with zero per-type `impl`s.
