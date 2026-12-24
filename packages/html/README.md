# html

Pure-Dawn, zero-dependency tolerant HTML5 DOM parser, CSS selector engine, whitelist XSS sanitizer, and text/link extractor across Native, JVM, and WASI.

## Overview

`html/html` parses real-world web HTML safely with bounded depth/node/byte limits (`default_limits`):

- **Tolerant HTML5 DOM Parser**: `parse_html` / `parse_html_with` handling `<!DOCTYPE>`, comments, HTML5 void elements (`br`, `img`, `meta`, `input`, ...), raw-text `<script>`/`<style>`, quoted/unquoted/boolean attributes, auto-closed missing end tags, and named + decimal/hex HTML entities.
- **CSS Selector Query Engine**: `select` / `select_first` supporting tag, `*`, `#id`, `.class`, `[attr]`, `[attr=v]`, `[attr^=v]`, `[attr$=v]`, `[attr*=v]`, `[attr~=v]`, compound selectors, descendant (`A B`), direct child (`A > B`), and comma groups (`A, B`), fail-closed on malformed selectors.
- **Whitelist XSS Sanitizer & Extractors**: `sanitize_html` / `sanitize_html_with` (strips `<script>`/`<style>`/`<iframe>`/`<object>`/`<svg>`, all `on*` handlers, and `javascript:`/`vbscript:`/`data:` URLs including entity/whitespace obfuscation), `extract_text`, `extract_links`, and safe `emit_html`.

## Example

```dawn
use html/html

let doc = html.parse_html("<div id='app'><a href='https://dawnlang.org'>Dawn</a></div>").expect("html")
let links = html.extract_links(doc)
let safe = html.sanitize_html("<p>Hi</p><script>alert(1)</script>")
```
