# packages/time

Pure-Dawn date, time, duration, timezone offset, RFC 3339 / ISO 8601, RFC 9110
HTTP-Date, and 5-field Cron expression package (`time/time`). Zero external
dependencies, zero C FFI, and identical deterministic behavior across Native,
JVM, and WASI backends.

## Features

- **O(1) Gregorian calendar and timestamp primitives (Howard Hinnant algorithms)**:
  - `Date`, `Time`, `Offset` (`UTC` and `[-18:00, +18:00]`), `DateTime`, `Instant` (normalized `0 <= nanos < 1_000_000_000`), `Duration`, `Weekday`, and structured `TimeError`.
  - `is_leap_year`, `days_in_month`, `days_from_civil`, `civil_from_days` handling proleptic Gregorian BCE/CE years, century leap rules (`1900`/`2000`/`2100`/`2400`), and negative pre-1970 Unix timestamps without loops or overflow.
  - `weekday`, `day_of_year`, `iso_week`, `date_add_days`, `date_diff_days`, `to_instant`, `from_instant`, `instant_add`, `instant_sub`, `instant_diff`, and `compare_instant`.
- **Exact integer `Duration` arithmetic, parsing, and formatting**:
  - `from_nanos`, `from_millis`, `from_secs`, `from_mins`, `from_hours`, `duration_add`, `duration_sub`, `duration_neg`, `duration_is_zero`, `duration_is_negative`, and `compare_duration`.
  - `format_duration` (such as `"1h30m5.25s"`, `"-500ms"`, `"0s"`) and fail-closed `parse_duration` supporting composite `ns`/`us`/`ms`/`s`/`m`/`h` units, decimal fractions, and signed 64-bit overflow detection.
- **RFC 3339 / ISO 8601 and RFC 9110 HTTP-Date codecs**:
  - `parse_rfc3339`, `format_rfc3339`, and `format_rfc3339_utc` supporting `T`/`t`/` ` separators, `Z`/`z`/`+HH:MM`/`-HH:MM` offsets, 1..9-digit fractional seconds with exact zero-rounding nanosecond truncation, and strict calendar validation.
  - `format_http_date` (RFC 9110 IMF-fixdate) and `parse_http_date` accepting IMF-fixdate, obsolete RFC 850, and ANSI C `asctime()` formats while rejecting mismatched weekday names and invalid dates.
- **Standard 5-field Cron parser and jump-forward next-run evaluator**:
  - `CronExpr`, `parse_cron` (`*`, `*/step`, `a-b`, `a-b/step`, comma lists, `JAN..DEC`, `SUN..SAT`, `0`/`7` Sunday, and `@yearly`/`@annually`/`@monthly`/`@weekly`/`@daily`/`@midnight`/`@hourly` macros).
  - `cron_matches` and `cron_next_after` implementing standard Vixie Cron `dom`/`dow` union semantics, deterministic leap-year jumping (such as `2096-02-29` -> `2104-02-29`), and bounded horizon fail-closed errors for impossible schedules such as `0 0 31 2 *`.

## Quick Example

```dawn
use time/time.{
  UTC,
  cron_next_after,
  format_duration,
  format_http_date,
  format_rfc3339_utc,
  instant_add,
  parse_cron,
  parse_duration,
  parse_rfc3339,
  to_instant,
}

pub fn next_expiry(ts: String) -> Result[String, time/time.TimeError] = {
  let dt = parse_rfc3339(ts)?
  let inst = to_instant(dt)?
  let ttl = parse_duration("1h30m5.25s")?
  let exp = instant_add(inst, ttl)?
  format_http_date(exp)
}
```
