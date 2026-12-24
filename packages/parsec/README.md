# parsec

Pure-Dawn, zero-dependency parser combinator library for building languages,
DSLs, configuration formats, and structured text parsers.

## Highlights

- Immutable UTF-8 byte-offset cursor (`Input`) with backend-identical `Span`
  offsets and on-demand 1-based `(line, col)` computation (`Pos`, `pos_at`,
  `format_error`).
- Explicit separation between backtrackable failure (`Failed`) and committed
  hard errors (`Fatal`, triggered by `cut`), matching Megaparsec and Nom
  `Err::Failure` so deep syntax errors are never swallowed by `alt` or `choice`.
- Automatic furthest-offset error merging and expectation labeling (`label`).
- Mandatory zero-length progress guard in `many`, `many1`, `sep_by`, `sep_by1`,
  `chainl1`, and `chainr1` so nullable inner parsers fail fast instead of
  looping forever.
- Ready-to-use lexical and expression combinators: `ws`, `ws1`, `lexeme`,
  `ident`, signed 64-bit overflow-checked `int_lit`, escape-complete
  `quoted_string`, `lazy` recursive tie-breaking, and `chainl1` / `chainr1`.

## Quick Example

```dawn
use parsec/parsec

fn calc_expr() -> parsec.Parser[Int] = {
  let num = parsec.lexeme(parsec.int_lit())
  let lp = parsec.lexeme(parsec.char('('))
  let rp = parsec.lexeme(parsec.char(')'))
  let atom = parsec.alt(
    num,
    parsec.between(lp, parsec.cut(rp), parsec.lazy(() => calc_expr())),
  )
  let mul_op = parsec.alt(
    parsec.map(parsec.lexeme(parsec.char('*')), _c => (a: Int, b: Int) => a * b),
    parsec.map(parsec.lexeme(parsec.char('/')), _c => (a: Int, b: Int) => a / b),
  )
  let term = parsec.chainl1(atom, mul_op)
  let add_op = parsec.alt(
    parsec.map(parsec.lexeme(parsec.char('+')), _c => (a: Int, b: Int) => a + b),
    parsec.map(parsec.lexeme(parsec.char('-')), _c => (a: Int, b: Int) => a - b),
  )
  parsec.chainl1(term, add_op)
}
```
