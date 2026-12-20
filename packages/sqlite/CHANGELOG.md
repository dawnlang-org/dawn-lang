# Changelog

## 0.2.0

Add `sqlite/codec` for zero-macro, type-safe SQLite row decoding and parameter
binding built on `derive Product` and static supertrait entailment (`FromSql`,
`ToSql`, `FromRowList`, `ToParamsList`, `RowDecode`, `RowEncode`, `RowCodec`,
`decode_row`, `query_as`, `query_one_as`, `query_opt_as`, and `bind_record`).

## 0.1.0

Add scoped native SQLite connections, copied query results, transactions and
explicit C extension loading. JVM and WASI return a stable unsupported error.
