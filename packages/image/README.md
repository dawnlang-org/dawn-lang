# image

Pure-Dawn, zero-C 2D RGBA8 raster image package supporting lossless PNG, QOI, PPM, and BMP codecs, geometric transforms, bilinear scaling, Porter-Duff alpha compositing, and basic drawing primitives.

## Overview

`image/image` works identically across Native, JVM, and WASI targets with fail-closed decode limits (`default_limits` caps decoded images at `16,777,216` pixels to prevent OOM decompression bombs):

- **Canvas & Limits**: `Pixel`, `Image`, `ImageLimits`, `default_limits`, `ImageError`, `img_new`, `img_from_rgba`, `img_width`, `img_height`, `img_get_pixel`, `img_set_pixel`.
- **Lossless Codecs**:
  - **QOI**: full official Quite OK Image encoder/decoder (`encode_qoi`, `decode_qoi`, `decode_qoi_with`).
  - **PNG (RFC 2083)**: encoder/decoder reusing `inflate/crc32` and `inflate/deflate` (`encode_png`, `decode_png`, `decode_png_with`), supporting 8-bit Grayscale, Grayscale+Alpha, RGB, RGBA, all 5 scanline filters (`None`, `Sub`, `Up`, `Average`, `Paeth`), and strict chunk CRC-32 + Adler-32 checks.
  - **PPM (`P6`) & BMP (24/32-bit `BI_RGB`)**: `encode_ppm`, `decode_ppm`, `encode_bmp`, `decode_bmp`.
- **Transforms, Compositing & Drawing**: `crop`, `flip_horizontal`, `flip_vertical`, `rotate90_cw`, `to_grayscale`, `resize_nearest`, `resize_bilinear`, `blit_over` (Porter-Duff source-over), `draw_rect`, and `draw_line` (Bresenham).

## Example

```dawn
use image/image

let img = image.img_new(16, 16, Pixel { r = 20, g = 40, b = 80, a = 255 }).expect("canvas")
let png_bytes = image.encode_png(img)
let decoded = image.decode_png(png_bytes).expect("png")
```
