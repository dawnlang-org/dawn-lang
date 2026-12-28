#!/usr/bin/env python3
"""Offline zero-JDK verification and rollback rehearsal for Schema 3 native releases.

Why this exists: R5-Prep Gate 3 requires proving that the pure-native seven-asset
release protocol (schema 3, omitting dawn-selfhost.jar and replacing jvm_reference
with the four-invariant clang-vs-gcc dual_cc_cross_check proof) works end to end
without a JDK on PATH, fails closed on missing assets, extra JARs, or tampered
dual-compiler digests, and closes the full release -> promote -> rollback -> revoke
lifecycle against both synthetic chains and a sandboxed copy of the live repo lock.

Runs offline in a few seconds with a tiny static fake compiler and a poisoned
java/javac/jar PATH sentinel so any accidental JVM invocation fails immediately.
"""

import argparse
import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from unittest.mock import patch

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))
import native_release as nr  # noqa: E402
import native_seed.contract as c  # noqa: E402
from native_seed import environment, lockchain, test_support  # noqa: E402
import release_publish as rp  # noqa: E402

installer = nr.installer
CANDIDATE = ROOT / "scripts/native-seed-candidate-v0.104.0.json"
passed = 0


def ok(condition, name):
    global passed
    if not condition:
        raise AssertionError(name)
    passed += 1
    print("OK  " + name, flush=True)


def refuses(name, code, thunk):
    try:
        thunk()
    except (c.Rejected, ValueError, KeyError, TypeError) as exc:
        ok(code in str(exc), f"{name} is refused ({code})")
        return
    raise AssertionError(f"{name} was accepted")


def sha256(data):
    return hashlib.sha256(data).hexdigest()


FAKE = r'''
#include <stdio.h>
#include <string.h>
int main(int n, char **v) {
  const char *salt = SALT;
  (void)salt;
  if (n == 2 && !strcmp(v[1], "--version")) { puts("dawnc " VERSION " (native) " SHORT); return 0; }
  if (n == 4 && !strcmp(v[1], "version") && !strcmp(v[2], "-m")) { printf("\tbuild\t" FULL "\n"); return 0; }
  return 2;
}
'''


def fake_compiler(work, name, version, build, salt):
    source = work / (name + ".c")
    source.write_text(FAKE)
    binary = work / name
    subprocess.run(
        [
            os.environ.get("CC", "cc"),
            "-static",
            "-O0",
            f'-DVERSION="{version}"',
            f'-DSHORT="{build[:15]}"',
            f'-DFULL="{build}"',
            f'-DSALT="{salt}"',
            str(source),
            "-o",
            str(binary),
        ],
        check=True,
        capture_output=True,
    )
    return binary


def make_java_sentinel(work):
    """Install poisoned java/javac/jar executables that abort if anything invokes a JDK."""
    sent_home = work / "no-jdk"
    sent_bin = sent_home / "bin"
    sent_bin.mkdir(parents=True, exist_ok=True)
    sent_log = work / "java-sentinel.log"
    for tool in ("java", "javac", "jar", "javap"):
        path = sent_bin / tool
        path.write_text(
            "#!/bin/sh\n"
            f'printf "%s %s\\n" "$0" "$*" >> "{sent_log}"\n'
            "exit 97\n"
        )
        path.chmod(0o755)
    env = dict(os.environ)
    env.pop("DAWN_SEED_CHAIN", None)
    env.pop("DAWN_SEED", None)
    env.pop("DAWN_NATIVE_SEED_LOCK", None)
    env["JAVA_HOME"] = "/nonexistent"
    env["PATH"] = str(sent_bin) + os.pathsep + env.get("PATH", "/usr/bin:/bin")
    return env, sent_log


class FakeGh:
    """Immutable release store for Schema 3 publish contract checks."""

    def __init__(self):
        self.releases = {}
        self.uploads = []
        self.fail_at = None
        self.cut_off = False
        self.late = {}
        self.starter = False
        self.states = {}
        self.downloads = []

    def exists(self, tag):
        return tag in self.releases

    def create(self, tag):
        assert tag not in self.releases
        self.releases[tag] = {}

    def assets(self, tag):
        return [
            dict(name=name, state=self.states.get((tag, name), "uploaded"))
            for name in sorted(self.releases[tag]) + sorted(self.late.get(tag, {}))
        ]

    def download(self, tag, name):
        assert self.states.get((tag, name), "uploaded") == "uploaded"
        self.downloads.append(name)
        store = {**self.releases[tag], **self.late.get(tag, {})}
        return store[name]

    def upload(self, tag, path):
        name = Path(path).name
        assert name not in self.releases[tag]
        self.uploads.append(name)
        if self.fail_at is not None and len(self.uploads) == self.fail_at:
            if self.cut_off:
                self.late.setdefault(tag, {})[name] = Path(path).read_bytes()
            if self.starter:
                self.releases[tag][name] = b""
                self.states[tag, name] = "starter"
            raise subprocess.CalledProcessError(1, "gh release upload", stderr=b"HTTP 502: Bad Gateway")
        self.releases[tag][name] = Path(path).read_bytes()


def fixture_lock(directory, label):
    lockchain.initial(directory, CANDIDATE, sha256(label.encode()))
    return directory / lockchain.LOCK_NAME


def make_dual_cc_proof(b_clang_bytes, b_gcc_bytes, emit_seed=b"canonical-selfhost-c"):
    b_clang = sha256(b_clang_bytes)
    b_gcc = sha256(b_gcc_bytes)
    emit_sha = sha256(emit_seed)
    return {
        "primary_family": "clang",
        "secondary_family": "gcc",
        "b_clang_sha256": b_clang,
        "c_clang_sha256": b_clang,
        "b_gcc_sha256": b_gcc,
        "c_gcc_sha256": b_gcc,
        "cross_clang_sha256": b_clang,
        "cross_gcc_sha256": b_gcc,
        "emit_c_clang_sha256": emit_sha,
        "emit_c_gcc_sha256": emit_sha,
    }


def write_info(directory, info):
    (directory / installer.METADATA).write_bytes(nr.canonical(info))


def live_repo_rollback_drill(work, zero_jdk_env):
    """Run a zero-JDK rollback drill on a sandboxed copy of the real repo lock chain."""
    sandbox = work / "live-lock-sandbox"
    sandbox.mkdir()
    lock_src, hist_src, rev_src = lockchain.paths()
    lock_dst, hist_dst, rev_dst = lockchain.paths(sandbox)
    shutil.copyfile(lock_src, lock_dst)
    if rev_src.exists():
        shutil.copyfile(rev_src, rev_dst)
    shutil.copytree(hist_src, hist_dst)
    before = lockchain.load(sandbox)
    current_seq = before.lock["sequence"]
    prior_candidates = [
        item[0]
        for item in before.chain[:-1]
        if item[0]["seed"]["sha256"] not in before.revoked
        and item[0]["seed"]["sha256"] != before.lock["seed"]["sha256"]
    ]
    ok(len(prior_candidates) >= 1, "live repo lock chain has at least one earlier qualified rollback target")
    target_lock = prior_candidates[-1]
    target_seq = target_lock["sequence"]
    res = subprocess.run(
        [
            sys.executable,
            "-B",
            str(ROOT / "scripts/advance-native-seed.py"),
            "rollback",
            str(target_seq),
            "--reason",
            "schema3-live-rollback-drill",
            "--scripts-dir",
            str(sandbox),
        ],
        env=zero_jdk_env,
        capture_output=True,
        text=True,
    )
    ok(
        res.returncode == 0 and f"rolled back to sequence {target_seq} as lock {current_seq + 1}" in res.stdout,
        f"zero-JDK live-chain rollback seq{current_seq} -> seq{target_seq} succeeds",
    )
    after = lockchain.load(sandbox)
    ok(
        after.lock["sequence"] == current_seq + 1
        and after.lock["lineage"]["rolled_back_to"] == target_seq
        and after.lock["seed"] == target_lock["seed"],
        "sandboxed live-chain rollback restores prior qualified seed and preserves hash chain",
    )


def run_selftest():
    with tempfile.TemporaryDirectory(prefix="schema3-rehearsal-") as temporary:
        work = Path(temporary)
        zero_jdk_env, sent_log = make_java_sentinel(work)
        head_commit = c.git(ROOT, "rev-parse", "HEAD").decode().strip()
        hosted_env = {**zero_jdk_env, **test_support.hosted_environment(head_commit)}

        with patch.dict(os.environ, hosted_env, clear=True):
            lock_path = fixture_lock(work / "lock", "schema3 rehearsal fixture")
            version = nr.source_version()
            tag = "v" + version
            a = fake_compiler(work, "stage-a", version, "b1:" + "a" * 64, "stage-a")
            b_clang = fake_compiler(work, "stage-b-clang", version, "b1:" + "b" * 64, "clang-18")
            b_gcc = fake_compiler(work, "stage-b-gcc", version, "b1:" + "b" * 64, "gcc-13")
            ok(sha256(b_clang.read_bytes()) != sha256(b_gcc.read_bytes()),
               "distinct fake clang and gcc ELFs have different digests")

            dual_proof = make_dual_cc_proof(b_clang.read_bytes(), b_gcc.read_bytes())
            dual_proof_file = work / "dual-cc-proof.json"
            dual_proof_file.write_bytes(nr.canonical(dual_proof))

            api = work / "api.json"
            api.write_text('{"modules": []}\n')
            diff = work / "diff.md"
            diff.write_text("# schema 3 diff\n")
            receipt = work / "chain-receipt.json"
            c.atomic_json(receipt, test_support.chain_record(ROOT, lockchain.release_lock(lock_path), a, b_clang))

            # 1. Producer CLI & API: Schema 3 produces exactly 7 pure-native assets with zero JARs.
            good = work / "pkg-schema3"
            cli_prod = subprocess.run(
                [
                    sys.executable,
                    "-B",
                    str(ROOT / "scripts/native_release.py"),
                    "produce",
                    "--schema",
                    "3",
                    "--lock",
                    str(lock_path),
                    "--native",
                    str(b_clang),
                    "--builder",
                    str(a),
                    "--dual-cc-proof",
                    str(dual_proof_file),
                    "--pub-api",
                    str(api),
                    "--pub-api-diff",
                    str(diff),
                    "--chain-receipt",
                    str(receipt),
                    "--expect-tag",
                    tag,
                    "--skip-smoke",
                    "--out",
                    str(good),
                ],
                env=hosted_env,
                capture_output=True,
                text=True,
            )
            ok(cli_prod.returncode == 0, "native_release.py produce --schema 3 succeeds with zero JDK")
            names = sorted(p.name for p in good.iterdir())
            info = json.loads((good / installer.METADATA).read_bytes())
            ok(
                info["schema"] == 3
                and names == sorted(nr.SCHEMA3_UPLOAD_ORDER)
                and len(names) == 7
                and nr.JAR not in names
                and (nr.JAR + ".sha256") not in names
                and "jvm_reference" not in info
                and info["dual_cc_cross_check"] == dual_proof,
                "schema 3 producer writes exactly 7 pure-native assets with dual_cc_cross_check and zero JARs",
            )
            ok(nr.SCHEMA3_UPLOAD_ORDER[-1] == installer.METADATA, "schema 3 metadata is uploaded last")

            cli_agg = subprocess.run(
                [
                    sys.executable,
                    "-B",
                    str(ROOT / "scripts/native_release.py"),
                    "aggregate",
                    str(good),
                    tag,
                    "--lock",
                    str(lock_path),
                    "--schema",
                    "3",
                ],
                env=hosted_env,
                capture_output=True,
                text=True,
            )
            ok(
                cli_agg.returncode == 0 and "schema 3 (7-asset) aggregate" in cli_agg.stdout,
                "native_release.py aggregate --schema 3 verifies the 7-asset set",
            )

            # Rehearsal mode with Schema 3 transport tag.
            rehearsal_tag = "rehearsal-p3-1-1"
            rehearsal_dir = work / "pkg-rehearsal-s3"
            shutil.copytree(good, rehearsal_dir)
            r_info = copy.deepcopy(info)
            r_info["release"]["tag"] = rehearsal_tag
            r_proof = json.loads((rehearsal_dir / nr.PROOF).read_bytes())
            r_proof["identities_sha256"] = nr.identity_digest(r_info)
            (rehearsal_dir / nr.PROOF).write_bytes(nr.canonical(r_proof))
            r_info["proof"]["sha256"] = sha256((rehearsal_dir / nr.PROOF).read_bytes())
            write_info(rehearsal_dir, r_info)
            environment.select("rehearsal", work)
            try:
                nr.aggregate(rehearsal_dir, rehearsal_tag, lock_path, expected_schema=3)
                ok(True, "rehearsal mode accepts Schema 3 7-asset set")
                with patch.object(installer, "release_origin", return_value=info["release"]["commit"]):
                    installed = installer.install(rehearsal_tag, work / "rehearsal-install", rehearsal_dir, "rehearsal")
                    ok(installed.read_bytes() == b_clang.read_bytes(),
                       "rehearsal installer installs verified Schema 3 ELF")
            finally:
                environment.select("prod")
            refuses(
                "prod aggregate rejects Schema 3 rehearsal tag",
                "release-metadata",
                lambda: nr.aggregate(rehearsal_dir, rehearsal_tag, lock_path),
            )

            # 2. Schema 3 fail-closed negative controls.
            def mutated(label, fn, code, lock=None, expected_schema=None):
                d = work / ("m-" + label.replace(" ", "-").replace("/", "-").replace("=", "-"))
                shutil.copytree(good, d)
                fn(d)
                refuses(label, code, lambda: nr.aggregate(d, tag, lock=lock, expected_schema=expected_schema))

            def meta_edit(fn):
                def apply(d):
                    cur = copy.deepcopy(info)
                    fn(cur)
                    write_info(d, cur)
                return apply

            for asset in nr.SCHEMA3_UPLOAD_ORDER:
                mutated("missing " + asset, lambda d, n=asset: (d / n).unlink(), "release-assets")

            mutated("stray dawn-selfhost.jar", lambda d: (d / nr.JAR).write_bytes(b"PK"), "release-assets")
            mutated("stray dawn-selfhost.jar.sha256",
                    lambda d: (d / (nr.JAR + ".sha256")).write_text("0" * 64 + "  dawn-selfhost.jar\n"),
                    "release-assets")
            mutated("stray extra file", lambda d: (d / "extra.txt").write_text("x"), "release-assets")
            mutated("expected schema 2 on schema 3", lambda d: None, "release-metadata", expected_schema=2)

            mutated("missing dual_cc_cross_check", meta_edit(lambda m: m.pop("dual_cc_cross_check")), "release-metadata")
            mutated(
                "schema 3 with jvm_reference",
                meta_edit(lambda m: m.__setitem__("jvm_reference", {
                    "name": nr.JAR, "kind": "jvm-jar", "sha256": "1" * 64,
                    "commit": info["release"]["commit"], "jdk_equivalence_sha256": "2" * 64,
                })),
                "release-metadata",
            )
            mutated(
                "dual_cc invariant 1 clang B != C",
                meta_edit(lambda m: m["dual_cc_cross_check"].__setitem__("c_clang_sha256", "0" * 64)),
                "release-metadata",
            )
            mutated(
                "dual_cc primary != native sha256",
                meta_edit(lambda m: m["dual_cc_cross_check"].update({
                    "b_clang_sha256": "3" * 64,
                    "c_clang_sha256": "3" * 64,
                    "cross_clang_sha256": "3" * 64,
                })),
                "release-metadata",
            )
            mutated(
                "dual_cc invariant 2 gcc B != C",
                meta_edit(lambda m: m["dual_cc_cross_check"].__setitem__("c_gcc_sha256", "0" * 64)),
                "release-metadata",
            )
            mutated(
                "dual_cc invariant 3 emit_C mismatch",
                meta_edit(lambda m: m["dual_cc_cross_check"].__setitem__("emit_c_gcc_sha256", "0" * 64)),
                "release-metadata",
            )
            mutated(
                "dual_cc invariant 4 cross_clang mismatch",
                meta_edit(lambda m: m["dual_cc_cross_check"].__setitem__("cross_clang_sha256", "0" * 64)),
                "release-metadata",
            )
            mutated(
                "dual_cc invariant 4 cross_gcc mismatch",
                meta_edit(lambda m: m["dual_cc_cross_check"].__setitem__("cross_gcc_sha256", "0" * 64)),
                "release-metadata",
            )
            mutated(
                "dual_cc same compiler spoof",
                meta_edit(lambda m: m["dual_cc_cross_check"].update({
                    "b_gcc_sha256": m["dual_cc_cross_check"]["b_clang_sha256"],
                    "c_gcc_sha256": m["dual_cc_cross_check"]["b_clang_sha256"],
                    "cross_gcc_sha256": m["dual_cc_cross_check"]["b_clang_sha256"],
                })),
                "release-metadata",
            )
            mutated(
                "dual_cc swapped families",
                meta_edit(lambda m: m["dual_cc_cross_check"].__setitem__("primary_family", "gcc")),
                "release-metadata",
            )
            mutated("tampered native ELF", lambda d: (d / nr.ASSET).write_bytes(b_clang.read_bytes() + b"x"),
                    "release-payload")
            mutated("tampered native sha256 sidecar",
                    lambda d: (d / (nr.ASSET + ".sha256")).write_text("0" * 64 + "  " + nr.ASSET + "\n"),
                    "release-payload")
            mutated("tampered native-bootstrap.json",
                    lambda d: (d / nr.PROOF).write_bytes((d / nr.PROOF).read_bytes() + b" "),
                    "release-proof")
            def downgrade_proof_schema(d):
                p = json.loads((d / nr.PROOF).read_bytes())
                p["schema"] = 2
                pb = nr.canonical(p)
                (d / nr.PROOF).write_bytes(pb)
                cur = copy.deepcopy(info)
                cur["proof"]["sha256"] = sha256(pb)
                write_info(d, cur)
            mutated("proof schema 2 on schema 3 release", downgrade_proof_schema, "release-proof")

            # Producer argument fail-closed checks.
            jar_stub = work / "stub.jar"
            jar_stub.write_bytes(b"PK")
            base_args = dict(
                schema=3, lock=str(lock_path), native=str(b_clang), builder=str(a),
                jdk21_jar=None, jdk26_jar=None, dual_cc_proof=str(dual_proof_file),
                pub_api=str(api), pub_api_diff=str(diff), chain_receipt=str(receipt),
                expect_tag=tag, skip_smoke=True, out=str(work / "never-created"),
            )
            refuses(
                "schema 3 produce without dual_cc_proof",
                "release-dual-cc",
                lambda: nr.produce(type("A", (), {**base_args, "dual_cc_proof": None})),
            )
            refuses(
                "schema 3 produce with jdk21_jar",
                "release-jar",
                lambda: nr.produce(type("A", (), {**base_args, "jdk21_jar": str(jar_stub)})),
            )
            refuses(
                "schema 2 produce with dual_cc_proof",
                "release-dual-cc",
                lambda: nr.produce(type("A", (), {
                    **base_args, "schema": 2, "jdk21_jar": str(jar_stub), "jdk26_jar": str(jar_stub),
                })),
            )
            bad_proof = work / "bad-dual-proof.json"
            bad_proof.write_bytes(nr.canonical({**dual_proof, "emit_c_gcc_sha256": "f" * 64}))
            refuses(
                "schema 3 produce with invalid dual_cc_proof",
                "release-dual-cc",
                lambda: nr.produce(type("A", (), {**base_args, "dual_cc_proof": str(bad_proof)})),
            )
            ok(not (work / "never-created").exists(), "refused schema 3 producer writes no output")

            # 3. Installer positive & negative controls for Schema 3.
            with tempfile.TemporaryDirectory(prefix="schema3-install-") as prefix:
                installed = installer.install(tag, prefix, str(good))
                ok(installed.read_bytes() == b_clang.read_bytes(), "installer installs 7-asset Schema 3 package")
                bad_inst = work / "bad-s3-install"
                shutil.copytree(good, bad_inst)
                tampered_info = copy.deepcopy(info)
                tampered_info["dual_cc_cross_check"]["emit_c_gcc_sha256"] = "0" * 64
                write_info(bad_inst, tampered_info)
                refuses(
                    "installer rejects tampered Schema 3 dual_cc_cross_check",
                    "dual_cc_cross_check",
                    lambda: installer.install(tag, prefix, str(bad_inst)),
                )
                ok(installed.read_bytes() == b_clang.read_bytes(), "failed Schema 3 install keeps previous binary")

            # 4. Publisher state machine for 7-asset Schema 3.
            def stage(gh, directory=good):
                logs = []
                rp.publish(gh, tag, directory, patience=1, delay=0, log=logs.append)
                return logs

            gh = FakeGh()
            logs = stage(gh)
            ok(
                gh.uploads == list(nr.SCHEMA3_UPLOAD_ORDER) and any(line.startswith("R0") for line in logs),
                "R0 publishes Schema 3 in exact 7-asset order with metadata last",
            )
            before_store = dict(gh.releases[tag])
            gh.uploads.clear()
            logs = stage(gh)
            ok(gh.uploads == [] and any(line.startswith("R2") for line in logs),
               "R2 verifies sealed Schema 3 release without re-uploading")

            for k in range(1, len(nr.SCHEMA3_UPLOAD_ORDER) + 1):
                gh = FakeGh()
                gh.fail_at = k
                try:
                    stage(gh)
                except subprocess.CalledProcessError:
                    pass
                else:
                    raise AssertionError("upload failure swallowed")
                partial = set(gh.releases[tag])
                ok(installer.METADATA not in partial, f"Schema 3 interruption at upload {k} never seals release")
                gh.fail_at = None
                gh.uploads.clear()
                stage(gh)
                ok(gh.releases[tag] == before_store and set(gh.uploads).isdisjoint(partial),
                   f"Schema 3 rerun after interruption {k} converges without replacing uploaded assets")

            gh = FakeGh()
            stage(gh)
            del gh.releases[tag][nr.PROOF]
            refuses("Schema 3 E1 sealed incomplete", "published-sealed-incomplete", lambda: stage(gh))

            gh = FakeGh()
            stage(gh)
            gh.releases[tag][nr.ASSET] = b"corrupted"
            refuses("Schema 3 E2 bytes differ", "published-differs", lambda: stage(gh))

            # 5. End-to-end release -> promote -> rollback -> revoke closure (zero JDK).
            spec = importlib.util.spec_from_file_location("advance_native_seed", ROOT / "scripts/advance-native-seed.py")
            advance = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(advance)

            commit = info["release"]["commit"]
            seed, std, runtime, registration = advance.evidence_from_assets(good, tag, commit, lock_path, ROOT)
            ok(
                seed["tag"] == tag
                and seed["sha256"] == info["native"]["sha256"]
                and seed["build_id"] == info["native"]["build_id"]
                and registration["evidence_sha256"] == sha256((good / installer.METADATA).read_bytes()),
                "advance-native-seed reads promotion evidence from 7-asset Schema 3 package",
            )

            chain_dir = work / "promo-chain"
            shutil.copytree(lock_path.parent, chain_dir)
            seq1_seed = lockchain.load(chain_dir).lock["seed"]
            lockchain.promote(chain_dir, seed, std, runtime, sha256(b"schema3-qual"), registration)
            seq2 = lockchain.load(chain_dir).lock
            ok(seq2["sequence"] == 2 and seq2["seed"]["tag"] == tag,
               "lock chain advances seq1 -> seq2 from Schema 3 release")
            refuses(
                "old Schema 3 release cannot replay against promoted seq2 lock",
                "release-lineage",
                lambda: nr.aggregate(good, tag, chain_dir / lockchain.LOCK_NAME),
            )

            # Rollback without --reason must fail closed.
            no_reason = subprocess.run(
                [
                    sys.executable, "-B", str(ROOT / "scripts/advance-native-seed.py"),
                    "rollback", "1", "--scripts-dir", str(chain_dir),
                ],
                env=zero_jdk_env,
                capture_output=True,
                text=True,
            )
            ok(no_reason.returncode != 0 and "lock-reason" in no_reason.stderr,
               "rollback without --reason is refused")

            # Rollback seq2 -> seq1 via CLI under zero JDK.
            rb = subprocess.run(
                [
                    sys.executable, "-B", str(ROOT / "scripts/advance-native-seed.py"),
                    "rollback", "1", "--reason", "schema3-rehearsal-rollback",
                    "--scripts-dir", str(chain_dir),
                ],
                env=zero_jdk_env,
                capture_output=True,
                text=True,
            )
            ok(rb.returncode == 0 and "rolled back to sequence 1 as lock 3" in rb.stdout,
               "zero-JDK rollback CLI restores seq1 as lock 3")
            seq3 = lockchain.load(chain_dir).lock
            ok(seq3["sequence"] == 3 and seq3["seed"] == seq1_seed and seq3["lineage"]["rolled_back_to"] == 1,
               "lock 3 restores exact seq1 seed identity")

            # Revoke seq2 seed and prove revoked re-entry / rollback to seq2 is refused.
            rv = subprocess.run(
                [
                    sys.executable, "-B", str(ROOT / "scripts/advance-native-seed.py"),
                    "revoke", seq2["seed"]["sha256"], "--reason", "schema3-rehearsal-revoke",
                    "--scripts-dir", str(chain_dir),
                ],
                env=zero_jdk_env,
                capture_output=True,
                text=True,
            )
            ok(rv.returncode == 0, "zero-JDK revoke CLI records revoked seq2 seed digest")
            rb_revoked = subprocess.run(
                [
                    sys.executable, "-B", str(ROOT / "scripts/advance-native-seed.py"),
                    "rollback", "2", "--reason", "attempt-revoked-reentry",
                    "--scripts-dir", str(chain_dir),
                ],
                env=zero_jdk_env,
                capture_output=True,
                text=True,
            )
            ok(rb_revoked.returncode != 0 and "seed-revoked" in rb_revoked.stderr,
               "rollback into revoked seq2 seed is refused")

            # 6. Sandboxed rollback drill on the real repository lock chain.
            live_repo_rollback_drill(work, zero_jdk_env)

            # 7. Zero-JDK sentinel proof.
            hits = sent_log.read_text().splitlines() if sent_log.exists() else []
            ok(not hits, f"zero JDK invocations across entire Schema 3 rehearsal (hits={hits})")

    print(f"OK: {passed} schema 3 pure-native release and rollback assertions (zero JDK)")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument(
        "--drill-rollback-only",
        action="store_true",
        help="run only the sandboxed zero-JDK rollback drill against the repository lock chain",
    )
    args = parser.parse_args()
    if args.drill_rollback_only:
        with tempfile.TemporaryDirectory(prefix="schema3-live-rollback-") as temporary:
            work = Path(temporary)
            zero_jdk_env, sent_log = make_java_sentinel(work)
            live_repo_rollback_drill(work, zero_jdk_env)
            hits = sent_log.read_text().splitlines() if sent_log.exists() else []
            ok(not hits, f"zero JDK invocations during live-chain rollback drill (hits={hits})")
        print(f"OK: {passed} live-chain zero-JDK rollback drill assertions")
        return 0
    run_selftest()
    return 0


if __name__ == "__main__":
    sys.exit(main())
