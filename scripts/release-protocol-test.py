#!/usr/bin/env python3
"""Contract tests for the schema 2 release protocol.

Why a fake `gh` and a fake compiler: the protocol's interesting behaviour is
what happens when an upload is cut off, when a name already exists with other
bytes, when a release is sealed and incomplete. None of that can be provoked on
demand against the real service, and none of it needs a real compiler. The fake
compiler is a tiny static ELF that answers `--version` and `version -m` like
dawnc does; everything the protocol checks (digests, sizes, build ids, ELF
shape) is a property of those bytes.

Every refusal below is a control: it must fail with the named rejection, and
the pristine package must pass first, so a green run cannot mean "nothing was
looked at".
"""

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
sys.path.insert(0, str(HERE))
import native_release as nr  # noqa: E402
import native_seed.contract as c  # noqa: E402
from native_seed import lockchain, test_support  # noqa: E402
import release_publish as rp  # noqa: E402

installer = nr.installer
ROOT = HERE.parent
CANDIDATE = ROOT / "scripts/native-seed-candidate-v0.104.0.json"
LOCK = None  # a qualified fixture lock, made in main(): the repository's own lock needs a real promotion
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


FAKE = r'''
#include <stdio.h>
#include <string.h>
int main(int n, char **v) {
  if (n == 2 && !strcmp(v[1], "--version")) { puts("dawnc " VERSION " (native) " SHORT); return 0; }
  if (n == 4 && !strcmp(v[1], "version") && !strcmp(v[2], "-m")) { printf("\tbuild\t" FULL "\n"); return 0; }
  return 2;
}
'''


def fake_compiler(work, name, version, build):
    source = work / (name + ".c")
    source.write_text(FAKE)
    binary = work / name
    subprocess.run(["cc", "-static", "-O0", f'-DVERSION="{version}"',
                    f'-DSHORT="{build[:15]}"', f'-DFULL="{build}"', str(source), "-o", str(binary)],
                   check=True, capture_output=True)
    return binary


class FakeGh:
    """A release store. It can create, list, download and upload, and nothing else:
    there is deliberately no delete and no replace, so no code path can use one."""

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
        return [dict(name=name, state=self.states.get((tag, name), "uploaded"))
                for name in sorted(self.releases[tag]) + sorted(self.late.get(tag, {}))]

    def download(self, tag, name):
        assert self.states.get((tag, name), "uploaded") == "uploaded", "an unfinished upload was downloaded"
        self.downloads.append(name)
        store = {**self.releases[tag], **self.late.get(tag, {})}
        return store[name]

    def upload(self, tag, path):
        name = Path(path).name
        assert name not in self.releases[tag], "an upload would replace an existing asset"
        self.uploads.append(name)
        if self.fail_at is not None and len(self.uploads) == self.fail_at:
            if self.cut_off:
                self.late.setdefault(tag, {})[name] = Path(path).read_bytes()
            if self.starter:
                self.releases[tag][name] = b""
                self.states[tag, name] = "starter"
            raise subprocess.CalledProcessError(1, "gh release upload", stderr=b"HTTP 502: Bad Gateway")
        self.releases[tag][name] = Path(path).read_bytes()


def build_package(work):
    version = nr.source_version()
    tag = "v" + version
    a = fake_compiler(work, "stage-a", version, "b1:" + "a" * 64)
    b = fake_compiler(work, "stage-b", version, "b1:" + "b" * 64)
    jar = work / "dawn-selfhost.jar"
    jar.write_bytes(b"PK jar bytes for the contract test\n")
    api = work / "api.json"
    api.write_text('{"modules": []}\n')
    diff = work / "diff.md"
    diff.write_text("# diff\n")
    out = work / "package"
    receipt = work / 'chain-receipt.json'
    c.atomic_json(receipt, test_support.chain_record(ROOT, lockchain.release_lock(LOCK), a, b))
    nr.produce(type("A", (), dict(lock=str(LOCK), native=str(b), builder=str(a), jdk21_jar=str(jar),
                                  jdk26_jar=str(jar), pub_api=str(api), pub_api_diff=str(diff),
                                  chain_receipt=str(work / "chain-receipt.json"), expect_tag=tag, skip_smoke=True, out=str(out))))
    return tag, out


def read(directory, name):
    return (directory / name).read_bytes()


def write_info(directory, info, fix_proof=True):
    """Rewrite metadata the way an attacker with a perfect printer would: still canonical."""
    (directory / installer.METADATA).write_bytes(nr.canonical(info))


def fixture_lock(directory, label):
    """A qualified lock whose receipt digest is a label; only the protocol reads it."""
    lockchain.initial(directory, CANDIDATE, sha256(label.encode()))
    return directory / lockchain.LOCK_NAME


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def main():
    global LOCK
    with tempfile.TemporaryDirectory(prefix="release-protocol-") as temporary:
        work = Path(temporary)
        LOCK = fixture_lock(work / "lock", "release protocol fixture")
        tag, good = build_package(work)
        info = json.loads(read(good, installer.METADATA))
        ok(info["schema"] == 2 and sorted(p.name for p in good.iterdir()) == sorted(nr.UPLOAD_ORDER),
           "the producer writes schema 2 and exactly the nine assets")
        ok(nr.UPLOAD_ORDER[-1] == installer.METADATA, "the metadata is the last asset to be uploaded")
        nr.aggregate(good, tag, LOCK)
        ok(True, "the pristine package passes the aggregate check against the seed lock")

        # Both environments consume the identical nine-asset schema. Only the
        # transport tag differs; the compiler keeps its real source version.
        from native_seed import environment
        rehearsal_tag = 'rehearsal-p3-1-1'
        rehearsal_assets = work / 'rehearsal-assets'
        shutil.copytree(good, rehearsal_assets)
        rehearsal_info = copy.deepcopy(info)
        rehearsal_info['release']['tag'] = rehearsal_tag
        proof = json.loads(read(rehearsal_assets, nr.PROOF))
        proof['identities_sha256'] = nr.identity_digest(rehearsal_info)
        (rehearsal_assets / nr.PROOF).write_bytes(nr.canonical(proof))
        rehearsal_info['proof']['sha256'] = sha256(read(rehearsal_assets, nr.PROOF))
        (rehearsal_assets / installer.METADATA).write_bytes(nr.canonical(rehearsal_info))
        environment.select('rehearsal', work)
        try:
            nr.aggregate(rehearsal_assets, rehearsal_tag, LOCK)
            ok(True, 'rehearsal uses the same nine assets and metadata commit')
            with patch.object(installer, 'release_origin', return_value=info['release']['commit']):
                target = installer.install(rehearsal_tag, work / 'rehearsal-install', rehearsal_assets, 'rehearsal')
                ok(target.read_bytes() == read(good, nr.ASSET), 'rehearsal installer executes the actual verified ELF')
        finally:
            environment.select('prod')
        refuses('production aggregate rejects rehearsal transport', 'release-metadata',
                lambda: nr.aggregate(rehearsal_assets, rehearsal_tag, LOCK))

        # The workflow passes relative paths; the producer runs the binaries with
        # an empty PATH, so a relative name must not be looked up there.
        previous = os.getcwd()
        os.chdir(work)
        try:
            nr.produce(type("A", (), dict(
                lock=str(LOCK), native="stage-b", builder="stage-a", jdk21_jar="dawn-selfhost.jar",
                jdk26_jar="dawn-selfhost.jar", pub_api="api.json", pub_api_diff="diff.md",
                chain_receipt=str(work / "chain-receipt.json"), expect_tag=tag, skip_smoke=True, out="relative-package")))
        finally:
            os.chdir(previous)
        ok(read(work / "relative-package", installer.METADATA) == read(good, installer.METADATA),
           "the producer accepts relative paths and writes the same metadata")

        def mutated(name, change, code, lock=None, rewrite_proof=False):
            directory = work / ("m-" + name.replace(" ", "-").replace("/", "-"))
            shutil.copytree(good, directory)
            change(directory)
            refuses(name, code, lambda: nr.aggregate(directory, tag, lock))

        def meta(key, value, then=None):
            def change(directory):
                value_info = copy.deepcopy(info)
                target = value_info
                parts = key.split(".")
                for part in parts[:-1]:
                    target = target[part]
                target[parts[-1]] = value
                write_info(directory, value_info)
            return change

        for key, value, code in (
                ("schema", 1, "release-metadata"), ("schema", 999, "release-metadata"),
                ("schema", True, "release-metadata"),
                ("native.kind", "jvm-jar", "release-metadata"),
                ("native.stage", "C", "release-metadata"),
                ("native.target", "aarch64-unknown-linux-gnu", "release-metadata"),
                ("native.name", "dawn-selfhost.jar", "release-metadata"),
                ("builder.name", "dawn-selfhost.jar", "release-metadata"),
                ("builder.kind", "jvm-jar", "release-metadata"),
                ("builder.kind", "unknown", "release-metadata"),
                ("builder.stage", "S", "release-metadata"),
                ("builder.version", "0.0.1", "release-metadata"),
                ("bootstrap.parent_receipt_sha256", "bad", "release-metadata"),
                ("bootstrap.std.commit", "0" * 40, "release-metadata"),
                ("jvm_reference.commit", "0" * 40, "release-metadata"),
                ("release.tag", "v0.0.1", "release-metadata"),
                ("release.commit", "abc", "release-metadata"),
                ("native.size", info["native"]["size"] + 1, "release-payload"),
                ("native.sha256", "0" * 64, "release-payload"),
                ("native.build_id", "b1:" + "0" * 64, "release-proof"),
                ("bootstrap.seed.sha256", "0" * 64, "release-proof"),
                ("bootstrap.parent_receipt_sha256", "0" * 64, "release-proof"),
                ("builder.sha256", "0" * 64, "release-proof"),
                ("recipe.recipe_sha256", "0" * 64, "release-proof"),
                ("proof.sha256", "0" * 64, "release-proof")):
            mutated(f"metadata {key}={value!r}"[:70], meta(key, value), code)

        mutated("duplicate JSON key", lambda d: (d / installer.METADATA).write_bytes(
            read(d, installer.METADATA).rstrip()[:-1] + b',"schema":2}'), "release-metadata")
        mutated("non-canonical metadata", lambda d: (d / installer.METADATA).write_bytes(
            json.dumps(info, indent=2).encode()), "release-metadata")
        for name, code in ((nr.ASSET, "release-payload"), (nr.ASSET + ".sha256", "release-payload"),
                           (nr.JAR, "release-jar"), (nr.JAR + ".sha256", "release-jar"),
                           (nr.PROOF, "release-proof")):
            mutated("tampered " + name, lambda d, n=name: (d / n).write_bytes(read(d, n) + b" "), code)
        for name in nr.UPLOAD_ORDER:
            mutated("missing " + name, lambda d, n=name: (d / n).unlink(), "release-assets")
        mutated("an extra asset", lambda d: (d / "extra.txt").write_text("x"), "release-assets")
        mutated("the seed lock differs", lambda d: None, "release-lineage",
                lock=_other_lock(work, "sequence-free"))

        # ---- promotion consumes the nine assets: what the lock would record comes from verified bytes
        spec = importlib.util.spec_from_file_location("advance_native_seed", ROOT / "scripts/advance-native-seed.py")
        advance = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(advance)
        commit = info["release"]["commit"]
        seed, std, runtime, registration = advance.evidence_from_assets(good, tag, commit, LOCK, ROOT)
        ok(seed["tag"] == tag and seed["sha256"] == info["native"]["sha256"] and
           seed["build_id"] == info["native"]["build_id"] and seed["version"] == f"dawnc {tag[1:]} (native)" and
           registration["evidence_sha256"] == sha256(read(good, installer.METADATA)),
           "promotion evidence is read from the verified nine assets")
        refuses("promotion evidence for another commit", "release-lineage",
                lambda: advance.evidence_from_assets(good, tag, "0" * 40, LOCK, ROOT))
        shutil.copytree(good, work / "promo-tampered")
        (work / "promo-tampered" / nr.ASSET).write_bytes(read(good, nr.ASSET) + b"x")
        refuses("promotion evidence from tampered payload", "release-payload",
                lambda: advance.evidence_from_assets(work / "promo-tampered", tag, commit, LOCK, ROOT))
        promoted = work / "promoted"
        shutil.copytree(LOCK.parent, promoted)
        lockchain.promote(promoted, seed, std, runtime, sha256(b"promotion receipt"), registration)
        ok(lockchain.load(promoted).lock["seed"]["tag"] == tag, "the promoted lock records the released seed")
        refuses("a package built from the seed that was just replaced", "release-lineage",
                lambda: nr.aggregate(good, tag, promoted / lockchain.LOCK_NAME))

        # A release must name the qualification its seed rests on (ruling of 2026-11-25).
        def null_qualification(directory):
            proof = json.loads(read(directory, nr.PROOF))
            proof["qualification_sha256"] = None
            proof_bytes = nr.canonical(proof)
            (directory / nr.PROOF).write_bytes(proof_bytes)
            changed = copy.deepcopy(info)
            changed["proof"]["sha256"] = sha256(proof_bytes)
            write_info(directory, changed)
        mutated("a proof that names no qualification", null_qualification, "release-qualification")
        mutated("a proof that names no qualification, with the lock", null_qualification,
                "release-qualification", lock=LOCK)
        candidate_dir = work / "candidate-as-lock"
        candidate_dir.mkdir()
        shutil.copyfile(CANDIDATE, candidate_dir / lockchain.LOCK_NAME)
        unqualified = dict(lock=str(candidate_dir / lockchain.LOCK_NAME), native=str(work / "stage-b"),
                           builder=str(work / "stage-a"), jdk21_jar=str(work / "dawn-selfhost.jar"),
                           jdk26_jar=str(work / "dawn-selfhost.jar"), pub_api=str(work / "api.json"),
                           pub_api_diff=str(work / "diff.md"), chain_receipt=str(work / "chain-receipt.json"), expect_tag=tag,
                           skip_smoke=True, out=str(work / "never"))
        refuses("producing from the unqualified candidate", "lock-", lambda: nr.produce(type("A", (), unqualified)))
        refuses("producing with no lock", "lock-missing", lambda: nr.produce(type("A", (), dict(
            unqualified, lock=str(work / "nowhere" / lockchain.LOCK_NAME)))))
        ok(not (work / "never").exists(), "a refused producer creates no output")
        revoked_dir = work / "revoked-lock"
        fixture_lock(revoked_dir, "revoked fixture")
        lockchain.revoke(revoked_dir, json.loads(CANDIDATE.read_bytes())["seed"]["sha256"], "withdrawn")
        refuses("producing from a revoked seed", "seed-revoked", lambda: nr.produce(type("A", (), dict(
            unqualified, lock=str(revoked_dir / lockchain.LOCK_NAME)))))

        # ---- the installer consumes the same package and refuses the same lies
        with tempfile.TemporaryDirectory(prefix="release-install-") as prefix:
            installed = installer.install(tag, prefix, str(good))
            ok(installed.read_bytes() == read(good, nr.ASSET), "the installer takes the nine-asset package")
            old = installed.read_bytes()
            for name, change in (("schema 1", meta("schema", 1)), ("build id", meta("native.build_id", "b1:" + "0" * 64))):
                bad = work / ("i-" + name.replace(" ", "-"))
                shutil.copytree(good, bad)
                change(bad)
                try:
                    installer.install(tag, prefix, str(bad))
                except (ValueError, KeyError, TypeError, subprocess.SubprocessError):
                    ok(installed.read_bytes() == old, f"the installer refuses {name} and keeps the old binary")
                else:
                    raise AssertionError("installer accepted " + name)

        # ---- the publisher: states, interruption points, no replacement
        listing = [dict(name=installer.METADATA, state="starter"),
                   dict(name=nr.ASSET, state="uploaded")]
        with patch.object(rp.native_fetch, "release_info", return_value={"assets": listing}) as fetch:
            ok(rp.Gh(repo="example/repo").assets(tag) == listing, "the GitHub listing preserves asset states")
            fetch.assert_called_once_with(tag, repo="example/repo")

        def stage(gh, directory=good):
            logs = []
            rp.publish(gh, tag, directory, patience=1, delay=0, log=logs.append)
            return logs

        gh = FakeGh()
        logs = stage(gh)
        ok(gh.uploads == list(nr.UPLOAD_ORDER) and any(line.startswith("R0") for line in logs),
           "R0: creates the release and uploads in the fixed order, metadata last")
        before = dict(gh.releases[tag])
        gh.uploads.clear()
        logs = stage(gh)
        ok(gh.uploads == [] and any(line.startswith("R2") for line in logs) and gh.releases[tag] == before,
           "R2: a sealed, complete release is only verified; nothing is uploaded")

        for k in range(1, len(nr.UPLOAD_ORDER) + 1):
            gh = FakeGh()
            gh.fail_at = k
            try:
                stage(gh)
            except subprocess.CalledProcessError:
                pass
            else:
                raise AssertionError("an upload failure was swallowed")
            partial = set(gh.releases[tag])
            ok(installer.METADATA not in partial, f"interruption at upload {k} never leaves a sealed release")
            gh.fail_at = None
            gh.uploads.clear()
            stage(gh)
            ok(gh.releases[tag] == before and len(set(gh.uploads)) == len(gh.uploads) and
               set(gh.uploads).isdisjoint(partial),
               f"re-run after interruption at upload {k} converges to the same assets without re-uploading any")

        for name in (nr.ASSET, installer.METADATA):
            gh = FakeGh()
            gh.fail_at, gh.cut_off = nr.UPLOAD_ORDER.index(name) + 1, True
            stage(gh)
            ok({**gh.releases[tag], **gh.late[tag]} == before and gh.uploads.count(name) == 1,
               f"a cut-off {name} upload that completes late is compared, not re-uploaded")

            gh = FakeGh()
            gh.fail_at, gh.starter = nr.UPLOAD_ORDER.index(name) + 1, True
            logs = []
            refuses(f"HTTP 502 leaving {name} in starter state", "published-interrupted-upload",
                    lambda: rp.publish(gh, tag, good, patience=1, delay=0, log=logs.append))
            partial, uploads = dict(gh.releases[tag]), list(gh.uploads)
            ok(partial[name] == b"" and name not in gh.downloads and gh.uploads[-1] == name and
               not any(line.startswith("R2") for line in logs),
               f"the {name} placeholder is neither verified nor treated as a seal")
            gh.fail_at = None
            refuses(f"rerun with {name} still in starter state", "manual incident handling required",
                    lambda: stage(gh))
            ok(gh.releases[tag] == partial and gh.uploads == uploads,
               f"the {name} placeholder is kept and the rerun uploads nothing")

        for state in ("starter", "unknown", None):
            gh = FakeGh()
            stage(gh)
            gh.states[tag, nr.ASSET] = state
            refuses(f"a sealed release with asset state {state!r}", "published-interrupted-upload",
                    lambda: stage(gh))
            ok(gh.uploads == list(nr.UPLOAD_ORDER), "an unfinished asset never makes a sealed release writable")

        gh = FakeGh()
        stage(gh)
        complete = gh.assets(tag)
        unfinished = copy.deepcopy(complete)
        next(asset for asset in unfinished if asset['name'] == installer.METADATA)['state'] = 'starter'
        gh.downloads.clear()
        with patch.object(gh, 'assets', side_effect=[complete, unfinished]):
            refuses("a starter metadata asset in the final listing", "published-interrupted-upload",
                    lambda: stage(gh))
        ok(len(gh.downloads) == len(nr.UPLOAD_ORDER) and gh.uploads == list(nr.UPLOAD_ORDER),
           "the final listing is checked before aggregate downloads, without another upload")

        gh = FakeGh()
        gh.fail_at = 2
        try:
            stage(gh)
        except subprocess.CalledProcessError:
            ok(True, "a failed upload that never appears fails the run")

        gh = FakeGh()
        stage(gh)
        gh.releases[tag][nr.ASSET] = b"different bytes"
        refuses("E2 a published asset with other bytes", "published-differs", lambda: stage(gh))
        ok(gh.releases[tag][nr.ASSET] == b"different bytes", "E2 leaves the published bytes untouched")

        gh = FakeGh()
        stage(gh)
        del gh.releases[tag][nr.PROOF]
        refuses("E1 a sealed release with a missing asset", "published-sealed-incomplete", lambda: stage(gh))
        ok(nr.PROOF not in gh.releases[tag], "E1 does not mint the missing asset")

        gh = FakeGh()
        stage(gh)
        gh.late[tag] = {nr.ASSET: read(good, nr.ASSET)}
        refuses("E3 a contract name published twice", "published-duplicate", lambda: stage(gh))
        gh.states[tag, nr.ASSET] = "starter"
        refuses("E3 duplicate names cannot be hidden by starter state", "published-duplicate", lambda: stage(gh))

        gh = FakeGh()
        gh.create(tag)
        gh.releases[tag]["historical-extra.txt"] = b"older release carried it"
        gh.states[tag, "historical-extra.txt"] = "starter"
        stage(gh)
        ok("historical-extra.txt" in gh.releases[tag], "E4 an unrelated historical asset is tolerated and kept")

        gh = FakeGh()
        gh.create(tag)
        gh.releases[tag][nr.API] = b'{"modules": ["newer"]}\n'
        gh.releases[tag][nr.API_DIFF] = b"# newer diff\n"
        stage(gh)
        ok(gh.releases[tag][nr.API] == b'{"modules": ["newer"]}\n', "the published pub-API report is adopted, not replaced")

        gh = FakeGh()
        gh.create(tag)
        gh.releases[tag][nr.API] = b"not json"
        refuses("an adopted report that is not JSON", "published-report", lambda: stage(gh))

        tampered = work / "tampered-package"
        shutil.copytree(good, tampered)
        (tampered / nr.PROOF).write_bytes(b"{}")
        gh = FakeGh()
        refuses("publishing a package that fails the aggregate check", "release-", lambda: stage(gh, tampered))
        ok(not gh.releases, "nothing is created for a package that does not pass the aggregate check")

    workflow_schema3_controls()
    workflow_nightly_native_controls()
    print(f"OK: {passed} release protocol assertions")


def _validate_release_workflow(wf, rehearsal_sh_text):
    """Validate release.yml DAG, Schema 2 defaults, and Schema 3 pure-native closure."""
    triggers = wf.get("on", wf.get(True))
    if not isinstance(triggers, dict) or "workflow_dispatch" not in triggers:
        raise ValueError("workflow-schema3: missing workflow_dispatch trigger")
    inputs = triggers["workflow_dispatch"].get("inputs", {})
    op_input = inputs.get("operation", {})
    schema_input = inputs.get("release_schema", {})
    if "dual-cc-cross-check" not in op_input.get("options", []):
        raise ValueError("workflow-schema3: operation input must expose dual-cc-cross-check")
    if schema_input.get("options") != ["2", "3"] or schema_input.get("default") != "2":
        raise ValueError("workflow-schema3: release_schema must offer ['2', '3'] with default '2'")

    jobs = wf.get("jobs", {})
    if not isinstance(jobs, dict) or not jobs:
        raise ValueError("workflow-schema3: missing jobs map")

    # Verify the entire job graph is acyclic and only references declared jobs.
    visiting = set()
    visited = set()

    def visit(name):
        if name in visiting:
            raise ValueError(f"workflow-dag: cycle at job {name}")
        if name in visited:
            return
        if name not in jobs:
            raise ValueError(f"workflow-dag: unknown job dependency {name}")
        visiting.add(name)
        needs = jobs[name].get("needs", [])
        if isinstance(needs, str):
            needs = [needs]
        for dep in needs:
            visit(dep)
        visiting.remove(name)
        visited.add(name)

    for job_name in jobs:
        visit(job_name)

    # Schema 2 tag push invariants remain intact.
    rel_job = jobs.get("release", {})
    if rel_job.get("needs") != ["release-jar", "native-chain"]:
        raise ValueError("workflow-schema2: release job must wait for release-jar and native-chain")

    qual_job = jobs.get("qualification", {})
    if "inputs.operation != 'dual-cc-cross-check'" not in str(qual_job.get("if", "")):
        raise ValueError("workflow-schema3: qualification must not run for dual-cc-cross-check")

    # dual-cc-cross-check job invariants (zero JDK, clang + gcc, proof upload).
    dual_job = jobs.get("dual-cc-cross-check")
    if not isinstance(dual_job, dict):
        raise ValueError("workflow-schema3: missing dual-cc-cross-check job")
    if dual_job.get("env", {}).get("JAVA_HOME") != "/nonexistent":
        raise ValueError("workflow-schema3: dual-cc-cross-check must pin JAVA_HOME=/nonexistent")
    dual_runs = "\n".join(str(s.get("run", "")) for s in dual_job.get("steps", []))
    dual_checkouts = [
        s for s in dual_job.get("steps", [])
        if s.get("uses", "").startswith("actions/checkout@")
        and s.get("with", {}).get("fetch-depth") == 0
    ]
    if len(dual_checkouts) != 1:
        raise ValueError("workflow-schema3: dual-cc-cross-check must checkout with fetch-depth: 0 for seed pair preparation")
    for required in (
        "./scripts/pinned-cc.sh --family clang",
        "./scripts/pinned-cc.sh --family gcc",
        "native-seed-chain.py\" check",
        "set -euo pipefail",
        "./scripts/dual-cc-fixpoint.sh",
        "--qualification",
        "--static",
        "--inline-rc",
        "--write-proof",
        "dual-cc-proof.json",
        'test -s "$RUNNER_TEMP/dual-cc/dual-cc-proof.json"',
    ):
        if required not in dual_runs:
            raise ValueError(f"workflow-schema3: dual-cc-cross-check missing {required!r}")
    proof_uploads = [
        s for s in dual_job.get("steps", [])
        if s.get("uses", "").startswith("actions/upload-artifact@")
        and s.get("with", {}).get("name") == "dual-cc-proof"
        and s.get("with", {}).get("if-no-files-found") == "error"
    ]
    if len(proof_uploads) != 1:
        raise ValueError("workflow-schema3: dual-cc-cross-check must fail-closed upload dual-cc-proof")

    # Schema 2 rehearsal jobs must skip on release_schema == '3'.
    for s2_job in ("rehearsal-jar", "rehearsal", "rehearsal-inputs", "rehearsal-collect"):
        cond = str(jobs.get(s2_job, {}).get("if", ""))
        if "inputs.release_schema == '2'" not in cond:
            raise ValueError(f"workflow-schema3: {s2_job} must be gated on inputs.release_schema == '2'")

    # Schema 3 rehearsal producer: zero JDK, no JAR job dep, bound to dual-cc-proof.
    s3_job = jobs.get("rehearsal-schema3")
    if not isinstance(s3_job, dict):
        raise ValueError("workflow-schema3: missing rehearsal-schema3 job")
    if "inputs.release_schema == '3'" not in str(s3_job.get("if", "")):
        raise ValueError("workflow-schema3: rehearsal-schema3 must be gated on inputs.release_schema == '3'")
    s3_needs = s3_job.get("needs", [])
    if isinstance(s3_needs, str):
        s3_needs = [s3_needs]
    if "rehearsal-jar" in s3_needs or "release-jar" in s3_needs:
        raise ValueError("workflow-schema3: rehearsal-schema3 must not depend on any JAR job")
    if set(s3_needs) != {"rehearsal-native-chain", "dual-cc-cross-check"}:
        raise ValueError("workflow-schema3: rehearsal-schema3 must depend on rehearsal-native-chain and dual-cc-cross-check")
    if s3_job.get("env", {}).get("JAVA_HOME") != "/nonexistent":
        raise ValueError("workflow-schema3: rehearsal-schema3 must pin JAVA_HOME=/nonexistent")
    s3_blob = json.dumps(s3_job)
    for forbidden in ("dawn-selfhost.jar", "build-release-jar.sh", "rehearsal-jar-jdk", "native_fetch.py jdk"):
        if forbidden in s3_blob:
            raise ValueError(f"workflow-schema3: rehearsal-schema3 must not reference {forbidden!r}")
    s3_runs = "\n".join(str(s.get("run", "")) for s in s3_job.get("steps", []))
    for required in (
        "--name dual-cc-proof --out dual-cc-proof",
        "bash scripts/native-rehearsal.sh native-verify",
        "bash scripts/native-rehearsal.sh api-schema3",
        "bash scripts/native-rehearsal.sh produce-schema3",
        "bash scripts/native-rehearsal.sh publish-schema3",
    ):
        if required not in s3_runs:
            raise ValueError(f"workflow-schema3: rehearsal-schema3 missing {required!r}")

    cleanup_s3 = jobs.get("rehearsal-cleanup-schema3", {})
    if "rehearsal-schema3" not in cleanup_s3.get("needs", []) or cleanup_s3.get("env", {}).get("JAVA_HOME") != "/nonexistent":
        raise ValueError("workflow-schema3: rehearsal-cleanup-schema3 must depend on rehearsal-schema3 with JAVA_HOME=/nonexistent")

    # Verify native-rehearsal.sh Schema 3 commands bind --schema 3 + --dual-cc-proof and omit JARs.
    for required in (
        "api-schema3)",
        "--skip-java-packages",
        "produce-schema3)",
        "--schema 3",
        "--dual-cc-proof dual-cc-proof/dual-cc-proof.json",
        "publish-schema3)",
        "aggregate --schema 3",
    ):
        if required not in rehearsal_sh_text:
            raise ValueError(f"workflow-schema3: native-rehearsal.sh missing {required!r}")
    p3_start = rehearsal_sh_text.index("produce-schema3)")
    p3_end = rehearsal_sh_text.index("publish-schema3)", p3_start)
    p3_block = rehearsal_sh_text[p3_start:p3_end]
    if "--jdk21-jar" in p3_block or "--jdk26-jar" in p3_block:
        raise ValueError("workflow-schema3: produce-schema3 must not pass JDK JAR arguments")
    pub3_start = p3_end
    pub3_block = rehearsal_sh_text[pub3_start:]
    if "dawn-selfhost.jar" in pub3_block:
        raise ValueError("workflow-schema3: publish-schema3 must not declare JAR assets")


def workflow_schema3_controls():
    import yaml

    wf_path = ROOT / ".github/workflows/release.yml"
    sh_path = ROOT / "scripts/native-rehearsal.sh"
    wf = yaml.safe_load(wf_path.read_text(encoding="utf-8"))
    sh_text = sh_path.read_text(encoding="utf-8")

    _validate_release_workflow(wf, sh_text)
    ok(True, "release.yml passes YAML, DAG, Schema 2 preservation, and Schema 3 pure-native closure checks")

    def bad_wf(name, mutate_fn, code):
        mutated = copy.deepcopy(wf)
        mutate_fn(mutated)
        refuses(name, code, lambda: _validate_release_workflow(mutated, sh_text))

    bad_wf(
        "release.yml default release_schema changed to 3",
        lambda w: w.get("on", w.get(True))["workflow_dispatch"]["inputs"]["release_schema"].__setitem__("default", "3"),
        "workflow-schema3",
    )
    bad_wf(
        "rehearsal-schema3 depending on rehearsal-jar",
        lambda w: w["jobs"]["rehearsal-schema3"]["needs"].append("rehearsal-jar"),
        "workflow-schema3",
    )
    bad_wf(
        "rehearsal-schema3 dropping dual-cc-cross-check",
        lambda w: w["jobs"]["rehearsal-schema3"].__setitem__("needs", ["rehearsal-native-chain"]),
        "workflow-schema3",
    )
    bad_wf(
        "rehearsal-schema3 dropping JAVA_HOME=/nonexistent",
        lambda w: w["jobs"]["rehearsal-schema3"]["env"].__setitem__("JAVA_HOME", "/usr/lib/jvm/java-21"),
        "workflow-schema3",
    )
    bad_wf(
        "dual-cc-cross-check dropping JAVA_HOME=/nonexistent",
        lambda w: w["jobs"]["dual-cc-cross-check"]["env"].clear(),
        "workflow-schema3",
    )
    bad_wf(
        "dual-cc-cross-check dropping fetch-depth: 0",
        lambda w: w["jobs"]["dual-cc-cross-check"]["steps"][0].pop("with", None),
        "workflow-schema3",
    )
    bad_wf(
        "dual-cc-cross-check dropping pipefail before tee",
        lambda w: w["jobs"]["dual-cc-cross-check"]["steps"][4].__setitem__(
            "run", w["jobs"]["dual-cc-cross-check"]["steps"][4]["run"].replace("set -euo pipefail", "")
        ),
        "workflow-schema3",
    )
    bad_wf(
        "dual-cc-cross-check dropping --qualification flag",
        lambda w: w["jobs"]["dual-cc-cross-check"]["steps"][4].__setitem__(
            "run", w["jobs"]["dual-cc-cross-check"]["steps"][4]["run"].replace("--qualification", "")
        ),
        "workflow-schema3",
    )
    bad_wf(
        "dual-cc-cross-check dropping --inline-rc flag",
        lambda w: w["jobs"]["dual-cc-cross-check"]["steps"][4].__setitem__(
            "run", w["jobs"]["dual-cc-cross-check"]["steps"][4]["run"].replace("--inline-rc", "")
        ),
        "workflow-schema3",
    )
    bad_wf(
        "release.yml DAG cycle",
        lambda w: w["jobs"]["native-chain"].__setitem__("needs", ["release"]),
        "workflow-dag",
    )
    refuses(
        "native-rehearsal.sh produce-schema3 passing --jdk21-jar",
        "workflow-schema3",
        lambda: _validate_release_workflow(
            wf, sh_text.replace("--schema 3", "--schema 3 --jdk21-jar foo.jar", 1)
        ),
    )


def _validate_nightly_workflow(wf):
    jobs = wf.get("jobs", {})
    if not isinstance(jobs, dict) or not jobs:
        raise ValueError("workflow-nightly: missing jobs")

    # Verify DAG acyclicity and valid needs references.
    state = {}
    def dfs(node):
        st = state.get(node, 0)
        if st == 1:
            raise ValueError(f"workflow-dag: cycle at nightly job {node}")
        if st == 2:
            return
        state[node] = 1
        needs = jobs[node].get("needs", [])
        if isinstance(needs, str):
            needs = [needs]
        for dep in needs:
            if dep not in jobs:
                raise ValueError(f"workflow-dag: nightly job {node} needs unknown job {dep}")
            dfs(dep)
        state[node] = 2
    for jname in jobs:
        dfs(jname)

    # Existing JVM nightly coverage must remain intact before jvm-final.
    for live_job in ("ecosystem-corpus", "core-lint", "native-asan", "native-inline-rc"):
        if live_job not in jobs:
            raise ValueError(f"workflow-nightly: missing live nightly job {live_job}")
    core_lint_runs = "\n".join(str(s.get("run", "")) for s in jobs["core-lint"].get("steps", []))
    if "DAWN_SEED_CHAIN=jar ./bin/dawn test selfhost" not in core_lint_runs:
        raise ValueError("workflow-nightly: core-lint must keep JVM selfhost lint leg")

    # Zero-Java core-lint-native job checks.
    cln = jobs.get("core-lint-native")
    if not isinstance(cln, dict):
        raise ValueError("workflow-nightly: missing core-lint-native job")
    if cln.get("env", {}).get("JAVA_HOME") != "/nonexistent":
        raise ValueError("workflow-nightly: core-lint-native must pin JAVA_HOME=/nonexistent")
    cln_blob = json.dumps(cln)
    for forbidden in ("dawn-toolchain", "DAWN_SEED_CHAIN=jar", "jvm-map", "dawn-selfhost.jar"):
        if forbidden in cln_blob:
            raise ValueError(f"workflow-nightly: core-lint-native must not reference {forbidden!r}")
    cln_runs = "\n".join(str(s.get("run", "")) for s in cln.get("steps", []))
    # Join nightly-only script paths at check time so gatemap.py does not
    # record a false push-gate edge from release-protocol-test.py to nightly scripts.
    for required in (
        "scripts/nightly-native-b.py run-zero-java",
        "/".join(("scripts", "core-lint-contract", "run.py")) + " --dawnc",
        "/".join(("scripts", "core-sites", "check.py")) + " --dawnc",
        "/".join(("scripts", "core-sites", "run.py")) + " --dawnc",
        "/".join(("scripts", "c-map", "check.py")) + " --dawnc",
        "/".join(("scripts", "c-map", "run.py")) + " --dawnc",
        "/".join(("scripts", "core-lint-contract", "corpus.sh")) + " --dawnc",
        "scripts/native-source-tree.py",
        "DAWN_CORE_LINT=1",
    ):
        if required not in cln_runs:
            raise ValueError(f"workflow-nightly: core-lint-native missing {required!r}")

    # Zero-Java nightly property jobs (fmt/diag/lex).
    for prop_job, prop_dir in (
        ("fmt-properties", "fmt-properties"),
        ("diag-properties", "diag-properties"),
        ("lex-properties", "lex-properties"),
    ):
        pj = jobs.get(prop_job)
        if not isinstance(pj, dict):
            raise ValueError(f"workflow-nightly: missing {prop_job} job")
        if pj.get("env", {}).get("JAVA_HOME") != "/nonexistent":
            raise ValueError(f"workflow-nightly: {prop_job} must pin JAVA_HOME=/nonexistent")
        pj_blob = json.dumps(pj)
        for forbidden in ("dawn-toolchain", "DAWN_SEED_CHAIN=jar", "dawn-selfhost.jar"):
            if forbidden in pj_blob:
                raise ValueError(f"workflow-nightly: {prop_job} must not reference {forbidden!r}")
        pj_runs = "\n".join(str(s.get("run", "")) for s in pj.get("steps", []))
        script_path = "/".join(("scripts", prop_dir, "run.py"))
        for required in (
            "scripts/nightly-native-b.py run-zero-java",
            f"{script_path} --dawnc",
        ):
            if required not in pj_runs:
                raise ValueError(f"workflow-nightly: {prop_job} missing {required!r}")

    # Zero-Java native-dual-cc-fixpoint job checks.
    dcc = jobs.get("native-dual-cc-fixpoint")
    if not isinstance(dcc, dict):
        raise ValueError("workflow-nightly: missing native-dual-cc-fixpoint job")
    if dcc.get("env", {}).get("JAVA_HOME") != "/nonexistent":
        raise ValueError("workflow-nightly: native-dual-cc-fixpoint must pin JAVA_HOME=/nonexistent")
    dcc_blob = json.dumps(dcc)
    for forbidden in ("dawn-toolchain", "DAWN_SEED_CHAIN=jar", "dawn-selfhost.jar"):
        if forbidden in dcc_blob:
            raise ValueError(f"workflow-nightly: native-dual-cc-fixpoint must not reference {forbidden!r}")
    dcc_runs = "\n".join(str(s.get("run", "")) for s in dcc.get("steps", []))
    for required in (
        "./scripts/pinned-cc.sh --family clang",
        "./scripts/pinned-cc.sh --family gcc",
        "scripts/nightly-native-b.py run-zero-java",
        "./scripts/dual-cc-fixpoint.sh",
        "--inline-rc",
        "--write-proof",
        "./scripts/web-exchange-contract/run.sh",
        "--skip-jvm",
    ):
        if required not in dcc_runs:
            raise ValueError(f"workflow-nightly: native-dual-cc-fixpoint missing {required!r}")


def workflow_nightly_native_controls():
    import yaml

    wf_path = ROOT / ".github/workflows/nightly.yml"
    wf = yaml.safe_load(wf_path.read_text(encoding="utf-8"))
    _validate_nightly_workflow(wf)
    ok(True, "nightly.yml passes YAML, DAG, live-JVM preservation, and zero-JDK native job checks")

    def bad_nightly(name, mutate_fn, code):
        mutated = copy.deepcopy(wf)
        mutate_fn(mutated)
        refuses(name, code, lambda: _validate_nightly_workflow(mutated))

    bad_nightly(
        "nightly core-lint-native dropping JAVA_HOME=/nonexistent",
        lambda w: w["jobs"]["core-lint-native"]["env"].clear(),
        "workflow-nightly",
    )
    bad_nightly(
        "nightly core-lint-native pulling dawn-toolchain",
        lambda w: w["jobs"]["core-lint-native"]["steps"].append({"uses": "./.github/actions/dawn-toolchain"}),
        "workflow-nightly",
    )
    bad_nightly(
        "nightly native-dual-cc-fixpoint dropping --skip-jvm",
        lambda w: w["jobs"]["native-dual-cc-fixpoint"]["steps"][-2].__setitem__(
            "run", w["jobs"]["native-dual-cc-fixpoint"]["steps"][-2]["run"].replace("--skip-jvm", "")
        ),
        "workflow-nightly",
    )
    bad_nightly(
        "nightly DAG cycle",
        lambda w: w["jobs"]["core-lint-native"].__setitem__("needs", ["core-lint-native"]),
        "workflow-dag",
    )


def _other_lock(work, label):
    return fixture_lock(work / f"lock-{label}", "another qualification receipt")


if __name__ == "__main__":
    with patch.dict(os.environ, test_support.hosted_environment(c.git(ROOT, 'rev-parse', 'HEAD').decode().strip())):
        main()
