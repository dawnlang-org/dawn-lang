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

## Typed Row Decoding, Binding, and Closure Mapping (`sqlite/codec`)

Use `sqlite/codec` for zero-macro, type-safe mapping between SQLite rows and
`derive Product` records, tuples, or arbitrary-arity closures. `FromSql` and
`ToSql` cover `Int`, `Float`, `Bool` (stored as `0`/`1` integers), `String`,
`Bytes` (stored losslessly as canonical lowercase hex text), and `Option[T]`
(mapping SQL `NULL` to `None`). Associated-type bounds
(`[R: Product, R.Repr: FromRowList]`, `[R: Product, R.Repr: ToParamsList]`) and
prelude `TypeProxy[T]` / `Product.type_field_names` eliminate manual row codec
`impl` blocks and placeholder values altogether, while `query_map`,
`query_one_map`, and `query_opt_map` (`[F: FnProduct, F.Args: FromRowList]`)
unpack rows directly into closures by parameter type.

```dawn
use sqlite/sqlite
use sqlite/codec

type User = { id: Int, name: String, active: Bool, bio: Option[String] } derive Product

# Zero trait impls needed: bind_record and query_as work on any derive Product record or tuple.
let params = codec.bind_record(user)
let users: Result[List[User], ForeignError] = codec.query_as(
  db, "SELECT id, name, active, bio FROM users ORDER BY id", []
)

# Unpack columns directly into an arbitrary-arity closure:
let summaries = codec.query_map(
  db,
  "SELECT id, name, active FROM users ORDER BY id",
  [],
  (id: Int, name: String, active: Bool) => "${id}: ${name} (${active})"
)
```

`codec.query_as`, `codec.query_one_as`, `codec.query_opt_as`, and
`codec.decode_row` attach compiler-derived field names (or positional indices
for tuples) to `sqlite.column_count` and `sqlite.type_mismatch` diagnostics, and
`codec.query_map` attaches the SQL column labels.


Run `scripts/sqlite-contract/run.sh --native` for engine, ownership, transaction
and FTS checks, and `--backends` for all JVM/WASI refusals and downstream package
consumers. Test assets and SHA256 digests live in `fixtures.lock.json`; missing
assets fail the run. Sanitizer engines are cached by source digest, compiler
identity, target, macros and sanitizer options; a cold cache builds them once.
