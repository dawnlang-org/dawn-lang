# packages/json

A JSON (RFC 8259) parser and renderer in pure Dawn that keeps integers exact and reports errors a caller can branch on.

The package identity is `json3` 3.1.0; keep the `json` dependency alias so imports stay `use json/...`.

```dawn
use json/parser.{parse, Reject}
use json/render.{render}
use json/value.{error_text}

fn reformat(text: String) -> String =
  match parse(text, duplicates = Reject) {
    Ok(j) -> render(j)
    Err(e) -> error_text(e)
  }
```

## Contract

- A number with no `.`, `e` or `E` is a `JInt`, so ids, money in minor units
  and epoch milliseconds above 2^53 are not rounded; any other number is a
  `JNum`. An integer wider than 64 bits is a `NumberRange` error that carries
  the literal; its `message` quotes only the first 64 characters of it.
- Objects keep insertion order. `render` is the canonical compact RFC 8259 JSON
  encoder (do not use derived `Show`, which formats Dawn ADT constructors).
- `parse(input, duplicates = LastWins)` defaults to `LastWins` (RFC 8259 /
  JSONTestSuite). Pass `duplicates = Reject` to reject repeated object member
  names (compared after string unescaping, scoped per object) in a single pass
  with `Duplicate(name)` at the second key's opening quote; `message` quotes at
  most 64 characters of `name`.
- `parse` never panics. A `JsonError` has a `kind` to branch on (`Syntax`,
  `Truncated`, `Trailing`, `Depth`, `NumberRange`, `Duplicate`), a code-point
  `offset` and a `message`; nesting deeper than `MAX_DEPTH` (512) is a `Depth`
  error.
- `json/codec` adds zero-macro, reflection-free JSON record and tuple encoding
  and decoding built on `derive Product`, compiler-synthesized tuple `Product`,
  `TypeProxy[R]`, and associated-type bounds (`[R: Product, R.Repr: ...]`). Any
  `derive Product` record encodes and decodes with zero trait impls via
  `to_json_record` / `from_json_record` / `encode_record` / `decode_record`,
  and any tuple `(T0, T1, ...)` encodes and decodes as a positional JSON array
  with zero trait impls via `to_json_tuple` / `from_json_tuple` /
  `encode_tuple` / `decode_tuple`. Nested records can either opt into `ToJson` /
  `FromJson` / `JsonCodec` with one-line impls or compose zero-impl via
  `JsonRecord[R]` and `JsonTuple[T]`. Optional `strict = true` rejects unknown
  keys across nested objects, arrays, and tuples with dotted and indexed paths.
- `json/lexer` is public because the parser imports it; callers do not need it.

## Typed Record and Tuple Codec (`json/codec`)

Zero-impl encoding and decoding for any `derive Product` record or arbitrary tuple:

```dawn
use json/codec.{CodecError, encode_record, decode_record, encode_tuple, decode_tuple}

type User = {
  id: Int,
  name: String,
  bio: Option[String],
} derive Product, Show

fn roundtrip_user(u: User) -> Result[User, CodecError] = {
  let wire = encode_record(u)
  decode_record(wire, strict = true)
}

fn roundtrip_pair(p: (Int, String, Bool)) -> Result[(Int, String, Bool), CodecError] = {
  let wire = encode_tuple(p)
  decode_tuple(wire)
}
```

For reusable nested records (such as `List[Address]` or `Option[Address]`), opt
into `ToJson` / `FromJson` / `JsonCodec` with one-line impls (no `Prototype`
or lambdas needed), or wrap fields in `JsonRecord[R]` / `JsonTuple[T]`:

```dawn
use json/codec.{
  ToJson,
  FromJson,
  JsonCodec,
  CodecError,
  DecodeOptions,
  to_json_record,
  from_json_record_at,
}
use json/value.{Json}

type Address = {
  city: String,
  zip: Int,
  note: Option[String],
} derive Product, Show

impl ToJson[Address] {
  fn to_json(v: Address) -> Json = to_json_record(v)
}

impl FromJson[Address] {
  fn from_json_at(path: String, j: Json, opts: DecodeOptions) -> Result[Address, CodecError] =
    from_json_record_at(path, j, opts)
}

impl JsonCodec[Address] { }
```

Changes between versions: [CHANGELOG.md](CHANGELOG.md). Migration guide: [MIGRATION.md](MIGRATION.md).
