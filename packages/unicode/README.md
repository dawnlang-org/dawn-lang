# packages/unicode

Pure-Dawn Unicode encoding, coordinate conversion, internationalization, and
display-width toolkit. Zero external dependencies, zero C FFI, and bit-identical
behavior across Native, JVM, and WASI backends.

## Features

- **Strict UTF-16 & UTF-32 Codecs**:
  - `encode_utf16_le`, `encode_utf16_be`, `decode_utf16_le`, `decode_utf16_be`, and `decode_utf16_bom` with full surrogate-pair handling (`U+10000..U+10FFFF`) and fail-closed rejection of odd byte lengths, lone high surrogates, lone low surrogates, and reversed surrogate pairs.
  - `encode_utf32_le`, `encode_utf32_be`, `decode_utf32_le`, and `decode_utf32_be` rejecting non-multiple-of-4 lengths, surrogate code points (`0xD800..0xDFFF`), and code points above `0x10FFFF`.
- **LSP UTF-16 Coordinate Conversion**:
  - `utf16_code_unit_len`, `utf8_byte_to_utf16_col`, and `utf16_col_to_utf8_byte` accurately accounting for BMP (1 unit) vs supplementary/emoji (2 units) characters and failing closed on out-of-range offsets, mid-UTF-8 byte offsets, or mid-surrogate-pair UTF-16 columns.
- **RFC 3492 Punycode & IDNA Domain Codec**:
  - `punycode_encode` and `punycode_decode` implementing the exact Bootstring parameters (`BASE=36`, `TMIN=1`, `TMAX=26`, `SKEW=38`, `DAMP=700`, `INITIAL_BIAS=72`, `INITIAL_N=128`) with fail-closed overflow and scalar-value checks.
  - `idna_to_ascii` and `idna_to_unicode` handling per-label `xn--` ACE prefixes, Unicode label separators, DNS label length (`<= 63`) and total domain length (`<= 253`) bounds, and rejecting empty labels or illegal characters.
- **Display Width, Case Folding & Latin Diacritic Folding**:
  - `is_combining_mark`, `char_width`, and `display_width` computing terminal column width (0 for controls and combining marks, 1 for narrow characters, 2 for East Asian Wide/Fullwidth/Hangul/Emoji).
  - `case_fold` (ASCII, Latin-1, German eszett `ss`, Greek final sigma, and full Unicode lowercasing) and `fold_latin_diacritics` (both precomposed NFC and combining NFD forms to plain ASCII for search indexing).

## Quick Example

```dawn
use unicode.{
  display_width, fold_latin_diacritics, idna_to_ascii, idna_to_unicode,
  utf8_byte_to_utf16_col,
}

pub fn demo() -> Result[(String, String, Int, String), unicode.UnicodeError] = {
  let ascii = idna_to_ascii("m\u{00FC}nchen.de")?
  let back = idna_to_unicode(ascii)?
  let col = utf8_byte_to_utf16_col("a\u{1F600}b", 5)?
  let folded = fold_latin_diacritics("Caf\u{00E9} na\u{00EF}ve r\u{00E9}sum\u{00E9}")
  let _ = display_width(back)
  Ok((ascii, back, col, folded))
}
```
