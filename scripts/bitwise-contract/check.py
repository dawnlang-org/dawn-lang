#!/usr/bin/env python3
"""Close the bitwise audit with independent values and compiling controls.

The host oracle is already consumed by runtime, comptime and LSP tests. Use
its exact integer vectors against the interpreter's private integer evaluator
and the independent reference too, without adding a production API or a
dependency between those packages. Scratch copies also keep every mutation
away from the checkout and regenerate the std embedding before building it.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import importlib.util
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
_SCRIPTS_DIR = str(Path(__file__).resolve().parents[1])
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)
from native_driver_contract import (  # noqa: E402
    compile_native_units_o0,
    ensure_default_native_dawnc,
    verify_native_dawnc,
)


def load(path):
    spec = importlib.util.spec_from_file_location(path.stem, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


ORACLE = load(ROOT / "scripts/fixed-ints/gen.py")
MUTATOR = Path(__file__).with_name("mutate.py")
NAMES = tuple(load(MUTATOR).MUTATIONS)

_WARM_LOCK = threading.Lock()
_WARM = None


def _available_cpus():
    try:
        return len(os.sched_getaffinity(0))
    except AttributeError:
        return os.cpu_count() or 1


def detect_jobs():
    raw = os.environ.get("DAWN_BITWISE_CONTRACT_JOBS", "").strip()
    if raw:
        try:
            jobs = int(raw)
        except ValueError:
            raise RuntimeError(f"DAWN_BITWISE_CONTRACT_JOBS must be a positive integer: {raw}")
        if jobs < 1:
            raise RuntimeError(f"DAWN_BITWISE_CONTRACT_JOBS must be >= 1: {raw}")
        return jobs
    return max(1, min(4, _available_cpus()))


def ensure_warm(dawnc_arg=None):
    global _WARM
    if _WARM is not None:
        return _WARM
    with _WARM_LOCK:
        if _WARM is not None:
            return _WARM
        raw = dawnc_arg if dawnc_arg is not None else os.environ.get("DAWNC_BIN", "").strip()
        resolved, _banner = (
            verify_native_dawnc(raw) if raw else ensure_default_native_dawnc(ROOT)
        )
        os.environ.pop("DAWN_SEED_CHAIN", None)
        os.environ.pop("DAWN_SEED", None)
        base_env = dict(os.environ, DAWN_STD=str(ROOT / "std"))
        base_env.pop("DAWN_SEED_CHAIN", None)
        base_env.pop("DAWN_SEED", None)
        _WARM = (Path(resolved), base_env)
        return _WARM


def run(args, *, expected=0, env=None):
    p = subprocess.run(list(map(str, args)), cwd=ROOT, env=env, capture_output=True, text=True, timeout=900)
    if expected is not None and p.returncode != expected:
        raise RuntimeError(f"{args[0]} exited {p.returncode}:\n{p.stdout[-6000:]}\n{p.stderr[-6000:]}")
    return p


def run_head(args, *, expected=0, tmp_dir=None, driver=None, skip_dep_reexec=False):
    head_bin, base_env = ensure_warm()
    use_bin = head_bin if driver is None else Path(driver)
    env = dict(base_env)
    if tmp_dir is not None:
        tdir = Path(tmp_dir)
        tdir.mkdir(parents=True, exist_ok=True)
        env["TMPDIR"] = str(tdir)
    cmd = [str(use_bin), *map(str, args)]
    return run(cmd, expected=expected, env=env)


def build_native_mutant(entry, out_bin, cc_cache, tmp_dir):
    units_dir = out_bin.with_suffix(".units")
    if units_dir.exists():
        shutil.rmtree(units_dir)
    run_head(["emitc", entry, "--split", units_dir, "--std", ROOT / "std"], tmp_dir=tmp_dir / "emitc")
    compile_native_units_o0(units_dir, out_bin, cc_cache, ROOT, jobs=2)


def dawn_list(xs):
    return "[" + ", ".join(map(str, xs)) + "]"


def build_cross_layer_pkg(work, package, src_dir, module):
    pkg_root = work / f"cross-{package}"
    packages = pkg_root / "packages"
    packages.mkdir(parents=True, exist_ok=True)
    (packages / "tileir").symlink_to(ROOT / "packages/tileir", target_is_directory=True)
    target = packages / package
    shutil.copytree(src_dir, target)
    tests = []
    for w in [8, 16, 32, 64]:
        counts, rows = ORACLE.bitwise_vectors(w, True)
        for i, (a, b, want) in enumerate(rows):
            tests.append(f'\ntest "closeout integer oracle i{w} row {i}" {{')
            if package == "tileinterp":
                tests.extend([
                    "  with_mem([@s] () => {",
                    "    for checks in [false, true] {",
                    "      let cx: Cx[s] = Cx { bufs = [], lens = [], written = mem.new(0), params = [], dtypes = [], bid = [0, 0, 0], grid = [1, 1, 1], ub = checks }",
                    "      var got: List[Int] = []",
                    f"      for n in {dawn_list(counts)} {{",
                    "        got = got ++ [" + ", ".join(
                        f'int_bin(cx, "{op}", {w}, {a}, {rhs})'
                        for op, rhs in [("andi", b), ("ori", b), ("xori", b), ("xori", -1),
                                        ("shli", "n"), ("shri", "n"), ("shru", "n")]) + "]",
                    "      }",
                    f"      assert got == {dawn_list(want)}",
                    "    }",
                    "  })",
                ])
            else:
                tests.append(f"  assert bitwise_ref_int({w}, [{a}], [{b}]) == {dawn_list(want[:4])}")
                shifts = [want[j * 7 + op] for op in [4, 5, 6] for j in range(len(counts))]
                tests.append(f"  assert shift_ref_int({w}, {dawn_list([a] * len(counts))}, {dawn_list(counts)}) == {dawn_list(shifts)}")
            tests.append("}")
    with (target / "src" / f"{module}.dawn").open("a") as f:
        f.write("\n".join(tests) + "\n")
    p = run_head(["test", "-O0", target], tmp_dir=pkg_root / "tmp", skip_dep_reexec=True)
    matched = [s for s in p.stdout.splitlines() if s.startswith("PASS  ") and "closeout integer oracle" in s]
    if len(matched) != 28:
        raise RuntimeError(f"{package}: expected 28 executed oracle tests:\n{p.stdout}")
    return (
        f"PASS {package}: 28 shared rows, 2156 integer expectations"
        + (", both UB modes" if package == "tileinterp" else "")
    )


def precompile_ubsan_rt(work, cc_map, pool):
    """Compile runtime/c/dawn_rt.c once per (compiler, opt) pair for reuse across UBSan legs."""
    rt_dir = work / "rt-ubsan-objs"
    rt_dir.mkdir(parents=True, exist_ok=True)
    keys = [(family, cc, opt) for family, cc in cc_map for opt in ("-O0", "-O2")]

    def compile_one(item):
        family, cc, opt = item
        obj = rt_dir / f"dawn_rt-{family}-{opt[1:]}.o"
        run([
            cc, "-std=c11", opt, "-fwrapv", "-fexceptions", "-fno-strict-aliasing", "-ffp-contract=off",
            "-fsanitize=undefined", "-fno-sanitize-recover=all", "-pthread",
            "-I", ROOT / "runtime/c", "-c", "-o", obj, ROOT / "runtime/c/dawn_rt.c",
        ])
        return (family, opt), obj

    return dict(pool.map(compile_one, keys))


def c_build(c, target, cc, opt, rt_obj=None):
    rt_in = rt_obj if rt_obj is not None else (ROOT / "runtime/c/dawn_rt.c")
    run([cc, "-std=c11", opt, "-fwrapv", "-fexceptions", "-fno-strict-aliasing", "-ffp-contract=off",
         "-fsanitize=undefined", "-fno-sanitize-recover=all", "-pthread",
         "-I", ROOT / "runtime/c", "-o", target, c, rt_in, "-lm"])


def run_ubsan_case(work, name, cc_map, rt_objs):
    source = ROOT / "scripts/spike-native" / name
    if not source.is_dir():
        source = source.with_suffix(".dawn")
    want = (ROOT / "scripts/spike-native" / f"{name}.expect").read_text()
    tdir = work / f"tmp-ubsan-{name}"
    if run_head(["run", "-O0", source], tmp_dir=tdir / "native").stdout != want:
        raise RuntimeError(f"{name}: native oracle mismatch")
    c = work / f"{name}.c"
    run_head(["emitc", source, "-o", c], tmp_dir=tdir / "emitc")
    lines = []
    for family, cc in cc_map:
        for opt in ["-O0", "-O2"]:
            target = work / f"{name}-{family}-{opt[1:]}"
            c_build(c, target, cc, opt, rt_obj=rt_objs.get((family, opt)))
            p = run([target])
            if p.stdout != want or p.stderr:
                raise RuntimeError(f"{name} {family} {opt}: oracle or UBSan mismatch:\n{p.stderr}")
            lines.append(f"PASS {name} {family} {opt} UBSan: exact oracle, empty stderr")
    return lines


def checker(driver, case, std, tmp_dir=None):
    p = run_head(
        ["__check", "--std", std, ROOT / "scripts/checker-corpus/cases" / case],
        driver=driver,
        tmp_dir=tmp_dir,
    )
    return "\n".join(s for s in p.stdout.splitlines() if s.startswith("D\t"))


PROBES = {
    "narrow-logical": ("i8", "i8.I8", "i8.to_int(a >>> n)", "i8.wrap(-1), 1", "127\n"),
    "negative-count": ("i8", "i8.I8", "i8.to_int(a << n)", "i8.wrap(1), -1", "-128\n"),
    "unsigned-right": ("u64", "u64.U64", "u64.to_int(a >> n)", "u64.MAX, 63", "1\n"),
    "c-truncation": ("i8", "i8.I8", "i8.to_int(a << n)", "i8.wrap(127), 7", "-128\n"),
}


def run_one_control(work, name, std, cases, rt_objs, cc_cache):
    tree = work / name
    res = run([sys.executable, "-B", ROOT / "scripts/native-source-tree.py", tree])
    entry = Path(res.stdout.strip().splitlines()[-1].strip())
    tdir = tree / "tmp"
    tdir.mkdir(parents=True, exist_ok=True)
    if name in PROBES:
        shutil.copytree(ROOT / "std", tree / "std", ignore=shutil.ignore_patterns("build", ".dawn"))
    run([sys.executable, MUTATOR, name, tree])
    if name in PROBES:
        (tree / "scripts").mkdir(exist_ok=True)
        shutil.copy(ROOT / "scripts/gen-stdsrc.py", tree / "scripts/gen-stdsrc.py")
        run([sys.executable, tree / "scripts/gen-stdsrc.py"])
    mutant_bin = tree / "dawnc-mutant"
    build_native_mutant(entry, mutant_bin, cc_cache, tdir)
    run_head(["--version"], driver=mutant_bin, tmp_dir=tdir / "ver")
    lines = []
    if name == "effect-forward":
        p = run_head(["test", "-O0", tree / "selfhost/src/check/checker.dawn"], expected=None,
                     driver=mutant_bin, tmp_dir=tdir / "test", skip_dep_reexec=True)
        marker = "FAIL  check/checker :: bitwise Int operators keep native TAST and Amount reduces before a count is checked"
        if p.returncode == 0 or marker not in p.stdout or "\nerror:" in p.stdout + p.stderr:
            raise RuntimeError(f"{name}: missed owning checker test:\n{p.stdout[-4000:]}")
    elif name not in PROBES:
        case = "binary_ops.dawn" if name == "int-trait" else "bitwise_ops.dawn"
        if checker(mutant_bin, case, std, tmp_dir=tdir / "check") == cases[case]:
            raise RuntimeError(f"{name}: checker corpus stayed green")
    else:
        mod, ty, expr, args, want = PROBES[name]
        source = tree / "probe.dawn"
        source.write_text(f"# Runtime operands prevent folding away the mutation.\nuse std/int/{mod}\n"
                          f"fn probe(a: {ty}, n: Int) -> Int = {expr}\n"
                          f'pub fn main() -> Unit !io = println(to_string(probe({args})))\n')
        if run_head(["run", "-O0", source], tmp_dir=tdir / "pos").stdout != want:
            raise RuntimeError(f"{name}: positive control failed")
        if name == "c-truncation":
            c, target = tree / "probe.c", tree / "probe.bin"
            run_head(["emitc", source, "-o", c], driver=mutant_bin, tmp_dir=tdir / "emitc")
            c_build(c, target, "gcc", "-O2", rt_obj=rt_objs.get(("gcc", "-O2")))
            p = run([target])
        else:
            p = run_head(["run", "-O0", "--std", tree / "std", source], driver=mutant_bin, tmp_dir=tdir / "mutrun")
        if p.stdout == want or p.stderr:
            raise RuntimeError(f"{name}: numerical control stayed green or crashed: {p}")
        lines.append(f"RED {name}: expected={want.strip()} actual={p.stdout.strip()}")
    lines.append(f"PASS mutant {name}: compiler built, owning check red")
    return lines


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--only", choices=NAMES)
    parser.add_argument("--values-only", action="store_true")
    parser.add_argument("--controls-only", action="store_true")
    parser.add_argument("--dawnc", default=None)
    args = parser.parse_args()
    head_bin, _ = ensure_warm(args.dawnc)
    jobs = detect_jobs()
    do_values = not args.only and not args.controls_only
    do_controls = not args.values_only
    selected_controls = [args.only] if args.only else (list(NAMES) if do_controls else [])

    clang = os.environ.get("DAWN_PINNED_CC") or shutil.which("clang-18")
    gcc = shutil.which("gcc")
    if do_values and (not clang or not gcc):
        raise RuntimeError("both gcc and pinned clang-18 are required")
    cc_map = [("gcc", gcc), ("clang", clang)] if do_values else ([("gcc", gcc)] if gcc else [])

    with tempfile.TemporaryDirectory(prefix="bitwise-contract-") as tmp:
        work = Path(tmp)
        cc_cache = work / "cc-cache"
        cc_cache.mkdir()
        with ThreadPoolExecutor(max_workers=jobs) as pool:
            rt_objs = {}
            if do_values:
                rt_objs = precompile_ubsan_rt(work, cc_map, pool)
            elif "c-truncation" in selected_controls and gcc:
                rt_objs = precompile_ubsan_rt(work, [("gcc", gcc)], pool)

            std = work / "prelude-only"
            cases = {}
            baseline_checker_fut = None
            if do_controls:
                std.mkdir()
                (std / "modules.txt").write_text("# Prelude-only checker control.\n")
                case_futs = {
                    case: pool.submit(checker, head_bin, case, std, work / f"tmp-base-{case}")
                    for case in ["binary_ops.dawn", "bitwise_ops.dawn"]
                }
                baseline_tree = work / "baseline-native-src"
                res = run([sys.executable, "-B", ROOT / "scripts/native-source-tree.py", baseline_tree])
                baseline_checker_fut = pool.submit(
                    run_head, ["test", "-O0", baseline_tree / "selfhost/src/check/checker.dawn"],
                    tmp_dir=work / "tmp-base-checker", skip_dep_reexec=True,
                )
                for case, fut in case_futs.items():
                    cases[case] = fut.result()

            # Schedule longest selfhost mutant builds first, alongside value legs,
            # then replay every PASS/RED line in exact registry/matrix order.
            control_futs = [
                (name, pool.submit(run_one_control, work, name, std, cases, rt_objs, cc_cache))
                for name in selected_controls
            ]
            cross_futs = []
            ubsan_futs = []
            if do_values:
                for package, src_dir, module in [
                    ("tileinterp", ROOT / "packages/tileinterp", "interp"),
                    ("tileref", ROOT / "packages/tileref", "ref"),
                ]:
                    cross_futs.append(pool.submit(build_cross_layer_pkg, work, package, src_dir, module))
                for name in ["bitwise_fixed", "int_edges"]:
                    ubsan_futs.append(pool.submit(run_ubsan_case, work, name, cc_map, rt_objs))

            for fut in cross_futs:
                print(fut.result(), flush=True)
            for fut in ubsan_futs:
                for line in fut.result():
                    print(line, flush=True)
            if baseline_checker_fut is not None:
                baseline_checker_fut.result()
            for _name, fut in control_futs:
                for line in fut.result():
                    print(line, flush=True)
    print("OK: bitwise closeout contract", flush=True)


if __name__ == "__main__":
    main()
