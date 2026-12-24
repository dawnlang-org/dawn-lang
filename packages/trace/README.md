# trace

Pure-Dawn W3C Trace Context Level 1 codec, deterministic distributed Span/Trace
tree builder, critical-path analyzer, OpenTelemetry OTLP/JSON exporter, and
ASCII timeline waterfall renderer. Runs identically on both the Native and JVM
backends with zero C FFI and only `packages/json` as a dependency.

## Capabilities

- **W3C Trace Context (`traceparent` & `tracestate`)**:
  - `parse_traceparent`, `format_traceparent`, `validate_trace_id`,
    `validate_span_id`: strict lowercase hex validation, zero-ID rejection,
    version `00` exact 55-byte enforcement, forward-compatible `01..fe`
    extension parsing, and strict `ff` rejection.
  - `parse_tracestate`, `format_tracestate`, `tracestate_get`,
    `tracestate_set`, `tracestate_delete`: simple and `tenant@system` key
    validation, printable-ASCII value rules, move-to-front updates, and
    32-entry W3C eviction cap.
- **Deterministic Tracing & Propagation**:
  - `tracer_new`, `start_root_span`, `start_child_span`, `span_set_attr`,
    `span_add_event`, `span_add_link`, `span_set_status`, `end_span`,
    `span_context`, `extract_context`, `inject_context` (case-insensitive HTTP
    header propagation).
  - Tree analysis: `span_duration_ns`, `span_children`,
    `trace_total_duration_ns`, `trace_critical_path`.
- **OTLP/JSON & Terminal Waterfall**:
  - `export_otlp_json`: emits spec-compliant OpenTelemetry
    `ExportTraceServiceRequest` JSON (`resourceSpans -> scopeSpans -> spans`)
    via `json/value` + `json/render`.
  - `render_waterfall`: pure-ASCII indented span tree with proportional Gantt
    bars, durations, and error markers.

## Example

```dawn
use trace/trace

let t0 = trace.tracer_new("api-gateway", 42)
let (t1, s0) = trace.start_root_span(t0, "GET /items", trace.Server, 1000000)
let done = match trace.end_span(s0, 4500000) {
  Ok(s) -> s
  Err(e) -> panic("${e}")
}
let _otlp = trace.export_otlp_json("api-gateway", [], [done])
```
