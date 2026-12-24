# qrcode

Pure-Dawn, zero-dependency ISO/IEC 18004 QR Code encoder covering Versions 1 through 40, all four error-correction levels (L/M/Q/H), optimal 8-mask selection, and vector SVG / compact Unicode terminal rendering.

## Overview

`qrcode/qrcode` implements the complete ISO/IEC 18004 specification with zero C FFI across Native, JVM, and WASI targets:

- **Automatic Mode & Version Selection**: selects Numeric, Alphanumeric, or UTF-8 Byte mode and the smallest Version `1..40` that fits the payload (or respects `min_version` via `encode_text_with_version`).
- **GF(2^8) Reed-Solomon & Interleaving**: primitive polynomial `0x11D`, full multi-block short/long data and ECC interleaving for all 40 versions and all 4 error-correction levels (`EcLow`, `EcMedium`, `EcQuartile`, `EcHigh`).
- **Function Patterns, BCH Format/Version & 8-Mask Penalty**: finder patterns, timing patterns, alignment patterns (`v >= 2`), dark module, BCH(15,5) format bits (`0x5412` mask), BCH(18,6) version bits (`v >= 7`), and all 4 ISO/IEC 18004 penalty rules over masks `0..7`.
- **Renderers**: single-path `<svg>` (`render_svg`), pure ASCII (`render_ascii`), and half-height Unicode half-block terminal output (`render_unicode_compact`), all fail-closed on negative quiet zones.

## Example

```dawn
use qrcode/qrcode

let qr = qrcode.encode_text("otpauth://totp/Dawn:alice?secret=JBSWY3DPEHPK3PXP", EcMedium).expect("qr")
let svg = qrcode.render_svg(qr, quiet_zone = 4, module_px = 4).expect("svg")
```
