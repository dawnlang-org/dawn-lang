#!/usr/bin/env python3
"""Install a Dawn native release binary as bin/dawn, without a runtime launcher."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import struct
import subprocess
import sys
import tempfile
import fetch_transport_core as transport
from native_seed import platforms
from native_seed.policy import require, release_tag, rehearsal_destination

REPOSITORY = "@REPOSITORY@"
if REPOSITORY.startswith("@"):
    # Source checkouts read the central coordinate; the release embeds it so
    # that the downloaded installer remains a single file.
    import repo_env
    REPOSITORY = "https://github.com/" + repo_env.github_repo()
ASSET = platforms.LINUX_X86_64.asset
TARGET = platforms.LINUX_X86_64.target
METADATA = "dawn-toolchain.json"
INSTALL_INPUTS = (ASSET, ASSET + ".sha256", METADATA)
# Release artifacts currently publish linux-x86_64; expand this tuple when
# additional native platform binaries are shipped alongside it.
PUBLISHED_PLATFORMS = (platforms.LINUX_X86_64,)
PLATFORM_ALIASES = {
    "linux-arm64": "linux-aarch64",
    "macos-arm64": "darwin-arm64",
}


def resolve_install_platform(platform_name=None):
    """Resolve the target PlatformSpec from an explicit --platform override or
    by detecting the current host (system, machine)."""
    if platform_name is None:
        return platforms.detect_host_platform(platform.system(), platform.machine())
    trimmed = platform_name.strip()
    canonical = PLATFORM_ALIASES.get(trimmed.lower(), trimmed)
    try:
        return platforms.resolve_platform(canonical)
    except ValueError as exc:
        supported = ", ".join(spec.key for spec in platforms.PLATFORMS)
        raise ValueError(
            f"unsupported platform {platform_name!r}: expected one of {supported} "
            "(aliases: linux-arm64, macos-arm64) or a supported target triple/asset name"
        ) from exc


def install_inputs_for(spec=None):
    resolved = platforms.LINUX_X86_64 if spec is None else spec
    return (resolved.asset, resolved.asset + ".sha256", METADATA)


def download(url, *, expected=None, validate=None, pin=None):
    if expected is not None:
        require(is_sha(expected), "a SHA-256 pin is required")
        def validate(data):
            require(hashlib.sha256(data).hexdigest() == expected, "download SHA-256 mismatch: " + url)
        pin = expected
    require(callable(validate), "download requires a pin or protocol validator")
    return transport.consumer_acquire(url, lambda: transport.url_bytes(url), validate, pin=pin)


def protocol_json(url, validate, pin):
    def checked(raw):
        value = parse_json(raw)
        require(type(value) is dict, "origin response must be an object")
        validate(value)
    raw = download(url, validate=checked, pin=pin)
    # Caller-injected readers in protocol tests obey the same acceptance rule.
    checked(raw)
    return parse_json(raw)


def release_origin(tag, environment, commit=None):
    """Check each actual origin response before accepting that transfer."""
    release_tag(tag, environment)
    api = "https://api.github.com/repos/" + REPOSITORY.removeprefix("https://github.com/")
    pin = dict(tag=tag, environment=environment, commit=commit)
    def release(value):
        require(value.get("tag_name") == tag and value.get("draft") is False and
                value.get("prerelease") is (environment == "rehearsal"), "release environment mismatch")
    protocol_json(api + "/releases/tags/" + tag, release, pin)
    def object_check(value):
        obj = value.get("object", {})
        require(type(obj) is dict and type(obj.get("sha")) is str and
                re.fullmatch(r"[0-9a-f]{40}", obj["sha"]), "invalid origin tag object")
        require(obj.get("type") in ("tag", "commit"), "origin tag does not point to a commit")
        if obj["type"] == "commit":
            require(commit is None or obj["sha"] == commit, "origin tag/metadata commit mismatch")
    def reference(value):
        require(value.get("ref") == "refs/tags/" + tag, "origin ref identity differs")
        object_check(value)
    obj = protocol_json(api + "/git/ref/tags/" + tag, reference, pin)["object"]
    for _ in range(16):
        if obj["type"] == "commit":
            return obj["sha"]
        sha = obj["sha"]
        def annotated(value):
            require(value.get("sha") == sha, "origin tag object digest differs")
            object_check(value)
        obj = protocol_json(api + "/git/tags/" + sha, annotated, dict(pin, object_sha=sha))["object"]
    raise ValueError("origin tag nesting exceeds the supported bound")


# Existing producer adapters recognize the native shared reader and avoid
# multiplying four transport attempts by another four-attempt wrapper.
download.verified_transport = True


def resolve_tag(tag):
    if tag:
        return release_tag(tag)
    prefix = REPOSITORY + "/releases/tag/"
    def validate(url):
        require(url.startswith(prefix), "latest did not resolve to a release tag")
        release_tag(url[len(prefix):])
    url = transport.consumer_acquire(REPOSITORY + "/releases/latest",
        lambda: transport.redirect_url(REPOSITORY + "/releases/latest"), validate,
        pin=dict(repository=REPOSITORY, purpose="production release tag"))
    return release_tag(url[len(prefix):])


def no_duplicate_keys(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, f"duplicate JSON key: {key}")
        result[key] = value
    return result


def reject_constant(name):
    raise ValueError(f"invalid JSON constant {name}")


def parse_json(raw):
    return json.loads(raw, object_pairs_hook=no_duplicate_keys, parse_constant=reject_constant)


def shape(value, names, label):
    require(type(value) is dict and set(value) == set(names.split()),
            f"{label}: expected exactly the fields {names}")


def is_sha(value):
    return type(value) is str and re.fullmatch(r"[0-9a-f]{64}", value) is not None


def is_build_id(value):
    return type(value) is str and re.fullmatch(r"b1:[0-9a-f]{64}", value) is not None


def is_version(value):
    return type(value) is str and re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", value) is not None


def version_key(version):
    return tuple(int(part) for part in version.split("."))


def validate_dual_cc_cross_check(dual, native_sha256=None):
    """Validate Schema 3 dual C-compiler (clang vs gcc) four-invariant proof."""
    shape(
        dual,
        "primary_family secondary_family b_clang_sha256 c_clang_sha256 "
        "b_gcc_sha256 c_gcc_sha256 cross_clang_sha256 cross_gcc_sha256 "
        "emit_c_clang_sha256 emit_c_gcc_sha256",
        "dual_cc_cross_check",
    )
    require(
        dual["primary_family"] == "clang" and dual["secondary_family"] == "gcc",
        "dual_cc_cross_check families must be primary clang and secondary gcc",
    )
    for key in (
        "b_clang_sha256",
        "c_clang_sha256",
        "b_gcc_sha256",
        "c_gcc_sha256",
        "cross_clang_sha256",
        "cross_gcc_sha256",
        "emit_c_clang_sha256",
        "emit_c_gcc_sha256",
    ):
        require(is_sha(dual[key]), f"dual_cc_cross_check invalid digest for {key}")
    require(
        dual["b_clang_sha256"] == dual["c_clang_sha256"],
        "dual_cc_cross_check invariant 1 failed: clang B != C",
    )
    require(
        native_sha256 is None or dual["b_clang_sha256"] == native_sha256,
        "dual_cc_cross_check primary clang ELF does not match native asset sha256",
    )
    require(
        dual["b_gcc_sha256"] == dual["c_gcc_sha256"],
        "dual_cc_cross_check invariant 2 failed: gcc B != C",
    )
    require(
        dual["b_clang_sha256"] != dual["b_gcc_sha256"],
        "dual_cc_cross_check primary and secondary ELFs must come from distinct C compilers",
    )
    require(
        dual["emit_c_clang_sha256"] == dual["emit_c_gcc_sha256"],
        "dual_cc_cross_check invariant 3 failed: clang and gcc emitted C differ",
    )
    require(
        dual["cross_clang_sha256"] == dual["b_clang_sha256"]
        and dual["cross_gcc_sha256"] == dual["b_gcc_sha256"],
        "dual_cc_cross_check invariant 4 failed: cross-stage closure mismatch",
    )


def metadata_for(raw, tag, environment="prod", spec=None):
    """Validate dawn-toolchain.json (schema 2 dual-chain or schema 3 pure-native)."""
    target_spec = (
        platforms.LINUX_X86_64
        if spec is None
        else (spec if isinstance(spec, platforms.PlatformSpec) else resolve_install_platform(spec))
    )
    info = parse_json(raw)
    require(type(info) is dict and "schema" in info, "metadata: expected object with schema")
    schema = info["schema"]
    require(type(schema) is int and schema in (2, 3),
            "unsupported toolchain metadata schema: schema 2 or 3 is required")
    if schema == 2:
        shape(info, "schema release native builder bootstrap recipe proof jvm_reference", "metadata")
    else:
        shape(info, "schema release native builder bootstrap recipe proof dual_cc_cross_check", "metadata")
    release = info["release"]
    shape(release, "tag version commit", "release")
    release_tag(tag, environment)
    require(release["tag"] == tag and is_version(release["version"]) and
            (environment == "rehearsal" or release["version"] == tag[1:]), "metadata tag/version mismatch")
    require(type(release["commit"]) is str and re.fullmatch(r"[0-9a-f]{40}", release["commit"]),
            "metadata needs a full source commit")
    native = info["native"]
    shape(native, "name kind stage sha256 size build_id target", "native")
    require((native["name"], native["kind"], native["stage"], native["target"]) ==
            (target_spec.asset, target_spec.kind, "B", target_spec.target), "native identity differs")
    require(is_sha(native["sha256"]) and type(native["size"]) is int and native["size"] > 0 and
            is_build_id(native["build_id"]), "native digest, size or build id is invalid")
    builder = info["builder"]
    shape(builder, "name kind stage sha256 version build_id", "builder")
    require((builder["name"], builder["kind"], builder["stage"]) == ("dawnc-stage-a", target_spec.kind, "A"),
            "builder must be the native stage A")
    require(builder["version"] == release["version"], "builder version differs from the release")
    require(is_sha(builder["sha256"]) and is_build_id(builder["build_id"]), "builder identity is invalid")
    bootstrap = info["bootstrap"]
    shape(bootstrap, "seed std runtime parent_receipt_sha256", "bootstrap")
    seed = bootstrap["seed"]
    shape(seed, "kind tag commit asset sha256 size target version build_id", "bootstrap seed")
    seed_version = re.fullmatch(r"dawnc ([0-9]+\.[0-9]+\.[0-9]+) \(native\)", seed["version"])
    seed_tag = seed["tag"]
    historical = type(seed_tag) is str and re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", seed_tag)
    if not historical:
        release_tag(seed_tag, environment)
    require(seed["kind"] == target_spec.kind and seed["asset"] == target_spec.asset and
            seed["target"] == target_spec.target and
            seed_version and (not historical or seed_version[1] == seed_tag[1:]) and
            version_key(seed_version[1]) <= version_key(release["version"]),
            "invalid bootstrap seed identity")
    require(type(seed["commit"]) is str and re.fullmatch(r"[0-9a-f]{40}", seed["commit"]) and
            is_sha(seed["sha256"]) and type(seed["size"]) is int and seed["size"] > 0 and
            is_build_id(seed["build_id"]), "invalid bootstrap seed identity")
    for name in ("std", "runtime"):
        item = bootstrap[name]
        shape(item, "algorithm commit sha256", "bootstrap " + name)
        require(type(item["algorithm"]) is str and is_sha(item["sha256"]) and
                item["commit"] == seed["commit"], "bootstrap seed pair differs")
    parent = bootstrap["parent_receipt_sha256"]
    require(parent is None or is_sha(parent), "invalid parent receipt digest")
    recipe = info["recipe"]
    shape(recipe, "inputs_sha256 toolchain_sha256 recipe_sha256", "recipe")
    require(all(is_sha(value) for value in recipe.values()), "invalid recipe digest")
    proof = info["proof"]
    shape(proof, "name sha256", "proof")
    require(proof["name"] == "native-bootstrap.json" and is_sha(proof["sha256"]), "invalid proof reference")
    if schema == 2:
        reference = info["jvm_reference"]
        shape(reference, "name kind sha256 commit jdk_equivalence_sha256", "JVM reference")
        require((reference["name"], reference["kind"]) == ("dawn-selfhost.jar", "jvm-jar") and
                reference["commit"] == release["commit"] and is_sha(reference["sha256"]) and
                is_sha(reference["jdk_equivalence_sha256"]), "JVM reference identity differs")
    else:
        validate_dual_cc_cross_check(info["dual_cc_cross_check"], native["sha256"])
    return info


def verify_elf(data, target=TARGET):
    platforms.verify_binary(data, target=target)


def verify_payload(payload, checksum, info, asset=None, target=None):
    resolved_asset = ASSET if asset is None else asset
    resolved_target = TARGET if target is None else target
    digest = hashlib.sha256(payload).hexdigest()
    require(checksum.decode("ascii") == f"{digest}  {resolved_asset}\n", "native checksum mismatch")
    require(info["native"]["sha256"] == digest and info["native"]["size"] == len(payload),
            "metadata native SHA-256 or size mismatch")
    platforms.verify_binary(payload, target=resolved_target)


def install(tag=None, prefix=None, from_dir=None, environment="prod", platform_name=None,
            supported_platforms=None):
    spec = resolve_install_platform(platform_name)
    allowed = PUBLISHED_PLATFORMS if supported_platforms is None else tuple(supported_platforms)
    published_assets = ", ".join(item.asset for item in allowed)
    require(spec in allowed,
            f"unsupported platform: release native installation currently ships {published_assets}; "
            f"selected {spec.key} ({spec.target}); select the explicit JVM toolchain for other platforms")
    require(not from_dir or tag, "--from-dir requires --tag")
    if environment == "rehearsal":
        rehearsal_destination(prefix)
        tag = release_tag(tag, environment)
    else:
        tag = resolve_tag(tag)
    base = REPOSITORY + "/releases/download/" + tag

    def fetch(name, validate, pin):
        if from_dir:
            raw = (Path(from_dir) / name).read_bytes()
            validate(raw)
            return raw
        return download(base + "/" + name, validate=validate, pin=pin)

    info = metadata_for(fetch(METADATA, lambda raw: metadata_for(raw, tag, environment, spec=spec),
                              dict(tag=tag, schema=2, platform=spec.key)), tag, environment, spec=spec)
    # Rehearsal never treats local files as origin evidence.
    if not from_dir or environment == "rehearsal":
        release_origin(tag, environment, info["release"]["commit"])
    def checksum_check(raw):
        require(re.fullmatch(rb"[0-9a-f]{64}  " + re.escape(spec.asset.encode()) + rb"\n", raw),
                "native checksum mismatch")
    checksum = fetch(spec.asset + ".sha256", checksum_check, dict(algorithm="sha256", name=spec.asset))
    payload = fetch(
        spec.asset,
        lambda raw: verify_payload(raw, checksum, info, asset=spec.asset, target=spec.target),
        info["native"]["sha256"],
    )
    verify_payload(payload, checksum, info, asset=spec.asset, target=spec.target)
    destination = Path(prefix or Path.home() / ".local").absolute() / "bin"
    destination.mkdir(parents=True, exist_ok=True)
    # Refuse a bin symlink. Replacing a dawn symlink below replaces its directory
    # entry, leaving the old link's target (including a checkout) untouched.
    directory_fd = os.open(destination, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        with tempfile.TemporaryDirectory(prefix=".dawn-install-", dir=destination) as work:
            candidate = Path(work) / "dawn"
            with candidate.open("xb") as stream:
                stream.write(payload)
                stream.flush()
                os.fchmod(stream.fileno(), 0o755)
                os.fsync(stream.fileno())
            env = {"PATH": "/nonexistent", "HOME": work, "LANG": "C.UTF-8"}
            version = subprocess.run([str(candidate), "--version"], env=env,
                                     capture_output=True, timeout=30, check=True)
            expected = f"dawnc {info['release']['version']} (native) {info['native']['build_id'][:15]}\n"
            require(version.stdout.decode() == expected and not version.stderr,
                    "native version does not match metadata")
            listing = subprocess.run([str(candidate), "version", "-m", str(candidate)], env=env,
                                     capture_output=True, timeout=30, check=True)
            digests = re.findall(rb"^\tbuild\t(b1:[0-9a-f]{64})$", listing.stdout, re.M)
            require(digests == [info["native"]["build_id"].encode()] and not listing.stderr,
                    "native build id does not match metadata")
            os.replace(candidate, "dawn", dst_dir_fd=directory_fd)
        return destination / "dawn"
    finally:
        os.close(directory_fd)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag", help="fixed release tag; omitted resolves latest once")
    parser.add_argument("--prefix", help="install prefix (default: ~/.local)")
    parser.add_argument("--from-dir", help="use an already downloaded release set with --tag")
    parser.add_argument("--env", choices=("prod", "rehearsal"), default="prod")
    parser.add_argument("--platform", help="target platform (default: auto-detect host; e.g. linux-x86_64, linux-arm64, macos-arm64)")
    args = parser.parse_args()
    try:
        target = install(args.tag, args.prefix, args.from_dir, args.env, platform_name=args.platform)
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    print(f"Installed {target}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
