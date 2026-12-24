# packages/protobuf

Pure-Dawn Protocol Buffers v3 (`proto3`) wire-format codec, IDL schema parser,
and schema-driven dynamic message encoder/decoder. Zero external dependencies,
zero C FFI, and bit-identical behavior across Native, JVM, and WASI backends.

## Features

- **Complete Protobuf v3 Wire Format Codec (fail-closed, zero signed-overflow UB)**:
  - Unsigned 64-bit base-128 `encode_varint` / `decode_varint` enforcing the 10-byte limit and rejecting non-zero upper 7 bits on byte 10.
  - 32-bit and 64-bit ZigZag (`zigzag_encode_32`, `zigzag_decode_32`, `zigzag_encode_64`, `zigzag_decode_64`) using pure unsigned bit operations across full `INT32_MIN..INT32_MAX` and `INT64_MIN..INT64_MAX` bounds.
  - Little-endian fixed-width and IEEE-754 codecs: `encode_fixed32`/`decode_fixed32`, `encode_fixed64`/`decode_fixed64`, `encode_f32`/`decode_f32`, `encode_f64`/`decode_f64`.
  - Streaming `MessageBuilder` (`put_varint`, `put_sint32`, `put_sint64`, `put_bool`, `put_fixed32`, `put_fixed64`, `put_f32`, `put_f64`, `put_string`, `put_bytes`, `put_message`, `put_packed_varints`, `put_packed_sint64s`, `build_message`).
  - `decode_raw_message` / `decode_raw_message_with` with configurable `WireLimits` (`max_depth`, `max_fields`, `max_bytes`), strict field number validation (`1..536870911`), rejection of deprecated/invalid wire types (`3`, `4`, `6`, `7`), and lossless unknown-field round-trip via `encode_raw_message`.
- **Pure-Dawn `proto3` IDL Schema Parser (`parse_proto3`)**:
  - Parses `syntax = "proto3";`, `package`, top-level and nested `message` and `enum` declarations, `optional`/`repeated` fields, `map<K, V>`, `oneof`, `reserved` ranges/names, field/file `option`s, and `//` / `/* */` comments.
  - Fail-closed static validation with 1-based `line:col` diagnostics for duplicate field numbers, reserved implementation range `19000..19999`, declared `reserved` violations, duplicate field/type names, illegal map key types, invalid proto3 enum zero values, and unresolved type references.
- **Schema-Driven Dynamic Codec (`decode_dynamic`, `encode_dynamic`)**:
  - Supports proto3 scalar defaults, explicit `optional` presence, last-one-wins scalar merging, recursive submessage merging, bidirectional packed/unpacked `repeated` decoding, canonical packed encoding, `map<K, V>` wire entries, strict checked UTF-8 validation on `string` fields, recursion depth caps (`max_depth`), and lossless unknown-field preservation.

## Quick Example

```dawn
use protobuf.{
  DInt, DString,
  decode_dynamic, dynamic_get, dynamic_message, encode_dynamic, parse_proto3,
}

pub fn roundtrip() -> Result[Option[protobuf.DynamicValue], protobuf.ProtoError] = {
  let schema = parse_proto3(
    "syntax = \"proto3\"; message Item { int32 id = 1; string name = 2; }"
  )?
  let msg = dynamic_message([("id", DInt(150)), ("name", DString("testing"))])
  let wire = encode_dynamic(schema, "Item", msg)?
  let decoded = decode_dynamic(schema, "Item", wire)?
  Ok(dynamic_get(decoded, "name"))
}
```
