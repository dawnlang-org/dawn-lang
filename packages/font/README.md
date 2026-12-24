# font

Pure-Dawn, zero-C TrueType and OpenType (SFNT `.ttf` / `.otf`) font parser,
Unicode character-to-glyph mapper, horizontal text measurement engine, and
TrueType glyph outline extractor.

## Features

- **SFNT directory and checksum verification**: `parse_font` validates TrueType
  (`0x00010000` / `true`) and OpenType CFF (`OTTO`) offset tables, enforces
  strict bounds on every table record, and exposes `table_tags`, `has_table`,
  `table_bytes`, and `sfnt_checksum`.
- **Global metrics and metadata**: parses `head` (validating magic `0x5F0F3CF5`,
  `units_per_em` in `16..16384`, and `index_to_loc_format`), `hhea`, `maxp`,
  and `name` (Platform 3/0 UTF-16BE with surrogate pairs and Platform 1
  MacRoman fallback for `family`, `subfamily`, `full_name`, `version`, and
  `postscript_name`).
- **Unicode `cmap` and typography metrics**: `glyph_index` supports `cmap`
  Format 12 (full 32-bit Unicode via binary search) and Format 4 (16-bit BMP
  segments with `idRangeOffset` lookup); `glyph_metrics` reads `hmtx` including
  trailing monospaced-advance `lsb` entries; `kerning` binary-searches `kern`
  Format 0 tables; `measure_text_units` and `measure_text_px` compute full
  kerning-adjusted text widths.
- **TrueType outline extraction (`loca` + `glyf`)**: `glyph_outline` decodes
  empty glyphs (`Ok(None)`), simple contours (`REPEAT_FLAG` and short/long
  delta coordinates), and composite glyphs with F2Dot14 transforms, offsets,
  and recursion-depth cycle protection.

## Quick Example

```dawn
use font/font

pub fn main() -> Unit !io = {
  let sample = font.minimal_test_ttf()
  match font.parse_font(sample) {
    Err(e) -> println(font.format_error(e))
    Ok(face) -> {
      let m = font.font_metrics(face)
      let n = font.font_names(face)
      let w = font.measure_text_units(face, "AV")
      println("family=" ++ n.family ++ " upem=${m.units_per_em} width=${w}")
    }
  }
}
```
