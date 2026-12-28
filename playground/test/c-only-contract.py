#!/usr/bin/env python3
"""Exercise native C and Core IR requests from HTTP with every JVM tool poisoned.

The sentinels cover probes as well as compilation, and a dawnc wrapper records
subcommands so C never invokes `__lower` and Core IR never invokes `emitc`.
The answer-store fixtures use wire bytes, so normalization cannot hide a
schema or field-order change.
"""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--native-only', action='store_true',
                    help='accepted for CLI compatibility; this contract is always native-only')
parser.add_argument('runner', type=Path)
parser.add_argument('dawnc', type=Path)
args = parser.parse_args()
os.environ.pop('DAWN_SEED_CHAIN', None)
os.environ.pop('DAWN_SEED', None)
spec = importlib.util.spec_from_file_location(
    'native_driver_contract', ROOT / 'scripts/native_driver_contract.py')
contract = importlib.util.module_from_spec(spec)
spec.loader.exec_module(contract)
dawnc, _ = contract.verify_native_dawnc(str(args.dawnc))
runner = str(args.runner)
hello = 'pub fn main() -> Unit !io = println("native-only")\n'
canonical = os.environ['PLAY_TOOLCHAIN_ID']


def normalized(b):
    return re.sub(rb'"ms":\d+', b'"ms":0', b).replace(b'"cached":true', b'"cached":false')


def key(tc, code, target):
    form = 'project' if 'use tileir/' in code else 'file'
    return hashlib.sha256(f'{tc}\n{form}\n{code}'.encode()).hexdigest() + '.' + target


with tempfile.TemporaryDirectory(prefix='play-c-contract.') as work:
    w = Path(work)
    calls = w / 'jvm-calls'
    spy = w / 'spy'
    spy.write_text('#!/bin/sh\nprintf "%s\\n" "$0 $*" >>' + shlex.quote(str(calls)) + '\nexit 99\n')
    spy.chmod(0o755)
    bins = w / 'jdk/bin'
    bins.mkdir(parents=True)
    for name in ('dawn', 'java', 'javap', 'javac', 'jar'):
        (bins / name).symlink_to(spy)
    dawnc_log = w / 'dawnc-calls'
    dawnc_wrap = w / 'dawnc-wrap'
    dawnc_wrap.write_text(
        '#!/bin/sh\n'
        'printf "%s\\n" "$1" >>' + shlex.quote(str(dawnc_log)) + '\n'
        'exec ' + shlex.quote(dawnc) + ' "$@"\n'
    )
    dawnc_wrap.chmod(0o755)
    answers = w / 'answers'
    answers.mkdir()
    env = dict(os.environ, DAWN_BIN=str(spy), PLAY_JAVA=str(spy), PLAY_JAVAP=str(spy),
               DAWNC_BIN=str(dawnc_wrap), PLAY_ANSWERS=str(answers), PLAY_COMPILE_TIMEOUT='30',
               PATH=str(bins) + os.pathsep + os.environ['PATH'], JAVA_HOME=str(bins.parent))

    def request(code=hello, target='c', changes=None, raw=None):
        body = raw if raw is not None else json.dumps({'code': code, 'target': target}).encode()
        wire = b'POST /compile HTTP/1.1\r\nHost: x\r\nContent-Length: ' + str(len(body)).encode() + b'\r\n\r\n' + body
        e = env | (changes or {})
        p = subprocess.run([runner, 'serve'], input=wire, capture_output=True, env=e, timeout=45)
        assert p.returncode == 0, p.stderr
        head, response = p.stdout.split(b'\r\n\r\n', 1)
        return int(head.split()[1]), json.loads(response), response

    dawnc_log.write_text('')
    status, c, live = request()
    assert status == 200 and c['ok'] and c['gaps']['count'] == 0 and not c['cached'], c
    c_subs = [l for l in dawnc_log.read_text().splitlines() if l != '--version']
    assert c_subs == ['emitc'], f'C request invoked unexpected subcommands: {c_subs}'
    assert not calls.exists(), 'C reached a JVM executable'

    dawnc_log.write_text('')
    status, core, live_core = request(target='core')
    assert status == 200 and core['ok'] and core['target'] == 'core' and core['pane']['kind'] == 'core', core
    assert core['calls_total'] == 0 and core['pane']['shown'] > 0 and not core['cached'], core
    assert any('fn prog.main' in line for line in core['pane']['text']), core['pane']['text']
    core_subs = [l for l in dawnc_log.read_text().splitlines() if l != '--version']
    assert core_subs == ['__lower'], f'Core IR request invoked unexpected subcommands: {core_subs}'
    assert not calls.exists(), 'Core IR reached a JVM executable'

    # Retired target=jvm is rejected cleanly as 400.
    status, d, _ = request(target='jvm')
    assert status == 400 and 'target' in d['output'], (status, d)

    for target in ('c', 'core'):
        for metadata in ('', 'missing', '0.100.0', '0.100.0 b1:xyz'):
            status, d, _ = request(target=target, changes={'PLAY_TOOLCHAIN_ID': metadata})
            assert status == 503 and 'metadata' in d['output'], (target, metadata, status, d)
        status, d, _ = request(target=target, changes={'DAWNC_BIN': '/nonexistent/dawnc'})
        assert status == 503 and 'dawnc' in d['output'], (target, status, d)

    fault = w / 'dawnc-fault'
    for target in ('c', 'core'):
        for name in ('wrong', 'empty', 'timeout', 'diagnostic'):
            probe = "echo 'dawnc 0.0.0 (native)'" if name == 'wrong' else 'exec ' + shlex.quote(dawnc) + ' "$@"'
            action = {'wrong': 'exit 91', 'empty': 'exit 1', 'timeout': 'sleep 5; exit 1',
                      'diagnostic': "echo 'error: deliberate native diagnostic'; exit 1"}[name]
            fault.write_text(f'#!/bin/sh\nif [ "$1" = --version ]; then {probe}; fi\n{action}\n')
            fault.chmod(0o755)
            status, d, _ = request(target=target, changes={'DAWNC_BIN': str(fault), 'PLAY_COMPILE_TIMEOUT': '1'})
            assert status == {'wrong': 503, 'empty': 500}.get(name, 200), (target, name, status, d)
            assert not d['ok'], (target, name, d)
            assert {'wrong': 'dawnc', 'empty': 'without diagnostics', 'timeout': 'timed out',
                    'diagnostic': 'deliberate native diagnostic'}[name] in d['output'], (target, name, d)

    status, d, _ = request(code='use java "java.lang.System"\npub fn main() -> Unit = ()\n')
    assert status == 200 and not d['ok'] and '`use java` is not available in this compiler' in d['output'], d
    for body, wanted in [(b'\xff', 400), (b'{}', 400), (b'{"target":"c","code":3}', 400),
                         (json.dumps({'target': 'c', 'code': '/' * 70000}).encode(), 413)]:
        assert request(raw=body)[0] == wanted
    assert not calls.exists(), 'a C/Core IR error or refusal reached a JVM executable'
    assert not list(answers.iterdir()), 'serving wrote a runtime answer'
    print('OK: HTTP C and Core IR success/errors/metadata/native faults/timeouts: zero JVM processes')

    # Legacy answers, including a deliberately poisoned body, must miss.
    (answers / key(canonical, hello, 'c')).write_text('200:S:"poison":true}')
    assert request()[1]['cached'] is False
    # Target schemas isolate each other: Core IR poison cannot satisfy C and vice versa.
    (answers / key('play-core-native-v1\n' + canonical, hello, 'c')).write_text('200:S:"poison":true}')
    assert request()[1]['cached'] is False
    rest_c = re.split(rb'"ms":\d+,', live, maxsplit=1)[1]
    ckey = answers / key('play-c-native-v1\n' + canonical, hello, 'c')
    ckey.write_bytes(b'200:S:' + rest_c)
    rest_core = re.split(rb'"ms":\d+,', live_core, maxsplit=1)[1]
    core_key = answers / key('play-core-native-v1\n' + canonical, hello, 'core')
    core_key.write_bytes(b'200:S:' + rest_core)
    before = {p.name: p.read_bytes() for p in answers.iterdir()}

    status, d, hit = request(target='c')
    assert status == 200 and d['cached'] is True and normalized(hit) == normalized(live), d
    status, d, hit_core = request(target='core')
    assert status == 200 and d['cached'] is True and normalized(hit_core) == normalized(live_core), d
    assert request(target='c', changes={'DAWNC_BIN': '/nonexistent/dawnc'})[0] == 503
    assert request(target='core', changes={'DAWNC_BIN': '/nonexistent/dawnc'})[0] == 503
    assert request(target='c', changes={'PLAY_TOOLCHAIN_ID': ''})[0] == 503
    assert request(target='core', changes={'PLAY_TOOLCHAIN_ID': ''})[0] == 503
    assert request(code=hello + ' ')[1]['cached'] is False
    other = canonical.replace('b1:', 'b1:0')[:-1]
    assert request(changes={'PLAY_TOOLCHAIN_ID': other})[1]['cached'] is False
    assert before == {p.name: p.read_bytes() for p in answers.iterdir()}
    assert not calls.exists(), 'a C/Core IR cache path reached a JVM executable'
    print('OK: legacy/schema/target/source/toolchain isolation, hit/live byte equality, read-only store')
