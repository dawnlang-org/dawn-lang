#!/usr/bin/env python3
"""Each way of getting a call site wrong turns its owning check red.

    ./scripts/core-sites/run.py
    ./scripts/core-sites/run.py --dawnc <path to native dawnc>

check.py beside this file holds Core's call sites to the parser's call nodes.
A rule that has never been seen red is a claim, so mutate.py puts back one
defect per rule in a private copy of the compiler, a compiler is built from the
copy (a jar by default, or a native -O0 binary under --dawnc / DAWNC_BIN), and
the rule has to fail on it in its own words:

  absolute       check.py fails with "is no call the parser sees" or "fall in
                 no function of the file" (doubled offsets land either inside
                 a checked kernel, which is the first, or past every function,
                 which is the second; which one shows depends on how large the
                 kernels are, so either one proves the mutant was detected)
  nlo            check.py fails with "has its name at"
  rc-drops-site  check.py fails with "has no site"
  dump-prints    the Core dump of the corpus (`__lower --dump`) differs from the
                 unmutated compiler's. This is the negative control for the
                 design's first hard criterion: a dump that printed sites is
                 what selfhost-core-diff.sh would report on every pure move.

The positive control runs first: an unmutated compiler passes check.py, so a
red mutant is not a harness that is always red. Every mutant is also required
to compile, since one that does not proves nothing.

Wall clock is a few minutes, one compiler build per mutant; it is not a push
gate. mutation-anchor-preflight.py proves every anchor in mutate.py matches
exactly once, on every push and without building anything.
"""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import os

# JAR build or JVM artifact oracle; keep this consumer independent of the default chain.
os.environ["DAWN_SEED_CHAIN"] = "jar"
from pathlib import Path
import runpy
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from native_driver_contract import verify_native_dawnc
HERE = ROOT / "scripts" / "core-sites"
DAWN = os.environ.get("DAWN_BIN", str(ROOT / "bin" / "dawn"))

EXPECT = {
    "absolute": ("is no call the parser sees", "fall in no function of the file"),
    "nlo": ("has its name at",),
    "rc-drops-site": ("has no site",),
    "dump-prints": None,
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
    ver = subprocess.run([cc, "--version"], text=True,
                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    is_clang = "clang" in ver.stdout.lower()
    flags = [
        "-std=c11", "-O0", "-fwrapv", "-fexceptions",
        "-fno-strict-aliasing", "-ffp-contract=off", "-pthread",
    ]
    if is_clang:
        flags.insert(1, "-Wno-parentheses-equality")
    return flags


def cc_jobs() -> int:
    try:
        cpus = len(os.sched_getaffinity(0))
    except AttributeError:
        cpus = os.cpu_count() or 1
    raw = os.environ.get("DAWN_CC_JOBS", "").strip()
    if raw.isdigit() and int(raw) >= 1:
        return int(raw)
    return max(1, min(cpus, 6))


def precompile_rt(cc: str, flags: list[str], rt_obj: Path) -> None:
    res = run([cc, *flags, "-I", str(ROOT / "runtime/c"),
               "-c", str(ROOT / "runtime/c/dawn_rt.c"), "-o", str(rt_obj)])
    if res.returncode != 0:
        raise SystemExit(f"FAIL: could not compile dawn_rt.c\n{res.stdout[-3000:]}")


def build_native(dawnc: str, tree: Path, out_bin: Path, cc: str, flags: list[str],
                 rt_obj: Path, obj_cache: Path) -> None:
    units_dir = out_bin.parent / f"{out_bin.stem}-units"
    units_dir.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ)
    env.pop("DAWN_SEED_CHAIN", None)
    env.pop("DAWN_SEED", None)
    emit = run([dawnc, "emitc", "--std", str(ROOT / "std"),
                str(tree / "selfhost/src/nmain.dawn"),
                "--split", str(units_dir)], env=env)
    if emit.returncode != 0:
        raise SystemExit(f"FAIL: could not emit C for {out_bin.name}\n{emit.stdout[-3000:]}")
    srcs = sorted(units_dir.glob("tu*.c"))
    if not srcs:
        raise SystemExit(f"FAIL: emitc --split produced no tu*.c in {units_dir}")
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
    if need_net:
        net_rt = rt_dir / ("dawn_rt_net_kqueue.c" if sys.platform == "darwin" and (rt_dir / "dawn_rt_net_kqueue.c").is_file() else "dawn_rt_net_linux.c")
        if net_rt.is_file():
            srcs.append(net_rt)
    if need_domain and (rt_dir / "dawn_rt_domain.c").is_file():
        srcs.append(rt_dir / "dawn_rt_domain.c")
    hdr = (units_dir / "dawn_prog.h").read_bytes()
    rt_h_hasher = hashlib.sha256()
    for h in sorted(rt_dir.glob("*.h")):
        rt_h_hasher.update(b"R:" + h.name.encode("utf-8") + b"\0" + h.read_bytes() + b"\0")
    rt_hdr = rt_h_hasher.digest()
    base_h = hashlib.sha256(cc.encode() + b"\0" + " ".join(flags).encode() + b"\0" + hdr + b"\0" + rt_hdr).digest()
    cflags = [*flags, "-I", str(units_dir), "-I", str(ROOT / "runtime/c")]
    objs = []
    todo = []
    for src in srcs:
        body = src.read_bytes()
        key = hashlib.sha256(base_h + body).hexdigest()[:24]
        obj = obj_cache / f"{key}.o"
        objs.append(obj)
        if not obj.is_file():
            todo.append((len(body), src, obj))

    def compile_one(item):
        _, src, obj = item
        tmp_obj = obj.with_suffix(f".{os.getpid()}.tmp.o")
        res = run([cc, *cflags, "-c", str(src), "-o", str(tmp_obj)])
        if res.returncode != 0:
            tmp_obj.unlink(missing_ok=True)
            return f"C compile failed for {src.name}:\n{res.stdout[-3000:]}"
        os.replace(tmp_obj, obj)
        return None

    if todo:
        todo.sort(reverse=True)
        with ThreadPoolExecutor(max_workers=min(cc_jobs(), len(todo))) as pool:
            errs = [e for e in pool.map(compile_one, todo) if e]
        if errs:
            raise SystemExit("FAIL: " + "\n".join(errs))
    link = run([cc, *cflags, "-o", str(out_bin), *map(str, objs), str(rt_obj), "-lm"])
    if link.returncode != 0:
        raise SystemExit(f"FAIL: C link failed for {out_bin.name}\n{link.stdout[-3000:]}")
    shutil.rmtree(units_dir, ignore_errors=True)


def build(tree: Path, jar: Path) -> None:
    result = run([DAWN, "build", str(tree / "selfhost"), "-o", str(jar)])
    if result.returncode != 0:
        raise SystemExit(f"FAIL: could not build {jar.name}\n{result.stdout[-3000:]}")


def checked(jar: Path):
    env = dict(os.environ, DAWN_BIN=str(jar), DAWN_STD=str(ROOT / "std"))
    return run([sys.executable, str(HERE / "check.py")], env=env)


def checked_native(dawnc_bin: Path):
    env = dict(os.environ, DAWN_STD=str(ROOT / "std"))
    env.pop("DAWN_SEED_CHAIN", None)
    env.pop("DAWN_SEED", None)
    env.pop("DAWN_BIN", None)
    env.pop("DAWNC_BIN", None)
    return run([sys.executable, str(HERE / "check.py"), "--dawnc", str(dawnc_bin)], env=env)


def dumped(jar: Path, out: Path) -> str:
    out.mkdir()
    result = run(["java", "-XX:-UsePerfData", "-Xss512m", "-Xmx2g", "-jar", str(jar), "__lower", "--dump", str(out),
                  str(HERE / "corpus.dawn")], env=dict(os.environ, DAWN_STD=str(ROOT / "std")))
    if result.returncode != 0:
        raise SystemExit(f"FAIL: `__lower --dump` failed with {jar.name}\n{result.stdout[-3000:]}")
    return "".join(p.read_text(encoding="utf-8") for p in sorted(out.glob("*.core")))


def dumped_native(dawnc_bin: Path, out: Path) -> str:
    out.mkdir()
    env = dict(os.environ, DAWN_STD=str(ROOT / "std"))
    env.pop("DAWN_SEED_CHAIN", None)
    env.pop("DAWN_SEED", None)
    result = run([str(dawnc_bin), "__lower", "--dump", str(out),
                  str(HERE / "native_corpus.dawn")], env=env)
    if result.returncode != 0:
        raise SystemExit(f"FAIL: `dawnc __lower --dump` failed with {dawnc_bin.name}\n{result.stdout[-3000:]}")
    return "".join(p.read_text(encoding="utf-8") for p in sorted(out.glob("*.core")))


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

    failures = []
    with tempfile.TemporaryDirectory(prefix="dawn-core-sites-") as temp:
        temp = Path(temp)
        head = temp / "head"
        copy_tree(head, strip_java=bool(dawnc))
        cc = os.environ.get("CC") or "cc"
        flags = c_flags_for(cc) if dawnc else []
        rt_obj = temp / "dawn_rt_o0.o"
        obj_cache = temp / "obj-cache"
        if dawnc:
            obj_cache.mkdir()
            precompile_rt(cc, flags, rt_obj)
            positive = checked_native(Path(dawnc))
            if positive.returncode != 0:
                raise SystemExit(f"FAIL: positive control: check.py --dawnc is red on HEAD\n{positive.stdout[-3000:]}")
            print("OK: positive control, check.py --dawnc passes on an unmutated compiler", flush=True)
            head_dump = dumped_native(Path(dawnc), temp / "head-dump")
        else:
            head_jar = temp / "head.jar"
            build(head, head_jar)
            positive = checked(head_jar)
            if positive.returncode != 0:
                raise SystemExit(f"FAIL: positive control: check.py is red on HEAD\n{positive.stdout[-3000:]}")
            print("OK: positive control, check.py passes on an unmutated compiler", flush=True)
            head_dump = dumped(head_jar, temp / "head-dump")
        shutil.rmtree(head)
        for name, words in selected:
            tree = temp / name
            copy_tree(tree, strip_java=bool(dawnc))
            apply(name, tree)
            if dawnc:
                mutant_bin = temp / f"{name}.bin"
                build_native(dawnc, tree, mutant_bin, cc, flags, rt_obj, obj_cache)
                if words is None:
                    if dumped_native(mutant_bin, temp / f"{name}-dump") != head_dump:
                        print(f"OK: {name} changes the Core dump of the native corpus", flush=True)
                    else:
                        failures.append(f"{name}: the Core dump did not change")
                else:
                    result = checked_native(mutant_bin)
                    if result.returncode != 0 and any(w in result.stdout for w in words):
                        print(f"OK: {name} turns check.py --dawnc red ({' | '.join(words)})", flush=True)
                    else:
                        failures.append(f"{name}: check.py --dawnc did not fail with `{' | '.join(words)}`\n{result.stdout[-3000:]}")
                mutant_bin.unlink(missing_ok=True)
            else:
                jar = temp / f"{name}.jar"
                build(tree, jar)
                if words is None:
                    if dumped(jar, temp / f"{name}-dump") != head_dump:
                        print(f"OK: {name} changes the Core dump of the corpus", flush=True)
                    else:
                        failures.append(f"{name}: the Core dump did not change")
                else:
                    result = checked(jar)
                    if result.returncode != 0 and any(w in result.stdout for w in words):
                        print(f"OK: {name} turns check.py red ({' | '.join(words)})", flush=True)
                    else:
                        failures.append(f"{name}: check.py did not fail with `{' | '.join(words)}`\n{result.stdout[-3000:]}")
                jar.unlink(missing_ok=True)
            shutil.rmtree(tree)
    if failures:
        for f in failures:
            print("FAIL: " + f)
        sys.exit(1)
    mode = " (--dawnc)" if dawnc else ""
    print(f"OK: all {len(selected)} mutant(s) red{mode} ({time.monotonic() - started:.0f} s)")


if __name__ == "__main__":
    main()
