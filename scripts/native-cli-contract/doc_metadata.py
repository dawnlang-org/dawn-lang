"""Qualify the actual doc CLI without another compiler build or a Java consumer.

The JVM is the same checkout's byte oracle. Only preparation and that oracle
may use the JDK; the native subprocesses get a closed tool environment.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os

# JAR build or JVM artifact oracle; keep this consumer independent of the default chain.
os.environ["DAWN_SEED_CHAIN"] = "jar"
from pathlib import Path
import shutil
import subprocess
import sys
import tomllib

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts/java-metadata'))
from prepare import prepare
from semantic import source_cases
from doc_metadata_test import (
    verify_discovery, verify_oracle, verify_parallel_determinism,
)

# Only packages that import Java classes need a --java-signatures manifest.
# Pure-Dawn packages are discovered directly from packages/*/dawn.toml.
JAVA_SIGNATURE_PACKAGES = frozenset({'web-jvm'})
RELATIVE_ORACLE_PACKAGE = 'sha2'


def discover_packages(root=ROOT):
    """Discover all packages under packages/*/dawn.toml fail-closed.

    Refuses missing or empty packages/, symlinks, stray files, directories
    without a valid dawn.toml (requiring a non-empty `name` string) or src/
    .dawn sources, and missing special contract packages so nothing can be
    silently skipped.
    """
    packages_dir = Path(root) / 'packages'
    if packages_dir.is_symlink() or not packages_dir.is_dir():
        raise ValueError(f'missing packages directory: {packages_dir}')
    inventory = []
    for entry in sorted(packages_dir.iterdir(), key=lambda p: p.name):
        if entry.is_symlink():
            raise ValueError(f'symbolic link in packages/: {entry.name}')
        if not entry.is_dir():
            raise ValueError(f'unexpected non-directory in packages/: {entry.name}')
        manifest_path = entry / 'dawn.toml'
        if manifest_path.is_symlink() or not manifest_path.is_file():
            raise ValueError(f'package directory missing dawn.toml: {entry.name}')
        try:
            manifest = tomllib.loads(manifest_path.read_text(encoding='utf-8'))
        except (OSError, UnicodeDecodeError, tomllib.TOMLDecodeError) as error:
            raise ValueError(f'invalid dawn.toml in packages/{entry.name}: {error}') from error
        pkg_name = manifest.get('name')
        if not isinstance(pkg_name, str) or not pkg_name.strip():
            raise ValueError(f'package dawn.toml missing non-empty name: {entry.name}')
        src_dir = entry / 'src'
        if src_dir.is_symlink() or not src_dir.is_dir():
            raise ValueError(f'package directory missing src/: {entry.name}')
        if not any(p.is_file() for p in src_dir.rglob('*.dawn')):
            raise ValueError(f'package src/ has no .dawn files: {entry.name}')
        inventory.append(entry.name)
    if not inventory:
        raise ValueError(f'no packages discovered under {packages_dir}')
    required = JAVA_SIGNATURE_PACKAGES | {RELATIVE_ORACLE_PACKAGE}
    missing = sorted(required - set(inventory))
    if missing:
        raise ValueError(f'missing required contract package(s): {", ".join(missing)}')
    return inventory


def detect_jobs(env=None, err_stream=None):
    source = os.environ if env is None else env
    err = sys.stderr if err_stream is None else err_stream
    for var in ('DAWN_DOC_METADATA_JOBS', 'DOC_METADATA_JOBS'):
        raw = source.get(var, '')
        if raw:
            if not raw.isdigit() or int(raw) < 1:
                print(f'error: {var} must be a positive integer: {raw}',
                      file=err)
                raise SystemExit(2)
            return int(raw)
    cpus = (len(os.sched_getaffinity(0)) if hasattr(os, 'sched_getaffinity')
            else (os.cpu_count() or 1))
    return max(1, min(cpus, 8))


def run_ordered(tasks, jobs):
    """Run independent zero-arg callables with bounded concurrency in order.

    Submits every task up to `jobs` workers and collects results in input
    order so outputs and first-failure diagnostics remain deterministic
    regardless of completion order.
    """
    if jobs <= 1 or len(tasks) <= 1:
        return [task() for task in tasks]
    with ThreadPoolExecutor(max_workers=min(jobs, len(tasks))) as pool:
        futures = [pool.submit(task) for task in tasks]
        return [future.result() for future in futures]


def package_weight(root, name):
    """Estimate package doc cost from source byte size for LPT scheduling."""
    src_dir = Path(root) / 'packages' / name / 'src'
    total = 0
    for path in src_dir.rglob('*.dawn'):
        try:
            total += path.stat().st_size
        except OSError:
            pass
    return total


def resolve_warmed_jvm(base_env=None):
    source = os.environ if base_env is None else base_env
    env = dict(source, DAWN_LAUNCHER_PRINT_JAVA='1', DAWN_SEED_CHAIN='jar')
    probe = subprocess.run([str(ROOT / 'bin/dawn')], cwd=ROOT, env=env,
                           capture_output=True, text=True, check=True)
    lines = [line.strip() for line in probe.stdout.splitlines() if line.strip()]
    if not lines:
        raise RuntimeError('could not resolve launcher java')
    jar = ROOT / 'build/dawn-selfhost.jar'
    if not jar.is_file():
        raise RuntimeError(f'missing warmed compiler jar: {jar}')
    return lines[-1], str(jar)


def cpu_command(command, limit=30):
    return [sys.executable, str(ROOT / 'scripts/cpu-limit.py'), str(limit), '--', *command]


# Bounded CPU caps for large pure-Dawn packages (packages/llm_gpu is 194 files /
# ~316K lines / 2.4 MB JSON: 9.33s native CPU and 15.58s C1-only JVM CPU locally,
# crossing the 30s default under concurrent hosted CI load). verify_oracle keeps
# the strict 30s default above.
NATIVE_DOC_CPU_LIMIT = 60
JVM_DOC_CPU_LIMIT = 90


def jvm_oracle(command, base_env=None):
    # The allowance counts every thread. Host-sized JIT pools can spend it
    # compiling in parallel before this short oracle produces any bytes.
    source = os.environ if base_env is None else base_env
    env = dict(source, DAWN_JVM_OPTS=(
        '-Xss512m -Xmx2g -XX:+UseSerialGC -XX:TieredStopAtLevel=1 '
        '-XX:ActiveProcessorCount=2'))
    return subprocess.run(cpu_command(command), cwd=ROOT, env=env,
                          capture_output=True)


def check(binary, work):
    jobs = detect_jobs()
    verify_parallel_determinism(run_ordered, detect_jobs)
    work = work.resolve()
    work.mkdir(parents=True, exist_ok=True)
    metadata = work / 'metadata'
    # Snapshot the process environment on the main thread before spawning
    # startup workers so no worker depends on mutable global os.environ.
    base_env = dict(os.environ)
    java_home = base_env['JAVA_HOME']

    def warm_jvm():
        # Keep launcher rebuild messages outside the oracle's diagnostic channel.
        subprocess.run([str(ROOT / 'bin/dawn'), '--version'], cwd=ROOT,
                       env=base_env, check=True, stdout=subprocess.DEVNULL)
        return resolve_warmed_jvm(base_env)

    # Overlap independent startup checks, JDK metadata preparation, and JVM
    # warmup while preserving exact fail-closed verification.
    startup = run_ordered([
        lambda: verify_oracle(jvm_oracle, ROOT),
        lambda: verify_discovery(discover_packages),
        warm_jvm,
        lambda: prepare(java_home, metadata),
    ], jobs)
    head_java, head_jar = startup[2]
    warm_jvm_env = dict(base_env, DAWN_STD=str(ROOT / 'std'))

    def run_jvm_doc(target):
        return subprocess.run(
            cpu_command([
                head_java, '-XX:-UsePerfData', '-Xss512m', '-Xmx2g',
                '-XX:+UseSerialGC', '-XX:TieredStopAtLevel=1',
                '-XX:ActiveProcessorCount=2', '-jar', head_jar,
                'doc', '--std', str(ROOT / 'std'), str(target),
            ], limit=JVM_DOC_CPU_LIMIT),
            cwd=ROOT, env=warm_jvm_env, capture_output=True)
    manifest = metadata / 'manifest.json'
    tools = work / 'tools'
    tools.mkdir()
    log = work / 'tool-calls'
    for name in ('java', 'javac', 'native-image', 'cc', 'clang', 'curl'):
        tool = tools / name
        tool.write_text('#!/bin/sh\nprintf "%s\\n" "$0" >> "$TOOL_LOG"\nexit 97\n')
        tool.chmod(0o755)
    env = {'HOME': str(work), 'PATH': str(tools), 'LANG': 'C.UTF-8',
           'TOOL_LOG': str(log), 'JAVA_HOME': str(tools),
           'CLASSPATH': str(work / 'absent.jar')}
    control = subprocess.run([str(tools / 'java')], env=env, check=False)
    assert control.returncode == 97 and log.exists()
    log.unlink()
    count = 0
    comparisons = []

    def run_native(label, args, code=0, fragment=None):
        result = subprocess.run(cpu_command([
            str(binary), 'doc', '--std', str(ROOT / 'std'), *map(str, args)],
            limit=NATIVE_DOC_CPU_LIMIT),
            cwd=work, env=env, capture_output=True)
        (work / (label + '.native.stdout')).write_bytes(result.stdout)
        (work / (label + '.native.stderr')).write_bytes(result.stderr)
        (work / (label + '.native.rc')).write_text(str(result.returncode) + '\n')
        assert result.returncode == code, (label, result)
        if code:
            assert not result.stdout and fragment.encode() in result.stderr, (label, result)
            if result.stderr.startswith(b'error: Java metadata '):
                assert result.stderr.count(b'\n') == 1, (label, result)
        else:
            assert not result.stderr, (label, result)
        assert not log.exists(), label
        return result

    def verify_pair(label, result, oracle, code=0):
        (work / (label + '.jvm.stdout')).write_bytes(oracle.stdout)
        (work / (label + '.jvm.stderr')).write_bytes(oracle.stderr)
        (work / (label + '.jvm.rc')).write_text(str(oracle.returncode) + '\n')
        assert (result.returncode, result.stdout, result.stderr) == (
            oracle.returncode, oracle.stdout, oracle.stderr), (label, result, oracle)
        return dict(label=label, code=code, size=len(result.stdout),
                    sha256=hashlib.sha256(result.stdout).hexdigest())

    def compare_one(label, target, args, code=0, fragment=None):
        result = run_native(label, args, code, fragment)
        oracle = run_jvm_doc(target)
        return verify_pair(label, result, oracle, code)

    inventory = discover_packages(ROOT)
    compare_tasks = []
    for name in inventory:
        target = ROOT / 'packages' / name
        # Only Java-interop packages need a signature context. Pure packages keep
        # exercising normal doc; the relative-path case below also grants one
        # to a pure package and compares its already captured byte oracle.
        args = ([target, '--java-signatures', manifest]
                if name in JAVA_SIGNATURE_PACKAGES else [target])
        compare_tasks.append((name, target, args, package_weight(ROOT, name)))
    compare_tasks.append(('stdlib', '--stdlib', ['--stdlib'], 1 << 60))

    if jobs <= 1 or len(compare_tasks) <= 1:
        for label, target, args, _ in compare_tasks:
            comparisons.append(compare_one(label, target, args))
            count += 1
    else:
        # Schedule heaviest targets first (stdlib and large packages) and submit
        # native and JVM invocations independently into the bounded pool so no
        # single straggler serializes native -> JVM at the tail. Collect and
        # verify strictly in original sorted order.
        order = sorted(range(len(compare_tasks)),
                       key=lambda idx: (-compare_tasks[idx][3], idx))
        native_futs = [None] * len(compare_tasks)
        jvm_futs = [None] * len(compare_tasks)
        with ThreadPoolExecutor(max_workers=jobs) as pool:
            for idx in order:
                label, target, args, _ = compare_tasks[idx]
                native_futs[idx] = pool.submit(run_native, label, args)
                jvm_futs[idx] = pool.submit(run_jvm_doc, target)
            for idx, (label, _target, _args, _) in enumerate(compare_tasks):
                result = native_futs[idx].result()
                oracle = jvm_futs[idx].result()
                comparisons.append(verify_pair(label, result, oracle))
                count += 1

    web = json.loads((work / 'web-jvm.native.stdout').read_bytes())['modules']
    assert len(web) == 1 and web[0]['path'] == 'server', web
    functions = {item['name']: item for item in web[0]['fns']}
    assert set(functions) == {'input_source', 'handle_port', 'start', 'join',
                              'stop', 'serve_app', 'serve_app_with'}, functions
    assert functions['input_source']['sig'] == 'fn input_source(s: InputStream) -> BodySource'
    assert functions['handle_port']['sig'] == 'fn handle_port(h: ServerHandle) -> Int'
    types = {item['name']: item for item in web[0]['types']}
    assert set(types) == {'ServerConfig', 'ServerHandle'}, types
    assert [field['name'] for field in types['ServerConfig']['ctors'][0]['fields']] == [
        'host', 'port', 'max_body', 'errors']
    assert types['ServerHandle']['ctors'] == [], types['ServerHandle']

    # Prepare isolated fixture files/directories so all CLI refusal, source-case,
    # and coordinate-priority checks can execute safely in parallel while
    # preserving deterministic ordering and exact invocation/assertion counts.
    plain_valid = work / 'plain_valid.dawn'
    plain_valid.write_text('pub fn visible() -> Int = 1\n')
    invalid = work / 'invalid.json'
    invalid.write_text('{')
    changed = work / 'changed'
    shutil.copytree(metadata, changed)
    table = json.loads((changed / 'manifest.json').read_bytes())
    class_file = changed / table['classes'][0]['path']
    class_file.write_bytes(b'bad')
    plain_missing = work / 'plain_missing_import.dawn'
    plain_missing.write_text('use java "absent.NotInTheManifest"\npub fn visible() -> Int = 1\n')
    plain_implicit = work / 'plain_implicit.dawn'
    plain_implicit.write_text('use java "java.lang.String"\npub fn visible() -> Int = 1\n')

    cases = source_cases(work)
    # The platform pack suffices for these cases; custom Java fixtures remain
    # in the existing semantic-host gate rather than being compiled again here.
    grouped = []
    doc_error_cases = []
    app = work / 'app'
    for case in cases:
        if case['name'] in ('bridges', 'arrays', 'sam', 'bad-array', 'bad-sam'):
            continue
        target = Path(case['path'])
        if case['expected'] == 'doc-error':
            # Writer failures need a program without checker errors.
            doc_error_cases.append((case['name'], target, [target], 1, case['contains']))
        elif case['name'] == 'bad-dependency-test':
            grouped.append({**case, 'path': str(work / 'dependency/src/lib.dawn')})
        else:
            destination = app / 'src' / target.name
            shutil.copyfile(target, destination)
            grouped.append({**case, 'path': str(destination)})

    dep = work / 'coordinate_dep'
    (dep / 'src').mkdir(parents=True)
    (dep / 'src/lib.dawn').write_text('pub fn value() -> Int = 1\n')
    header = 'schema = 1\nname = "app"\n'
    java = '[java-deps]\napi = "fixture:api:1"\n'
    (dep / 'dawn.toml').write_text('schema = 1\nname = "dep"\n' + java)

    def make_coord_app(dirname, manifest_text):
        capp = work / dirname
        (capp / 'src').mkdir(parents=True)
        (capp / 'src/main.dawn').write_text('pub fn main() -> Unit !io = ()\n')
        (capp / 'dawn.toml').write_text(manifest_text)
        return capp

    coord_direct = make_coord_app('coordinate_app_direct', header + java)
    coord_transitive = make_coord_app(
        'coordinate_app_transitive', header + '[deps]\ndep = "../coordinate_dep"\n')
    coord_bad_name = make_coord_app(
        'coordinate_app_bad_name', 'schema = 1\nname = "Bad-Name"\n' + java)

    # Caller-relative manifest; its class paths still resolve from its directory.
    tail_native_specs = [
        ('relative', ['--java-signatures', 'metadata/manifest.json', ROOT / 'packages/sha2'], 0, None),
        ('missing-value', ['--java-signatures'], 2, '--java-signatures needs a path'),
        ('duplicate', ['--java-signatures', manifest, '--java-signatures', manifest],
         2, '--java-signatures may only be specified once'),
        ('stdlib-conflict', ['--stdlib', '--java-signatures', manifest],
         2, '--java-signatures requires a source target'),
        ('builtins-conflict', ['--builtins', '--java-signatures', manifest],
         2, '--java-signatures requires a source target'),
        ('empty', ['--java-signatures', '', plain_valid], 2, 'error: Java metadata path:'),
        ('absent', ['--java-signatures', 'absent.json', plain_valid], 2, 'error: Java metadata path:'),
        ('help-value', ['--java-signatures', '--help', plain_valid], 2, 'error: Java metadata path:'),
        ('invalid-json', ['--java-signatures', invalid, plain_valid],
         2, 'error: Java metadata schema:'),
        ('changed-class', ['--java-signatures', changed / 'manifest.json', plain_valid],
         2, 'error: Java metadata identity:'),
        ('missing-import', ['--java-signatures', manifest, plain_missing],
         2, 'reference absent.NotInTheManifest'),
        ('implicit-refusal', [plain_implicit], 1, '`use java` is not available in this compiler'),
    ]
    for flag in ('--cp', '--closure', '--native', '--vendor'):
        args = ['--java-signatures', manifest, flag]
        if flag == '--cp':
            args.append(str(metadata))
        tail_native_specs.append((
            flag[2:] + '-refusal', args + [plain_implicit], 2,
            flag + ' is not supported by the native compiler'))

    tail_compare_specs = doc_error_cases + [
        ('source-analysis', app, ['--java-signatures', manifest, app], 1, 'missingDependencyMember'),
    ]
    tail_coord_specs = [
        ('coordinates-False', ['--java-signatures', invalid, coord_direct], 2, 'fixture:api:1'),
        ('coordinates-True', ['--java-signatures', invalid, coord_transitive], 2, 'fixture:api:1'),
        ('plan-priority', ['--java-signatures', invalid, coord_bad_name],
         1, 'invalid package name `Bad-Name`'),
    ]

    if jobs <= 1:
        rel_result = run_native(*tail_native_specs[0])
        count += 1
        assert rel_result.stdout == (work / 'sha2.jvm.stdout').read_bytes()
        for spec in tail_native_specs[1:]:
            run_native(*spec)
            count += 1
        for label, target, args, code, fragment in tail_compare_specs:
            comparisons.append(compare_one(label, target, args, code, fragment))
            count += 1
        for spec in tail_coord_specs:
            run_native(*spec)
            count += 1
    else:
        with ThreadPoolExecutor(max_workers=jobs) as pool:
            # Submit heavier JVM+native comparisons first so they overlap with
            # the fast native-only refusal checks.
            cmp_futs = [
                (label, code, pool.submit(run_native, label, args, code, fragment),
                 pool.submit(run_jvm_doc, target))
                for label, target, args, code, fragment in tail_compare_specs
            ]
            nat_futs = [pool.submit(run_native, *spec) for spec in tail_native_specs]
            coord_futs = [pool.submit(run_native, *spec) for spec in tail_coord_specs]

            rel_result = nat_futs[0].result()
            count += 1
            assert rel_result.stdout == (work / 'sha2.jvm.stdout').read_bytes()
            for fut in nat_futs[1:]:
                fut.result()
                count += 1
            for label, code, nfut, jfut in cmp_futs:
                comparisons.append(verify_pair(label, nfut.result(), jfut.result(), code))
                count += 1
            for fut in coord_futs:
                fut.result()
                count += 1

    diagnostics = (work / 'source-analysis.native.stderr').read_bytes()
    for case in grouped:
        path = case['path'].encode()
        if case['expected'] == 'ok':
            assert path not in diagnostics, case
        else:
            assert path in diagnostics and case['contains'].encode() in diagnostics, case
    (work / 'summary.json').write_text(json.dumps(dict(
        packages=inventory, comparisons=comparisons,
        native_assertions=count + len(grouped) - 1, native_invocations=count,
        grouped_source_cases=grouped,
        manifest_sha256=hashlib.sha256(manifest.read_bytes()).hexdigest(),
        external_tool_calls=0), indent=2) + '\n')
    print(f'OK native doc metadata: {len(inventory)} packages and stdlib byte-identical; '
          f'{count + len(grouped) - 1} case assertions in {count} CLI invocations; '
          'no external tool calls', flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--dawnc', type=Path, required=True)
    parser.add_argument('--out', type=Path, required=True)
    arguments = parser.parse_args()
    check(arguments.dawnc.resolve(), arguments.out)
