# packages/toml

Pure-Dawn TOML v1.0.0 parser, deterministic canonical serializer, and zero-macro
typed configuration loader built on `derive Product`, `TypeProxy[R]`, and
`Product.type_field_names`. Zero external dependencies, zero C FFI, and identical
behavior across Native, JVM, and WASI backends.

## Features

- **Full TOML v1.0.0 parser (`parse_toml`)**:
  - `TomlValue` (`TString`, `TInt`, `TFloat`, `TBool`, `TDatetime`, `TArray`, `TTable`) and structured `TomlError` carrying exact 1-based `line:col` locations and dotted/indexed field paths.
  - Basic (`"..."`), multiline basic (`"""..."""` with line-ending backslash trimming), literal (`'...'`), and multiline literal (`'''...'''`) strings, including `\b`, `\t`, `\n`, `\f`, `\r`, `\"`, `\\`, `\uXXXX`, and `\UXXXXXXXX` Unicode scalar validation.
  - Decimal, underscored, `0x`/`0o`/`0b` 64-bit signed integers with exact overflow and leading-zero checks, plus IEEE-754 floats (exponents, `+inf`/`-inf`/`nan`).
  - Strict RFC 3339 offset datetime, local datetime, local date, and local time validation (including Gregorian leap-year rules).
  - Bare, quoted, and dotted keys; single-line immutable inline tables (`{ k = v }`, rejecting trailing commas and newlines); standard `[table]` headers; `[[array_of_tables]]` headers; and `#` comments.
  - Fail-closed diagnostics for duplicate keys, redefined tables, attempts to extend inline or static tables, disallowed control characters, and malformed escapes or dates.
- **Deterministic canonical serializer (`format_toml`)**:
  - Emits canonical TOML v1.0.0 preserving insertion order with round-trip fidelity (`parse_toml(format_toml(v)) == Ok(v)`).
- **Zero-macro typed config records (`TomlCodec`, `TomlFields`, `TomlRecord`)**:
  - `decode_toml_record[R](src, strict = false)` and `encode_toml_record[R](value)` work directly on any `derive Product` record with zero per-type trait impls, supporting `String`, `Int`, `Float`, `Bool`, `Option[T]`, `List[T]`, `TomlValue`, and arbitrarily nested `TomlRecord[Sub]`.
  - `strict = true` rejects unknown keys at every nesting level with exact dotted paths; missing required fields and type mismatches report exact dotted/indexed paths.
- **Pure environment variable overlay (`overlay_env_vars`)**:
  - Applies `PREFIX_SECTION__KEY=value` overrides onto a parsed `TomlValue` table deterministically without reading process environment directly, preserving single underscores inside `snake_case` field names.

## Quick Example

```dawn
use toml.{TomlRecord, decode_toml_record, encode_toml_record, overlay_env_vars, parse_toml, from_toml_record}

type TlsConfig = {
  cert_path: String,
  min_version: Option[String],
} derive Product, Show

type ServerConfig = {
  host: String,
  port: Int,
  tls: Option[TomlRecord[TlsConfig]],
} derive Product, Show

pub fn load(src: String, env_pairs: List[(String, String)]) -> Result[ServerConfig, toml.TomlError] = {
  let raw = parse_toml(src)?
  let merged = overlay_env_vars(raw, "APP", env_pairs)?
  from_toml_record(merged, strict = true)
}
```
