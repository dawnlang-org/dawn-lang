#!/usr/bin/env python3
"""Build verified deterministic prebuilt modular C runtime archives.

Why a standalone builder rather than invoking `ar` inside `dawnc`:
Project-local incremental builds already reuse `.dawn/cache/cc/v1/<key>.o`.
Prebuilt `libdawn_rt_{core,net,domain,gpu}.a` archives live at the toolchain
prefix (`<prefix>/lib/dawn/`) so standalone files, fresh projects, and cold
package tests skip compiling `dawn_rt.c` altogether without adding an `ar`
runtime dependency to `dawnc`.

By default, builds both standard `-O2` native variants in keyed subdirectories
(`<out>/<flags_key>/`):
- inline-RC enabled (`-DDAWN_RT_INLINE_RC`, used by `dawn build` and `dawn run`)
- plain RC (`-O2` without `-DDAWN_RT_INLINE_RC`, used by `dawn test`)

Use `--single` for a flat single-variant `<out>/manifest.txt` layout. Every key
written into `manifest.txt` matches `selfhost/src/c/rtarchive.dawn` and
`selfhost/src/nmain.dawn` byte-for-byte (`cc_fp`, `flags_key`, `headers_sha256`,
per-unit source SHA-256, and archive SHA-256). Any mismatch fails closed inside
`dawnc` and falls back to compiling the embedded C source.
"""

from __future__ import annotations

import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
MANIFEST_HEADER = "dawn-rt-archive-manifest-v1"
INDEX_HEADER = "dawn-rt-archive-index-v1"
NATIVE_TARGET = "native-linux-x86_64"
HEADERS = ("dawn_rt.h", "dawn_rt_internal.h", "dawn_ffi.h")
UNITS = (
    ("core", "dawn_rt.c", "libdawn_rt_core.a"),
    ("net", "dawn_rt_net_linux.c", "libdawn_rt_net.a"),
    ("domain", "dawn_rt_domain.c", "libdawn_rt_domain.a"),
    ("gpu", "dawn_rt_gpu_cuda.c", "libdawn_rt_gpu.a"),
)


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    return sha256_bytes(path.read_bytes())


def cc_fingerprint(cc: str) -> str:
    res = subprocess.run([cc, "--version"], capture_output=True, text=True, check=True)
    return sha256_bytes(f"cc-v1\n{cc}\n{res.stdout}".encode("utf-8"))


def native_compile_flags(cc: str, opt: str, inline_rc: bool) -> list[str]:
    flags = [
        cc,
        "-std=c11",
        f"-{opt}",
        "-ffp-contract=off",
        "-fwrapv",
        "-fexceptions",
        "-fno-strict-aliasing",
        "-pthread",
    ]
    if inline_rc:
        flags.append("-DDAWN_RT_INLINE_RC")
    flags.append("-Wno-parentheses-equality")
    return flags


def headers_digest(runtime_dir: Path) -> str:
    parts = [sha256_file(runtime_dir / h) for h in HEADERS]
    payload = "dawn-rt-hdr-v1\n" + "\n".join(parts)
    return sha256_bytes(payload.encode("utf-8"))


def pick_ar(explicit: str) -> str:
    if explicit:
        return explicit
    for cand in ("ar", "llvm-ar"):
        found = shutil.which(cand)
        if found:
            return cand
    raise SystemExit("error: neither `ar` nor `llvm-ar` found on PATH")


def atomic_write_bytes(dest: Path, data: bytes) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=".tmp-", dir=str(dest.parent))
    tmp = Path(tmp_name)
    try:
        with os.fdopen(fd, "wb") as fh:
            fh.write(data)
        os.chmod(tmp, 0o644)
        os.replace(tmp, dest)
    except Exception:
        tmp.unlink(missing_ok=True)
        raise


def build_variant(
    runtime_dir: Path,
    variant_dir: Path,
    cc: str,
    ar: str,
    opt: str,
    inline_rc: bool,
) -> tuple[str, Path]:
    flags = native_compile_flags(cc, opt, inline_rc)
    cc_fp = cc_fingerprint(cc)
    flags_key = sha256_bytes("\n".join(flags).encode("utf-8"))
    hdr_sha = headers_digest(runtime_dir)

    variant_dir.mkdir(parents=True, exist_ok=True)
    lines = [
        MANIFEST_HEADER,
        f"target={NATIVE_TARGET}",
        f"cc_fp={cc_fp}",
        f"flags_key={flags_key}",
        f"headers_sha256={hdr_sha}",
    ]
    with tempfile.TemporaryDirectory(prefix="dawn-rt-ar-") as td:
        work = Path(td)
        for kind, src_name, archive_name in UNITS:
            src_path = runtime_dir / src_name
            unit_sha = sha256_file(src_path)
            obj_path = work / f"dawn_rt_{kind}.o"
            ar_tmp = work / archive_name
            subprocess.run(
                [*flags, "-I", str(runtime_dir), "-c", str(src_path), "-o", str(obj_path)],
                check=True,
            )
            subprocess.run([ar, "rcsD", str(ar_tmp), str(obj_path)], check=True)
            ar_bytes = ar_tmp.read_bytes()
            if not ar_bytes.startswith(b"!<arch>\n"):
                raise SystemExit(f"error: {ar} did not produce a standard Unix archive for {archive_name}")
            ar_sha = sha256_bytes(ar_bytes)
            atomic_write_bytes(variant_dir / archive_name, ar_bytes)
            lines.append(f"unit {kind} {unit_sha} {ar_sha} {archive_name}")

    manifest_path = variant_dir / "manifest.txt"
    atomic_write_bytes(manifest_path, ("\n".join(lines) + "\n").encode("utf-8"))
    return flags_key, manifest_path


def check_variant(
    runtime_dir: Path,
    variant_dir: Path,
    cc: str,
    opt: str,
    inline_rc: bool,
) -> None:
    manifest_path = variant_dir / "manifest.txt"
    if not manifest_path.is_file():
        raise SystemExit(f"FAIL: missing manifest: {manifest_path}")
    raw = manifest_path.read_text(encoding="utf-8").splitlines()
    if not raw or raw[0] != MANIFEST_HEADER:
        raise SystemExit("FAIL: invalid manifest header")
    flags = native_compile_flags(cc, opt, inline_rc)
    want = {
        "target": NATIVE_TARGET,
        "cc_fp": cc_fingerprint(cc),
        "flags_key": sha256_bytes("\n".join(flags).encode("utf-8")),
        "headers_sha256": headers_digest(runtime_dir),
    }
    seen_units: dict[str, tuple[str, str, str]] = {}
    for line in raw[1:]:
        if not line:
            continue
        if line.startswith("unit "):
            parts = line.split(" ")
            if len(parts) != 5:
                raise SystemExit(f"FAIL: malformed unit line: {line}")
            seen_units[parts[1]] = (parts[2], parts[3], parts[4])
        elif "=" in line:
            k, v = line.split("=", 1)
            if k not in want or want[k] != v:
                raise SystemExit(f"FAIL: manifest mismatch for {k}: got {v!r}, want {want.get(k)!r}")
        else:
            raise SystemExit(f"FAIL: unexpected manifest line: {line}")
    for kind, src_name, archive_name in UNITS:
        if kind not in seen_units:
            raise SystemExit(f"FAIL: missing unit {kind} in manifest")
        u_sha, a_sha, fname = seen_units[kind]
        if fname != archive_name:
            raise SystemExit(f"FAIL: unexpected filename for {kind}: {fname}")
        if sha256_file(runtime_dir / src_name) != u_sha:
            raise SystemExit(f"FAIL: stale source digest for {src_name}")
        ar_path = variant_dir / fname
        if not ar_path.is_file():
            raise SystemExit(f"FAIL: missing archive {ar_path}")
        ar_bytes = ar_path.read_bytes()
        if not ar_bytes.startswith(b"!<arch>\n") or sha256_bytes(ar_bytes) != a_sha:
            raise SystemExit(f"FAIL: archive integrity check failed for {ar_path}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Build or verify prebuilt modular C runtime archives.")
    parser.add_argument("--runtime", default=str(ROOT / "runtime" / "c"), help="Path to runtime/c directory")
    parser.add_argument("--out", required=True, help="Output directory for libdawn_rt_*.a and manifest.txt")
    parser.add_argument("--cc", default=os.environ.get("CC", "cc"), help="C compiler command (matches dawnc CC)")
    parser.add_argument("--ar", default="", help="Archive tool (default: ar or llvm-ar)")
    parser.add_argument("--opt", choices=("O0", "O1", "O2"), default="O2", help="Optimization level")
    parser.add_argument("--single", action="store_true", help="Write one flat variant directly into --out")
    parser.add_argument("--no-inline-rc", action="store_true", help="With --single, omit -DDAWN_RT_INLINE_RC")
    parser.add_argument("--check", action="store_true", help="Verify existing archives instead of building")
    args = parser.parse_args(argv)

    runtime_dir = Path(args.runtime).resolve()
    out_dir = Path(args.out).resolve()

    if args.single:
        inline_rc = not args.no_inline_rc
        if args.check:
            check_variant(runtime_dir, out_dir, args.cc, args.opt, inline_rc)
            print(f"ok: {out_dir / 'manifest.txt'} verified ({len(UNITS)} archives, target={NATIVE_TARGET})")
            return 0
        ar = pick_ar(args.ar)
        _, manifest = build_variant(runtime_dir, out_dir, args.cc, ar, args.opt, inline_rc)
        print(f"wrote {manifest} ({len(UNITS)} archives, cc={args.cc}, -{args.opt}, inline_rc={inline_rc})")
        return 0

    variants = (True, False)
    if args.check:
        for inline_rc in variants:
            fk = sha256_bytes("\n".join(native_compile_flags(args.cc, args.opt, inline_rc)).encode("utf-8"))
            check_variant(runtime_dir, out_dir / fk, args.cc, args.opt, inline_rc)
        print(f"ok: {out_dir} verified ({len(variants)} variants x {len(UNITS)} archives, target={NATIVE_TARGET})")
        return 0

    ar = pick_ar(args.ar)
    idx_lines = [INDEX_HEADER]
    for inline_rc in variants:
        fk = sha256_bytes("\n".join(native_compile_flags(args.cc, args.opt, inline_rc)).encode("utf-8"))
        build_variant(runtime_dir, out_dir / fk, args.cc, ar, args.opt, inline_rc)
        idx_lines.append(f"variant {fk} -{args.opt} inline_rc={'1' if inline_rc else '0'}")
    atomic_write_bytes(out_dir / "index.txt", ("\n".join(idx_lines) + "\n").encode("utf-8"))
    print(f"wrote {out_dir / 'index.txt'} ({len(variants)} variants x {len(UNITS)} archives, cc={args.cc}, -{args.opt})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
