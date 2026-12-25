#!/usr/bin/env python3
"""Materialize the current compiler's portable source project without links.

This live-source helper serves existing native tests and mutant compiler
harnesses. It resolves the transitive local `[deps]` closure starting from
`selfhost/dawn.toml` and `compiler-plan/dawn.toml` so unrelated repository
packages are neither copied into compiler trees nor falsely attributed as
compiler inputs. Qualification snapshots use native-seed.py capture and its
committed Git inventory instead.
"""
from collections import deque
from pathlib import Path
import sys
import tempfile
import tomllib
from unittest.mock import patch

# runpy callers do not necessarily put this script's directory on sys.path.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import native_seed.contract as c


def _dep_rel_path(spec):
    if isinstance(spec, str):
        return spec
    if isinstance(spec, dict) and isinstance(spec.get('path'), str):
        return spec['path']
    return None


def _check_no_symlink_components(root, target):
    rel = target.relative_to(root)
    cur = root
    for part in rel.parts:
        cur = cur / part
        c.require(not cur.is_symlink(), 'source-type', f'project path crosses a symbolic link: {cur}')


def compiler_projects(root):
    """Return the deterministic transitive local project closure for the compiler."""
    root = Path(root).resolve()
    seeds = [root / 'selfhost', root / 'compiler-plan']
    seen = {}
    queue = deque(seeds)
    while queue:
        project = queue.popleft()
        c.require(not project.is_symlink(), 'source-type', f'project must be a regular directory: {project.name}')
        resolved = project.resolve()
        try:
            rel = resolved.relative_to(root).as_posix()
        except ValueError:
            c.require(False, 'source-type', f'dependency escapes repository root: {project}')
        if rel in seen:
            continue
        _check_no_symlink_components(root, resolved)
        c.require(resolved.is_dir() and not resolved.is_symlink(),
                  'source-type', f'project must be a regular directory: {resolved.name}')
        manifest_path = resolved / 'dawn.toml'
        raw = c.regular_bytes(manifest_path)
        seen[rel] = resolved
        try:
            manifest = tomllib.loads(raw.decode('utf-8'))
        except (UnicodeDecodeError, tomllib.TOMLDecodeError) as exc:
            c.require(False, 'source-type', f'invalid dawn.toml in {rel}: {exc}')
        deps = manifest.get('deps')
        if isinstance(deps, dict):
            for dep_name in sorted(deps):
                dep_rel = _dep_rel_path(deps[dep_name])
                if dep_rel is None:
                    continue
                target = (resolved / dep_rel)
                # Normalize `..` lexically without following symlinks so a symlinked
                # dependency directory is rejected rather than silently resolved.
                norm = Path(*resolved.parts)
                for part in Path(dep_rel).parts:
                    if part in ('', '.'):
                        continue
                    if part == '..':
                        norm = norm.parent
                    else:
                        norm = norm / part
                try:
                    norm.relative_to(root)
                except ValueError:
                    c.require(False, 'source-type', f'dependency {dep_name} escapes repository root: {dep_rel}')
                _check_no_symlink_components(root, norm)
                c.require(norm.exists(), 'source-missing', f'dependency `{dep_name}` directory missing: {norm}')
                queue.append(norm)
    ordered = [root / 'selfhost', root / 'compiler-plan']
    extras = [seen[k] for k in sorted(seen) if k not in ('selfhost', 'compiler-plan')]
    return ordered + extras


def link_compiler_packages(root, destination):
    """Populate `destination/packages/<name>` symlinks for compiler dep packages only."""
    root = Path(root).resolve()
    destination = Path(destination)
    linked = []
    for project in compiler_projects(root):
        rel = project.relative_to(root)
        if len(rel.parts) == 2 and rel.parts[0] == 'packages':
            target_dir = destination / rel.parts[0]
            target_dir.mkdir(parents=True, exist_ok=True)
            link_path = target_dir / rel.parts[1]
            if not link_path.exists() and not link_path.is_symlink():
                link_path.symlink_to(project, target_is_directory=True)
            linked.append(rel.as_posix())
    return linked


def capture(destination):
    root = Path(__file__).resolve().parents[1]
    destination = c.safe_destination(destination)
    c.require(not destination.exists(), 'destination', 'new directory required')
    projects = compiler_projects(root)
    files = {}
    for project in projects:
        c.require(project.is_dir() and not project.is_symlink(),
                  'source-type', f'project must be a regular directory: {project.name}')
        prefix = project.relative_to(root).as_posix()
        for name in ('dawn.toml', 'dawn.lock'):
            path = project / name
            if path.exists() or path.is_symlink() or name == 'dawn.toml':
                files[prefix + '/' + name] = ('100644', c.regular_bytes(path))
        for path, value in c.scan(project / 'src').items():
            files[prefix + '/src/' + path] = value
    files = c.portable(files)
    c.require('selfhost/src/nmain.dawn' in files, 'source-missing', 'native entry missing')
    c.write_tree(destination, files, readonly=False)
    return destination / 'selfhost/src/nmain.dawn'


def selftest():
    manifests = []
    with tempfile.TemporaryDirectory(prefix='native-source-capture-') as work:
        for name in ('first', 'second'):
            root = Path(work) / name
            for project in ('selfhost', 'compiler-plan', 'packages/inflate', 'packages/unrelated'):
                (root / project / 'src').mkdir(parents=True)
                (root / project / 'dawn.toml').write_text('schema = 1\nname = "fixture"\n')
            (root / 'packages/unrelated/src/unused.dawn').write_text('pub fn unused() -> Int = 1\n')
            (root / 'selfhost/dawn.toml').write_text(
                'schema = 1\nname = "selfhost"\n[java-deps]\na = "g:a:1"\n'
                '[deps]\np = "../compiler-plan"\n')
            (root / 'compiler-plan/dawn.toml').write_text(
                'schema = 1\nname = "plan"\n[deps]\np = "../packages/inflate"\n')
            source = b'pub fn main() -> Unit !io = ()\n'
            (root / 'selfhost/src/nmain.dawn').write_bytes(source)
            script = root / 'scripts/capture.py'
            with patch.dict(capture.__globals__, {'__file__': str(script)}):
                entry = capture(Path(work) / ('captured-' + name))
            assert entry.read_bytes() == source
            captured = entry.parents[2]
            assert not any(p.is_symlink() for p in captured.rglob('*'))
            assert (captured / 'packages/inflate/dawn.toml').is_file()
            assert not (captured / 'packages/unrelated').exists(), 'unrelated package leaked into compiler capture'
            linked_root = Path(work) / ('linked-' + name)
            linked = link_compiler_packages(root, linked_root)
            assert linked == ['packages/inflate'], f'unexpected linked packages: {linked}'
            assert (linked_root / 'packages/inflate/dawn.toml').is_file()
            assert not (linked_root / 'packages/unrelated').exists(), 'unrelated package leaked into compiler links'
            manifests.append((entry.parents[1] / 'dawn.toml').read_bytes())
        assert manifests[0] == manifests[1], 'captured manifest depends on checkout location'
        # Missing transitive dependency must fail closed with source-missing.
        broken = Path(work) / 'first'
        (broken / 'packages/inflate/dawn.toml').unlink()
        try:
            compiler_projects(broken)
            raise AssertionError('missing transitive manifest was not refused')
        except c.Rejected as exc:
            assert str(exc).startswith('source-missing:'), f'unexpected error: {exc}'
    print('OK portable compiler source capture resolves transitive deps only and stays checkout-independent')


if __name__ == '__main__':
    if sys.argv[1:] == ['--selftest']:
        selftest()
    elif len(sys.argv) == 3 and sys.argv[1] == '--link-compiler-packages':
        root = Path(__file__).resolve().parents[1]
        for rel in link_compiler_packages(root, Path(sys.argv[2])):
            print(rel)
    else:
        print(capture(sys.argv[1]))
