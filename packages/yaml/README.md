# packages/yaml

Pure-Dawn YAML 1.2 Core Schema parser, multi-document stream reader,
bomb-resistant anchor/alias/merge-key expander, canonical YAML emitter,
`json/value.Json` bridge, and zero-macro `Product` record codec (`yaml/yaml`).
Zero C FFI and identical deterministic behavior across Native, JVM, and WASI
backends.

## Features

- **YAML 1.2 Core Schema AST & Fail-Closed Parser (`parse_yaml`, `parse_yaml_with`, `parse_yaml_documents`)**:
  - `YamlValue` (`YNull`, `YBool`, `YInt`, `YFloat`, `YString`, `YSeq`, `YMap`), structured `YamlError(line, col, message)`, and configurable `YamlLimits(max_depth, max_nodes, max_alias_expansions, max_bytes)`.
  - Block mappings and sequences (including compact `- key: val` nesting and zero-indent sequence values under mapping keys), multiline flow `{...}` and `[...]` collections, `#` comments, UTF-8 BOM stripping, and `---` / `...` multi-document streams.
  - Strict YAML 1.2 Core Schema resolution: only `true`/`True`/`TRUE` and `false`/`False`/`FALSE` resolve to `YBool` (no YAML 1.1 Norway problem: `NO`, `yes`, `on`, `off` remain `YString`); `null`/`Null`/`NULL`/`~`/empty resolve to `YNull`; decimal, `0x` hex, and `0o` octal integers resolve to `YInt`; decimal floats and `.inf`/`-.inf`/`.nan` resolve to `YFloat`.
  - Single-quoted (`''`) and double-quoted strings (`\0`, `\n`, `\r`, `\t`, `\"`, `\\`, `\/`, `\xXX`, `\uXXXX`, `\UXXXXXXXX` with surrogate validation) plus literal (`|`) and folded (`>`) block scalars with clip, strip (`-`), keep (`+`), and explicit indent indicators (`|2`, `>2`).
  - Anchors (`&a`), aliases (`*a`), and merge keys (`<<: *a`, `<<: [*a, *b]`) guarded by `max_alias_expansions`, `max_nodes`, `max_depth`, and circular-alias detection to stop Billion Laughs bombs immediately.
  - Fail-closed diagnostics for tab indentation, duplicate mapping keys, indentation mismatches, undefined/circular aliases, and invalid escapes.
- **Canonical Emitter, JSON Bridge, and Zero-Macro Product Record Codec**:
  - `emit_yaml` and `emit_yaml_documents` render readable block YAML with safe automatic quoting so `parse_yaml(emit_yaml(v)) == Ok(v)`.
  - `yaml_to_json` (failing closed on `NaN`/`Inf`) and `json_to_yaml`.
  - `decode_yaml_record[R](text, strict = false)` and `encode_yaml_record[R](rec)` reuse `json/codec` (`derive Product` + `TypeProxy[R]`) for zero-impl typed YAML configuration loading.

## Quick Example

```dawn
use json/codec.{JsonRecord}
use yaml/yaml.{decode_yaml_record, encode_yaml_record, parse_yaml}

type Service = {
  image: String,
  ports: List[Int],
  region: String,
} derive Product, Show

pub fn round_trip(src: String) -> Result[String, yaml/yaml.YamlError] = {
  let svc: Service = decode_yaml_record(src, strict = true)?
  Ok(encode_yaml_record(svc))
}
```
