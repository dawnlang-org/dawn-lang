# packages/ini

Pure-Dawn zero-dependency configuration parser and canonical serializer
(`ini/ini`) supporting classic INI, systemd unit files, `.gitconfig`
subsections, `.editorconfig`, and Java `.properties` (with full `\uXXXX`
Unicode escapes including UTF-16 surrogate pairs). Zero external dependencies,
zero C FFI, and identical behavior across Native, JVM, and WASI targets.

## Features

- **INI / systemd / `.gitconfig` codec**:
  - `IniConfig`, `IniOptions` (`allow_duplicate_keys`, `case_sensitive_keys`,
    `allow_colon_separator`, `parse_inline_comments`), `default_ini_options`,
    `IniError` (with 1-based line numbers), and `ini_error_text`.
  - `parse_ini` and `parse_ini_with`: top-level root keys (`""` section),
    `[section]` and `.gitconfig` `[section "subsection"]` headers, `;`/`#`
    comments, single/double-quoted values with escape sequences, trailing `\`
    line continuation, and UTF-8 BOM stripping.
  - Accessors and mutation: `ini_get`, `ini_get_all` (systemd multi-valued
    `ExecStart=` / `Environment=`), `ini_get_int`, `ini_get_bool`
    (`true/yes/on/1` vs `false/no/off/0`), `ini_sections`, `ini_set`, and
    `emit_ini`.
- **Java `.properties` codec**:
  - `parse_properties` and `emit_properties`: `=`, `:`, and whitespace
    key-value separators, backslash line continuation, `\n`/`\r`/`\t`/`\\`/
    `\=`/`\:` escapes, and `\uXXXX` Unicode code points including UTF-16
    surrogate pairs with fail-closed diagnostics on malformed escapes.
