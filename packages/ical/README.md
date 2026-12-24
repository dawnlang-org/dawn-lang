# ical

Pure-Dawn, zero-dependency RFC 5545 iCalendar (`.ics`) parser, serializer, and
`RRULE` recurrence expansion engine.

## Highlights

- **RFC 5545 Content Line Codec**:
  - Spec-compliant unfolding (`CRLF`/`LF` + single space or tab) and 75-octet
    UTF-8-boundary-safe line folding (`\r\n `).
  - Full property parameter parsing (quoted values, multi-value parameters) and
    section 3.3.11 text escaping (`\\`, `\n`/`\N`, `\,`, `\;`).
- **Validated Calendar Dates and Times**:
  - `IcalDate` (`YYYYMMDD`) and `IcalDateTime` (`YYYYMMDDTHHMMSS[Z]` with
    optional `TZID`), strict Gregorian leap-year validation (accepts
    `2024-02-29`, rejects `2025-02-29`), and Howard Hinnant civil-day math.
- **Structured Components**:
  - `Calendar`, `VEvent`, `VTodo`, `VAlarm`, `Prop`, and `Param` with
    roundtrip-preserving `parse_calendar` / `format_calendar` and fail-closed
    nesting checks.
- **RFC 5545 `RRULE` Engine**:
  - `parse_rrule`, `format_rrule`, `expand_rrule`, and
    `expand_event_occurrences` (merges `RDATE`, excludes `EXDATE`, sorted and
    deduplicated, bounded by `max_results`).
  - Supports `DAILY`, `WEEKLY` (with `WKST`), `MONTHLY` (`BYMONTHDAY`
    including `-1`, `BYDAY` with ordinals like `2MO`/`-1FR`, `BYSETPOS`), and
    `YEARLY` (`BYMONTH`, `BYDAY`, leap-day skipping).

## Quick Example

```dawn
use ical/ical

fn next_thanksgivings() -> Result[Int, ical.IcalError] = {
  let rule = match ical.parse_rrule("FREQ=YEARLY;BYMONTH=11;BYDAY=4TH") {
    Err(e) -> { return Err(e) }
    Ok(r) -> r
  }
  let start = ical.make_utc_datetime(2024, 11, 28, 12, 0, 0)
  let r_start = ical.make_utc_datetime(2024, 1, 1, 0, 0, 0)
  let r_end = ical.make_utc_datetime(2027, 12, 31, 23, 59, 59)
  match ical.expand_rrule(rule, start, r_start, r_end, 10) {
    Err(e) -> Err(e)
    Ok(occs) -> Ok(len(occs))
  }
}
```
