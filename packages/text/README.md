# packages/text

Pure-Dawn, zero-dependency Unicode text algorithms for compilers, language
servers, search indices, CLIs, and code generators. Zero external dependencies,
zero C FFI, and identical behavior across Native, JVM, and WASI backends.

## Features

- **Unicode edit distance and fuzzy matching**:
  - `levenshtein(a, b)` and `damerau_levenshtein(a, b)` (OSA adjacent transposition distance over Unicode scalar code points, handling ASCII, CJK, and emoji).
  - `normalized_similarity(a, b)`, `jaro_similarity(a, b)`, and `jaro_winkler(a, b, prefix_scale = 0.1)`.
  - Optimal DP Sublime/fzf-style subsequence matcher `fuzzy_match(pattern, candidate) -> Option[FuzzyMatch]` rewarding word starts, CamelCase boundaries, consecutive runs, and exact case.
  - `did_you_mean(query, candidates, max_results = 5)` ranked suggestions with similarity thresholding.
- **Linear-time single and multi-pattern substring search**:
  - `kmp_find_all(text, pattern)` in `O(n + m)` with overlapping match support.
  - True `O(n + sum(|p_i|) + z)` `AhoCorasick` automaton (`ac_compile`, `ac_find_all`, `ac_contains_any`, `ac_replace_leftmost_longest`) built with BFS fail links and dictionary suffix links, failing closed on empty pattern sets or empty patterns.
- **Identifier case conversion, slugify, and text layout**:
  - `split_words(s)` handling `camelCase`, `PascalCase`, acronym boundaries (`HTTPSServer -> ["HTTPS", "Server"]`, `xml2Json -> ["xml2", "Json"]`), `snake_case`, `kebab-case`, `SCREAMING_SNAKE`, slashes, and spaces.
  - `to_snake_case`, `to_screaming_snake_case`, `to_camel_case`, `to_pascal_case`, `to_kebab_case`, `to_title_case`, `slugify` (Unicode-preserving), `slugify_ascii`, and `slugify_with`.
  - `word_wrap(text, max_width)` (fail-closed on `max_width <= 0`, preserving paragraph boundaries), `dedent(text)`, and `indent(text, prefix)`.

## Quick Example

```dawn
use text.{ac_compile, ac_find_all, ac_replace_leftmost_longest, did_you_mean, to_snake_case}

pub fn demo() -> Result[String, String] = {
  let _ = to_snake_case("HTTPSServer")
  let _ = did_you_mean("pritn", ["print", "println", "parse", "printf"])
  let ac = ac_compile(["he", "she", "his", "hers"])?
  let _ = ac_find_all(ac, "ushers")
  ac_replace_leftmost_longest(ac, "ushers", ["HE", "SHE", "HIS", "HERS"])
}
```
