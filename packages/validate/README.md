# validate

Pure-Dawn, zero-C composable data validation, normalization, safe coercion,
and full-path RFC 6901 JSON Pointer error accumulation (`validate/validate`).

## Why `packages/validate`

While JSON Schema targets declarative wire-level interoperability, application
APIs, forms, and CLI boundaries typically need **combinator-style validation
paired with deterministic normalization** in one pass:

- **Full-path error accumulation**: collects every missing field, type error,
  range violation, format failure, duplicate array item, and unknown key in a
  single pass, reporting RFC 6901 JSON Pointer paths (such as `""`, `/name`,
  `/users/1/email`, `/a~1b`) and stable machine-readable error codes ready for
  HTTP 422 responses via `issues_to_json` or human logs via `format_issues`.
- **Safe normalization and coercion**: trim and lowercase strings before rule
  evaluation, apply `default_field` defaults, strip unexpected keys with
  `StripKeys` to prevent mass-assignment injection, and coerce strict base-10
  integers (`v_int_coerce`), finite floats (`v_float_coerce`), and booleans
  (`v_bool_coerce`) without silent truncation or signed overflow.
- **Rich combinators**: built-in string formats (`FmtEmail`, `FmtUuid`,
  `FmtIpv4`, `FmtIsoDate`, `FmtHttpUrl`, `FmtSlug`), arrays with structural
  uniqueness (`arr_unique`), objects with `StrictKeys`/`StripKeys`/`PassthroughKeys`,
  records (`v_record`), nullable values, untagged unions (`v_union`),
  discriminated unions (`v_discriminated_union`), cross-field predicates
  (`v_refine`), and bounded nesting/issue limits (`ValidateLimits`).

## Quick Example

```dawn
use std/io
use json/render
use validate/validate

pub fn main() -> Unit !io = {
  let email_schema = validate.str_format(
    validate.str_lowercase(validate.str_trim(validate.v_string())),
    validate.FmtEmail,
  )
  let user_schema = validate.v_object(
    [
      validate.req_field("email", email_schema),
      validate.default_field("role", validate.v_string(), validate.j_str("member")),
    ],
    validate.StripKeys,
  )
  let raw = "{\"email\":\"  Alice@Example.COM \",\"is_admin\":true}"
  match validate.validate_text(user_schema, raw) {
    validate.Valid(clean) -> io.println("ok:" ++ render.render(clean))
    validate.Invalid(issues) -> panic(validate.format_issues(issues))
  }
}
```
