#!/usr/bin/env python3
"""Each way of getting a call site wrong turns its owning check red.

    ./scripts/core-sites/run.py

check.py beside this file holds Core's call sites to the parser's call nodes.
A rule that has never been seen red is a claim, so mutate.py puts back one
defect per rule in a private copy of the compiler, a jar is built from the
copy, and the rule has to fail on it in its own words:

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

The positive control runs first: a jar built from an unmutated copy passes
check.py, so a red mutant is not a harness that is always red. Every mutant
is also required to compile, since one that does not proves nothing.

Wall clock is a few minutes, one compiler build per mutant; it is not a push
gate. mutation-anchor-preflight.py proves every anchor in mutate.py matches
exactly once, on every push and without building anything.
"""

import os
from pathlib import Path
import runpy
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
HERE = ROOT / "scripts" / "core-sites"
_SCRIPTS_DIR = str(Path(__file__).resolve().parents[1])
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)
from native_driver_contract import (  # noqa: E402
    compile_native_units_o0,
    ensure_default_native_dawnc,
    verify_native_dawnc,
)

EXPECT = {
    "absolute": ("is no call the parser sees", "fall in no function of the file"),
    "nlo": ("has its name at",),
    "rc-drops-site": ("has no site",),
    "dump-prints": None,
}


def run(cmd, env=None, timeout=1800):
    return subprocess.run(cmd, cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, timeout=timeout)


def resolve_host_dawnc() -> str:
    raw = os.environ.get("DAWNC_BIN", "").strip()
    resolved, _banner = (
        verify_native_dawnc(raw) if raw else ensure_default_native_dawnc(ROOT)
    )
    os.environ.pop("DAWN_SEED_CHAIN", None)
    os.environ.pop("DAWN_SEED", None)
    return resolved


def copy_tree(dest: Path) -> Path:
    res = run([sys.executable, "-B", str(ROOT / "scripts/native-source-tree.py"), str(dest)])
    if res.returncode != 0:
        raise SystemExit(f"FAIL: native-source-tree.py failed\n{res.stdout[-3000:]}")
    return Path(res.stdout.strip().splitlines()[-1].strip())


def build_native(host_dawnc: str, entry: Path, out_bin: Path, cc_cache: Path) -> None:
    units_dir = out_bin.with_suffix(".units")
    if units_dir.exists():
        shutil.rmtree(units_dir)
    emit = run([host_dawnc, "emitc", str(entry), "--split", str(units_dir),
                "--std", str(ROOT / "std")])
    if emit.returncode != 0:
        raise SystemExit(f"FAIL: could not emit C for {out_bin.name}\n{emit.stdout[-3000:]}")
    try:
        compile_native_units_o0(units_dir, out_bin, cc_cache, ROOT)
    except RuntimeError as exc:
        raise SystemExit(f"FAIL: could not compile {out_bin.name}\n{exc}")


def checked(dawnc_bin: Path):
    env = dict(os.environ, DAWN_STD=str(ROOT / "std"))
    env.pop("DAWN_SEED_CHAIN", None)
    env.pop("DAWN_SEED", None)
    env.pop("DAWNC_BIN", None)
    return run([sys.executable, str(HERE / "check.py"), "--dawnc", str(dawnc_bin)], env=env)


def dumped(dawnc_bin: Path, out: Path) -> str:
    out.mkdir()
    env = dict(os.environ, DAWN_STD=str(ROOT / "std"))
    env.pop("DAWN_SEED_CHAIN", None)
    env.pop("DAWN_SEED", None)
    # Use native_corpus.dawn (pure Dawn) so `__lower --dump` runs natively
    # without `use java` (corpus.dawn beside this file imports java.lang.Math).
    result = run([str(dawnc_bin), "__lower", "--dump", str(out),
                  str(HERE / "native_corpus.dawn")], env=env)
    if result.returncode != 0:
        raise SystemExit(f"FAIL: `__lower --dump` failed with {dawnc_bin.name}\n{result.stdout[-3000:]}")
    return "".join(p.read_text(encoding="utf-8") for p in sorted(out.glob("*.core")))


def main() -> None:
    started = time.monotonic()
    mutations = runpy.run_path(str(HERE / "mutate.py"))
    registry, apply = mutations["MUTATIONS"], mutations["apply"]
    if set(registry) != set(EXPECT):
        raise SystemExit(f"FAIL: mutate.py and run.py disagree about {sorted(set(registry) ^ set(EXPECT))}")
    host_dawnc = resolve_host_dawnc()
    failures = []
    with tempfile.TemporaryDirectory(prefix="dawn-core-sites-") as temp:
        temp = Path(temp)
        cc_cache = temp / "cc-cache"
        cc_cache.mkdir()
        head_bin = Path(host_dawnc)
        positive = checked(head_bin)
        if positive.returncode != 0:
            raise SystemExit(f"FAIL: positive control: check.py is red on HEAD\n{positive.stdout[-3000:]}")
        print("OK: positive control, check.py passes on an unmutated compiler", flush=True)
        head_dump = dumped(head_bin, temp / "head-dump")
        for name, words in EXPECT.items():
            tree = temp / name
            entry = copy_tree(tree)
            apply(name, tree)
            mutant_bin = temp / f"{name}.dawnc"
            build_native(host_dawnc, entry, mutant_bin, cc_cache)
            if words is None:
                if dumped(mutant_bin, temp / f"{name}-dump") != head_dump:
                    print(f"OK: {name} changes the Core dump of the corpus", flush=True)
                else:
                    failures.append(f"{name}: the Core dump did not change")
            else:
                result = checked(mutant_bin)
                if result.returncode != 0 and any(w in result.stdout for w in words):
                    print(f"OK: {name} turns check.py red ({' | '.join(words)})", flush=True)
                else:
                    failures.append(f"{name}: check.py did not fail with `{' | '.join(words)}`\n{result.stdout[-3000:]}")
            shutil.rmtree(tree)
            mutant_bin.unlink(missing_ok=True)
            shutil.rmtree(mutant_bin.with_suffix(".units"), ignore_errors=True)
    if failures:
        for f in failures:
            print("FAIL: " + f)
        sys.exit(1)
    print(f"OK: all {len(EXPECT)} mutants red ({time.monotonic() - started:.0f} s)")


if __name__ == "__main__":
    main()
