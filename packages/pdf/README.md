# pdf

Pure-Dawn, zero-dependency ISO 32000-1 / PDF 1.4 document generator and structural validator with Standard 14 Type 1 font metrics, word wrapping, vector graphics, styled multi-column tables, and deduplicated raster Image XObjects.

## Overview

`pdf/pdf` assembles deterministic PDF 1.4 byte streams using pure immutable builders and exact 20-byte `xref` offset tables, with identical output across Native, JVM, and WASI targets and zero C FFI:

- **Document Model & Metadata**: `PageSize` (`A4`, `Letter`, `Legal`, `A5`, `Custom(w, h)`), `landscape`, `page_size_dims`, `PdfMetadata`, `metadata_empty`, `PdfDoc`, `doc_new`, `doc_with_metadata`, `doc_add_page`, `doc_page_count`, `render_pdf`.
- **Pages & Coordinate System**: PDF user-space coordinates measured in points (`1/72` inch) with origin `(0, 0)` at the bottom-left corner of the page (`page_new`, `page_width`, `page_height`).
- **Standard 14 Fonts & Text Layout**: `Font` (`Helvetica`, `HelveticaBold`, `HelveticaOblique`, `TimesRoman`, `TimesBold`, `Courier`, `CourierBold`), `measure_text_width` (Adobe AFM character width tables; strict `0.6 * size` monospace for Courier), `wrap_text`, `draw_text`, and `draw_wrapped_text` (returning the updated page and bottom Y coordinate). Only fonts actually used on a page are declared in that page's `/Resources /Font` dictionary.
- **Vector Graphics & Colors**: `Rgb`, `rgb`, `rgb_checked`, `rgb_u8`, color helpers (`rgb_black`, `rgb_white`, `rgb_gray`, `rgb_red`, `rgb_green`, `rgb_blue`), `draw_line`, `draw_rule`, `draw_rect`, `draw_circle` (4-segment cubic Bezier approximation with `k = 0.5522847498`), `draw_polyline`, `draw_polygon`, and `set_dash`.
- **Table Layout Engine**: `Align` (`AlignLeft`, `AlignCenter`, `AlignRight`), `TableColumn`, `TableStyle`, `table_style_default`, and `draw_table` with automatic cell wrapping, alignment, header background, zebra striping, borders, and returned bottom Y coordinate.
- **Embedded Raster Images**: `PdfImage`, `image_rgb`, `image_gray`, `image_width`, `image_height`, and `draw_image`, emitting 8-bit `DeviceRGB` / `DeviceGray` Image XObjects with document-wide content deduplication.
- **Built-in Structural Validator**: `PdfSummary` and `validate_pdf(bytes)` independently checking the `%PDF-1.x` header, `%%EOF`, `startxref`, 20-byte `xref` entries, exact byte offsets matching every `N 0 obj ... endobj`, `/Size`, `/Root`, `/Info`, and page count.

## Safety & Escaping Boundaries

- All literal PDF strings (metadata and text operators) escape `\`, `(`, `)`, `\r`, `\n`, `\t`, and control bytes; WinAnsi Latin-1 characters (`0xA0..0xFF`) are emitted as 3-digit octal escapes and unsupported Unicode scalars above `0xFF` are safely replaced with `?`, preventing PDF syntax injection.
- Numeric coordinates use a fixed-point decimal formatter (4 fractional digits, trailing zeros stripped) that never emits scientific notation (`1e-5`), `-0`, `NaN`, or `Infinity`.
- Empty documents, non-positive or non-finite page/font/image dimensions, mismatched image buffer lengths, truncated PDFs, and tampered `xref` offsets fail closed with structured `PdfError` variants.

## Example

```dawn
use pdf/pdf

let p = pdf.page_new(pdf.A4)
let p = pdf.draw_text(p, 50.0, 790.0, pdf.HelveticaBold, 18.0, pdf.rgb_black(), "Quarterly Report")
let (p, next_y) = pdf.draw_wrapped_text(
  p, 50.0, 760.0, 495.0, 15.0, pdf.Helvetica, 11.0, pdf.rgb_gray(0.2),
  "Pure-Dawn deterministic PDF 1.4 generation with exact xref byte offsets."
)
let meta = pdf.PdfMetadata {
  title = Some("Report"),
  author = None,
  subject = None,
  creator = None,
  producer = None,
  keywords = None,
}
let doc = pdf.doc_add_page(pdf.doc_with_metadata(pdf.doc_new(), meta), p)
let bytes = pdf.render_pdf(doc)
```
