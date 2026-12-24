# tui

Pure-Dawn, zero-dependency Sans-I/O terminal UI toolkit featuring a
double-buffered cell grid, zero-flicker minimal ANSI diff renderer,
declarative constraint layout solver, core TUI widgets, and an incremental
VT100/CSI/SS3/SGR-1006 key and mouse input parser. Runs identically on both
the Native and JVM backends with zero C FFI.

## Capabilities

- **Virtual Terminal Buffer & Minimal Diff Renderer**: `Rect`, `Color`
  (`Default`, `Ansi`, `Indexed256`, `Rgb`), `Style`, `Cell`, `Buffer`
  (`buffer_new`, `buffer_set_cell`, `buffer_set_str`, `buffer_fill_rect`,
  `buffer_to_plain_text`), `render_full`, and `render_diff`. Sanitizes control
  bytes (preventing raw ESC/ANSI injection), handles East Asian width-2 CJK
  characters without splitting at right edges, emits empty `""` on identical
  frames, and merges consecutive cursor moves and SGR transitions.
- **Constraint Layout Engine (`layout_split`)**: Horizontal and vertical
  splitting with `Fixed`, `Percent`, `Min`, and weighted `Fill` constraints
  preserving exact area bounds with zero overlap or negative dimensions.
- **Core Widgets**: `draw_block` (`Ascii`, `Single`, `Double`, `Rounded`
  borders), `draw_paragraph` (wide-char-aware wrapping), `draw_gauge`,
  `draw_list` (scrollable selection), and `draw_sparkline` (8-level Unicode
  bars).
- **Incremental Input Parser (`parse_input_event`)**: Parses UTF-8 chars,
  `Ctrl+A..Z`, `Alt+<key>`, CSI arrows/modifiers (`\x1b[1;5C`), SS3/CSI
  `F1..F12`, SGR 1006 mouse clicks/drags/scrolls, and Bracketed Paste with
  streaming `InputIncomplete` support and bounded CSI length guards.

## Quick Example

```dawn
use tui/tui

let area = tui.rect_new(0, 0, 24, 3)
let buf0 = tui.buffer_new(24, 3)
let (buf1, inner) = tui.draw_block(buf0, area, "Status", tui.Ascii, tui.default_style())
let buf2 = tui.draw_gauge(buf1, inner, 0.5, "50%", tui.default_style(), tui.default_style())
let _ansi = tui.render_diff(buf0, buf2)
```
