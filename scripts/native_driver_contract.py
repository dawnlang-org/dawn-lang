#!/usr/bin/env python3
"""Verify that a caller-supplied native driver is a real ELF `dawnc` binary.

Pure-native and WASM contract scripts accept `--dawnc <path>` or `DAWNC_BIN`
so callers can drive C emission without JVM bootstrap. Without this check,
passing `./bin/dawn` (a shell launcher) or an unrelated executable would either
silently invoke the JVM chain or fail downstream with an opaque subcommand
error. Refusing non-ELF files before execution guarantees the shell launcher is
never accidentally invoked during verification.
"""

from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

BANNER_RE = re.compile(
    r"^dawnc [0-9]+\.[0-9]+\.[0-9]+ \(native\)(?: b1:[0-9a-f]{12})?$"
)


def ensure_default_native_dawnc(root):
    """Resolve and verify the repo's default native Stage-B ELF `dawnc` binary."""
    repo = Path(root).resolve()
    launcher = repo / "bin/dawn"
    if not launcher.is_file() or not os.access(launcher, os.X_OK):
        raise ValueError(f"native source launcher is not executable: {launcher}")
    env = dict(os.environ)
    env.pop("DAWN_SEED_CHAIN", None)
    env.pop("DAWN_SEED", None)
    env["DAWN_NATIVE_PRINT_GENERATION"] = "1"
    try:
        probe = subprocess.run(
            [str(launcher), "--version"],
            cwd=str(repo),
            env=env,
            capture_output=True,
            text=True,
        )
    except (OSError, subprocess.SubprocessError) as exc:
        raise ValueError(f"failed to resolve default native dawnc: {exc}") from exc
    if probe.returncode != 0:
        detail = (probe.stderr or probe.stdout).strip()
        raise ValueError(
            f"default native launcher exited {probe.returncode}: {detail}"
        )
    try:
        payload = json.loads(probe.stdout)
    except ValueError as exc:
        raise ValueError(
            f"invalid generation payload from {launcher}: {probe.stdout.strip()!r}"
        ) from exc
    executable = payload.get("executable") if isinstance(payload, dict) else None
    if not isinstance(executable, str) or not executable:
        raise ValueError(
            f"generation payload missing executable path: {payload!r}"
        )
    return verify_native_dawnc(executable)


def compile_native_units_o0(units_dir, out_bin, cc_cache, root, jobs=None):
    """Compile split C units + runtime/c/dawn_rt.c at -O0 with content-addressed .o caching."""
    units = Path(units_dir)
    repo = Path(root).resolve()
    runtime = repo / "runtime/c"
    cache = Path(cc_cache)
    cache.mkdir(parents=True, exist_ok=True)
    cc_bin = os.environ.get("CC") or "cc"
    ver = subprocess.run([cc_bin, "--version"], capture_output=True, text=True)
    is_clang = "clang" in (ver.stdout + ver.stderr).lower()
    flags = [
        "-std=c11", "-O0", "-fwrapv", "-fexceptions",
        "-fno-strict-aliasing", "-ffp-contract=off", "-pthread",
        "-I", str(units), "-I", str(runtime),
    ]
    if is_clang:
        flags.insert(1, "-Wno-parentheses-equality")
    srcs = sorted(units.glob("tu*.c"))
    if not srcs:
        main_c = units / "main.c"
        if not main_c.is_file():
            raise RuntimeError(f"{units} holds no translation unit (tu*.c or main.c)")
        srcs = [main_c]
    unit_srcs = list(srcs)
    srcs.append(runtime / "dawn_rt.c")
    need_net = False
    need_domain = False
    for src in unit_srcs:
        data = src.read_bytes()
        if not need_net and (b"dawn_rt_net_register" in data or b"dawn_io_net_" in data):
            need_net = True
        if not need_domain and (
            b"dawn_io_domain_" in data or b"dawn_io_tchan_" in data
            or b"dawn_io_shared_" in data or b"dawn_shared_" in data
        ):
            need_domain = True
        if need_net and need_domain:
            break
    if need_net:
        net_rt = runtime / ("dawn_rt_net_kqueue.c" if sys.platform == "darwin" and (runtime / "dawn_rt_net_kqueue.c").is_file() else "dawn_rt_net_linux.c")
        if net_rt.is_file():
            srcs.append(net_rt)
    if need_domain and (runtime / "dawn_rt_domain.c").is_file():
        srcs.append(runtime / "dawn_rt_domain.c")

    hdr_hasher = hashlib.sha256()
    hdr_hasher.update((cc_bin + "\0" + ver.stdout + "\0" + "\0".join(flags)).encode())
    for hdir in (units, runtime):
        for h in sorted(hdir.glob("*.h")):
            hdr_hasher.update(h.name.encode() + b"\0" + h.read_bytes() + b"\0")
    hdr_digest = hdr_hasher.hexdigest()

    if jobs is None:
        try:
            avail = len(os.sched_getaffinity(0))
        except AttributeError:
            avail = os.cpu_count() or 1
        jobs = max(1, min(avail, 4))

    objs = []
    to_compile = []
    for src in srcs:
        src_bytes = src.read_bytes()
        key = hashlib.sha256(
            hdr_digest.encode() + b"\0" + src.name.encode() + b"\0" + src_bytes
        ).hexdigest()[:32]
        obj = cache / f"{key}.o"
        objs.append(obj)
        if not obj.is_file():
            to_compile.append((len(src_bytes), src, obj))

    def compile_one(item):
        _, src, obj = item
        if obj.is_file():
            return None
        fd, tmp_name = tempfile.mkstemp(prefix=".obj-", suffix=".o", dir=str(cache))
        os.close(fd)
        tmp_path = Path(tmp_name)
        try:
            res = subprocess.run(
                [cc_bin, *flags, "-c", str(src), "-o", str(tmp_path)],
                capture_output=True, text=True,
            )
            if res.returncode != 0:
                tmp_path.unlink(missing_ok=True)
                return f"C compile failed for {src.name}:\n{(res.stdout + res.stderr)[-3000:]}"
            os.replace(tmp_path, obj)
            return None
        except Exception:
            tmp_path.unlink(missing_ok=True)
            raise

    if to_compile:
        to_compile.sort(reverse=True)
        with ThreadPoolExecutor(max_workers=min(jobs, len(to_compile))) as pool:
            errors = [e for e in pool.map(compile_one, to_compile) if e]
        if errors:
            raise RuntimeError("\n".join(errors))

    link = subprocess.run(
        [cc_bin, *flags, "-o", str(out_bin), *map(str, objs), "-lm"],
        capture_output=True, text=True,
    )
    if link.returncode != 0:
        raise RuntimeError(
            f"C link failed for {out_bin}:\n{(link.stdout + link.stderr)[-3000:]}"
        )


def verify_native_dawnc(candidate):
    """Return (resolved_path, banner) for a real native ELF `dawnc`, or raise ValueError."""
    if not candidate:
        raise ValueError("native dawnc path is empty")
    path = Path(candidate)
    if not path.is_file() or not os.access(path, os.X_OK):
        raise ValueError(f"native dawnc is not an executable file: {candidate}")
    try:
        with path.open("rb") as stream:
            magic = stream.read(4)
    except OSError as exc:
        raise ValueError(f"could not read native dawnc {candidate}: {exc}") from exc
    if magic != b"\x7fELF":
        raise ValueError(
            f"native dawnc must be a native ELF binary, not {candidate}"
        )
    env = dict(os.environ)
    env.pop("DAWN_SEED_CHAIN", None)
    env.pop("DAWN_SEED", None)
    resolved = str(path.resolve())
    try:
        probe = subprocess.run(
            [resolved, "--version"],
            env=env,
            capture_output=True,
            text=True,
            timeout=30,
        )
    except (OSError, subprocess.SubprocessError) as exc:
        raise ValueError(f"failed to execute native dawnc {candidate}: {exc}") from exc
    if probe.returncode != 0:
        detail = (probe.stderr or probe.stdout).strip()
        raise ValueError(
            f"native dawnc --version exited {probe.returncode}: {detail}"
        )
    lines = [line.strip() for line in probe.stdout.splitlines() if line.strip()]
    if len(lines) != 1 or BANNER_RE.fullmatch(lines[0]) is None:
        raise ValueError(
            f"unexpected --version banner from native dawnc {candidate}: {probe.stdout.strip()!r}"
        )
    return resolved, lines[0]


def main(argv=None):
    args = sys.argv[1:] if argv is None else list(argv)
    if len(args) == 2 and args[0] == "--default":
        try:
            resolved, _banner = ensure_default_native_dawnc(args[1])
        except ValueError as exc:
            print(f"error: {exc}", file=sys.stderr)
            return 2
        print(resolved)
        return 0
    if len(args) != 1:
        print(
            "usage: native_driver_contract.py <path-to-dawnc> | --default <repo-root>",
            file=sys.stderr,
        )
        return 2
    try:
        resolved, _banner = verify_native_dawnc(args[0])
    except ValueError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 2
    print(resolved)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
