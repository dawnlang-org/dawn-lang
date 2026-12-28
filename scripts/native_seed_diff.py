#!/usr/bin/env python3
"""Resolve and verify the locked N-1 native seed ELF and paired std tree.

Why this exists alongside scripts/seedjar.sh: scripts/selfhost-{fmt,param,run}-diff.sh
historically loaded only the N-1 seed JAR and JDK via seedjar.sh. To run the
same N vs N-1 differential contracts natively with zero JDK dependency (Group
G5 of JVM retirement prep), all three scripts need one shared, fail-closed
resolver that validates the locked native seed ELF from scripts/native-seed-lock.json
(size, SHA-256, ELF header, version, build ID) and extracts + verifies the
paired std/ and runtime/c/ tree from the seed's recorded git commit.
"""

import argparse
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from native_seed import contract as c, lockchain, platforms  # noqa: E402
import native_fetch  # noqa: E402


def _extract_seed_tree(repo: Path, commit: str, out_dir: Path) -> None:
    """Extract std/ and runtime/c/ from the locked seed commit offline via git archive."""
    out_dir.mkdir(parents=True, exist_ok=True)
    proc = subprocess.run(
        ["git", "-C", str(repo), "archive", "--format=tar", commit, "std", "runtime/c"],
        capture_output=True,
        check=False,
    )
    if proc.returncode != 0:
        detail = proc.stderr.decode("utf-8", errors="replace").strip()
        raise c.Rejected(
            f"seed-tree: cannot archive std/ and runtime/c/ from seed commit {commit}: {detail}"
        )
    with tarfile.open(fileobj=io.BytesIO(proc.stdout), mode="r:") as tf:
        for member in tf.getmembers():
            rel = Path(member.name)
            if rel.is_absolute() or ".." in rel.parts:
                raise c.Rejected(f"seed-tree: unsafe archive member: {member.name}")
            if member.issym() or member.islnk():
                raise c.Rejected(f"seed-tree: symlink in seed archive: {member.name}")
        tf.extractall(out_dir)


def _fetch_seed(seed_entry: dict) -> bytes:
    """Download the locked native seed asset from the configured GitHub release."""
    import repo_env

    gh_repo = repo_env.read_env(ROOT)["DAWN_GITHUB_REPO"]
    url = f"https://github.com/{gh_repo}/releases/download/{seed_entry['tag']}/{seed_entry['asset']}"
    return native_fetch.bytes_url(url, seed_entry["sha256"])


def resolve_native_seed(
    repo: Path,
    out_tree: Path,
    seed_override: str | None = None,
) -> dict[str, str]:
    """Verify the locked N-1 native seed binary and extract + verify its paired std/ tree."""
    lock_dir = (repo / "scripts/native-seed-lock.json").parent
    loaded = lockchain.load(lock_dir)
    lock = loaded.lock
    host = platforms.detect_host_platform()
    seed_entry = c.seed_for_platform(lock, host)
    c.require(
        seed_entry["sha256"] not in loaded.revoked,
        "revoked",
        "locked native seed is revoked",
    )

    if seed_override:
        seed_path = Path(seed_override)
        if not seed_path.is_absolute():
            seed_path = (Path.cwd() / seed_path).resolve() if seed_path.exists() else (repo / seed_path).resolve()
        c.require(
            not seed_path.is_symlink() and seed_path.is_file(),
            "seed-override",
            f"native seed path must be a regular non-symlink file: {seed_path}",
        )
        lockchain.verify_seed_bytes(
            c.regular_bytes(seed_path),
            lock,
            target=host.target,
        )
    else:
        seed_path = lockchain.cached_seed(
            lock,
            repo / ".dawn/native-seeds",
            _fetch_seed,
            target=host.target,
        )

    _extract_seed_tree(repo, lock["seed"]["commit"], out_tree)
    c.verify_seed_tree(repo, lock, out_tree)

    return {
        "seed_bin": str(seed_path.resolve()),
        "seed_tag": str(seed_entry["tag"]),
        "seed_commit": str(seed_entry["commit"]),
        "seed_std": str((out_tree / "std").resolve()),
    }


def self_test(repo: Path, seed_override: str | None = None) -> None:
    """Verify fail-closed controls on non-ELF, tampered seed bytes, and tampered std."""
    lock_dir = (repo / "scripts/native-seed-lock.json").parent
    loaded = lockchain.load(lock_dir)
    lock = loaded.lock
    host = platforms.detect_host_platform()
    seed_entry = c.seed_for_platform(lock, host)

    with tempfile.TemporaryDirectory(prefix="native-seed-diff-selftest-") as tmp:
        work = Path(tmp)

        # Control 1: non-ELF shell launcher ./bin/dawn must be refused.
        try:
            resolve_native_seed(repo, work / "t1", seed_override=str(repo / "bin/dawn"))
        except c.Rejected:
            pass
        else:
            raise AssertionError("FAIL: non-ELF bin/dawn was unexpectedly accepted as native seed")

        # Control 2: locate a real locked seed if provided or cached locally,
        # otherwise synthesize a mismatched byte file to prove digest refusal.
        real_seed = None
        if seed_override and Path(seed_override).is_file():
            real_seed = Path(seed_override)
        else:
            cached = repo / ".dawn/native-seeds" / seed_entry["tag"] / seed_entry["asset"]
            if cached.is_file():
                real_seed = cached

        bad_seed = work / "tampered-seed"
        if real_seed is not None:
            raw = bytearray(real_seed.read_bytes())
            raw[-1] ^= 0x01
            bad_seed.write_bytes(bytes(raw))
        else:
            bad_seed.write_bytes(b"\x7fELF" + b"\x00" * 64)
        bad_seed.chmod(0o755)
        try:
            resolve_native_seed(repo, work / "t2", seed_override=str(bad_seed))
        except c.Rejected as exc:
            if not str(exc).startswith("seed-digest:"):
                raise AssertionError(f"FAIL: tampered seed failed with {exc}, expected seed-digest") from exc
        else:
            raise AssertionError("FAIL: tampered native seed bytes were unexpectedly accepted")

        # Control 3: extract real locked std/ tree, flip 1 byte in std/str.dawn,
        # and verify verify_seed_tree fails closed with std-pairing.
        tampered_tree = work / "t3"
        _extract_seed_tree(repo, lock["seed"]["commit"], tampered_tree)
        c.verify_seed_tree(repo, lock, tampered_tree)
        str_dawn = tampered_tree / "std/str.dawn"
        str_dawn.write_bytes(str_dawn.read_bytes() + b"\n# tampered\n")
        try:
            c.verify_seed_tree(repo, lock, tampered_tree)
        except c.Rejected as exc:
            if not str(exc).startswith("std-pairing:"):
                raise AssertionError(f"FAIL: tampered std failed with {exc}, expected std-pairing") from exc
        else:
            raise AssertionError("FAIL: tampered paired std tree was unexpectedly accepted")

        # Control 4: if a real locked seed is present, verify clean end-to-end resolution.
        if real_seed is not None:
            resolved = resolve_native_seed(repo, work / "t4", seed_override=str(real_seed))
            assert Path(resolved["seed_bin"]).is_file()
            assert (Path(resolved["seed_std"]) / "modules.txt").is_file()
            print(
                f"OK: native_seed_diff self-test passed (non-ELF, tampered seed, "
                f"tampered std refused; locked {resolved['seed_tag']} resolved)"
            )
        else:
            print(
                "OK: native_seed_diff self-test passed (non-ELF, tampered seed, "
                "tampered std refused; locked std tree verified offline)"
            )


def main() -> None:
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_res = sub.add_parser("resolve")
    p_res.add_argument("--repo", type=Path, default=ROOT)
    p_res.add_argument("--out-tree", type=Path, required=True)
    p_res.add_argument("--seed", default=None)
    p_res.add_argument("--json", action="store_true")

    p_st = sub.add_parser("self-test")
    p_st.add_argument("--repo", type=Path, default=ROOT)
    p_st.add_argument("--seed", default=None)

    args = ap.parse_args()
    try:
        if args.cmd == "self-test":
            self_test(args.repo.resolve(), args.seed)
        else:
            info = resolve_native_seed(args.repo.resolve(), args.out_tree, args.seed)
            if args.json:
                print(json.dumps(info))
            else:
                for k, v in info.items():
                    print(f"{k}={v}")
    except c.Rejected as exc:
        print(f"error: {exc}", file=sys.stderr)
        sys.exit(2)


if __name__ == "__main__":
    main()
