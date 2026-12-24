# svg

Pure-Dawn, zero-dependency SVG 1.1 vector graphics canvas and statistical
charting package.

## Features

- **Strict XML 1.0 safety**: every text node and attribute value is escaped for
  `&`, `<`, `>`, `"`, and `'`; forbidden XML control characters, invalid
  attribute names, `NaN`/`Infinity`, and non-positive canvas dimensions fail
  closed with `Err(SvgError)`.
- **Deterministic cross-backend numbers**: canonical float formatting eliminates
  `-0.0` and redundant trailing zeros so Native and JVM backends emit
  byte-identical SVG markup.
- **Typed SVG primitives**: `SvgDoc`, `SvgStyle`, `svg_line`, `svg_rect`,
  `svg_circle`, `svg_ellipse`, `svg_polyline`, `svg_polygon`, `svg_path` with
  typed `PathCmd` (`MoveTo`, `LineTo`, `HLine`, `VLine`, `CubicTo`, `QuadTo`,
  `ArcTo`, `ClosePath`), `svg_text`, `svg_group` (with `transform` and `<title>`
  tooltips), and `render_svg`.
- **Heckbert 1-2-5 axis ticks and Okabe-Ito palette**: `nice_ticks` computes
  clean axis bounds across negative spans, constant data, and multi-decade
  magnitudes; `default_palette` provides an 8-color colorblind-safe palette and
  `color_scale_viridis` provides a continuous heatmap ramp.
- **High-level statistical charts**: `line_chart` (multi-series line and area),
  `bar_chart` (grouped vertical bars with `y = 0` negative baseline),
  `scatter_chart`, `heatmap_chart` (annotated matrix with colorbar legend), and
  `sparkline`.

## Quick Example

```dawn
use svg/svg

pub fn main() -> Unit !io = {
  let cfg = svg.default_chart_config()
  let s = svg.Series {
    name = "Latency",
    points = [
      svg.Point { x = 1.0, y = 12.5 },
      svg.Point { x = 2.0, y = 9.2 },
      svg.Point { x = 3.0, y = 14.0 },
    ],
    color = None,
    fill_area = true,
    show_points = true,
    point_radius = 4.0,
  }
  match svg.line_chart(cfg, [s]) {
    Ok(markup) -> println(markup)
    Err(e) -> println(svg.format_error(e))
  }
}
```
