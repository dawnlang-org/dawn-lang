"""Exercise the oracle through the real shell launcher without building a JAR.

A deployed launcher and a recording Java stand-in expose the actual arguments,
inherited CPU allowance, bytes and status. Running this before qualification
keeps caller JVM settings from silently restoring a host-sized compiler pool.
"""
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
from unittest.mock import patch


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
        with patch.dict(os.environ, JAVA_HOME=str(jdk), DAWN_SEED_CHAIN='jar',
                        DAWN_JVM_OPTS=hostile):
            result = oracle([str(launcher), 'doc', 'source.dawn'])
            assert os.environ['DAWN_JVM_OPTS'] == hostile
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


if __name__ == '__main__':
    from doc_metadata import ROOT, discover_packages, jvm_oracle
    verify_oracle(jvm_oracle, ROOT)
    verify_discovery(discover_packages)
