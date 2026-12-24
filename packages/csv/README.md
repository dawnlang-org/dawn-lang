# packages/csv

Pure-Dawn RFC 4180 CSV and TSV parser, minimal-escaping serializer, and
zero-macro typed record codec built on `derive Product`, `TypeProxy[R]`,
`Product.type_field_names`, and associated-type bounds. Zero external
dependencies, zero C FFI, and identical behavior across Native, JVM, and WASI
backends.

## Features

- **Configurable RFC 4180 and TSV parsing (`CsvConfig`)**:
  - Presets `default_config()` (comma `,`, LF), `rfc4180_config()` (comma `,`,
    CRLF), `tsv_config()` (tab `\t`, LF), and `semicolon_config()` (`;`, LF).
  - Configurable delimiter, quote byte, `strict_columns`, UTF-8 BOM stripping
    (`strip_bom`), empty-line skipping (`skip_empty_lines`), optional comment
    line prefix (`comment`), and output `line_ending`.
- **Streaming and whole-block parsing (`CsvReader`, `fold_rows`, `parse_rows`, `parse_table`)**:
  - Byte-level linear-time scanner preserving arbitrary UTF-8 and multi-line
    quoted fields verbatim.
  - Pure functional streaming cursor `next_row` and `fold_rows` for constant
    row-buffer consumption.
  - Header-indexed `Table` representation with `table_get`, `table_row_map`,
    and `table_column`.
- **Fail-closed diagnostics (`CsvError`, `CsvErrorKind`)**:
  - Exact 1-based `line`, `col`, and `row` coordinates for `InvalidConfig`,
    `UnterminatedQuote`, `InvalidCharAfterQuote`, `QuoteInUnquotedField`,
    `ColumnCountMismatch`, `EmptyInput`, `DuplicateHeader`, `MissingColumn`,
    `UnknownColumn`, `InvalidCellValue`, and `SchemaMismatch`.
- **Minimal necessary escaping serializer (`escape_field`, `encode_row`, `encode_rows`, `encode_table`)**:
  - Quotes only fields that contain the delimiter, quote byte, CR/LF, or
    leading comment prefix (plus single-empty-field rows when
    `skip_empty_lines = true`), doubling embedded quotes for lossless
    round-trip fidelity.
- **Zero-macro `Product` + `TypeProxy[R]` record codec (`encode_records`, `decode_records`, `decode_table_records`, `record_headers`)**:
  - Works directly on any `derive Product` record with zero per-type trait
    impls, supporting `String`, `Int`, `Float`, `Bool`, and `Option[T]`.
  - Automatically derives CSV headers via `TypeProxy[R]` (even for empty
    lists), resolves arbitrary column permutations in O(1) per cell, accepts
    missing `Option[T]` columns and empty cells as `None`, validates required
    headers even on header-only inputs, and supports `strict_unknown = true`
    to reject undeclared columns.

## Quick Example

```dawn
use csv.{decode_records, encode_records, record_headers}

type User = {
  id: Int,
  name: String,
  score: Float,
  active: Bool,
  note: Option[String],
} derive Product, Show

pub fn roundtrip(users: List[User]) -> Result[List[User], csv.CsvError] = {
  let _hdr = record_headers(TypeProxy: TypeProxy[User])
  let text = encode_records(users)?
  decode_records(text, strict_unknown = true)
}
```
