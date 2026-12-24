# packages/log

Pure-Dawn zero-dependency observability foundation combining a structured
logging engine (Logfmt and RFC 8259 JSON Lines) with a Prometheus / OpenMetrics
v0.0.4 metrics registry (Counter, Gauge, Histogram, and deterministic
`/metrics` text exposition). Zero external dependencies, zero C FFI, and
identical behavior across Native, JVM, and WASI backends.

## Features

- **Structured logging (`Logfmt` and `JSON Lines`)**:
  - Levels: `Trace`, `Debug`, `Info`, `Warn`, `Error`, `level_name`,
    `parse_level`, `level_enabled`.
  - Typed fields: `FieldVal` (`FStr`, `FInt`, `FFloat`, `FBool`, `FNull`),
    `f_str`, `f_int`, `f_float`, `f_bool`, `f_null`, and child context
    inheritance/override via `with_fields`.
  - Automatic case-insensitive sensitive field redaction
    (`default_redacted_keys` + `with_redacted_keys` -> `"[REDACTED]"`).
  - Log-injection protection: control characters and newlines in keys and
    values are escaped so every emitted record stays strictly single-line;
    non-finite floats serialize safely (`null` in RFC 8259 JSON Lines).
  - Pure functional `LogBuffer` collector (`new_log_buffer`, `log_to_buffer`)
    and `!io` stderr emitter (`emit_stderr`).
- **Prometheus / OpenMetrics v0.0.4 metrics**:
  - Fail-closed validation of metric names (`[a-zA-Z_:][a-zA-Z0-9_:]*`), label
    names (`[a-zA-Z_][a-zA-Z0-9_]*`, rejecting `__*` and histogram `le`),
    duplicate/cross-type registrations, negative or non-finite Counter deltas,
    `NaN` Gauge values, and non-increasing or non-finite Histogram buckets.
  - `Counter` (`register_counter`, `counter_inc`, `counter_add`), `Gauge`
    (`register_gauge`, `gauge_set`, `gauge_inc`, `gauge_dec`, `gauge_add`),
    `Histogram` (`register_histogram`, `default_latency_buckets`,
    `histogram_observe`).
  - `render_prometheus` emits deterministic sorted `# HELP`, `# TYPE`, and
    properly escaped Prometheus text exposition v0.0.4.

## Quick Example

```dawn
use log.{
  default_logger_config, new_logger, with_fields, format_entry, Info,
  f_str, f_int, new_registry, register_counter, counter_inc, render_prometheus,
  CounterSpec, label,
}

pub fn demo() -> Result[String, log.MetricError] = {
  let logger = with_fields(new_logger(default_logger_config()), [f_str("svc", "api")])
  let _line = format_entry(logger, "2026-12-24T00:00:00Z", Info, "ready", [f_int("port", 8080)])
  let r0 = register_counter(
    new_registry(),
    CounterSpec { name = "http_requests_total", help = "Total HTTP requests", label_names = ["method"] },
  )?
  let r1 = counter_inc(r0, "http_requests_total", [label("method", "GET")])?
  Ok(render_prometheus(r1))
}
```
