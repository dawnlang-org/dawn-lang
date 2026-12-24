# avro

Pure-Dawn, zero-C implementation of the Apache Avro 1.11.1 specification:
Schema parser and validator, Parsing Canonical Form, CRC-64-AVRO 64-bit Rabin
fingerprints, ZigZag/IEEE-754 binary datum codec, Writer-to-Reader schema
resolution, and Object Container File (`.avro` OCF) reader/writer.

## Features

- **Full Avro 1.11.1 schema model**: all 8 primitive types (`null`, `boolean`,
  `int`, `long`, `float`, `double`, `bytes`, `string`) and all 6 complex types
  (`record` with field defaults, `enum` with unique symbol validation, `array`,
  `map`, `union` rejecting nested or duplicate branches, and `fixed` with
  positive size), namespace inheritance, named type references, Parsing
  Canonical Form (`canonical_form`), and official CRC-64-AVRO 64-bit Rabin
  fingerprints (`rabin_fingerprint_64` / `rabin_fingerprint_hex`).
- **UB-free binary datum codec**: 64-bit ZigZag + Varint encoding across the
  full `INT64_MIN..INT64_MAX` range without signed overflow, IEEE-754 little-
  endian `float`/`double`, positive and negative array/map block counts,
  configurable `AvroLimits` (`max_depth`, `max_bytes`, `max_items`), and strict
  trailing-byte rejection.
- **Schema resolution (`decode_resolved`)**: numeric promotions (`int -> long /
  float / double`, `long -> float / double`, `float -> double`, `string <->
  bytes`), record field reordering, skipping removed writer fields, filling
  reader field defaults (failing closed when missing), and union matching.
- **Object Container File (`.avro` OCF)**: `encode_ocf` and `decode_ocf`
  implementing the `Obj\x01` magic header, Avro metadata map (`avro.schema`,
  `avro.codec = "null"`), 16-byte sync marker framing, and per-block sync marker
  verification.

## Quick Example

```dawn
use avro/avro

pub fn main() -> Unit !io = {
  let raw = "{\"type\":\"record\",\"name\":\"Event\",\"fields\":[{\"name\":\"id\",\"type\":\"int\"},{\"name\":\"tag\",\"type\":\"string\"}]}"
  match avro.parse_schema(raw) {
    Err(e) -> println(avro.format_error(e))
    Ok(sc) -> {
      let rec = avro.VRecord([("id", avro.VInt(42)), ("tag", avro.VString("ok"))])
      match avro.encode_datum(sc, rec) {
        Err(e) -> println(avro.format_error(e))
        Ok(wire) ->
          match avro.decode_datum(sc, wire, avro.default_limits()) {
            Ok(_) -> println("ok bytes=${len(wire)}")
            Err(e) -> println(avro.format_error(e))
          }
      }
    }
  }
}
```
