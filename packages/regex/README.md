# regex

Pure-Dawn, zero-C linear-time regular expression engine built on the Russ Cox /
RE2 Thompson NFA and PikeVM architecture, guaranteeing `O(n * m)` worst-case
matching time and immunity to catastrophic backtracking (ReDoS) by construction.

Why this package exists. Backtracking regex engines can take exponential time on
adversarial patterns such as `(a?){28}a{28}` or `(a+)+b`, turning untrusted
input into a denial-of-service vector. Built in 100% pure Dawn using scoped
`std/mem` buffers (`I64Buf@s`) for O(1) generation-timestamp deduplication and
zero-recursion epsilon closures, `packages/regex` behaves identically across
Native, JVM, and WASI targets with zero external dependencies.

## Supported Syntax (RE2 Subset)

- Literals, `.` (with `(?s)` dot-matches-newline), `(?i)` ASCII case-insensitive,
  and `(?m)` multi-line `^`/`$` inline flags (`(?ims)` and scoped `(?i:...)`).
- Character classes `[a-z0-9_-]`, negated classes `[^...]`, shorthands
  `\d`/`\D`/`\w`/`\W`/`\s`/`\S`, and escapes (`\n`, `\r`, `\t`, `\\`, `\.`, ...).
- Anchors `^`, `$`, `\A`, `\z`, and word boundaries `\b`, `\B`.
- Alternation `|`, capturing groups `(...)`, and non-capturing groups `(?:...)`.
- Greedy and non-greedy quantifiers `*`, `+`, `?`, `*?`, `+?`, `??`, `{m}`,
  `{m,}`, `{m,n}`, `{m,n}?`.
- Fail-closed compilation limits (`RegexLimits`): rejects oversized repetition
  expansions (such as `a{100000}`), excessive instruction counts, unclosed
  groups/classes, reversed ranges (`[z-a]`), dangling escapes, and unsupported
  backreferences/lookarounds with exact byte-offset `RegexError`.

## Example

```dawn
use regex/regex.{
  RegexError,
  compile,
  is_match,
  find,
  captures,
  group,
  replace_all,
  split,
}

pub fn demo() -> Result[String, RegexError] = {
  let re = compile("(?i)([a-z]+)=([0-9]+)")?
  let ok = is_match(re, "PORT=8080")
  let rendered = replace_all(re, "host=1 port=8080", "$1:$2")
  let parts = split(compile(",\\s*")?, "a, b,  c")
  match captures(re, "Port=8080") {
    Some(c) -> Ok("${ok} ${rendered} ${group(c, 1).unwrap_or("")} ${len(parts)}")
    None -> Ok("${ok} ${rendered}")
  }
}
```

## Non-Goals

Backreferences (`\1`) and arbitrary lookarounds (`(?=...)`, `(?<=...)`) are
intentionally excluded because they break the `O(n * m)` worst-case time
guarantee. Patterns containing them fail closed at `compile` time.
