# packages/markdown

Pure-Dawn CommonMark core and GitHub Flavored Markdown (GFM) parser, AST,
table-of-contents extractor, YAML/TOML frontmatter splitter, plain-text
extractor, and XSS-safe HTML renderer. Zero external dependencies, zero C FFI,
and identical behavior across Native, JVM, and WASI backends.

## Features

- **Structured AST (`Doc`, `Block`, `Inline`, `ListItem`, `TableAlign`)**:
  - Blocks: ATX headings (`#..######`, with optional closing `#`), Setext headings (`===`/`---`), backtick and tilde fenced code blocks (supporting nested shorter fences and info strings), indented code blocks, nested block quotes, tight/loose bullet and ordered lists with nested indentation and GFM task lists (`- [ ]` / `- [x]`), GFM aligned pipe tables (with `\|` escapes and column normalization), and thematic breaks.
  - Inlines: multi-backtick code spans with outer space stripping, emphasis (`*`/`_`), strong (`**`/`__`), combined `***`, GFM strikethrough (`~~...~~`), inline links and images with optional titles, reference links (`[text][ref]` / `[ref]` with `[ref]: url "title"` definitions), ASCII punctuation backslash escapes, autolinks (`<https://...>` / `<mailto:...>`), and hard/soft line breaks.
  - Pathological input immunity: depth-capped at 64 nested levels with linear-time pre-scanned delimiter matching immune to `[[[[...` and `****...` backtracking blowups.
- **XSS-safe HTML rendering (`render_html`, `render_html_with`, `markdown_to_html`, `markdown_to_html_with`)**:
  - Default `RenderOptions` sets `allow_raw_html = false`, `sanitize_urls = true`, `add_heading_ids = true`, `hard_breaks = false`.
  - Strictly escapes all HTML text and attribute values and neutralizes unsafe URL protocols (such as case/whitespace-obfuscated `javascript:`, `vbscript:`, and `data:text/html` / `data:image/svg+xml`) via scheme allowlisting.
- **Document utilities**:
  - `extract_toc(doc)` generates deduplicated GitHub-style heading slugs (`intro`, `intro-1`, `intro-2`).
  - `plain_text(doc)` extracts searchable plain text from the parsed AST.
  - `split_frontmatter(input)` losslessly splits leading `---` (YAML) or `+++` (TOML) frontmatter blocks from document bodies.

## Quick Example

```dawn
use markdown.{extract_toc, markdown_to_html, parse, split_frontmatter}

pub fn render_post(src: String) -> (Option[(String, String)], String, Int) = {
  let (fm, body) = split_frontmatter(src)
  let doc = parse(body)
  let toc = extract_toc(doc)
  (fm, markdown_to_html(body), len(toc))
}
```
