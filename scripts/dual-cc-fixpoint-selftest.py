#!/usr/bin/env python3
"""Offline unit tests for cc-units.sh clang/gcc selection and pinned-cc.sh --family.

Why this test exists: cc-units.sh and pinned-cc.sh govern both the production
clang-18 qualification chain and the secondary gcc-13 dual-compiler cross-check.
Verifying flag selection and fail-closed version checks with tiny mock compilers
and one real C unit catches accidental Clang-only flag leaks to GCC and protects
existing clang argv identity without running a full bootstrap.
"""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CC_UNITS = ROOT / 'scripts/cc-units.sh'
PINNED_CC = ROOT / 'scripts/pinned-cc.sh'


def write_exec(path: Path, body: str) -> Path:
    path.write_text(body, encoding='utf-8')
    path.chmod(0o755)
    return path


def make_mock_cc(path: Path, log: Path, *, version_line: str = '', dumpversion: str = '') -> Path:
    body = (
        f'#!{sys.executable}\n'
        'import json, pathlib, sys\n'
        f'log = pathlib.Path({str(log)!r})\n'
        f'ver = {version_line!r}\n'
        f'dver = {dumpversion!r}\n'
        'args = sys.argv[1:]\n'
        'if args == ["--version"]:\n'
        '    print(ver)\n'
        '    sys.exit(0)\n'
        'if args == ["-dumpversion"]:\n'
        '    print(dver)\n'
        '    sys.exit(0)\n'
        'if "-fsyntax-only" in args:\n'
        '    sys.exit(0)\n'
        'with log.open("a", encoding="utf-8") as fh:\n'
        '    fh.write(json.dumps(args) + "\\n")\n'
        'pathlib.Path(args[args.index("-o") + 1]).write_bytes(b"obj")\n'
    )
    return write_exec(path, body)


def make_minimal_runtime_and_units(work: Path):
    rt = work / 'rt'
    rt.mkdir(parents=True)
    (rt / 'dawn_rt.h').write_text('/* stub */\n', encoding='utf-8')
    (rt / 'dawn_rt.c').write_text('int dawn_rt_stub(void) { return 0; }\n', encoding='utf-8')
    units = work / 'units'
    units.mkdir(parents=True)
    (units / 'main.c').write_text('int main(void) { return 0; }\n', encoding='utf-8')
    return rt, units


def test_cc_units_flags(work: Path):
    rt, units = make_minimal_runtime_and_units(work / 'ccu')

    # 1. Clang keeps exact historical flag order including -Wno-parentheses-equality and --gcc-install-dir.
    clang_log = work / 'clang.jsonl'
    fake_clang = make_mock_cc(work / 'fake-clang-18', clang_log, version_line='Ubuntu clang version 18.1.3', dumpversion='18.1.3')
    res = subprocess.run(
        [str(CC_UNITS), '--qualification', '--static', '--inline-rc', '--runtime', str(rt),
         '-o', str(work / 'out-clang'), str(units)],
        env={'PATH': '/usr/bin:/bin', 'CC': str(fake_clang), 'CC_JOBS': '1'},
        capture_output=True, text=True,
    )
    assert res.returncode == 0, res.stderr
    clang_cmds = [json.loads(line) for line in clang_log.read_text(encoding='utf-8').splitlines()]
    assert len(clang_cmds) == 3  # main.c, dawn_rt.c, link
    for argv in clang_cmds:
        assert argv[0] == '-std=c11'
        assert argv[1] == '-Wno-parentheses-equality'
        assert '-ffp-contract=off' in argv
        assert '-fwrapv' in argv
        assert '-fexceptions' in argv
        assert '-fno-strict-aliasing' in argv
        assert '--gcc-install-dir=/usr/lib/gcc/x86_64-linux-gnu/13' in argv
        assert '-DDAWN_RT_INLINE_RC' in argv

    # 2. GCC omits Clang-only flags (-Wno-parentheses-equality and --gcc-install-dir) while preserving all shared flags.
    gcc_log = work / 'gcc.jsonl'
    fake_gcc = make_mock_cc(work / 'fake-gcc-13', gcc_log, version_line='gcc (Ubuntu 13.3.0) 13.3.0', dumpversion='13')
    res = subprocess.run(
        [str(CC_UNITS), '--qualification', '--static', '--inline-rc', '--runtime', str(rt),
         '-o', str(work / 'out-gcc'), str(units)],
        env={'PATH': '/usr/bin:/bin', 'CC': str(fake_gcc), 'CC_JOBS': '1'},
        capture_output=True, text=True,
    )
    assert res.returncode == 0, res.stderr
    gcc_cmds = [json.loads(line) for line in gcc_log.read_text(encoding='utf-8').splitlines()]
    assert len(gcc_cmds) == 3
    for argv in gcc_cmds:
        assert argv[0] == '-std=c11'
        assert '-Wno-parentheses-equality' not in argv
        assert not any(a.startswith('--gcc-install-dir=') for a in argv)
        for req in ('-O2', '-fwrapv', '-fexceptions', '-fno-strict-aliasing', '-ffp-contract=off', '-pthread', '-DDAWN_RT_INLINE_RC'):
            assert req in argv, (req, argv)

    # 3. Fail-closed on invalid --cc-family and unknown compiled binary.
    bad_fam = subprocess.run(
        [str(CC_UNITS), '--cc-family', 'msvc', '--runtime', str(rt), '-o', str(work / 'bad1'), str(units)],
        env={'PATH': '/usr/bin:/bin', 'CC': str(fake_gcc), 'CC_JOBS': '1'},
        capture_output=True, text=True,
    )
    assert bad_fam.returncode == 2 and 'cc-family:' in bad_fam.stderr, bad_fam.stderr

    true_bin = shutil.which('true')
    if true_bin:
        bad_bin = subprocess.run(
            [str(CC_UNITS), '--runtime', str(rt), '-o', str(work / 'bad2'), str(units)],
            env={'PATH': '/usr/bin:/bin', 'CC': true_bin, 'CC_JOBS': '1'},
            capture_output=True, text=True,
        )
        assert bad_bin.returncode == 2 and 'cc-family:' in bad_bin.stderr, bad_bin.stderr

    # 4. Real GCC compilation check (if gcc is installed on host).
    real_gcc = shutil.which('gcc-13') or shutil.which('gcc')
    if real_gcc:
        real_out = work / 'real-gcc-bin'
        res = subprocess.run(
            [str(CC_UNITS), '--qualification', '--runtime', str(rt), '-o', str(real_out), str(units)],
            env={'PATH': '/usr/bin:/bin', 'CC': real_gcc, 'CC_JOBS': '1'},
            capture_output=True, text=True,
        )
        assert res.returncode == 0 and real_out.is_file(), res.stderr
        assert subprocess.run([str(real_out)], check=False).returncode == 0


def test_pinned_cc(work: Path):
    gh_env = work / 'github_env'
    gh_env.write_text('', encoding='utf-8')
    dummy_log = work / 'pinned.jsonl'

    # 1. Default clang accepts 18.1.3 and rejects 18.1.4.
    ok_clang = make_mock_cc(work / 'clang-18-ok', dummy_log, version_line='Ubuntu clang version 18.1.3', dumpversion='18.1.3')
    bad_clang = make_mock_cc(work / 'clang-18-bad', dummy_log, version_line='Ubuntu clang version 18.1.4', dumpversion='18.1.4')
    r = subprocess.run([str(PINNED_CC)], env={'PATH': '/usr/bin:/bin', 'DAWN_PINNED_CC': str(ok_clang), 'GITHUB_ENV': str(gh_env)}, capture_output=True, text=True)
    assert r.returncode == 0 and f'CC={ok_clang}' in gh_env.read_text(encoding='utf-8'), r.stderr
    r = subprocess.run([str(PINNED_CC)], env={'PATH': '/usr/bin:/bin', 'DAWN_PINNED_CC': str(bad_clang), 'GITHUB_ENV': str(gh_env)}, capture_output=True, text=True)
    assert r.returncode != 0 and '18.1.4' in r.stderr, r.stderr

    # 2. --family gcc accepts 13 and 13.3.0, rejects 14.1.0 and clang masquerading as gcc.
    for ver in ('13', '13.3.0'):
        gh_env.write_text('', encoding='utf-8')
        ok_gcc = make_mock_cc(work / f'gcc-ok-{ver}', dummy_log, version_line=f'gcc (Ubuntu {ver}) {ver}', dumpversion=ver)
        r = subprocess.run(
            [str(PINNED_CC), '--family', 'gcc'],
            env={'PATH': '/usr/bin:/bin', 'DAWN_PINNED_GCC': str(ok_gcc), 'GITHUB_ENV': str(gh_env)},
            capture_output=True, text=True,
        )
        assert r.returncode == 0 and f'CC={ok_gcc}' in gh_env.read_text(encoding='utf-8'), r.stderr

    bad_gcc = make_mock_cc(work / 'gcc-14', dummy_log, version_line='gcc (Ubuntu 14.1.0) 14.1.0', dumpversion='14')
    r = subprocess.run(
        [str(PINNED_CC), '--family', 'gcc'],
        env={'PATH': '/usr/bin:/bin', 'DAWN_PINNED_GCC': str(bad_gcc), 'GITHUB_ENV': str(gh_env)},
        capture_output=True, text=True,
    )
    assert r.returncode != 0 and 'pinned to gcc 13' in r.stderr, r.stderr

    masquerade = make_mock_cc(work / 'gcc-as-clang', dummy_log, version_line='Ubuntu clang version 13.0.1', dumpversion='13.0.1')
    r = subprocess.run(
        [str(PINNED_CC), '--family', 'gcc'],
        env={'PATH': '/usr/bin:/bin', 'DAWN_PINNED_GCC': str(masquerade), 'GITHUB_ENV': str(gh_env)},
        capture_output=True, text=True,
    )
    assert r.returncode != 0 and 'not gcc' in r.stderr, r.stderr

    bad_opt = subprocess.run([str(PINNED_CC), '--family', 'tcc'], env={'PATH': '/usr/bin:/bin'}, capture_output=True, text=True)
    assert bad_opt.returncode == 2 and 'unsupported compiler family' in bad_opt.stderr, bad_opt.stderr


def main():
    with tempfile.TemporaryDirectory(prefix='dual-cc-selftest-') as tmp:
        work = Path(tmp)
        test_cc_units_flags(work)
        test_pinned_cc(work)
    print('OK: cc-units.sh clang/gcc selection and pinned-cc.sh --family gcc verified')


if __name__ == '__main__':
    main()
