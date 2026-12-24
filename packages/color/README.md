# color

Pure-Dawn, zero-dependency color space conversions, perceptually uniform OKLab/OKLCH mixing, WCAG 2.1 accessibility contrast checks, and ANSI terminal quantization.

## Overview

`color/color` provides deterministic, backend-independent color math across Native, JVM, and WASI:

- **Color Types & Hex Codecs**: `Rgba`, `RgbF`, `Hsl`, `Hsv`, `Oklab`, `Oklch`, `ColorError`, fail-closed `rgba_new`, `parse_hex` (`#RGB`, `#RGBA`, `#RRGGBB`, `#RRGGBBAA`, with or without `#`), `format_hex`, and `format_hex_rgba`.
- **Color Space Conversions & Mixing**: IEC 61966-2-1 `srgb_to_linear` / `linear_to_srgb`, `rgb_to_hsl` / `hsl_to_rgb`, `rgb_to_hsv` / `hsv_to_rgb`, Bjorn Ottosson `rgb_to_oklab` / `oklab_to_rgb`, `oklab_to_oklch` / `oklch_to_oklab`, `mix_oklab`, and Porter-Duff `alpha_over`.
- **WCAG 2.1 Contrast & ANSI Terminal Output**: `relative_luminance`, `contrast_ratio`, `meets_wcag_aa`, `meets_wcag_aaa`, `best_text_color`, `ansi_fg_truecolor`, `ansi_bg_truecolor`, and `rgb_to_ansi256`.

## Example

```dawn
use color/color

let fg = color.parse_hex("#111827").expect("valid hex")
let bg = color.parse_hex("#f9fafb").expect("valid hex")
let ok = color.meets_wcag_aaa(fg, bg, large_text = false)
```
