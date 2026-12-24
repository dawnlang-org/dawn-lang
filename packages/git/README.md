# git

Pure-Dawn, zero-dependency implementation of Git core data structures and wire
primitives: FIPS 180-4 SHA-1 object hashing, loose objects, Tree/Commit/Tag
codecs, `pkt-line` v1/v2 framing, `git-check-ref-format` reference validation,
and `.gitconfig` parsing.

## Highlights

- **Zero dependencies, fail-closed**: no C FFI, no subprocesses, no filesystem
  or network side effects. Safe to embed in build tools, forge backends, CI
  verifiers, or deterministic unit tests.
- **Git SHA-1 and Loose Objects**:
  - Pure-Dawn 32-bit masked FIPS 180-4 SHA-1 with zero signed-overflow UB.
  - Strict 20-byte / 40-lowercase-hex `Oid`, `ObjectKind` (`Blob`, `Tree`,
    `Commit`, `Tag`), `hash_object`, `encode_loose_object`, and
    `decode_loose_object` matching `git hash-object` byte for byte.
- **Structured Tree, Commit, and Tag Codecs**:
  - Canonical Git tree sorting (`git_tree_sort_key` appends `/` to directories),
    canonical modes (`100644`, `100755`, `120000`, `40000`, `160000`), and
    path traversal / duplicate / unsorted refusal.
  - Commit and annotated Tag codecs with `Signature`, multi-line extra headers
    (`gpgsig`, `encoding`), and strict field validation.
- **Git `pkt-line` v1/v2 Framing**:
  - `PktData`, `PktFlush` (`0000`), `PktDelim` (`0001`), and `PktResponseEnd`
    (`0002`), incremental chunked decoding (`decode_pkt_line`), `65516`-byte
    payload cap, and `0003` / invalid-hex / oversize refusal.
- **Full `git-check-ref-format` Engine**:
  - Enforces all 10 `git-check-ref-format(1)` rules with `allow_onelevel`
    toggle.
- **`.gitconfig` Parser**:
  - Case-insensitive sections and keys, case-sensitive escaped subsections,
    `#` and `;` comments, backslash line continuations, bare boolean keys,
    multi-value preservation, and `k`/`m`/`g` integer suffixes.

## Quick Example

```dawn
use std/bytes
use git/git

fn hash_hello_blob() -> Result[Bool, git.GitError] = {
  let oid = git.hash_object(git.Blob, bytes.utf8("hello world\n"))
  let hex = git.oid_to_hex(oid)
  match git.validate_ref_name("refs/heads/main", false) {
    Err(e) -> Err(e)
    Ok(_) -> Ok(hex == "3b18e512dba79e4c8300dd08aeb37f8e728b8dad")
  }
}
```
