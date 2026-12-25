#!/usr/bin/env python3
"""Compare warm sessions with the frozen cold loop and prove real cache hits.

The session reuses a module's step when its input and what it read of the
carry it enters with are unchanged (docs/lsp-module-memo-design.md): the
surfaces its `use` lines name, the program-wide impl table, and the intern
table for digest collisions. The mutants below each weaken one part of that
rule, the early cutoff that lets an edited module's importers keep their steps
(and the order and grafted tables its export surface is compared by), the
position view rebuilt around reused steps, or the export surface the
comparison reads. Each mutation is built
before either owning assertion is evaluated. Runtime linkage errors and
timeouts never substitute for a cache-contract failure.

`--shards N --shard I` splits the engine mutants by index modulo N.
The no-flag invocation is unchanged:
one positive subject and all engine mutants, in the order of its group in mutate.py.
"""
import argparse
import os
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys
import tempfile
import time

from cold import ROOT, HERE, OWNER, apply, edit, install_probe, owned, run, run_in_slots


def owning_assertion(output):
    return bool(re.search(
        r"^FAIL\s+contract/module_memo :: module memo [^\n]*\n\s+assertion failed:", output, re.M))


def semantic_assertion(output):
    return bool(re.search(
        r"^FAIL\s+(?:reference :: )?" + re.escape(OWNER) + r"(?: \(case \d+\)|\n\s+assertion failed: SEMANTIC_MISMATCH: case \d+)",
        output, re.M))


def semantic_passed(output):
    return bool(re.search(r"^PASS\s+(?:reference :: )?" + re.escape(OWNER) + r"$", output, re.M))


def parse_memo_test_names(source):
    names = re.findall(r'^test\s+"([^"]+)"\s*\{', source, re.M)
    if not names:
        raise RuntimeError("No test blocks found in selfhost/src/contract/module_memo.dawn")
    return names


def oracle_wrapper_java(test_names):
    quoted = ",\n        ".join(
        '"' + n.replace("\\", "\\\\").replace('"', '\\"') + '"' for n in test_names
    )
    return '''package contract;

import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.util.Arrays;

/**
 * In-process companion driver for SemanticSnapshot and contract/module_memo
 * used by module-memo.py so each subject compiles the mutated selfhost closure
 * once instead of twice, keeps dawn$pkg$selfhost.* class names for
 * SemanticSnapshot, and executes only the 19 semantic comparisons plus all
 * module_memo tests instead of unrelated selfhost unit tests.
 */
public final class ModuleMemoOracle {
    private static final String[] MEMO_TESTS = new String[] {
        ''' + quoted + '''
    };

    private static void selfTest() throws ReflectiveOperationException {
        if (!SemanticSnapshot.same(new Object[]{new long[]{1, 2}, "x", null},
                  new Object[]{new long[]{1, 2}, "x", null})
                || SemanticSnapshot.same(new Object[]{new long[]{1, 2}}, new Object[]{new long[]{1, 3}})
                || SemanticSnapshot.same(new long[]{1}, new long[]{1, 2})
                || SemanticSnapshot.same(null, "x") || SemanticSnapshot.same(0.0, -0.0)
                || SemanticSnapshot.same(Double.longBitsToDouble(0x7ff8000000000001L),
                        Double.longBitsToDouble(0x7ff8000000000002L))) {
            throw new AssertionError("Structural comparator control failed");
        }
        Object[] a = new Object[2];
        Object[] b = new Object[2];
        a[0] = a;
        b[0] = b;
        a[1] = 1L;
        b[1] = 1L;
        if (!SemanticSnapshot.same(a, b)) throw new AssertionError("Cycle equality control failed");
        b[1] = 2L;
        if (SemanticSnapshot.same(a, b)) throw new AssertionError("Cycle inequality control failed");
        try {
            SemanticSnapshot.same(new Object(), new Object());
            throw new AssertionError("Unknown host object was accepted");
        } catch (IllegalArgumentException expected) {
            // Unknown capabilities cannot silently compare equal.
        }
    }

    public static long verify() {
        try {
            selfTest();
            Class<?> reference = Class.forName("dawn$pkg$selfhost.contract.reference");
            Object samples = reference.getMethod("samples").invoke(null);
            Method count = Arrays.stream(reference.getMethods())
                    .filter(m -> m.getName().equals("sample_count")).findFirst().orElseThrow();
            Method at = Arrays.stream(reference.getMethods())
                    .filter(m -> m.getName().equals("sample_at")).findFirst().orElseThrow();
            long length = (Long) count.invoke(null, samples);
            if (length != 19) throw new AssertionError("Expected 19 full-product pairs, got " + length);
            for (int i = 0; i < length; i++) {
                Object pair = at.invoke(null, samples, (long) i);
                Object a = pair.getClass().getField("old").get(pair);
                Object b = pair.getClass().getField("current").get(pair);
                if (!SemanticSnapshot.same(a, b)) {
                    return (long) i;
                }
            }
            return -1L;
        } catch (RuntimeException | Error e) {
            throw e;
        } catch (Throwable t) {
            throw new RuntimeException("oracle failure: " + t, t);
        }
    }

    public static long runMemoTests() {
        try {
            Class<?> cls = Class.forName("dawn$pkg$selfhost.contract.module_memo");
            Method[] methods = new Method[MEMO_TESTS.length];
            for (int i = 0; i < MEMO_TESTS.length; i++) {
                methods[i] = cls.getMethod("dawn$test$" + i);
            }
            try {
                cls.getMethod("dawn$test$" + MEMO_TESTS.length);
                throw new AssertionError("module_memo emitted more tests than parsed (" + MEMO_TESTS.length + ")");
            } catch (NoSuchMethodException expected) {
                // Exact test count verified.
            }
            long failed = 0;
            for (int i = 0; i < MEMO_TESTS.length; i++) {
                String label = "contract/module_memo :: " + MEMO_TESTS[i];
                try {
                    methods[i].invoke(null);
                    System.out.println("PASS  " + label);
                } catch (InvocationTargetException ite) {
                    Throwable cause = ite.getCause() != null ? ite.getCause() : ite;
                    System.out.println("FAIL  " + label);
                    String msg = cause.getMessage();
                    if (msg != null) {
                        for (String line : msg.split("\\n", -1)) {
                            System.out.println("      " + line);
                        }
                    } else {
                        System.out.println("      " + cause.getClass().getName());
                    }
                    failed++;
                }
            }
            return failed;
        } catch (RuntimeException | Error e) {
            throw e;
        } catch (Throwable t) {
            throw new RuntimeException("memo runner failure: " + t, t);
        }
    }
}
'''


def check_cli():
    """Exercise actual CLI parsing and current-source partitions without a compiler."""
    cases = [
        (['--shards', '0'], 2, 'require --shards >= 1'),
        (['--shards', '2', '--shard', '-1'], 2, 'require --shards >= 1'),
        (['--shards', '2', '--shard', '2'], 2, 'require --shards >= 1'),
        (['--shards', '30', '--shard', '29'], 2, 'selected shard has no engine mutants'),
        (['--shards', '30', '--check-shards'], 2, 'every shard must contain engine mutants'),
    ]
    for count in [1, 2, 3]:
        cases.append((['--shards', str(count), '--check-shards'], 0, 'unique mutants; disjoint shard sizes'))
    for args, expected, message in cases:
        result = subprocess.run([sys.executable, __file__, *args], text=True,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if result.returncode != expected or message not in result.stdout:
            raise RuntimeError(f'CLI contract failed for {args}: {result.stdout}')
    print(f'OK: module memo shard CLI contracts ({len(cases)} cases)')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--shards', type=int, default=1)
    parser.add_argument('--shard', type=int, default=0)
    parser.add_argument('--check-shards', action='store_true',
                        help='validate mutation anchors and complete disjoint shard coverage without compiling')
    parser.add_argument('--self-test', action='store_true', help='check shard CLI contracts without compiling')
    args = parser.parse_args()
    if args.self_test:
        check_cli()
        return
    if args.shards < 1 or not 0 <= args.shard < args.shards:
        parser.error('require --shards >= 1 and 0 <= --shard < --shards')
    started = time.monotonic()
    assert owning_assertion("FAIL  contract/module_memo :: module memo control\n      assertion failed: expected hit\n")
    assert not owning_assertion("FAIL  contract/module_memo :: module memo control\n      NoSuchMethodError\n")
    assert not owning_assertion("FAIL  elsewhere :: module memo control\n      assertion failed: x\n")
    assert semantic_assertion(f"FAIL  {OWNER}\n      assertion failed: SEMANTIC_MISMATCH: case 0\n")
    assert not semantic_assertion(f"FAIL  {OWNER}\n      NoSuchMethodError\n")
    assert semantic_passed(f"PASS  {OWNER}\n")
    reference = (HERE / "reference-tests.dawn.txt").read_text()
    reference = edit(reference, "use std/io\n",
                     "use std/io\nuse driver/incremental\n")
    # both calls below are replaced, and an import nothing uses is an error
    reference = edit(reference, "LocDiag, analyze_program, analyze_reference}",
                     "LocDiag, analyze_reference}")
    reference = edit(reference, "    for loaded in cases {\n      for opts in [ct_default(), ct_fuel(0)] {",
                     "    for opts in [ct_default(), ct_fuel(0)] {\n"
                     "      var owner = incremental.new(std, opts, jsig_refused(), 100)\n"
                     "      for loaded in cases {")
    reference = edit(reference,
                     "        let current = analyze_program(loaded, std, opts, jsig_refused())",
                     "        let first = incremental.analyze(owner, loaded)\n"
                     "        let warm = incremental.analyze(first.session, loaded)\n"
                     "        owner = warm.session\n"
                     "        let current = warm.program")
    reference = edit(reference,
                     "    let current = analyze_program(loaded, std, ct_default(), jsig_refused())",
                     "    let owner = incremental.new(std, ct_default(), jsig_refused(), 100)\n"
                     "    let first = incremental.analyze(owner, loaded)\n"
                     "    let current = incremental.analyze(first.session, loaded).program")
    engine = "selfhost/src/driver/incremental.dawn"
    checker = "selfhost/src/check/checker.dawn"
    originals = {path: (ROOT / path).read_text() for path in (engine, checker)}
    # The engine mutants are the module-memo group of mutate.py, where the
    # preflight proves their anchors before any build; their order there is
    # the shard assignment below.
    group = owned(runpy.run_path(str(HERE / "mutate.py"))["MUTATIONS"], "module-memo")
    variants = [(name, edits[0][0], edits) for name, edits in group.items()]
    # Every anchor is applied in every shard, before anything is built. The edits
    # are string replacements and cost nothing, so a shard that builds four
    # mutants still refuses a subject whose anchor has drifted under it, which is
    # the failure this family exists to catch and the one a partial run would
    # otherwise hide until some other shard happened to run.
    mutants = [(name, path, apply(originals[path], edits, path)) for name, path, edits in variants]
    names = [name for name, _, _ in mutants]
    if len(set(names)) != len(names):
        raise RuntimeError('Duplicate engine mutant identity')
    if args.check_shards:
        partitions = [names[index::args.shards] for index in range(args.shards)]
        if any(not partition for partition in partitions):
            parser.error('every shard must contain engine mutants')
        covered = [name for partition in partitions for name in partition]
        if len(covered) != len(names) or set(covered) != set(names):
            raise RuntimeError('Shard coverage is incomplete or duplicated')
        print(f'OK: {len(names)} unique mutants; disjoint shard sizes ' +
              ', '.join(str(len(partition)) for partition in partitions))
        return
    selected = [mutant for index, mutant in enumerate(mutants) if index % args.shards == args.shard]
    if not selected:
        parser.error('the selected shard has no engine mutants')
    # The positive subject runs in shard 0 only, and that is a measurement
    # rather than a preference. The subjects cost the same as each other
    # (24.3 to 24.4s each of shard 0's 122.52s, measured locally at loadavg
    # 3.5 to 4.9 on 2026-09-13, and 67s each under a loaded sweep), so on a
    # runner a subject is prefix's observed 497s over thirteen, about 38s.
    # Rerunning the positive in each shard would take the other two shards
    # from 153s to 191s, and the only two jobs with room for a shard at all
    # sit at 758s and 736s: 949s and 927s, both past the 920s of the longest
    # job in that run and one of them within a second of the 950s pole.
    #
    # What a positive-less shard still has: its own acceptance predicate is
    # self-tested above (a named assertion is accepted, a linkage error and a
    # foreign owner are not), every subject in it must still build or the
    # shard raises, and a mutant that dies any way other than the two named
    # assertions is refused by the `oracle execution failed` branch below
    # rather than counted, so a broken oracle has to be broken into reporting
    # one specific assertion to be invisible. What it does not have is the one
    # thing only an unmutated subject can show, that those assertions are not
    # stuck on FAIL. That is a property of the tree and not of the shard: it is
    # established once per run by shard 0, over the same commit, and a run
    # whose oracle is broken goes red there.
    #
    # 2026-10-19: gates.yml runs six shards, not three (25 mutants at about
    # 56s each on a runner, see the note above incremental-memo-1). The
    # argument is the same with six: shard 0 is two subjects longer than
    # the others, and repeating the positive in each would add five.
    subjects = ([("positive", engine, originals[engine])] if args.shard == 0 else []) + selected
    ref_loop = (HERE / "reference-loop.dawn.txt").read_text()
    memo_source = (ROOT / "selfhost/src/contract/module_memo.dawn").read_text()
    memo_test_names = parse_memo_test_names(memo_source)
    fixture_test_companion = (
        'use java "contract.ModuleMemoOracle"\n\n'
        f'test "{OWNER}" {{\n'
        '  let mismatch = ModuleMemoOracle.verify()\n'
        '  if mismatch >= 0 {\n'
        '    panic("assertion failed: SEMANTIC_MISMATCH: case " ++ to_string(mismatch))\n'
        '  }\n'
        '}\n\n'
        'test "module memo test suite" {\n'
        '  let failed = ModuleMemoOracle.runMemoTests()\n'
        '  if failed > 0 {\n'
        '    panic("module memo suite failed")\n'
        '  }\n'
        '}\n'
    )
    with tempfile.TemporaryDirectory(prefix="dawn-module-memo-reference-") as temp:
        base = Path(temp)
        classes = base / "classes"
        classes.mkdir()
        oracle_wrapper = base / "ModuleMemoOracle.java"
        oracle_wrapper.write_text(oracle_wrapper_java(memo_test_names))
        subprocess.run(["javac", "--release", "21", "-d", str(classes),
                        str(HERE / "SemanticSnapshot.java"), str(oracle_wrapper)], check=True)
        oracle = base / "snapshot.jar"
        subprocess.run(["jar", "cf", str(oracle), "-C", str(classes), "."], check=True)

        def init_slot(slot_root):
            fixture = install_probe(slot_root, {"reference": reference})
            # Import both contract/reference and contract/module_memo from the
            # fixture entry, and drive both via the fixture's companion
            # main.test.dawn so selfhost keeps its dawn$pkg$selfhost.* package
            # names (required by SemanticSnapshot), compiles once instead of
            # twice per subject, and runs only the 19 full-product comparisons
            # plus all module_memo tests (not unrelated selfhost unit tests).
            memo_path = slot_root / "selfhost/src/contract/module_memo.dawn"
            memo_path.write_text(
                memo_path.read_text() + "\npub fn _memo_suite_anchor() -> Unit = ()\n"
            )
            (fixture / "src/main.dawn").write_text(
                "use compiler/contract/reference\n"
                "use compiler/contract/module_memo\n\n"
                "pub fn main() -> Unit !io = {\n"
                "  module_memo._memo_suite_anchor()\n"
                "  reference.main()\n"
                "}\n"
            )
            (fixture / "src/main.test.dawn").write_text(fixture_test_companion)
            driver = slot_root / "selfhost/src/driver/analyze.dawn"
            driver.write_text(driver.read_text() + "\n" + ref_loop)
            slot_tmp = slot_root / ".tmp"
            slot_tmp.mkdir(parents=True, exist_ok=True)
            return slot_root, fixture / "src/main.test.dawn", slot_tmp

        subject_items = [(idx, name, path, source) for idx, (name, path, source) in enumerate(subjects)]

        def run_subject(ctx, item):
            slot_root, test_entry, slot_tmp = ctx
            idx, _name, path, source = item
            leg_started = time.monotonic()
            try:
                (slot_root / path).write_text(source)
                # Compiler runs with single-core C1 (compiler_c1=True) and
                # pre-resolved classpath (extra_cp=oracle, no re-exec JVM),
                # while the child TestMain JVM runs with C2 (tiered_c1=False)
                # for fast execution of the 19 semantic snapshots + 29 memo tests.
                status, output = run(
                    "test", test_entry,
                    tiered_c1=False, compiler_c1=True,
                    extra_cp=[oracle], tmp_dir=slot_tmp,
                )
                return idx, status, output, time.monotonic() - leg_started
            finally:
                (slot_root / path).write_text(originals[path])

        by_idx = {}
        for idx, rc, out, dt in run_in_slots(base, subject_items, run_subject, slot_init=init_slot):
            by_idx[idx] = (rc, out, dt)

        for idx, (name, _path, _source) in enumerate(subjects):
            rc, out, dt = by_idx[idx]
            ran_tests = bool(re.search(r"^(?:PASS|FAIL)\s+", out, re.M))
            if rc and not ran_tests:
                raise RuntimeError(f"{name} did not compile\n{out}")
            sem_ok = semantic_passed(out)
            sem_fail = semantic_assertion(out)
            if not sem_ok and not sem_fail:
                raise RuntimeError(f"{name} oracle execution failed\n{out}")
            count_fail = bool(rc and owning_assertion(out))
            if name == "positive":
                if rc or not sem_ok:
                    raise RuntimeError(f"positive failed\n{out}")
            elif not sem_fail and not count_fail:
                raise RuntimeError(f"{name} missed both owning assertions\n{out}")
            print(f"OK: module memo {name} {dt:.1f}s", flush=True)
    if args.shards == 1:
        print(f"OK: full-product warm/cold reference and {len(variants)} compiling cache mutants")
        return
    print(f"OK: module memo {len(selected)} of {len(variants)} compiling cache mutants, "
          f"shard {args.shard}/{args.shards}, "
          f"{'with' if args.shard == 0 else 'without'} the warm/cold reference, "
          f"{time.monotonic() - started:.2f}s")


if __name__ == "__main__":
    main()
