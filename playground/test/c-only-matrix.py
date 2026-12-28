#!/usr/bin/env python3
"""Verify native C and Core IR HTTP views, full warm and byte-identical hits.

Matrix mode exercises every sidebar sample and Tile IR supplement with zero JVM
processes, verifying direct compiler artifact parity, sound C call tables,
Core IR rendering, full warm completeness, and byte-identical cache hits.
"""
from concurrent.futures import ThreadPoolExecutor, as_completed
from contextlib import contextmanager
import hashlib
import itertools
import json
import os
from pathlib import Path
import re
import resource
import shutil
import statistics
import subprocess
import sys
import tempfile
import threading
import time

# Correctness charges CPU work; the enclosing job owns the wall watchdog.
# Children inherit this per-process allowance throughout the complete warm.
FULL_WARM_CPU_SECONDS = 240

ROOT = Path(__file__).resolve().parents[2]
runner, dawnc = map(str, map(Path, sys.argv[1:3]))
mode = sys.argv[3] if len(sys.argv) > 3 else 'matrix'
assert mode in ('matrix', 'all', '0', '1', '2', '3', '4'), mode


def matrix_workers():
    raw = os.environ.get('DAWN_PLAY_TEST_JOBS')
    if raw is not None and raw.strip() != '':
        jobs = int(raw)
        if jobs < 1:
            raise ValueError('DAWN_PLAY_TEST_JOBS must be >= 1')
        return jobs
    try:
        cpus = len(os.sched_getaffinity(0))
    except (AttributeError, OSError):
        cpus = os.cpu_count() or 1
    return max(1, min(cpus, 4))


_cmd_seq = itertools.count()
_cmd_lock = threading.Lock()


def run(argv, *, timeout=180, cpu_seconds=None, **kw):
    argv = list(map(str, argv))
    if cpu_seconds is not None:
        argv = [sys.executable, str(ROOT / 'scripts/cpu-limit.py'),
                str(cpu_seconds), '--', *argv]
        timeout = None
    with _cmd_lock:
        seq = next(_cmd_seq)
    record = w / 'commands' / str(seq)
    record.mkdir()
    metadata = {'argv': argv, 'returncode': None, 'timeout': False,
                'wall_timeout_seconds': timeout, 'cpu_limit_seconds': cpu_seconds}
    started = time.monotonic()
    before = resource.getrusage(resource.RUSAGE_CHILDREN)
    try:
        p = subprocess.run(argv, capture_output=True, timeout=timeout, **kw)
    except subprocess.TimeoutExpired as error:
        metadata['timeout'] = True
        (record / 'stdout').write_bytes(error.stdout or b'')
        (record / 'stderr').write_bytes(error.stderr or b'')
        raise
    else:
        metadata['returncode'] = p.returncode
        (record / 'stdout').write_bytes(p.stdout)
        (record / 'stderr').write_bytes(p.stderr)
    finally:
        after = resource.getrusage(resource.RUSAGE_CHILDREN)
        metadata['wall_seconds'] = time.monotonic() - started
        metadata['cpu_seconds'] = (after.ru_utime + after.ru_stime -
                                   before.ru_utime - before.ru_stime)
        (record / 'result.json').write_text(json.dumps(metadata) + '\n')
    assert p.returncode == 0, (argv[0:2], p.stderr.decode(errors='replace')[-3000:])
    return p.stdout


def norm(b):
    return re.sub(rb'"ms":\d+', b'"ms":0', b).replace(b'"cached":true', b'"cached":false')


@contextmanager
def workspace():
    with tempfile.TemporaryDirectory(prefix='play-c-matrix.') as work:
        try:
            yield work
        except BaseException:
            saved = Path(tempfile.mkdtemp(prefix='play-c-matrix-failure.',
                                         dir=os.environ.get('RUNNER_TEMP')))
            shutil.copytree(work, saved, dirs_exist_ok=True)
            print(f'C matrix failure artifacts: {saved}', file=sys.stderr, flush=True)
            raise


with workspace() as work:
    w = Path(work)
    (w / 'commands').mkdir()
    (w / 'wire').mkdir()
    empty = w / 'empty'
    empty.mkdir()
    env = {k: v for k, v in os.environ.items() if k not in ('DAWN_SEED_CHAIN', 'DAWN_SEED')}
    env.update(DAWNC_BIN=dawnc, PLAY_ANSWERS=str(empty), PLAY_TIMEOUT='10', JAVA_HOME='/nonexistent')

    def request(binary, code, target, answers=None, *, base_env=None):
        body = json.dumps({'code': code, 'target': target}).encode()
        http = b'POST /compile HTTP/1.1\r\nHost: x\r\nContent-Length: ' + str(len(body)).encode() + b'\r\n\r\n' + body
        started = time.monotonic_ns()
        req_env = (base_env if base_env is not None else env) | ({'PLAY_ANSWERS': str(answers)} if answers else {})
        response = run([binary, 'serve'], input=http, env=req_env)
        ms = (time.monotonic_ns() - started) / 1e6
        head, payload = response.split(b'\r\n\r\n', 1)
        assert int(head.split()[1]) == 200, response[:500]
        return json.loads(payload), payload, ms

    def isolated_env(tag):
        s_work = w / 'worker-work' / tag
        s_slots = w / 'worker-slots' / tag
        s_work.mkdir(parents=True, exist_ok=True)
        s_slots.mkdir(parents=True, exist_ok=True)
        return env | {'PLAY_WORK_ROOT': str(s_work), 'PLAY_SLOT_DIR': str(s_slots)}

    if mode == 'matrix':
        cold_views = {}
        samples = sorted((ROOT / 'site/play-ui/samples').glob('*.dawn'))
        supplements = [ROOT / 'playground/test' / f'{n}.dawn' for n in ('tile_vadd', 'tile_hostif', 'tile_broken')]
        all_sources = samples + supplements
        warmed = w / 'warmed'

        def run_warm():
            warm_env = isolated_env('warm')
            run([runner, 'warm', ROOT / 'site/play-ui/samples', warmed], env=warm_env,
                cpu_seconds=FULL_WARM_CPU_SECONDS)

        def run_sample(source):
            code = source.read_text()
            s_env = isolated_env('sample-' + source.stem)
            lines = []
            raw = w / 'raw' / source.stem
            raw.mkdir(parents=True)
            project = 'use tileir/' in code
            target = raw / 'prog.dawn'
            if project:
                (raw / 'src').mkdir()
                target = raw / 'src/main.dawn'
                (raw / 'dawn.toml').write_text(
                    'schema = 1\nname = "tile"\nversion = "0.0.0"\n[deps]\n'
                    f'tileir = "{ROOT / "packages/tileir"}"\n'
                    f'tileref = "{ROOT / "packages/tileref"}"\n'
                    f'tileinterp = "{ROOT / "packages/tileinterp"}"\n'
                )
            target.write_text(code)
            target = raw if project else target
            module = 'main' if project else 'prog'
            if source.stem != 'tile_broken':
                output, cmap = raw / 'out.c', raw / 'c.dawnmap'
                run([dawnc, 'emitc', target, '-o', output, '--map', cmap], env=s_env)
                core_dir, sites_dir = raw / 'core', raw / 'sites'
                run([dawnc, '__lower', '--dump', core_dir, '--sites', sites_dir, target], env=s_env)
                core_bytes = (core_dir / f'{module}.core').read_bytes()
                assert core_bytes, (source.stem, 'empty core dump')
                lines.append('C artifacts ' + json.dumps({
                    'sample': source.stem,
                    'form': 'project' if project else 'file',
                    'c_sha256': hashlib.sha256(output.read_bytes()).hexdigest(),
                    'map_sha256': hashlib.sha256(cmap.read_bytes()).hexdigest(),
                    'core_sha256': hashlib.sha256(core_bytes).hexdigest(),
                }))
            bc, bbc, _ = request(runner, code, 'c', base_env=s_env)
            bcore, bbcore, _ = request(runner, code, 'core', base_env=s_env)
            evidence = {'sample': source.stem, 'source': code,
                        'c': bbc.decode(), 'core': bbcore.decode()}
            (w / 'wire' / (source.stem + '.json')).write_text(
                json.dumps(evidence, ensure_ascii=False) + '\n')

            if source.stem == 'tile_broken':
                assert not bc['ok'] and bc['phase'] == 'compile', bc
                assert norm(bbc) == norm(bbcore), (bc, bcore)
                lines.append('C matrix ' + json.dumps({'sample': source.stem, 'diagnostic_equal': True}))
                return source, (bc, bbc), (bcore, bbcore), lines

            assert bc['ok'] and bc['target'] == 'c' and bc['pane']['kind'] == 'c', (source.stem, bc)
            assert bc['gaps']['count'] == 0, (source.stem, 'C local gap', bc.get('gaps'))
            assert [c['id'] for c in bc['calls']] == list(range(len(bc['calls']))), source.stem
            assert all(c['parent'] < c['id'] for c in bc['calls']), source.stem
            assert bc['pane']['shown'] == len(bc['pane']['text']) > 0, source.stem
            assert len(bc['pane']['outs']) == len(bc['calls']), source.stem

            assert bcore['ok'] and bcore['target'] == 'core' and bcore['pane']['kind'] == 'core', (source.stem, bcore)
            assert bcore['calls_total'] == 0 and bcore['calls'] == [] and bcore['pane']['outs'] == [], source.stem
            assert bcore['gaps']['count'] == 0 and bcore['pane']['shown'] == len(bcore['pane']['text']) > 0, source.stem
            assert any(f'module {module}' in line for line in bcore['pane']['text']), source.stem

            lines.append('C matrix ' + json.dumps({
                'sample': source.stem,
                'source_sha256': hashlib.sha256(code.encode()).hexdigest(),
                'c_calls': len(bc['calls']),
                'c_lines': bc['pane']['shown'],
                'core_lines': bcore['pane']['shown'],
            }, separators=(',', ':')))
            return source, (bc, bbc), (bcore, bbcore), lines

        ordered_schedule = sorted(
            all_sources,
            key=lambda p: (0 if 'use tileir/' in p.read_text() else 1, -p.stat().st_size, p.name),
        )
        workers = matrix_workers()
        with ThreadPoolExecutor(max_workers=workers) as pool:
            warm_future = pool.submit(run_warm)
            sample_futures = {source: pool.submit(run_sample, source) for source in ordered_schedule}
            all_futures = [warm_future, *sample_futures.values()]
            try:
                for fut in as_completed(all_futures):
                    fut.result()
            except BaseException:
                for fut in all_futures:
                    fut.cancel()
                raise
            for source in all_sources:
                _, c_view, core_view, lines = sample_futures[source].result()
                cold_views[source, 'c'] = c_view
                cold_views[source, 'core'] = core_view
                for line in lines:
                    print(line, flush=True)

        wanted = sum(3 + ('use tileir/' in p.read_text()) for p in samples)
        assert len(list(warmed.iterdir())) == wanted, (len(list(warmed.iterdir())), wanted)
        assert not any(empty.iterdir()), 'warm populated the cold answer store'

        def check_hit(pair):
            source, target = pair
            code = source.read_text()
            live, lb = cold_views[source, target]
            hit, hb, _ = request(runner, code, target, warmed, base_env=isolated_env(f'hit-{source.stem}-{target}'))
            assert not live['cached'] and hit['cached'] and norm(lb) == norm(hb), (source.stem, target, 'hit/live bytes')

        hit_pairs = [(source, target) for source in samples for target in ('c', 'core')]
        with ThreadPoolExecutor(max_workers=workers) as pool:
            for _ in pool.map(check_hit, hit_pairs):
                pass
        print(f'OK: {len(samples)} sidebar samples, {len(supplements)} project supplements, full warm {wanted} answers, C/Core IR byte-identical hits', flush=True)

    measurements = []
    groups = range(5) if mode == 'all' else [] if mode == 'matrix' else [int(mode)]
    for group in groups:
        for name in ('hello', 'flash_attn', 'host_launch', 'refused'):
            code = (ROOT / 'site/play-ui/samples' / f'{name}.dawn').read_text()
            _, _, nc = request(runner, code, 'c')
            _, _, ncore = request(runner, code, 'core')
            one = w / 'one-sample'
            one.mkdir(exist_ok=True)
            for p in one.iterdir():
                p.unlink()
            (one / f'{name}.dawn').write_text(code)
            start = time.monotonic_ns()
            run([runner, 'warm', one, w / 'bench-answers'], env=env)
            warm_ms = (time.monotonic_ns() - start) / 1e6
            row = {'group': group, 'sample': name, 'c_ms': nc, 'core_ms': ncore, 'warm_ms': warm_ms}
            measurements.append(row)
            print('C perf raw ' + json.dumps(row, separators=(',', ':')), flush=True)
    for name in ('hello', 'flash_attn', 'host_launch', 'refused'):
        rows = [r for r in measurements if r['sample'] == name]
        if len(rows) < 5:
            continue
        median = {k: statistics.median(r[k] for r in rows) for k in rows[0] if k.endswith('_ms')}
        print('C perf median ' + json.dumps({'sample': name, **median}, separators=(',', ':')), flush=True)
