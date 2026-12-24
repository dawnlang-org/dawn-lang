# bson

Pure-Dawn, zero-C-FFI implementation of the BSON v1.1 binary specification,
12-byte ObjectId utilities, multi-document `.bson` stream decoding, and
MongoDB Extended JSON v2 (Canonical and Relaxed) bidirectional conversion.
Runs identically on both the Native and JVM backends with only `packages/json`
as a dependency.

## Capabilities

- **BSON v1.1 Binary Codec (`encode_doc`, `decode_doc`, `decode_doc_stream`)**:
  Covers all 15 standard core types (`Double`, `Utf8`, `Doc`, `Array`,
  `Binary`, `ObjectId`, `Bool`, `UtcDatetime`, `Null`, `Regex`, `Int32`,
  `Timestamp`, `Int64`, `MinKey`, `MaxKey`) with strict UTF-8 validation,
  exact sequential `"0"`, `"1"`, ... array-key checks, UB-free 64-bit integer
  and IEEE-754 double bit handling, and fail-closed `BsonLimits` (`16 MiB`
  document cap, `64` nesting depth cap).
- **ObjectId (`object_id_from_hex`, `object_id_to_hex`, `object_id_timestamp`,
  `object_id_new`)**: Exact 12-byte / 24-hex conversion and 4-byte big-endian
  epoch-second timestamp extraction.
- **MongoDB Extended JSON v2 (`to_extended_json_canonical`,
  `to_extended_json_relaxed`, `from_extended_json`)**: Lossless Canonical
  round-trip (`$numberInt`, `$numberLong`, `$numberDouble`, `$oid`, `$date`,
  `$binary`, `$timestamp`, `$regularExpression`, `$minKey`, `$maxKey`) plus
  human-readable Relaxed ISO-8601 UTC dates and numeric JSON.

## Quick Example

```dawn
use bson/bson
use json/render

let doc = bson.doc_new([("hello", bson.BUtf8("world"))])
let raw = match bson.encode_doc(doc) {
  Ok(b) -> b
  Err(e) -> panic("${e}")
}
let restored = match bson.decode_doc(raw, bson.default_limits()) {
  Ok(d) -> d
  Err(e) -> panic("${e}")
}
let _ejson = render.render(bson.to_extended_json_canonical(restored))
```
