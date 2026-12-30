#!/usr/bin/env python3
"""Each way of getting the C side table wrong turns its owning check red.

    ./scripts/c-map/run.py
    ./scripts/c-map/run.py --dawnc <path to native dawnc>

check.py beside this file holds `__emitc --map` (or `emitc --map` in native
mode) to the C it describes and to `__lower --sites`. A rule that has never
been seen red is a claim, so mutate.py puts back one defect per rule in a
private copy of the compiler, a compiler is built from the copy, and the rule
has to fail on it in its own words:

  text-leak         check.py: "is not the C written without it"
  no-claim          check.py: "has no place in the C"
  head-shift        check.py: "holds no"
  col-pad           check.py: "holds no"
  unit-off          check.py: "by the unit table, and that is another line"
  same-line-twin    `dawn test selfhost` (or `dawnc test -O0 emitc.dawn`), the
                    emitter's `claim` test:
                    "two identical call texts on one line are claimed left to right"
  prefix-enclosing  check.py: "has no place in the C"

The mutants checked by check.py run its corpus and kernels cases (nmain is
the slow one and adds no shape the two lack). same-line-twin is an
equivalent mutant on every program the emitter compiles today, since it never
writes two identical call texts on one line; its red comes from the unit
test that drives `claim` with such a line, and the checker's rule for the
same shape is held red by `check.py --self-test`, which this script runs
first.

The positive control runs before the mutants: an unmutated compiler passes
check.py, so a red mutant is not a harness that is always red. Every mutant
is also required to compile, since one that does not proves nothing. Wall
clock is a few minutes, one compiler build per mutant; it is not a push gate.
mutation-anchor-preflight.py proves every anchor in mutate.py matches exactly
once, on every push and without building anything.
"""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import os
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from native_driver_contract import ensure_default_native_dawnc, verify_native_dawnc
HERE = ROOT / "scripts" / "c-map"
DAWN = os.environ.get("DAWN_BIN", str(ROOT / "bin" / "dawn"))

# (how the mutant is judged, the words its red has to say)
EXPECT = {
    "text-leak": ("check", "is not the C written without it"),
    "no-claim": ("check", "has no place in the C"),
    "head-shift": ("check", "holds no"),
    "col-pad": ("check", "holds no"),
    "unit-off": ("check", "by the unit table, and that is another line"),
    "same-line-twin": ("test", "two identical call texts on one line are claimed left to right"),
    "prefix-enclosing": ("check", "has no place in the C"),
}


def run(cmd, env=None, timeout=1800):
    return subprocess.run(cmd, cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, timeout=timeout)


def strip_java_deps(manifest: Path) -> None:
    out = []
    skipping = False
    for line in manifest.read_text(encoding="utf-8").splitlines(True):
        s = line.strip()
        if s.startswith("["):
            skipping = (s == "[java-deps]")
        if not skipping:
            out.append(line)
    manifest.write_text("".join(out), encoding="utf-8")


def copy_tree(dest: Path, strip_java: bool = False) -> None:
    for directory in ("selfhost", "compiler-plan"):
        shutil.copytree(ROOT / directory, dest / directory,
                        ignore=shutil.ignore_patterns("build", ".dawn"))
    for link in ("packages", "std"):
        (dest / link).symlink_to(ROOT / link, target_is_directory=True)
    if strip_java:
        strip_java_deps(dest / "selfhost" / "dawn.toml")


def c_flags_for(cc: str) -> list[str]:
    flags = [
        "-std=c11", "-O0", "-fwrapv", "-fexceptions",
        "-fno-strict-aliasing", "-ffp-contract=off", "-pthread",
    ]
    probe = run([cc, "--version"], timeout=30)
    if probe.returncode == 0 and "clang" in probe.stdout.lower():
        flags.insert(1, "-Wno-parentheses-equality")
    return flags


def precompile_rt(cc: str, flags: list[str], obj_path: Path) -> None:
    res = run([cc] + flags + ["-I", str(ROOT / "runtime/c"),
                              "-c", str(ROOT / "runtime/c/dawn_rt.c"), "-o", str(obj_path)])
    if res.returncode != 0:
        raise SystemExit(f"FAIL: could not precompile runtime/c/dawn_rt.c\n{res.stdout}")


def build(tree: Path, jar: Path) -> None:
    result = run([DAWN, "build", str(tree / "selfhost"), "-o", str(jar)])
    if result.returncode != 0:
        raise SystemExit(f"FAIL: could not build {jar.name}\n{result.stdout[-3000:]}")


def build_native(dawnc: str, tree: Path, out_bin: Path, cc: str, flags: list[str],
                 rt_obj: Path, obj_cache: Path) -> None:
    units_dir = out_bin.with_suffix(".units")
    if units_dir.exists():
        shutil.rmtree(units_dir)
    emit = run([dawnc, "emitc", str(tree / "selfhost/src/nmain.dawn"),
                "--split", str(units_dir), "--std", str(ROOT / "std")])
    if emit.returncode != 0:
        raise SystemExit(f"FAIL: could not emit C for {out_bin.name}\n{emit.stdout[-3000:]}")
    avail = len(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else (os.cpu_count() or 1)
    env_jobs = os.environ.get("DAWN_CC_JOBS", "").strip()
    if env_jobs.isdigit() and int(env_jobs) >= 1:
        jobs = min(avail, int(env_jobs))
    else:
        jobs = max(1, min(avail, 4))
    srcs = sorted(units_dir.glob("tu*.c"))
    if not srcs:
        srcs = [units_dir / "main.c"]
    rt_dir = ROOT / "runtime/c"
    need_net = False
    need_domain = False
    for src in srcs:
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
    opt_rt_srcs: list[Path] = []
    if need_net:
        net_rt = rt_dir / ("dawn_rt_net_kqueue.c" if sys.platform == "darwin" and (rt_dir / "dawn_rt_net_kqueue.c").is_file() else "dawn_rt_net_linux.c")
        if net_rt.is_file():
            opt_rt_srcs.append(net_rt)
    if need_domain and (rt_dir / "dawn_rt_domain.c").is_file():
        opt_rt_srcs.append(rt_dir / "dawn_rt_domain.c")
    all_srcs = srcs + opt_rt_srcs
    hdr_hasher = hashlib.sha256()
    hdr_path = units_dir / "dawn_prog.h"
    if hdr_path.exists():
        hdr_hasher.update(b"U:" + hdr_path.read_bytes() + b"\0")
    for h in sorted(rt_dir.glob("*.h")):
        hdr_hasher.update(b"R:" + h.name.encode("utf-8") + b"\0" + h.read_bytes() + b"\0")
    hdr_digest = hdr_hasher.hexdigest()
    cc_flags = flags + ["-I", str(units_dir), "-I", str(rt_dir)]
    objs_by_idx = {}
    to_compile = []
    for idx, src in enumerate(all_srcs):
        key = hashlib.sha256(
            (hdr_digest + "\n" + " ".join(flags) + "\n").encode("utf-8") + src.read_bytes()
        ).hexdigest()
        cached_obj = obj_cache / f"{key}.o"
        objs_by_idx[idx] = str(cached_obj)
        if not cached_obj.exists():
            to_compile.append((src.stat().st_size, str(src), cached_obj))

    def compile_one(item):
        _, src, cached_obj = item
        tmp_obj = cached_obj.with_suffix(f".{os.getpid()}.tmp.o")
        res = subprocess.run([cc] + cc_flags + ["-c", src, "-o", str(tmp_obj)],
                             text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if res.returncode == 0:
            os.replace(tmp_obj, cached_obj)
        else:
            tmp_obj.unlink(missing_ok=True)
        return res

    if to_compile:
        with ThreadPoolExecutor(max_workers=min(jobs, len(to_compile))) as pool:
            results = list(pool.map(compile_one, sorted(to_compile, reverse=True)))
        for res in results:
            if res.returncode != 0:
                raise SystemExit(f"FAIL: C compile failed for {out_bin.name}\n{res.stdout[-3000:]}")
    unit_objs = [objs_by_idx[i] for i in range(len(srcs))]
    opt_rt_objs = [objs_by_idx[len(srcs) + i] for i in range(len(opt_rt_srcs))]
    objs = unit_objs + [str(rt_obj)] + opt_rt_objs
    link = run([cc] + flags + ["-o", str(out_bin)] + objs + ["-lm"])
    if link.returncode != 0:
        raise SystemExit(f"FAIL: C link failed for {out_bin.name}\n{link.stdout[-3000:]}")
    shutil.rmtree(units_dir, ignore_errors=True)


def checked(jar: Path):
    env = dict(os.environ, DAWN_BIN=str(jar), DAWN_STD=str(ROOT / "std"))
    return run([sys.executable, str(HERE / "check.py"), "corpus", "kernels"], env=env)


def checked_native(compiler: Path):
    env = dict(os.environ, DAWN_STD=str(ROOT / "std"))
    env.pop("DAWN_SEED_CHAIN", None)
    env.pop("DAWN_SEED", None)
    env.pop("DAWN_BIN", None)
    env.pop("DAWNC_BIN", None)
    return run([sys.executable, str(HERE / "check.py"), "--dawnc", str(compiler),
                "corpus", "kernels"], env=env)


def tested(jar: Path, tree: Path):
    env = dict(os.environ, DAWN_STD=str(ROOT / "std"))
    return run(["java", "-XX:-UsePerfData", "-Xss512m", "-Xmx4g", "-jar", str(jar),
                "test", str(tree / "selfhost")], env=env)


def tested_native(dawnc: str, tree: Path):
    env = dict(os.environ, DAWN_STD=str(ROOT / "std"))
    env.pop("DAWN_SEED_CHAIN", None)
    env.pop("DAWN_SEED", None)
    return run([dawnc, "test", "-O0", str(tree / "selfhost/src/c/emitc.dawn")], env=env)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--dawnc", default=None,
                        help="path to native ELF dawnc binary (also DAWNC_BIN)")
    parser.add_argument("--only", default=None,
                        help="comma-separated subset of mutants to run")
    args = parser.parse_args()
    dawnc = ""
    if args.dawnc is not None:
        if not args.dawnc:
            print("error: --dawnc requires a non-empty path", file=sys.stderr)
            raise SystemExit(2)
        dawnc = args.dawnc
    else:
        dawnc = os.environ.get("DAWNC_BIN", "").strip()
    if dawnc:
        try:
            dawnc, _banner = verify_native_dawnc(dawnc)
        except ValueError as exc:
            print(f"error: {exc}", file=sys.stderr)
            raise SystemExit(2)
    else:
        try:
            dawnc, _banner = ensure_default_native_dawnc(ROOT)
        except ValueError as exc:
            print(f"error: {exc}", file=sys.stderr)
            raise SystemExit(2)
    os.environ.pop("DAWN_SEED_CHAIN", None)
    os.environ.pop("DAWN_SEED", None)

    started = time.monotonic()
    mutations = runpy.run_path(str(HERE / "mutate.py"))
    registry, apply = mutations["MUTATIONS"], mutations["apply"]
    if set(registry) != set(EXPECT):
        raise SystemExit(f"FAIL: mutate.py and run.py disagree about {sorted(set(registry) ^ set(EXPECT))}")
    selected = list(EXPECT.items())
    if args.only:
        want = [w.strip() for w in args.only.split(",") if w.strip()]
        unknown = [w for w in want if w not in EXPECT]
        if unknown:
            print(f"error: unknown mutant(s): {', '.join(unknown)}", file=sys.stderr)
            raise SystemExit(2)
        selected = [(name, EXPECT[name]) for name in want]

    selftest_cmd = [sys.executable, str(HERE / "check.py")]
    if dawnc:
        selftest_cmd += ["--dawnc", dawnc]
    selftest_cmd.append("--self-test")
    selftest = run(selftest_cmd)
    if selftest.returncode != 0:
        raise SystemExit(f"FAIL: check.py --self-test\n{selftest.stdout[-3000:]}")
    print("OK: check.py --self-test, its occurrence rules red on hand-made wrong claims", flush=True)
    failures = []
    need_check = any(how == "check" for _, (how, _) in selected)
    need_test = any(how == "test" for _, (how, _) in selected)
    with tempfile.TemporaryDirectory(prefix="dawn-c-map-") as temp:
        temp = Path(temp)
        head = temp / "head"
        copy_tree(head, strip_java=bool(dawnc))
        cc = os.environ.get("CC") or "cc"
        flags = c_flags_for(cc) if dawnc else []
        rt_obj = temp / "dawn_rt_o0.o"
        obj_cache = temp / "obj-cache"
        if dawnc:
            obj_cache.mkdir()
            if need_check:
                precompile_rt(cc, flags, rt_obj)
                positive = checked_native(Path(dawnc))
                if positive.returncode != 0:
                    raise SystemExit(f"FAIL: positive control: check.py --dawnc is red on HEAD\n{positive.stdout[-3000:]}")
                print("OK: positive control, check.py --dawnc passes on an unmutated compiler", flush=True)
            if need_test:
                pos_test = tested_native(dawnc, head)
                if pos_test.returncode != 0:
                    raise SystemExit(f"FAIL: positive control: dawnc test emitc.dawn is red on HEAD\n{pos_test.stdout[-3000:]}")
                print("OK: positive control, dawnc test emitc.dawn passes on HEAD", flush=True)
        else:
            head_jar = temp / "head.jar"
            build(head, head_jar)
            if need_check:
                positive = checked(head_jar)
                if positive.returncode != 0:
                    raise SystemExit(f"FAIL: positive control: check.py is red on HEAD\n{positive.stdout[-3000:]}")
                print("OK: positive control, check.py passes on an unmutated compiler", flush=True)
        shutil.rmtree(head)
        for name, (how, words) in selected:
            tree = temp / name
            copy_tree(tree, strip_java=bool(dawnc))
            apply(name, tree)
            if dawnc:
                if how == "test":
                    result = tested_native(dawnc, tree)
                    if re.search(r"^error:", result.stdout, re.M):
                        raise SystemExit(f"FAIL: {name}: mutated emitc.dawn failed to compile\n{result.stdout[-3000:]}")
                    label = "dawnc test emitc.dawn"
                else:
                    mutant_bin = temp / f"{name}.bin"
                    build_native(dawnc, tree, mutant_bin, cc, flags, rt_obj, obj_cache)
                    result = checked_native(mutant_bin)
                    mutant_bin.unlink(missing_ok=True)
                    label = "check.py --dawnc"
            else:
                jar = temp / f"{name}.jar"
                build(tree, jar)
                result = checked(jar) if how == "check" else tested(jar, tree)
                jar.unlink(missing_ok=True)
                label = "check.py" if how == "check" else "dawn test selfhost"
            if result.returncode != 0 and words in result.stdout:
                print(f"OK: {name} turns {label} red ({words})", flush=True)
            else:
                failures.append(f"{name}: did not fail with `{words}`\n{result.stdout[-3000:]}")
            shutil.rmtree(tree)
    if failures:
        for f in failures:
            print("FAIL: " + f)
        sys.exit(1)
    mode = " (--dawnc)" if dawnc else ""
    print(f"OK: all {len(selected)} mutant(s) red{mode} ({time.monotonic() - started:.0f} s)")


if __name__ == "__main__":
    main()
