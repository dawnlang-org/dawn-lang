# i18n

Pure-Dawn, zero-dependency internationalization and localization engine
implementing BCP 47 locale parsing and canonicalization, RFC 4647
`Accept-Language` negotiation, CLDR cardinal and ordinal plural rules,
recursive ICU MessageFormat parsing and rendering, multi-locale message
catalogs with hierarchical fallback, and exact fixed-point number and
currency formatting.

Why this package exists. Internationalization code in servers and CLIs often
either pulls in heavy native ICU/CLDR bindings or falls back to fragile
string concatenation that breaks on Slavic/Arabic plurals, English ordinals,
nested templates, and floating-point currency rounding. `packages/i18n`
delivers deterministic, fail-closed localization in 100% pure Dawn with
identical behavior across Native, JVM, and WASI targets.

## Capabilities

- **BCP 47 Locales and RFC 4647 Negotiation**: Canonical parsing and
  formatting (`en-US`, `zh-Hans-CN`, `zh-Hant-TW`, `sr-Latn-RS`), hierarchical
  fallback chains, `q`-weighted `Accept-Language` parsing (respecting `q=0`
  exclusions), and exact-to-prefix locale negotiation.
- **CLDR Plural Rules**: Cardinal rules covering East Asian (`zh`, `ja`, `ko`,
  `vi`, `th`), Germanic/Romance (`en`, `de`, `es`, `it`, `nl`), French (`fr`),
  East Slavic (`ru`, `uk`), Polish (`pl`), and full 6-category Arabic (`ar`),
  plus English ordinal rules (`1st`/`2nd`/`3rd`/`4th`, `11th`/`12th`/`13th`).
- **ICU MessageFormat**: Pre-compilable `parse_message` / `render_message` and
  one-shot `format_message` supporting `{name}`, `plural` (with `=N` exact
  matches, `offset:N`, and `#` substitution), `selectordinal`, `select`,
  arbitrary nesting up to `max_message_depth()`, ICU apostrophe escaping
  (`''`, `'{'`, `'}'`, `'#'`), and mandatory `other` branch validation.
- **Message Catalog and Fixed-Point Formatting**: Hierarchical `Catalog`
  fallback (`zh-Hans-CN` -> `zh-Hans` -> `zh` -> default locale), grouped
  integer formatting, exact scaled-integer decimal formatting, and ISO 4217
  minor-unit currency formatting without floating-point rounding drift.

## Quick Example

```dawn
use i18n/i18n.{
  ArgInt,
  ArgStr,
  I18nError,
  catalog_add,
  catalog_new,
  catalog_t,
  format_currency,
  negotiate_locale,
}

pub fn i18n_demo() -> Result[String, I18nError] = {
  let loc = negotiate_locale("fr-CA;q=0.8, zh-Hans-CN;q=0.9, en;q=0.5", ["en-US", "zh-Hans", "fr-FR"], "en-US")
  let cat0 = catalog_new("en-US")?
  let cat1 = catalog_add(cat0, "en-US", "cart", "{user}: {count, plural, =0 {empty} one {# item} other {# items}}")?
  let cat2 = catalog_add(cat1, "zh-Hans", "cart", "{user}: {count, plural, =0 {0 items} other {# items}}")?
  let msg = catalog_t(cat2, loc, "cart", [("user", ArgStr("Alice")), ("count", ArgInt(3))])?
  let total = format_currency(123456, "USD", "en-US")?
  Ok(loc ++ "|" ++ msg ++ "|" ++ total)
}
```

## Non-Goals

Full CLDR tables (hundreds of minority locale plural rules, localized month
and weekday name tables, timezone display names, and bidirectional text
shaping) are intentionally excluded so the package remains compact,
zero-dependency, and fast to compile on every target.
