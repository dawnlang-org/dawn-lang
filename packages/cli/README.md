# cli

Zero-macro declarative CLI flag parser, automatic `--help` documentation
generator, and `FnProduct`-powered arbitrary-arity command and subcommand
dispatcher in 100% pure Dawn.

Why this package exists. Hand-written `argv` loops duplicate flag names across
parsing, validation, help text, and handler unpacking. Built purely on Dawn's
`derive Product`, `Product.type_field_names`, `TypeProxy[T]`, associated-type
bounds (`R.Repr: CliFields`), associated-type equality (`F.Args = R.Repr`,
`F.Ret = U`), and associated-effect upper bounds (`F.FnCall <= !e`), this
package turns any plain `derive Product` record into a strict, fail-closed CLI
interface with zero macros, zero C FFI, and identical behavior on Native, JVM,
and WASI.

## Flag Mapping Rules

Every `lower_snake_case` record field maps automatically to `--kebab-case`
(and also accepts `--snake_case`):

- `Bool`: `--flag` (`true`), `--no-flag` (`false`), `--flag=true|false`;
  defaults to `false` when omitted.
- `Option[T]` (`T: CliValue`): defaults to `None`; parses to `Some(v)` when
  supplied (`Option[Bool]` also supports `--flag` and `--no-flag`).
- `List[T]` (`T: CliValue`): repeatable (`--tag a --tag b`), defaults to `[]`.
- Scalar `T: CliValue` (`String`, `Int`, `Float`, or custom enum/newtype):
  required (`MissingRequired` when omitted, `DuplicateFlag` when repeated).
- Supports `--flag value`, `--flag=value`, `--` end-of-options separator,
  `-h`/`--help` (`HelpRequested`), and Levenshtein `"did you mean --...?"`
  suggestions on unknown flags and unknown subcommands.

## Example

```dawn
use cli/cli.{
  CliError,
  app,
  command,
  with_command,
  dispatch,
}

type ServeFlags = {
  host: String,
  port: Int,
  tls: Bool,
  workers: Option[Int],
  tag: List[String],
} derive Product

fn run_serve(
  host: String,
  port: Int,
  tls: Bool,
  workers: Option[Int],
  tag: List[String],
) -> String =
  "${host}:${port} tls=${tls} tags=${len(tag)}"

pub fn run_cli(argv: List[String]) -> Result[String, CliError] !io = {
  let serve_spec: TypeProxy[ServeFlags] = TypeProxy
  let root =
    with_command(
      app("mytool", "Example CLI built with zero-macro FnProduct dispatch"),
      command(serve_spec, "serve", "Start HTTP server", run_serve),
    )
  dispatch(root, argv)
}
```

## Non-Goals

This package does not bind short single-letter option clusters (`-abc`), read
environment variables implicitly, or couple to `std/io.args` so all parsing
and subcommand dispatch remain deterministic and directly unit-testable.
