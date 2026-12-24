# css

Pure-Dawn, zero-dependency CSS3 stylesheet and inline-style parser, W3C Selectors Level 3/4 specificity `(a, b, c)` calculator, cascade and custom-property (`--*` / `var()`) evaluator, canonical formatter, minifier, and inline-style sanitizer.

## Overview

`css/css` operates with zero external dependencies and zero C FFI, producing identical results across Native, ASan/UBSan, and JVM targets:

- **Stylesheet & Inline-Style Parsing**: `CssLimits` (`max_depth`, `max_rules`, `max_tokens`), `default_limits`, `CssError` (1-based `line:col`), `Declaration`, `CssRule` (`StyleRule`, `AtRule` supporting `@media`, `@supports`, `@keyframes`, `@import`, `@font-face`, `@layer`), `Stylesheet`, `parse_stylesheet`, and `parse_inline_style`. Handles quoted strings containing `;`/`}`, nested parentheses, `/* ... */` comments, and `!important`.
- **Selectors & W3C Specificity `(a, b, c)`**: `Specificity`, `compare_specificity`, `parse_selector_list`, and `selector_specificity`. Counts `#id` in `ids`, `.class` / `[attr]` / `:pseudo-class` in `classes`, element types and `::pseudo-elements` in `types`, `*` and combinators as `(0, 0, 0)`, `:where(...)` as `(0, 0, 0)`, and `:is(...)` / `:not(...)` as the maximum specificity across their selector-list arguments.
- **Cascade & Custom Properties**: `MatchedRule`, `compute_cascade` (resolving `!important` > `Specificity` > `source_order`), and `resolve_custom_properties` (supporting nested `var(--name, fallback)` and cycle detection against `--a -> --b -> --a`).
- **Formatting, Minification & Sanitization**: `print_stylesheet` (canonical 2-space indentation), `minify_stylesheet` (stripping comments and trailing semicolons while preserving required spaces inside `calc(...)`), and `sanitize_inline_style(src, allowed_properties)` (blocking `expression(...)`, `javascript:`, `vbscript:`, and `url(...)` injections).

## Quick Example

```dawn
use css/css

let sheet = css.parse_stylesheet("#nav .item > a:hover::after { color: #1a2b3c !important; width: calc(100% - 16px); }")
let spec = css.selector_specificity("#nav .item > a:hover::after")
```
