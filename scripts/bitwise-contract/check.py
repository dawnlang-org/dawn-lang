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

# JVM C emitter and independent native oracle; keep this consumer independent of the default chain.
os.environ["DAWN_SEED_CHAIN"] = "jar"
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
DAWN = ROOT / "bin/dawn"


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


def ensure_warm():
    global _WARM
    if _WARM is not None:
        return _WARM
    with _WARM_LOCK:
        if _WARM is not None:
            return _WARM
        env = dict(os.environ, DAWN_SEED_CHAIN="jar")
        run([DAWN, "--version"], env=env)
        java_proc = run([DAWN], env={**env, "DAWN_LAUNCHER_PRINT_JAVA": "1"})
        java_bin = java_proc.stdout.strip().splitlines()[-1].strip()
        head_jar = ROOT / "build/dawn-selfhost.jar"
        base_env = dict(env, DAWN_STD=str(ROOT / "std"))
        _WARM = (java_bin, head_jar, base_env)
        return _WARM


def run(args, *, expected=0, env=None):
    p = subprocess.run(list(map(str, args)), cwd=ROOT, env=env, capture_output=True, text=True, timeout=900)
    if expected is not None and p.returncode != expected:
        raise RuntimeError(f"{args[0]} exited {p.returncode}:\n{p.stdout[-6000:]}\n{p.stderr[-6000:]}")
    return p


def run_head(args, *, expected=0, tmp_dir=None, jar=None, skip_dep_reexec=False):
    java_bin, head_jar, base_env = ensure_warm()
    use_jar = head_jar if jar is None else jar
    env = dict(base_env)
    cmd = [
        java_bin, "-XX:-UsePerfData", "-Xss512m", "-Xmx2g",
        "-XX:+UseSerialGC", "-XX:TieredStopAtLevel=1",
    ]
    if tmp_dir is not None:
        tdir = Path(tmp_dir)
        tdir.mkdir(parents=True, exist_ok=True)
        env["TMPDIR"] = str(tdir)
        cmd.append(f"-Djava.io.tmpdir={tdir}")
    if skip_dep_reexec and "DAWN_SELFHOST_CP" not in env:
        env["DAWN_SELFHOST_CP"] = ""
    cmd.extend(["-jar", str(use_jar), *map(str, args)])
    return run(cmd, expected=expected, env=env)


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
    p = run_head(["test", target], tmp_dir=pkg_root / "tmp", skip_dep_reexec=True)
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
    if run_head(["run", source], tmp_dir=tdir / "jvm").stdout != want:
        raise RuntimeError(f"{name}: JVM oracle mismatch")
    c = work / f"{name}.c"
    run_head(["__emitc", source, "-o", c], tmp_dir=tdir / "emitc")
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


def checker(jar, case, std, tmp_dir=None):
    p = run_head(
        ["__check", "--std", std, ROOT / "scripts/checker-corpus/cases" / case],
        jar=jar,
        tmp_dir=tmp_dir,
    )
    return "\n".join(s for s in p.stdout.splitlines() if s.startswith("D\t"))


PROBES = {
    "narrow-logical": ("i8", "i8.I8", "i8.to_int(a >>> n)", "i8.wrap(-1), 1", "127\n"),
    "negative-count": ("i8", "i8.I8", "i8.to_int(a << n)", "i8.wrap(1), -1", "-128\n"),
    "unsigned-right": ("u64", "u64.U64", "u64.to_int(a >> n)", "u64.MAX, 63", "1\n"),
    "c-truncation": ("i8", "i8.I8", "i8.to_int(a << n)", "i8.wrap(127), 7", "-128\n"),
}


def run_one_control(work, name, std, cases, rt_objs):
    tree = work / name
    tdir = tree / "tmp"
    tdir.mkdir(parents=True, exist_ok=True)
    for part in ["selfhost", "compiler-plan", "std"]:
        shutil.copytree(ROOT / part, tree / part, ignore=shutil.ignore_patterns("build", ".dawn"))
    run([sys.executable, "-B", ROOT / "scripts/native-source-tree.py", "--link-compiler-packages", tree])
    run([sys.executable, MUTATOR, name, tree])
    if name in PROBES:
        (tree / "scripts").mkdir()
        shutil.copy(ROOT / "scripts/gen-stdsrc.py", tree / "scripts/gen-stdsrc.py")
        run([sys.executable, tree / "scripts/gen-stdsrc.py"])
    jar = tree / "compiler.jar"
    run_head(["build", tree / "selfhost", "-o", jar], tmp_dir=tdir / "build")
    run_head(["--version"], jar=jar, tmp_dir=tdir / "ver")
    lines = []
    if name == "effect-forward":
        checker_test = tree / "selfhost/src/check/checker.test.dawn"
        if not checker_test.exists():
            checker_test = tree / "selfhost/src/check/checker.dawn"
        p = run_head(["test", checker_test], expected=None,
                     tmp_dir=tdir / "test", skip_dep_reexec=True)
        owner = "bitwise Int operators keep native TAST and Amount reduces before a count is checked"
        found = (
            f"FAIL  {owner}" in p.stdout
            or f"FAIL  check/checker :: {owner}" in p.stdout
            or f"FAIL  check/checker$test :: {owner}" in p.stdout
        )
        if p.returncode == 0 or not found or "\nerror:" in p.stdout + p.stderr:
            raise RuntimeError(f"{name}: missed owning checker test:\n{p.stdout[-4000:]}")
    elif name not in PROBES:
        case = "binary_ops.dawn" if name == "int-trait" else "bitwise_ops.dawn"
        if checker(jar, case, std, tmp_dir=tdir / "check") == cases[case]:
            raise RuntimeError(f"{name}: checker corpus stayed green")
    else:
        mod, ty, expr, args, want = PROBES[name]
        source = tree / "probe.dawn"
        source.write_text(f"# Runtime operands prevent folding away the mutation.\nuse std/int/{mod}\n"
                          f"fn probe(a: {ty}, n: Int) -> Int = {expr}\n"
                          f'pub fn main() -> Unit !io = println(to_string(probe({args})))\n')
        if run_head(["run", source], tmp_dir=tdir / "pos").stdout != want:
            raise RuntimeError(f"{name}: positive control failed")
        if name == "c-truncation":
            c, target = tree / "probe.c", tree / "probe.bin"
            run_head(["__emitc", source, "-o", c], jar=jar, tmp_dir=tdir / "emitc")
            c_build(c, target, "gcc", "-O2", rt_obj=rt_objs.get(("gcc", "-O2")))
            p = run([target])
        else:
            p = run_head(["run", "--std", tree / "std", source], jar=jar, tmp_dir=tdir / "mutrun")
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
    args = parser.parse_args()
    ensure_warm()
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
                    case: pool.submit(checker, ROOT / "build/dawn-selfhost.jar", case, std, work / f"tmp-base-{case}")
                    for case in ["binary_ops.dawn", "bitwise_ops.dawn"]
                }
                baseline_checker_fut = pool.submit(
                    run_head, ["test", ROOT / "selfhost/src/check/checker.dawn"],
                    tmp_dir=work / "tmp-base-checker", skip_dep_reexec=True,
                )
                for case, fut in case_futs.items():
                    cases[case] = fut.result()

            # Schedule longest selfhost mutant builds first, alongside value legs,
            # then replay every PASS/RED line in exact registry/matrix order.
            control_futs = [
                (name, pool.submit(run_one_control, work, name, std, cases, rt_objs))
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
