# sqlite

Scoped SQLite connections and materialized queries through the C extern ABI.
The native package loads the system `libsqlite3.so.0` using
`RTLD_NOW | RTLD_LOCAL`. It supports Linux with glibc 2.34 or newer and dynamic
linking. SQLite 3.35.5 or newer is required. Missing libraries and symbols return
`sqlite.no_library` and `sqlite.no_symbol`; loading never calls a missing symbol.
JVM and WASI operations return `sqlite.unsupported_backend`.

Use `sqlite/sqlite`. Connections are valid only inside `with_db`; statements
remain private. Tokens are never reused, so a connection captured from a finished
scope returns `sqlite.invalid_handle`. Calls belong to one OS thread; multiple
connections may be used on that thread. Dawn reference counting manages copied
values, while `bracket` closes SQLite resources on return and panic.

The package does not bundle SQLite or libsimple, expose borrowed column views,
or support static linking, other operating systems, or WASI persistence.

```dawn
use sqlite/sqlite

# Give the result a type so the callback's ? expressions have context.
let answer: Result[sqlite.Rows, ForeignError] = sqlite.with_db(":memory:", db =>
  sqlite.query(db, "select ? as title", [sqlite.Text("hello")], [sqlite.ColText]))
```

`Value` is `Integer`, `Real`, `Text` or `Null`. `ColInt`, `ColFloat` and `ColText`
request SQLite conversions; SQL NULL always becomes `Null`. `Rows.names` keeps
labels (including duplicates) even for an empty result. Every text and label is
copied, and invalid UTF-8 returns `sqlite.invalid_utf8`. Bindings preserve embedded
NUL; paths, SQL and extension entry points reject it as `sqlite.embedded_nul`.
Parameters start at 1 and columns at 0. Counts must match. Empty SQL and multiple
statements are refused; trailing comments are allowed.

`execute` consumes one statement and discards rows. `execute_changes` is for DML:
it returns `sqlite3_changes`, limited to C int range. DDL retains the preceding
DML count in SQLite; use `execute` for DDL, PRAGMA and transaction statements.
`last_id` preserves signed 64-bit rowids. `busy_timeout` accepts 0 to 2147483647 ms.

`with_tx(db, Deferred | Immediate, body)` rejects nesting. It commits `Ok` and
rolls back `Err`, panic and failed commits. `in_transaction` reads SQLite's real
autocommit flag, including automatic rollbacks. Cleanup errors append to a
primary error's message and preserve its kind. During panic, cleanup failures are reported to stderr and the original panic
propagates (a fault writing the diagnostic is contained). There are no automatic savepoints.

`load_extension(db, path, entry)` loads an explicitly trusted library using only
`SQLITE_DBCONFIG_ENABLE_LOAD_EXTENSION` and the C API, then disables C loading.
The SQL function stays disabled before, during and after loading. The caller
provides libsimple as a deployment dependency; no extension is bundled. Tests
pin libsimple v0.7.1 and its archive SHA256 independently of production.

Recoverable errors use `ForeignError.kind`: `sqlite.no_library`, `no_symbol`,
`version`, `invalid_handle`, `embedded_nul`, `range`, `statement_state`,
`empty_sql`, `multiple_statements`, `parameter_count`, `column_count`,
`invalid_utf8`, `busy`, `locked`, `readonly`, `cant_open`, `constraint`,
`no_memory`, `extension`, `nested_transaction`, `type_mismatch`, `no_rows`,
`too_many_rows`, and generic `error`, all with the `sqlite.` prefix. SQLite
messages are copied before cleanup.

## Typed Row Decoding and Parameter Binding (`sqlite/codec`)

Use `sqlite/codec` for zero-macro, type-safe mapping between SQLite rows and
`derive Product` records. `FromSql` and `ToSql` cover `Int`, `Float`, `Bool`
(stored as `0`/`1` integers), `String`, `Bytes` (stored losslessly as canonical
lowercase hex text), and `Option[T]` (mapping SQL `NULL` to `None`).
`FromRowList` and `ToParamsList` recurse over prelude `HNil`/`HCons`, while
`RowDecode[R]: Product[R]`, `RowEncode[R]: Product[R]`, and
`RowCodec[R]: RowDecode[R] + RowEncode[R]` compose via static supertrait
entailment.

```dawn
use sqlite/sqlite
use sqlite/codec

type User = { id: Int, name: String, active: Bool, bio: Option[String] } derive Product

impl codec.RowDecode[User] {
  fn row_cols(p: codec.Proxy[User]) -> List[sqlite.Col] =
    codec.product_cols(p, r => to_product(r))
  fn row_sample(p: codec.Proxy[User]) -> User =
    codec.product_sample(p, r => to_product(r), repr => from_product(repr))
  fn decode_row_values(values: List[sqlite.Value]) -> Result[User, ForeignError] =
    codec.decode_product_row(values, r => to_product(r), repr => from_product(repr))
}
impl codec.RowEncode[User] {
  fn encode_row_values(row: User) -> List[sqlite.Value] =
    codec.to_params_list(to_product(row))
}
impl codec.RowCodec[User] { }
```

With those impls in place, call `codec.bind_record(user)` to build bind
parameters and `codec.query_as`, `codec.query_one_as`, `codec.query_opt_as`, or
`codec.decode_row` to decode rows with compiler-derived field names attached to
`sqlite.column_count` and `sqlite.type_mismatch` diagnostics.


Run `scripts/sqlite-contract/run.sh --native` for engine, ownership, transaction
and FTS checks, and `--backends` for all JVM/WASI refusals and downstream package
consumers. Test assets and SHA256 digests live in `fixtures.lock.json`; missing
assets fail the run. Sanitizer engines are cached by source digest, compiler
identity, target, macros and sanitizer options; a cold cache builds them once.
