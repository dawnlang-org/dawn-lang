#!/usr/bin/env python3
"""Generate selfhost/src/embed/manifest.dawn from std/ and runtime/c/.

Stage 1 of decoupling the compiler binary from embedded source blobs (`R2-S1`):
instead of immediately dropping `stdsrc.dawn` and `rtsrc.dawn` (which would
break standalone single-file `dawnc` binaries and the pinned bootstrap seed),
this generator records the canonical relative path, SHA-256 digest of every
file, whole-tree SHA-256 digests (`std` and `runtime/c`), and combined bundle
SHA-256 digest in a small checked-in Dawn module (`embed/manifest.dawn`).

The driver uses this manifest to fail-closed verify an adjacent
`<bin>/../share/dawn/{std,runtime/c}` tree (or explicit `DAWN_SHARE_DIR`)
before reading std or C runtime sources from disk, while preserving lossless
fallback to embedded `stdsrc.dawn` / `rtsrc.dawn` whenever no `share/dawn`
tree is present.

Deterministic: output is a pure function of the tracked files under `std/`
(`VERSION`, `modules.txt`, and every module listed in `modules.txt`) and
`runtime/c/` (matching `scripts/gen-rtsrc.py`'s `FILES`). The `--check` flag
exits non-zero when `selfhost/src/embed/manifest.dawn` is stale, and the
companion selfhost test in `driver/share.test.dawn` verifies round-trip
agreement with the working tree on every `dawn test selfhost` run.
"""

import hashlib
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
STD = ROOT / "std"
RT = ROOT / "runtime" / "c"
OUT = ROOT / "selfhost" / "src" / "embed" / "manifest.dawn"

FORMAT_VERSION = "dawn-embed-manifest-v1"
TREE_HEADER = "dawn-embed-tree-v1"
BUNDLE_HEADER = "dawn-embed-bundle-v1"

# Kept strictly identical to scripts/gen-rtsrc.py's FILES list.
RT_FILES = [
    "dawn_rt.c",
    "dawn_rt_internal.h",
    "dawn_rt_net_linux.c",
    "dawn_rt_net_kqueue.c",
    "dawn_rt_gpu_cuda.c",
    "dawn_rt_domain.c",
    "dawn_rt.h",
    "dawn_rt_simd.h",
    "dawn_ffi.h",
    "dawn_rt_wasi_eh.cc",
    "dawn_rt_wasi_tag.c",
]


def index_names(text: str) -> list[str]:
    names = []
    for line in text.split("\n"):
        cut = line.split("#", 1)[0].strip()
        if cut:
            names.append(cut)
    return names


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def collect_std_entries() -> list[tuple[str, str]]:
    idx_text = (STD / "modules.txt").read_text(encoding="utf-8")
    rels = ["VERSION", "modules.txt"] + [n + ".dawn" for n in index_names(idx_text)]
    rels_sorted = sorted(rels)
    entries: list[tuple[str, str]] = []
    for rel in rels_sorted:
        path = STD / rel
        if not path.is_file():
            sys.exit(f"missing std file listed in manifest set: std/{rel}")
        entries.append((rel, sha256_bytes(path.read_bytes())))
    return entries


def collect_rt_entries() -> list[tuple[str, str]]:
    rels_sorted = sorted(RT_FILES)
    entries: list[tuple[str, str]] = []
    for rel in rels_sorted:
        path = RT / rel
        if not path.is_file():
            sys.exit(f"missing runtime file listed in manifest set: runtime/c/{rel}")
        entries.append((rel, sha256_bytes(path.read_bytes())))
    return entries


def tree_sha256(tree_label: str, entries: list[tuple[str, str]]) -> str:
    rows = [TREE_HEADER, f"tree={tree_label}"]
    for rel, digest in entries:
        rows.append(f"{rel}\t{digest}")
    payload = ("\n".join(rows) + "\n").encode("utf-8")
    return sha256_bytes(payload)


def bundle_sha256(std_tree: str, rt_tree: str) -> str:
    payload = (
        f"{BUNDLE_HEADER}\n"
        f"std={std_tree}\n"
        f"runtime/c={rt_tree}\n"
    ).encode("utf-8")
    return sha256_bytes(payload)


def render_entries_fn(name: str, doc: str, entries: list[tuple[str, str]]) -> list[str]:
    lines = [
        f"## {doc}",
        f"pub fn {name}() -> List[(String, String)] = [",
    ]
    for i, (rel, digest) in enumerate(entries):
        comma = "," if i + 1 < len(entries) else ""
        lines.append(f'  ("{rel}", "{digest}"){comma}')
    lines.append("]")
    return lines


def render() -> tuple[str, str, str, str, int, int]:
    std_entries = collect_std_entries()
    rt_entries = collect_rt_entries()
    std_hash = tree_sha256("std", std_entries)
    rt_hash = tree_sha256("runtime/c", rt_entries)
    bundle_hash = bundle_sha256(std_hash, rt_hash)

    lines = [
        "## GENERATED FILE -- do not edit. Regenerate with `python3 scripts/gen-embed-manifest.py`",
        "## after any edit under std/ or runtime/c/; the round-trip test in",
        "## driver/share.test.dawn fails when stale.",
        "##",
        "## Cryptographic SHA-256 inventory of the canonical `std/` and `runtime/c/`",
        "## trees compiled alongside this toolchain (docs/r2-embed-manifest-design.md).",
        "## Used by `driver/share.dawn` to fail-closed verify `<bin>/../share/dawn`",
        "## (or `DAWN_SHARE_DIR`) before reading std or C runtime sources off disk.",
        "",
        "## Format marker pinned in canonical tree and bundle hash calculations.",
        f'pub const FORMAT_VERSION: String = "{FORMAT_VERSION}"',
        "",
        "## Whole-tree SHA-256 over the sorted `(rel_path, sha256)` listing of `std/`.",
        "pub fn std_tree_sha256() -> String =",
        f'  "{std_hash}"',
        "",
        "## Whole-tree SHA-256 over the sorted `(rel_path, sha256)` listing of `runtime/c/`.",
        "pub fn rt_tree_sha256() -> String =",
        f'  "{rt_hash}"',
        "",
        "## Combined bundle SHA-256 binding both `std/` and `runtime/c/` tree digests.",
        "pub fn bundle_sha256() -> String =",
        f'  "{bundle_hash}"',
        "",
    ]
    lines.extend(
        render_entries_fn(
            "std_entries",
            "Sorted `(relative_path, sha256_hex)` pairs for every file in `std/`.",
            std_entries,
        )
    )
    lines.append("")
    lines.extend(
        render_entries_fn(
            "rt_entries",
            "Sorted `(relative_path, sha256_hex)` pairs for every file in `runtime/c/`.",
            rt_entries,
        )
    )
    lines.append("")
    return "\n".join(lines), std_hash, rt_hash, bundle_hash, len(std_entries), len(rt_entries)


def main() -> None:
    check_only = False
    print_hashes = False
    if len(sys.argv) == 2 and sys.argv[1] == "--check":
        check_only = True
    elif len(sys.argv) == 2 and sys.argv[1] == "--print-hashes":
        print_hashes = True
    elif len(sys.argv) != 1:
        sys.exit(f"usage: {sys.argv[0]} [--check | --print-hashes]")

    expected, std_hash, rt_hash, bundle_hash, n_std, n_rt = render()

    if print_hashes:
        print(f"std_tree_sha256={std_hash}")
        print(f"rt_tree_sha256={rt_hash}")
        print(f"bundle_sha256={bundle_hash}")
        return

    if check_only:
        actual = OUT.read_text(encoding="utf-8") if OUT.is_file() else ""
        if actual != expected:
            sys.exit(
                f"stale embed manifest: {OUT.relative_to(ROOT)} "
                "(run python3 scripts/gen-embed-manifest.py)"
            )
        print(
            f"ok: {OUT.relative_to(ROOT)} matches std/ ({n_std} files) "
            f"and runtime/c/ ({n_rt} files), bundle={bundle_hash[:16]}"
        )
        return

    OUT.write_text(expected, encoding="utf-8")
    print(
        f"wrote {OUT.relative_to(ROOT)} ({OUT.stat().st_size} bytes, "
        f"std={n_std}, rt={n_rt}, bundle={bundle_hash[:16]})"
    )


if __name__ == "__main__":
    main()
