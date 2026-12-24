# packages/semver

Pure-Dawn SemVer 2.0.0 parser, formatter, Section 11 precedence comparator,
Cargo/npm-style version requirement evaluator, and highest / MVS version
selection solver (`semver/semver`). Zero external dependencies, zero C FFI,
and identical deterministic behavior across Native, JVM, and WASI backends.

## Features

- **Strict SemVer 2.0.0 parser & formatter (`parse_version`, `parse_version_lenient`, `format_version`)**:
  - `PreIdent` (`PreNum(Int)` / `PreAlpha(String)`), `Version(major, minor, patch, pre, build)`, and `SemverError`.
  - Strict BNF validation: rejects leading zeros in `major`/`minor`/`patch` and numeric prerelease identifiers (`01.0.0`, `1.0.0-01`), permits alphanumeric identifiers with leading zeros (`1.0.0-01a`) and build metadata (`1.0.0+001`), and rejects empty segments, signs, illegal characters, and 64-bit integer overflow.
  - `parse_version_lenient` accepts an optional single leading `v` or `V` prefix (such as `v0.108.0`).
  - Helpers: `is_prerelease`, `strip_build`, `bump_major`, `bump_minor`, `bump_patch`.
- **Exact SemVer 2.0.0 Section 11 precedence (`compare_version`, `version_eq`, `version_exact_eq`, `sort_versions`)**:
  - Ignores `+build` metadata in `compare_version` and `version_eq` (while `version_exact_eq` compares build metadata too).
  - Ranks release > prerelease, numeric prerelease < alphanumeric prerelease, numeric by integer value, alphanumeric by ASCII lexical order, and shorter prerelease lists before longer ones.
- **Cargo/npm compound version requirements (`VersionReq`, `parse_req`, `matches`, `matches_including_prerelease`)**:
  - Supports `^` (Caret: `^1.2.3`, `^0.2.3`, `^0.0.3`, `^0.0`, `^0`), `~` (Tilde: `~1.2.3`, `~1.2`, `~1`), `>=`, `<=`, `>`, `<`, `=`, wildcards (`*`, `1.*`, `1.2.*`, `1.x`, `1.2.X`), comma-separated AND conjunctions, and `||`-separated OR disjunctions.
  - Enforces Cargo/npm prerelease isolation by default: prereleases match only when a comparator in the same clause targets the exact same `(major, minor, patch)` with a prerelease tag (with `matches_including_prerelease` for explicit opt-in).
- **Version selection & compatibility helpers**:
  - `select_highest`, `select_minimal` (MVS), `select_compatible`, `select_minimal_compatible`, and `is_caret_compatible`.

## Quick Example

```dawn
use semver/semver.{
  format_version,
  parse_req,
  parse_version,
  select_minimal_compatible,
}

pub fn resolve_mvs(reqs_src: List[String], pool_src: List[String]) -> Result[Option[String], semver/semver.SemverError] = {
  var reqs = []
  for r in reqs_src { reqs = reqs ++ [parse_req(r)?] }
  var pool = []
  for v in pool_src { pool = pool ++ [parse_version(v)?] }
  Ok(match select_minimal_compatible(reqs, pool) {
    Some(v) -> Some(format_version(v))
    None -> None
  })
}
```
