"""Exercise the oracle through the real shell launcher without building a JAR.

A deployed launcher and a recording Java stand-in expose the actual arguments,
inherited CPU allowance, bytes and status. Running this before qualification
keeps caller JVM settings from silently restoring a host-sized compiler pool.
"""
import io
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import threading
import time
import unittest


def verify_oracle(oracle, root):
    with tempfile.TemporaryDirectory(prefix='doc-oracle-') as directory:
        tree = Path(directory)
        (tree / 'bin').mkdir()
        (tree / 'build').mkdir()
        (tree / 'build/dawn-selfhost.jar').touch()
        launcher = tree / 'bin/dawn'
        shutil.copy2(root / 'bin/dawn', launcher)
        jdk = tree / 'jdk'
        (jdk / 'bin').mkdir(parents=True)
        java = jdk / 'bin/java'
        java.write_text(f'#!{sys.executable}\n'
                        'import json, resource, sys\n'
                        'print(json.dumps(dict(args=sys.argv[1:], '
                        'limit=resource.getrlimit(resource.RLIMIT_CPU))))\n'
                        'sys.stderr.buffer.write(b"probe\\x00stderr")\n'
                        'sys.exit(7)\n')
        java.chmod(0o755)
        hostile = '-XX:ActiveProcessorCount=256 -XX:+UseParallelGC'
        # Pass an isolated environment copy rather than mutating process-global
        # os.environ, because verify_oracle runs concurrently with JDK metadata
        # preparation and JVM warmup inside doc_metadata.check().
        caller_env = dict(os.environ, JAVA_HOME=str(jdk), DAWN_SEED_CHAIN='jar',
                          DAWN_JVM_OPTS=hostile)
        result = oracle([str(launcher), 'doc', 'source.dawn'], base_env=caller_env)
        assert caller_env['DAWN_JVM_OPTS'] == hostile
        assert os.environ.get('JAVA_HOME') != str(jdk)
        assert (result.returncode, result.stderr) == (7, b'probe\x00stderr'), result
        value = json.loads(result.stdout)
        options = value['args'][:value['args'].index('-jar')]
        assert [x for x in options if x.startswith('-XX:ActiveProcessorCount=')] == [
            '-XX:ActiveProcessorCount=2'], options
        assert '-XX:+UseSerialGC' in options and '-XX:+UseParallelGC' not in options
        assert value['args'][-2:] == ['doc', 'source.dawn'], value
        assert value['limit'] == [30, 31], value
    print('OK doc JVM oracle: bounded processors, caller isolation, CPU allowance, bytes/status')


def _make_pkg(root, name, manifest=None, with_src=True, with_dawn=True):
    pkg_dir = root / 'packages' / name
    pkg_dir.mkdir(parents=True, exist_ok=True)
    if manifest is not None:
        (pkg_dir / 'dawn.toml').write_text(manifest, encoding='utf-8')
    if with_src:
        src_dir = pkg_dir / 'src'
        src_dir.mkdir(exist_ok=True)
        if with_dawn:
            (src_dir / 'lib.dawn').write_text('## Doc.\npub fn f() -> Int = 1\n',
                                            encoding='utf-8')


def _expect_refusal(fn, fragment, label):
    try:
        fn()
    except ValueError as error:
        assert fragment in str(error), (label, str(error))
        return
    raise AssertionError(f'{label}: expected ValueError containing {fragment!r}')


def verify_discovery(discover):
    with tempfile.TemporaryDirectory(prefix='doc-discover-') as directory:
        tree = Path(directory)
        # Missing packages/ directory fails closed.
        _expect_refusal(lambda: discover(tree), 'missing packages directory', 'missing dir')

        # Empty packages/ directory fails closed.
        (tree / 'packages').mkdir()
        _expect_refusal(lambda: discover(tree), 'no packages discovered', 'empty dir')

        # Seed required contract packages and verify sorted discovery.
        _make_pkg(tree, 'web-jvm', 'schema = 1\nname = "web_jvm"\n')
        _make_pkg(tree, 'sha2', 'schema = 1\nname = "sha2"\n')
        assert discover(tree) == ['sha2', 'web-jvm']

        # Adding a synthetic package is picked up automatically in sorted order.
        _make_pkg(tree, 'alpha', 'schema = 1\nname = "alpha"\n')
        _make_pkg(tree, 'zeta', 'schema = 1\nname = "zeta"\n')
        assert discover(tree) == ['alpha', 'sha2', 'web-jvm', 'zeta']

        # Removing a synthetic package immediately updates the discovered list.
        shutil.rmtree(tree / 'packages' / 'alpha')
        assert discover(tree) == ['sha2', 'web-jvm', 'zeta']

        # Stray file in packages/ fails closed rather than being ignored.
        stray = tree / 'packages' / 'README.txt'
        stray.write_text('stray\n', encoding='utf-8')
        _expect_refusal(lambda: discover(tree), 'unexpected non-directory', 'stray file')
        stray.unlink()

        # Directory missing dawn.toml fails closed.
        broken = tree / 'packages' / 'broken'
        broken.mkdir()
        _expect_refusal(lambda: discover(tree), 'missing dawn.toml', 'missing manifest')

        # Malformed dawn.toml fails closed.
        (broken / 'dawn.toml').write_text('name = [unclosed\n', encoding='utf-8')
        _expect_refusal(lambda: discover(tree), 'invalid dawn.toml', 'bad toml')

        # dawn.toml missing name fails closed.
        (broken / 'dawn.toml').write_text('schema = 1\n', encoding='utf-8')
        _expect_refusal(lambda: discover(tree), 'missing non-empty name', 'missing name')

        # Missing src/ fails closed.
        (broken / 'dawn.toml').write_text('schema = 1\nname = "broken"\n', encoding='utf-8')
        _expect_refusal(lambda: discover(tree), 'missing src/', 'missing src')

        # Empty src/ without .dawn files fails closed.
        (broken / 'src').mkdir()
        _expect_refusal(lambda: discover(tree), 'no .dawn files', 'empty src')
        shutil.rmtree(broken)

        # Symlinked package directory fails closed.
        link = tree / 'packages' / 'alias'
        link.symlink_to(tree / 'packages' / 'zeta')
        _expect_refusal(lambda: discover(tree), 'symbolic link', 'symlink pkg')
        link.unlink()

        # Missing required special package (web-jvm) fails closed.
        shutil.rmtree(tree / 'packages' / 'web-jvm')
        _expect_refusal(lambda: discover(tree), 'missing required contract package', 'missing web-jvm')
    print('OK doc package discovery: auto-add/remove and 9 fail-closed refusal controls')


def verify_parallel_determinism(run_ordered, detect_jobs):
    # Deliberately invert task sleep durations so concurrent completion order
    # reverses input order; output ordering must stay identical to jobs=1.
    delays = [0.06, 0.04, 0.02, 0.0]

    def make_tasks():
        return [
            (lambda idx=idx, d=d: (time.sleep(d), f'pkg-{idx}')[1])
            for idx, d in enumerate(delays)
        ]

    serial = run_ordered(make_tasks(), 1)
    parallel = run_ordered(make_tasks(), 4)
    assert serial == parallel == ['pkg-0', 'pkg-1', 'pkg-2', 'pkg-3'], (serial, parallel)

    # First-failure reporting stays deterministic in input order even when a
    # later task fails faster than an earlier failing task.
    def fail_early():
        time.sleep(0.05)
        raise ValueError('first-failure')

    def fail_fast():
        raise ValueError('later-faster-failure')

    for workers in (1, 4):
        try:
            run_ordered([lambda: 'ok', fail_early, fail_fast], workers)
        except ValueError as error:
            assert str(error) == 'first-failure', (workers, str(error))
        else:
            raise AssertionError(f'expected deterministic failure under jobs={workers}')

    # Verify both env knobs and refusal of invalid values without mutating
    # process-global os.environ or sys.stderr.
    assert detect_jobs(env={'DAWN_DOC_METADATA_JOBS': '6', 'DOC_METADATA_JOBS': '3'}) == 6
    assert detect_jobs(env={'DAWN_DOC_METADATA_JOBS': '', 'DOC_METADATA_JOBS': '5'}) == 5
    for var in ('DAWN_DOC_METADATA_JOBS', 'DOC_METADATA_JOBS'):
        for bad in ('0', '-2', 'abc'):
            env = {'DAWN_DOC_METADATA_JOBS': '', 'DOC_METADATA_JOBS': ''}
            env[var] = bad
            err_buf = io.StringIO()
            try:
                detect_jobs(env=env, err_stream=err_buf)
            except SystemExit as exc:
                assert exc.code == 2, (var, bad, exc.code)
                assert var in err_buf.getvalue(), (var, err_buf.getvalue())
            else:
                raise AssertionError(f'accepted invalid {var}={bad!r}')
    print('OK doc metadata concurrency: deterministic ordering, failure priority, job validation')


def _load_doc_metadata():
    script_dir = str(Path(__file__).resolve().parent)
    if script_dir not in sys.path:
        sys.path.insert(0, script_dir)
    import doc_metadata
    return doc_metadata


class DocMetadataTest(unittest.TestCase):
    def test_verify_oracle(self):
        dm = _load_doc_metadata()
        verify_oracle(dm.jvm_oracle, dm.ROOT)

    def test_verify_discovery(self):
        dm = _load_doc_metadata()
        verify_discovery(dm.discover_packages)

    def test_verify_parallel_determinism(self):
        dm = _load_doc_metadata()
        verify_parallel_determinism(dm.run_ordered, dm.detect_jobs)

    def test_verify_oracle_no_os_environ_race_with_parallel_jdk_reader(self):
        """Regression test for the concurrent JAVA_HOME poisoning race.

        Previously verify_oracle used patch.dict(os.environ, JAVA_HOME=temp_jdk)
        while doc_metadata.check() ran prepare(os.environ['JAVA_HOME'], ...)
        in a sibling ThreadPoolExecutor worker, causing FileNotFoundError on
        /tmp/doc-oracle-.../jdk/release.
        """
        dm = _load_doc_metadata()
        with tempfile.TemporaryDirectory(prefix='doc-jdk-sentinel-') as sentinel_dir:
            sentinel_jdk = Path(sentinel_dir)
            (sentinel_jdk / 'release').write_bytes(b'JAVA_VERSION="21"\n')
            prev_java_home = os.environ.get('JAVA_HOME')
            prev_jvm_opts = os.environ.get('DAWN_JVM_OPTS')
            os.environ['JAVA_HOME'] = str(sentinel_jdk)
            os.environ.pop('DAWN_JVM_OPTS', None)
            try:
                in_oracle = threading.Barrier(2, timeout=10)
                reader_done = threading.Barrier(2, timeout=10)
                observed = {}

                def synchronized_oracle(command, base_env=None):
                    in_oracle.wait()
                    result = dm.jvm_oracle(command, base_env=base_env)
                    reader_done.wait()
                    return result

                def concurrent_prepare_reader():
                    in_oracle.wait()
                    java_home = os.environ['JAVA_HOME']
                    observed['java_home'] = java_home
                    observed['jvm_opts'] = os.environ.get('DAWN_JVM_OPTS')
                    observed['release'] = (Path(java_home) / 'release').read_bytes()
                    reader_done.wait()
                    return 'ok'

                results = dm.run_ordered([
                    lambda: verify_oracle(synchronized_oracle, dm.ROOT),
                    concurrent_prepare_reader,
                ], jobs=2)
                self.assertEqual(results[1], 'ok')
                self.assertEqual(observed['java_home'], str(sentinel_jdk))
                self.assertIsNone(observed['jvm_opts'])
                self.assertEqual(observed['release'], b'JAVA_VERSION="21"\n')
            finally:
                if prev_java_home is None:
                    os.environ.pop('JAVA_HOME', None)
                else:
                    os.environ['JAVA_HOME'] = prev_java_home
                if prev_jvm_opts is None:
                    os.environ.pop('DAWN_JVM_OPTS', None)
                else:
                    os.environ['DAWN_JVM_OPTS'] = prev_jvm_opts


if __name__ == '__main__':
    dm = _load_doc_metadata()
    verify_oracle(dm.jvm_oracle, dm.ROOT)
    verify_discovery(dm.discover_packages)
    verify_parallel_determinism(dm.run_ordered, dm.detect_jobs)
