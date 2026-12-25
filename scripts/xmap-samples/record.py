#!/usr/bin/env python3
"""Run each compiler on the Playground's starter programs and keep what it said.

    python3 scripts/xmap-samples/record.py --samples DIR

The Playground's online compile view (docs/playground-compile-design.md)
pairs a visitor's code with the C and bytecode it compiles to, and a click on
a call lights the lines that call wrote. Two side tables know the answer, one
per backend, and each is its compiler's to say, never guessed here:

  - C: `dawn __emitc --map`, which says for each call of the Dawn source the
    lines of the C text it wrote and the columns on the last of them.
  - JVM: `dawn __emit --map`, which says the pc range of each call's bytecode;
    the listing is `javap -c -p -s` of the class, whose lines carry the pcs.

This script is the layer that *runs* them, and nothing else: the pairing is
packages/xmap's, so that the Playground's compile view, a Dawn process which
cannot start Python on a request, does it with the same code. What stays here
is what has to run a compiler and a JDK's `javap`: for each program one
directory holding `spec.txt` (what the program is: `packages/xmap`'s
`parse_spec` says the format), the C text (`out.c`), the two maps
(`c.dawnmap`, `jvm.dawnmap`) and the listing (`javap.txt`), plus
`programs.txt` naming the directories in order. scripts/xmap-samples/run.sh
holds each of them to a mapping with no gap.

This file began as site/explorer/record.py, the recorder of the static
explorer page, retired 2026-10-17 (docs/explorer-page-design.md); the page's
two programs and its Tile IR half went with it.
"""

from concurrent.futures import ThreadPoolExecutor
import importlib.util
from pathlib import Path
import os

# JVM sample recording and javap metadata; preserve the independent JVM consumer.
os.environ["DAWN_SEED_CHAIN"] = "jar"
import shutil
import subprocess
import sys
import tempfile
import threading

ROOT = Path(__file__).resolve().parents[2]
DAWN = os.environ.get("DAWN_BIN", str(ROOT / "bin" / "dawn"))

# The Playground's starter programs (site/play-ui/samples): the corpus the
# online compile view (docs/playground-compile-design.md) has to map with no
# gap.
#
# Every one of them. A sample that imports tileir is a project on the
# Playground (playground/src/play/exec.dawn's `wants_tileir` and
# `tile_manifest`): `src/main.dawn` beside a manifest whose only dependencies
# are packages/tileir, packages/tileref and packages/tileinterp, its module `main`. It is recorded
# the same way here, so the maps are the ones the Playground pairs. Until
# 2026-10-19 such a sample was left out, because xmap took the name of an
# infix operator on tiles (`a * b`, recorded as `impl mul` with its name at
# the `*`) for a gap (docs/playground-compile-design.md K8).
SAMPLES = [
    {"name": p.stem, "source": f"site/play-ui/samples/{p.name}"}
    for p in sorted((ROOT / "site" / "play-ui" / "samples").glob("*.dawn"))
]

# The text the Playground decides by, word for word (play/contract.dawn
# `wants_tileir`).
TILEIR_IMPORT = "use tileir/"


def fail(msg):
    print(f"scripts/xmap-samples/record.py: {msg}", file=sys.stderr)
    sys.exit(1)


_WARM_LOCK = threading.Lock()
_WARM = None


def _available_cpus():
    try:
        return len(os.sched_getaffinity(0))
    except AttributeError:
        return os.cpu_count() or 1


def detect_jobs():
    raw = os.environ.get("DAWN_XMAP_SAMPLES_JOBS", "").strip()
    if raw:
        try:
            jobs = int(raw)
        except ValueError:
            fail(f"DAWN_XMAP_SAMPLES_JOBS must be a positive integer: {raw}")
        if jobs < 1:
            fail(f"DAWN_XMAP_SAMPLES_JOBS must be >= 1: {raw}")
        return jobs
    return max(1, min(4, _available_cpus()))


def _std_embedded_matches():
    std_dir = ROOT / "std"
    embed_path = ROOT / "selfhost" / "src" / "embed" / "stdsrc.dawn"
    gen_path = ROOT / "scripts" / "gen-stdsrc.py"
    if not (std_dir / "modules.txt").is_file() or not embed_path.is_file() or not gen_path.is_file():
        return False
    spec = importlib.util.spec_from_file_location("_xmap_record_gen_stdsrc", gen_path)
    gen = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(gen)
    gen.STD = std_dir
    idx_text = (std_dir / "modules.txt").read_text(encoding="utf-8")
    names = gen.index_names(idx_text)
    files = ["modules.txt"] + [n + ".dawn" for n in names]
    embed_text = embed_path.read_text(encoding="utf-8")
    for fname in files:
        fpath = std_dir / fname
        if not fpath.is_file():
            return False
        snippet = f'name == "{fname}" {{\n    Some("{gen.esc(fpath.read_text(encoding="utf-8"))}")'
        if snippet not in embed_text:
            return False
    return f'"{gen.esc(gen.moved_rows(names))}"' in embed_text


def ensure_warm():
    global _WARM
    if _WARM is not None:
        return _WARM
    with _WARM_LOCK:
        if _WARM is not None:
            return _WARM
        env = dict(os.environ, DAWN_SEED_CHAIN="jar")
        run([DAWN, "--version"], env=env)
        if "DAWN_BIN" not in os.environ and (ROOT / "build" / "dawn-selfhost.jar").is_file():
            java_bin = run([DAWN], env={**env, "DAWN_LAUNCHER_PRINT_JAVA": "1"}).stdout.strip().splitlines()[-1].strip()
            run_env = dict(env)
            if _std_embedded_matches():
                run_env.pop("DAWN_STD", None)
            else:
                run_env["DAWN_STD"] = str(ROOT / "std")
            cmd_prefix = [
                java_bin, "-XX:-UsePerfData", "-Xss512m", "-Xmx2g",
                "-XX:+UseSerialGC", "-XX:TieredStopAtLevel=1",
                "-jar", str(ROOT / "build" / "dawn-selfhost.jar"),
            ]
            _WARM = (cmd_prefix, run_env, True)
        else:
            _WARM = ([DAWN], env, False)
        return _WARM


def run(cmd, cwd=ROOT, env=None):
    r = subprocess.run(cmd, capture_output=True, text=True, cwd=cwd, env=env)
    if r.returncode != 0:
        fail(f"`{' '.join(str(c) for c in cmd)}` failed:\n" + (r.stderr + r.stdout)[-3000:])
    return r


def run_dawn(args, tmp_dir):
    cmd_prefix, base_env, is_java = ensure_warm()
    env = dict(base_env, TMPDIR=str(tmp_dir))
    cmd = list(cmd_prefix)
    if is_java:
        cmd.insert(1, f"-Djava.io.tmpdir={tmp_dir}")
    return run(cmd + [str(a) for a in args], env=env)


def javap_binary():
    if os.environ.get("JAVAP"):
        return os.environ["JAVAP"]
    # the JDK bin/dawn runs on, found the way it finds it: an unmarked javap on
    # PATH may be another release, and its listing another format
    home = os.environ.get("JAVA_HOME", "")
    if not home:
        for pat in ("graalvm-*/Contents/Home", "graalvm-*"):
            hits = sorted((Path.home() / "tools").glob(pat))
            if hits:
                home = str(hits[0])
                break
    if home and (Path(home) / "bin" / "javap").exists():
        return str(Path(home) / "bin" / "javap")
    return "javap"


def target_of(prog, work):
    """The path `dawn __emitc/__emit` is given, and the module the code is in."""
    src = ROOT / prog["source"]
    if TILEIR_IMPORT in src.read_text(encoding="utf-8"):
        proj = work / "proj"
        (proj / "src").mkdir(parents=True)
        shutil.copy(src, proj / "src" / "main.dawn")
        (proj / "dawn.toml").write_text(
            f'schema = 1\nname = "tile"\nversion = "0.0.0"\n\n[deps]\n'
            f'tileir = "{ROOT / "packages/tileir"}"\ntileref = "{ROOT / "packages/tileref"}"\n'
            f'tileinterp = "{ROOT / "packages/tileinterp"}"\n',
            encoding="utf-8",
        )
        return proj, "main"
    one = work / src.name
    shutil.copy(src, one)
    return one, src.stem


def write_raw(prog, outdir):
    """One program's directory: its spec and what the compilers said of it."""
    d = outdir / prog["name"]
    d.mkdir(parents=True)
    with tempfile.TemporaryDirectory(prefix="xmap-samples.") as w:
        work = Path(w)
        target, module = target_of(prog, work)
        run_dawn(["__emitc", str(target), "-o", str(d / "out.c"), "--map", str(d / "c.dawnmap")], work)
        run_dawn(["__emit", str(target), "-o", str(work / "classes"), "--map", str(d / "jvm.dawnmap")], work)
        listing = run([javap_binary(), "-J-XX:-UsePerfData", "-c", "-p", "-s", str(work / "classes" / f"{module}.class")]).stdout
    (d / "javap.txt").write_text(listing, encoding="utf-8")
    spec = [f"source {prog['source']}", f"module {module}"]
    (d / "spec.txt").write_text("\n".join(spec) + "\n", encoding="utf-8")


def main_raw(out, progs):
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    ensure_warm()
    workers = detect_jobs()
    # Each program is its own pair of compiler runs and its own directory, so
    # they run concurrently in a bounded worker pool while preserving exact
    # output and programs.txt ordering.
    with ThreadPoolExecutor(max_workers=workers) as pool:
        for prog, _ in zip(progs, pool.map(lambda p: write_raw(p, out), progs)):
            print(f"xmap-samples: {prog['name']}: recorded")
    names = [p["name"] for p in progs]
    (out / "programs.txt").write_text("\n".join(names) + "\n", encoding="utf-8")


def main():
    args = sys.argv[1:]
    if len(args) == 2 and args[0] == "--samples":
        main_raw(Path(args[1]), SAMPLES)
    else:
        fail("usage: record.py --samples DIR")


if __name__ == "__main__":
    main()
