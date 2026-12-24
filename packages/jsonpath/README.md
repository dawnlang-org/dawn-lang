# jsonpath

Pure-Dawn, zero-C implementation of the IETF RFC 9535 (2024) JSONPath query
specification over `packages/json`, with RFC 9535 Normalized Path output,
standard filter expressions and built-in function extensions, and fail-closed
execution limits.

Why this package exists. Selecting, filtering, and projecting nested JSON
structures is a core requirement for configuration pipelines, API gateways,
policy engines, and agent tooling. `packages/jsonpath` implements the formal
RFC 9535 grammar and semantics in 100% pure Dawn with identical behavior across
Native, JVM, and WASI targets and zero non-standard scripting escapes.

## Supported RFC 9535 Features

- **Segments**: Root identifier `$`, child segments (`.name`, `.*`, `[...]`),
  and descendant segments (`..name`, `..*`, `..[...]`).
- **All 5 Selectors**:
  - Name selectors: single-quoted `'name'` and double-quoted `"name"` with
    RFC 9535 escapes and `\uXXXX` UTF-16 surrogate pair decoding.
  - Wildcard selector: `*`.
  - Index selector: `[0]`, `[-1]` (strictly rejects `-0`, leading zeros such as
    `[01]`, and integers outside `[-(2^53)+1, (2^53)-1]`).
  - Array slice selector: `[start:end:step]` with full RFC 9535 Section 2.3.4.2
    positive/negative step normalization and empty result on `step == 0`.
  - Filter selector: `[?<logical-expr>]` with `||`, `&&`, `!`, `(...)`,
    `==`/`!=`/`<`/`<=`/`>`/`>=`, relative `@` and root `$` queries, literals,
    `Nothing == Nothing` semantics, deep structural equality, and strict
    parse-time singular-query checking on comparison operands.
- **Built-in Function Extensions (RFC 9535 Section 2.4)**: `length(v)`
  (Unicode scalar count for strings, element count for arrays, member count for
  objects), `count(nodes)`, and `value(nodes)`.
- **Normalized Paths (RFC 9535 Section 2.7)**: Every `NodeMatch` returns its
  canonical Normalized Path (e.g. `$['store']['book'][0]['author']`) with
  canonical single-quoted escaping.
- **Fail-Closed Limits**: `QueryLimits` bounds `max_depth`, `max_results`, and
  `max_steps` to prevent `$..*..*` combinatorial blowup.

## Quick Example

```dawn
use json/parser
use jsonpath/jsonpath.{query_paths, query_values}

pub fn cheap_book_authors(doc_text: String) -> Result[String, String] = {
  match parser.parse(doc_text) {
    Err(e) -> Err(e.message)
    Ok(doc) -> {
      let authors = match query_values("$.store.book[?@.price < 10].author", doc) {
        Ok(xs) -> xs
        Err(e) -> return Err(e.message)
      }
      let paths = match query_paths("$.store.book[?@.price < 10].author", doc) {
        Ok(ps) -> ps
        Err(e) -> return Err(e.message)
      }
      Ok("${len(authors)} ${len(paths)}")
    }
  }
}
```

## Non-Goals

Non-standard legacy JSONPath extensions (arbitrary script expressions `(expr)`,
parent operator `^`, property name operator `~`, or regex `=~` operators outside
RFC 9535) are intentionally excluded so queries remain portable, deterministic,
and strictly compliant with RFC 9535.
