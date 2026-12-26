#!/usr/bin/env python3
"""Release-prep package version checker for `packages/*/dawn.toml`.

Why this script exists:
Now that Dawn enforces cross-major compatibility purely through semantic version
compatibility classes (`semv_compat_class` + `class_conflicts`) rather than
encoding major numbers in package names, forgetting to bump `version` in
`packages/<pkg>/dawn.toml` before tagging a release lets modified package code
ship under an old version number. Running this check during release preparation
catches unbumped edits under `packages/<pkg>/src/` or `packages/<pkg>/dawn.toml`
relative to the previous release tag (or any `--base <git-ref>`), validates
semver formatting on every package manifest, and flags newly added packages
cleanly without requiring extra CI budget on push.

Usage:
  python3 -B scripts/check-pkg-versions.py [--base <git-ref>] [--report-only]
  python3 -B scripts/check-pkg-versions.py --self-test
"""

from __future__ import annotations

import argparse
import pathlib
import re
import subprocess
import sys
import tempfile
import tomllib

ROOT = pathlib.Path(__file__).resolve().parent.parent
SEMVER_RE = re.compile(r"^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$")


def run_git(repo: pathlib.Path, args: list[str], *, check: bool = True) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["git", *args],
        cwd=str(repo),
        capture_output=True,
        text=True,
        check=check,
    )


def default_base_ref(repo: pathlib.Path) -> str:
    res = run_git(repo, ["describe", "--tags", "--abbrev=0", "--match", "v*"], check=False)
    if res.returncode != 0 or not res.stdout.strip():
        raise RuntimeError(
            "could not determine latest v* tag via `git describe`; pass --base <git-ref> explicitly"
        )
    return res.stdout.strip()


def parse_semver(value: str) -> tuple[int, int, int] | None:
    m = SEMVER_RE.match(value)
    if not m:
        return None
    return (int(m.group(1)), int(m.group(2)), int(m.group(3)))


def read_manifest_meta(raw: str, where: str) -> tuple[str | None, str | None, str | None]:
    try:
        data = tomllib.loads(raw)
    except tomllib.TOMLDecodeError as exc:
        return None, None, f"{where}: invalid TOML ({exc})"
    name = data.get("name")
    version = data.get("version")
    if not isinstance(name, str) or not name:
        return None, None, f"{where}: missing or non-string `name`"
    if not isinstance(version, str) or not version:
        return name, None, f"{where}: missing or non-string `version`"
    if parse_semver(version) is None:
        return name, version, f"{where}: invalid semver `{version}` (expected X.Y.Z)"
    return name, version, None


def git_show_file(repo: pathlib.Path, ref: str, rel_path: str) -> str | None:
    res = run_git(repo, ["show", f"{ref}:{rel_path}"], check=False)
    if res.returncode != 0:
        return None
    return res.stdout


def package_changed_files(repo: pathlib.Path, base_ref: str, pkg_dir: str) -> list[str]:
    paths = [f"{pkg_dir}/src", f"{pkg_dir}/dawn.toml"]
    diff_res = run_git(repo, ["diff", "--name-only", base_ref, "--", *paths], check=True)
    changed = [line.strip() for line in diff_res.stdout.splitlines() if line.strip()]
    untracked_res = run_git(
        repo,
        ["ls-files", "--others", "--exclude-standard", "--", *paths],
        check=True,
    )
    for line in untracked_res.stdout.splitlines():
        item = line.strip()
        if item and item not in changed:
            changed.append(item)
    return sorted(changed)


def audit_packages(repo: pathlib.Path, base_ref: str) -> dict[str, list[str]]:
    pkg_root = repo / "packages"
    results: dict[str, list[str]] = {
        "ok": [],
        "bumped": [],
        "new": [],
        "unbumped": [],
        "invalid": [],
    }
    if not pkg_root.is_dir():
        return results

    for manifest in sorted(pkg_root.glob("*/dawn.toml")):
        pkg_rel = manifest.parent.relative_to(repo).as_posix()
        manifest_rel = manifest.relative_to(repo).as_posix()
        raw_now = manifest.read_text(encoding="utf-8")
        name_now, ver_now, err_now = read_manifest_meta(raw_now, manifest_rel)
        if err_now is not None or ver_now is None:
            results["invalid"].append(err_now or f"{manifest_rel}: invalid manifest")
            continue

        raw_base = git_show_file(repo, base_ref, manifest_rel)
        if raw_base is None:
            results["new"].append(f"{pkg_rel} ({name_now} {ver_now})")
            continue

        _name_base, ver_base, err_base = read_manifest_meta(raw_base, f"{base_ref}:{manifest_rel}")
        if err_base is not None or ver_base is None:
            results["invalid"].append(err_base or f"{base_ref}:{manifest_rel}: invalid manifest")
            continue

        changed = package_changed_files(repo, base_ref, pkg_rel)
        if not changed:
            results["ok"].append(f"{pkg_rel} ({name_now} {ver_now})")
            continue

        parsed_now = parse_semver(ver_now)
        parsed_base = parse_semver(ver_base)
        assert parsed_now is not None and parsed_base is not None
        if parsed_now > parsed_base:
            results["bumped"].append(
                f"{pkg_rel} ({name_now} {ver_base} -> {ver_now}, {len(changed)} changed file(s))"
            )
        else:
            results["unbumped"].append(
                f"{pkg_rel} ({name_now} {ver_now}, base {ver_base}, {len(changed)} changed file(s): "
                + ", ".join(changed[:3])
                + ("..." if len(changed) > 3 else "")
                + ")"
            )

    return results


def self_test() -> int:
    with tempfile.TemporaryDirectory(prefix="check-pkg-versions-test-") as tmp:
        repo = pathlib.Path(tmp)
        run_git(repo, ["init", "-q"])
        run_git(repo, ["config", "user.email", "test@example.com"])
        run_git(repo, ["config", "user.name", "Test User"])

        def write(rel: str, text: str) -> None:
            p = repo / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(text, encoding="utf-8")

        # Initial baseline at tag v0.1.0 with 4 packages.
        write("packages/alpha/dawn.toml", 'schema = 1\nname = "alpha"\nversion = "1.0.0"\n')
        write("packages/alpha/src/a.dawn", "pub fn a() -> Int = 1\n")
        write("packages/beta/dawn.toml", 'schema = 1\nname = "beta"\nversion = "2.0.0"\n')
        write("packages/beta/src/b.dawn", "pub fn b() -> Int = 2\n")
        write("packages/gamma/dawn.toml", 'schema = 1\nname = "gamma"\nversion = "0.2.0"\n')
        write("packages/gamma/src/g.dawn", "pub fn g() -> Int = 3\n")
        write("packages/delta/dawn.toml", 'schema = 1\nname = "delta"\nversion = "1.2.0"\n')
        write("packages/delta/src/d.dawn", "pub fn d() -> Int = 4\n")
        run_git(repo, ["add", "."])
        run_git(repo, ["commit", "-q", "-m", "Initial baseline"])
        run_git(repo, ["tag", "v0.1.0"])

        # Post-tag edits:
        # - alpha: unchanged -> ok
        # - beta: source changed AND version bumped 2.0.0 -> 2.1.0 -> bumped
        # - gamma: source changed WITHOUT version bump -> unbumped
        # - delta: manifest comment changed WITHOUT version bump -> unbumped
        # - epsilon: brand-new package -> new
        write("packages/beta/src/b.dawn", "pub fn b() -> Int = 20\n")
        write("packages/beta/dawn.toml", 'schema = 1\nname = "beta"\nversion = "2.1.0"\n')
        write("packages/gamma/src/g.dawn", "pub fn g() -> Int = 30\n")
        write("packages/delta/dawn.toml", '# edited\nschema = 1\nname = "delta"\nversion = "1.2.0"\n')
        write("packages/epsilon/dawn.toml", 'schema = 1\nname = "epsilon"\nversion = "0.1.0"\n')
        write("packages/epsilon/src/e.dawn", "pub fn e() -> Int = 5\n")
        run_git(repo, ["add", "."])
        run_git(repo, ["commit", "-q", "-m", "Post-tag package changes"])

        base = default_base_ref(repo)
        assert base == "v0.1.0", f"expected v0.1.0, got {base}"
        res = audit_packages(repo, base)
        assert len(res["ok"]) == 1 and res["ok"][0].startswith("packages/alpha "), res
        assert len(res["bumped"]) == 1 and res["bumped"][0].startswith("packages/beta "), res
        assert len(res["new"]) == 1 and res["new"][0].startswith("packages/epsilon "), res
        assert len(res["unbumped"]) == 2, res
        assert res["unbumped"][0].startswith("packages/delta "), res
        assert res["unbumped"][1].startswith("packages/gamma "), res
        assert res["invalid"] == [], res

        # Also verify invalid semver is caught.
        write("packages/badver/dawn.toml", 'schema = 1\nname = "badver"\nversion = "1.2"\n')
        write("packages/badver/src/x.dawn", "pub fn x() -> Int = 0\n")
        res2 = audit_packages(repo, base)
        assert len(res2["invalid"]) == 1 and "invalid semver" in res2["invalid"][0], res2

    print("OK: check-pkg-versions.py self-test passed (6 cases)")
    return 0


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        description="Check packages/*/dawn.toml version bumps against a base git ref."
    )
    parser.add_argument(
        "--base",
        help="Git ref to compare against (default: latest v* tag).",
    )
    parser.add_argument(
        "--report-only",
        action="store_true",
        help="Print the report and exit 0 even when unbumped packages exist.",
    )
    parser.add_argument(
        "--self-test",
        action="store_true",
        help="Run built-in temporary-repo self-tests and exit.",
    )
    args = parser.parse_args(argv)

    if args.self_test:
        return self_test()

    try:
        base_ref = args.base or default_base_ref(ROOT)
        results = audit_packages(ROOT, base_ref)
    except (RuntimeError, subprocess.CalledProcessError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 2

    print(
        f"base={base_ref} "
        f"ok={len(results['ok'])} "
        f"bumped={len(results['bumped'])} "
        f"new={len(results['new'])} "
        f"unbumped={len(results['unbumped'])} "
        f"invalid={len(results['invalid'])}"
    )
    for label in ("invalid", "unbumped", "bumped", "new"):
        for item in results[label]:
            print(f"  {label.upper():8s} {item}")

    if results["invalid"]:
        return 1
    if results["unbumped"] and not args.report_only:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
