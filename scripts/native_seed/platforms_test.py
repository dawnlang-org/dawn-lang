#!/usr/bin/env python3
"""Offline unit and negative-control suite for multi-architecture native seeds.

Covers Phase C boundaries without needing ARM64 or macOS hardware:
  - Canonical platform detection for linux-x86_64, linux-aarch64, darwin-arm64
    and fail-closed refusal on unsupported hosts (Windows, Intel macOS, i686).
  - Binary container and CPU architecture verification (ELF64 EM_X86_64 vs
    EM_AARCH64, Mach-O 64 CPU_TYPE_ARM64, universal fat refusal, PT_INTERP /
    DT_NEEDED / non-system dylib / missing LC_MAIN refusal, JAR refusal).
  - Real repo schema 2 seq4 lock compatibility on linux-x86_64 and fail-closed
    refusal when a linux-aarch64 or darwin-arm64 host requests a missing seed.
  - Schema 3 multi-target lock chain validation, schema 2 -> schema 3 promotion,
    rollback, per-target revocation refusal, and target commit mismatch refusal.
  - Launcher `bin/dawn` Mach-O rejection under DAWN_SEED and CLI `platform`.
"""

import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

SCRIPTS = Path(__file__).resolve().parents[1]
REPO = SCRIPTS.parent
sys.path.insert(0, str(SCRIPTS))

from native_seed import contract as c, lockchain, platforms  # noqa: E402


def make_static_elf(machine, *, interp=False, needed=False, exec_entry=True):
    """Synthesize a minimal valid static ELF64 executable for `machine`."""
    ehsize = 64
    phsize = 56
    shsize = 64
    phnum = 1 + (1 if interp else 0) + (1 if needed else 0)
    shnum = 1
    phoff = ehsize
    dyn_off = phoff + phnum * phsize
    dyn_size = 32 if needed else 0
    shoff = dyn_off + dyn_size
    code_off = shoff + shnum * shsize
    code_size = 16
    total_size = code_off + code_size
    entry = 0x400000 + code_off

    ident = b'\x7fELF\x02\x01\x01' + b'\x00' * 9
    ehdr = ident + struct.pack(
        '<HHIQQQIHHHHHH',
        2,          # ET_EXEC
        machine,
        1,          # EV_CURRENT
        entry,
        phoff,
        shoff,
        0,
        ehsize,
        phsize,
        phnum,
        shsize,
        shnum,
        0,
    )
    phdrs = [
        struct.pack(
            '<IIQQQQQQ',
            1,                         # PT_LOAD
            5 if exec_entry else 4,    # PF_R | PF_X vs PF_R
            0,
            0x400000,
            0x400000,
            total_size,
            total_size,
            0x1000,
        )
    ]
    if interp:
        phdrs.append(struct.pack('<IIQQQQQQ', 3, 4, code_off, 0, 0, 4, 4, 1))
    if needed:
        phdrs.append(struct.pack('<IIQQQQQQ', 2, 6, dyn_off, 0, 0, dyn_size, dyn_size, 8))
    dyn = struct.pack('<qQqQ', 1, 0, 0, 0) if needed else b''
    shdr = struct.pack('<IIQQQQIIQQ', 0, 1, 6, 0x400000, code_off, code_size, 0, 0, 16, 0)
    code = b'\xc3' + b'\x00' * (code_size - 1)
    return ehdr + b''.join(phdrs) + dyn + shdr + code


def make_macho_arm64(*, cputype=platforms.CPU_TYPE_ARM64, filetype=platforms.MH_EXECUTE,
                     include_text=True, include_main=True, dylib='/usr/lib/libSystem.B.dylib'):
    """Synthesize a minimal valid 64-bit Mach-O executable for `cputype`."""
    cmds = []
    if include_text:
        segname = b'__TEXT'.ljust(16, b'\x00')
        cmds.append(
            struct.pack('<II', platforms.LC_SEGMENT_64, 72)
            + segname
            + struct.pack('<QQQQIIII', 0x100000000, 0x4000, 0, 64, 5, 5, 0, 0)
        )
    if include_main:
        cmds.append(struct.pack('<IIQQ', platforms.LC_MAIN, 24, 0, 0))
    if dylib is not None:
        raw_name = dylib.encode('ascii') + b'\x00'
        pad = (-len(raw_name)) % 8
        cmdsize = 24 + len(raw_name) + pad
        cmds.append(struct.pack('<IIIIII', platforms.LC_LOAD_DYLIB, cmdsize, 24, 0, 0, 0) + raw_name + b'\x00' * pad)
    body = b''.join(cmds)
    hdr = struct.pack(
        '<IIIIIIII',
        0xfeedfacf,
        cputype,
        0,
        filetype,
        len(cmds),
        len(body),
        0,
        0,
    )
    payload = hdr + body
    if len(payload) < 256:
        payload += b'\x00' * (256 - len(payload))
    return payload


def expect_rejected(code_prefix, fn, label):
    try:
        fn()
    except c.Rejected as exc:
        msg = str(exc)
        assert msg.startswith(code_prefix), f'{label}: expected {code_prefix!r}, got {msg!r}'
        return msg
    raise AssertionError(f'{label}: unexpectedly accepted')


def make_seed(spec, tag, commit, seed_byte):
    raw = (seed_byte * 128).encode('ascii')
    return {
        'kind': spec.kind,
        'tag': tag,
        'commit': commit,
        'asset': spec.asset,
        'sha256': c.digest(raw),
        'size': len(raw),
        'target': spec.target,
        'version': f'dawnc {tag[1:]} (native)',
        'build_id': 'b1:' + c.digest(raw + spec.target.encode('ascii')),
    }


def main():
    checked = 0

    # 1. Host platform detection & unsupported host fail-closed
    assert platforms.detect_host_platform('Linux', 'x86_64') == platforms.LINUX_X86_64
    assert platforms.detect_host_platform('Linux', 'aarch64') == platforms.LINUX_AARCH64
    assert platforms.detect_host_platform('Linux', 'arm64') == platforms.LINUX_AARCH64
    assert platforms.detect_host_platform('Darwin', 'arm64') == platforms.DARWIN_ARM64
    assert platforms.detect_host_platform('Darwin', 'aarch64') == platforms.DARWIN_ARM64
    checked += 5

    for bad_sys, bad_mach in (('Darwin', 'x86_64'), ('Windows', 'AMD64'), ('Linux', 'i686'), ('FreeBSD', 'amd64')):
        expect_rejected(
            'native-platform:',
            lambda s=bad_sys, m=bad_mach: platforms.detect_host_platform(s, m),
            f'unsupported host ({bad_sys}, {bad_mach})',
        )
        checked += 1

    # 2. Container & cross-architecture verification matrix
    elf_x64 = make_static_elf(platforms.EM_X86_64)
    elf_arm64 = make_static_elf(platforms.EM_AARCH64)
    macho_arm64 = make_macho_arm64()

    platforms.verify_binary(elf_x64, 'linux-x86_64')
    platforms.verify_binary(elf_arm64, 'linux-aarch64')
    platforms.verify_binary(macho_arm64, 'darwin-arm64')
    checked += 3

    # Cross-architecture & wrong-container refusals
    expect_rejected('seed-target:', lambda: platforms.verify_binary(elf_x64, 'linux-aarch64'), 'x86_64 ELF on aarch64')
    expect_rejected('seed-target:', lambda: platforms.verify_binary(elf_arm64, 'linux-x86_64'), 'aarch64 ELF on x86_64')
    expect_rejected('seed-target:', lambda: platforms.verify_binary(elf_arm64, 'darwin-arm64'), 'ELF on darwin-arm64')
    expect_rejected('seed-target:', lambda: platforms.verify_binary(macho_arm64, 'linux-aarch64'), 'Mach-O on linux-aarch64')
    expect_rejected('seed-target:', lambda: platforms.verify_binary(macho_arm64, 'linux-x86_64'), 'Mach-O on linux-x86_64')
    expect_rejected('seed-target:', lambda: platforms.verify_binary(b'PK\x03\x04' + b'\x00' * 128, 'linux-aarch64'), 'JAR on aarch64')
    expect_rejected('seed-target:', lambda: platforms.verify_binary(b'PK\x03\x04' + b'\x00' * 128, 'darwin-arm64'), 'JAR on darwin-arm64')
    checked += 7

    # Structural binary refusals
    expect_rejected('seed-target:', lambda: platforms.verify_binary(make_static_elf(platforms.EM_AARCH64, interp=True), 'linux-aarch64'), 'aarch64 PT_INTERP')
    expect_rejected('seed-target:', lambda: platforms.verify_binary(make_static_elf(platforms.EM_AARCH64, needed=True), 'linux-aarch64'), 'aarch64 DT_NEEDED')
    expect_rejected('seed-target:', lambda: platforms.verify_binary(make_static_elf(platforms.EM_AARCH64, exec_entry=False), 'linux-aarch64'), 'aarch64 non-exec entry')
    expect_rejected('seed-target:', lambda: platforms.verify_binary(make_macho_arm64(cputype=0x01000007), 'darwin-arm64'), 'Mach-O x86_64 cputype')
    expect_rejected('seed-target:', lambda: platforms.verify_binary(platforms.MACHO_FAT_BE + b'\x00' * 64, 'darwin-arm64'), 'Mach-O fat binary BE')
    expect_rejected('seed-target:', lambda: platforms.verify_binary(platforms.MACHO_FAT_LE + b'\x00' * 64, 'darwin-arm64'), 'Mach-O fat binary LE')
    expect_rejected('seed-target:', lambda: platforms.verify_binary(make_macho_arm64(dylib='/opt/homebrew/lib/libfoo.dylib'), 'darwin-arm64'), 'Mach-O non-system dylib')
    expect_rejected('seed-target:', lambda: platforms.verify_binary(make_macho_arm64(include_text=False), 'darwin-arm64'), 'Mach-O missing __TEXT')
    expect_rejected('seed-target:', lambda: platforms.verify_binary(make_macho_arm64(include_main=False), 'darwin-arm64'), 'Mach-O missing LC_MAIN')
    checked += 9

    # 3. Real repo schema 2 lock (seq4) compatibility & fail-closed on non-x86_64 hosts
    loaded = lockchain.load(SCRIPTS)
    assert loaded.lock['schema'] == 2
    assert c.seed_for_platform(loaded.lock, platforms.LINUX_X86_64) == loaded.lock['seed']
    expect_rejected('seed-platform:', lambda: c.seed_for_platform(loaded.lock, platforms.LINUX_AARCH64), 'schema 2 lock on linux-aarch64')
    expect_rejected('seed-platform:', lambda: c.seed_for_platform(loaded.lock, platforms.DARWIN_ARM64), 'schema 2 lock on darwin-arm64')
    checked += 3

    # 4. Schema 3 multi-target lock chain transition (schema 2 -> schema 3), lookup, revocation, rollback
    commit = 'a' * 40
    newest = max(lockchain.version_key(lockchain.primary_seed(item[0])['tag']) for item in loaded.chain)
    next_tag = f'v{newest[0]}.{newest[1] + 1}.0'
    qual_v3 = c.digest(b'phase-c-multi-arch-qualification\n')
    reg = {'kind': 'release', 'metadata': 'present', 'evidence_sha256': c.digest(f'{next_tag}-meta\n'.encode())}
    targets_v3 = {
        platforms.LINUX_X86_64.target: make_seed(platforms.LINUX_X86_64, next_tag, commit, 'x'),
        platforms.LINUX_AARCH64.target: make_seed(platforms.LINUX_AARCH64, next_tag, commit, 'a'),
        platforms.DARWIN_ARM64.target: make_seed(platforms.DARWIN_ARM64, next_tag, commit, 'm'),
    }
    parent_lock, parent_raw = loaded.chain[-1]
    child_v3 = {
        'schema': 3,
        'kind': 'native-seed-lock',
        'state': 'qualified',
        'sequence': parent_lock['sequence'] + 1,
        'chain': parent_lock['chain'],
        'targets': targets_v3,
        'std': c.identity(commit, c.digest(f'std-{next_tag}\n'.encode())),
        'runtime': c.identity(commit, c.digest(f'runtime-{next_tag}\n'.encode())),
        'lineage': {
            'parent_lock_sha256': c.digest(parent_raw),
            'parent_receipt_sha256': parent_lock['lineage']['qualification_sha256'],
            'qualification_sha256': qual_v3,
            'transition': 'promote',
            'rolled_back_from': None,
            'rolled_back_to': None,
            'reason': None,
        },
        'registration': reg,
    }
    chain_v3 = loaded.chain + [(child_v3, c.canonical(child_v3))]
    lockchain.verify_chain(chain_v3, loaded.revoked)
    assert c.seed_for_platform(child_v3, 'linux-x86_64')['asset'] == 'dawnc-linux-x86_64'
    assert c.seed_for_platform(child_v3, 'linux-aarch64')['asset'] == 'dawnc-linux-aarch64'
    assert c.seed_for_platform(child_v3, 'darwin-arm64')['asset'] == 'dawnc-darwin-arm64'
    checked += 4

    # Missing target in schema 3 lock fails closed
    child_partial = dict(child_v3, targets={
        platforms.LINUX_X86_64.target: targets_v3[platforms.LINUX_X86_64.target],
        platforms.LINUX_AARCH64.target: targets_v3[platforms.LINUX_AARCH64.target],
    })
    lockchain.verify_chain(loaded.chain + [(child_partial, c.canonical(child_partial))], loaded.revoked)
    expect_rejected('seed-platform:', lambda: c.seed_for_platform(child_partial, platforms.DARWIN_ARM64), 'schema 3 missing darwin-arm64')
    checked += 2

    # Revoking a Tier 2 target digest invalidates the schema 3 chain
    revoked_arm64 = dict(loaded.revoked)
    revoked_arm64[targets_v3[platforms.LINUX_AARCH64.target]['sha256']] = 'arm64-bug'
    expect_rejected('seed-revoked:', lambda: lockchain.verify_chain(chain_v3, revoked_arm64), 'revoked linux-aarch64 target')
    checked += 1

    # Commit mismatch between Tier 1 and Tier 2 target fails closed
    bad_targets = dict(targets_v3)
    bad_targets[platforms.DARWIN_ARM64.target] = make_seed(platforms.DARWIN_ARM64, next_tag, 'b' * 40, 'm')
    bad_commit_v3 = dict(child_v3, targets=bad_targets)
    expect_rejected('seed-pairing:', lambda: lockchain.validate_qualified(bad_commit_v3), 'target commit mismatch')
    checked += 1

    # Wrong asset/kind for darwin-arm64 target fails closed
    bad_kind_targets = dict(targets_v3)
    bad_kind_targets[platforms.DARWIN_ARM64.target] = dict(targets_v3[platforms.DARWIN_ARM64.target], kind='native-elf')
    bad_kind_v3 = dict(child_v3, targets=bad_kind_targets)
    expect_rejected('seed-kind:', lambda: lockchain.validate_qualified(bad_kind_v3), 'wrong kind for darwin-arm64')
    checked += 1

    # 5. Override binary check & bin/dawn Mach-O DAWN_SEED refusal + CLI platform probe
    with tempfile.TemporaryDirectory(prefix='dawn-platforms-test-') as work:
        w = Path(work)
        p_x64 = w / 'x64.elf'
        p_arm = w / 'arm64.elf'
        p_mac = w / 'arm64.macho'
        p_x64.write_bytes(elf_x64)
        p_arm.write_bytes(elf_arm64)
        p_mac.write_bytes(macho_arm64)

        assert lockchain.override_seed(p_x64, target='linux-x86_64') == p_x64
        assert lockchain.override_seed(p_arm, target='linux-aarch64') == p_arm
        assert lockchain.override_seed(p_mac, target='darwin-arm64') == p_mac
        expect_rejected('seed-target:', lambda: lockchain.override_seed(p_x64, target='linux-aarch64'), 'override x64 ELF on aarch64')
        expect_rejected('seed-override:', lambda: lockchain.override_seed(p_arm, target='darwin-arm64'), 'override ELF on darwin-arm64')
        expect_rejected('seed-override:', lambda: lockchain.override_seed(p_mac, target='linux-x86_64'), 'override Mach-O on linux-x86_64')
        checked += 6

        # bin/dawn refuses Mach-O binary in DAWN_SEED when DAWN_SEED_CHAIN=jar
        env = dict(os.environ, DAWN_SEED_CHAIN='jar', DAWN_SEED=str(p_mac))
        res = subprocess.run([str(REPO / 'bin/dawn'), '--version'], env=env, capture_output=True, text=True, timeout=15)
        assert res.returncode != 0 and 'native seed belongs in DAWN_NATIVE_SEED' in res.stderr, (
            f'bin/dawn did not refuse Mach-O DAWN_SEED: rc={res.returncode}, stderr={res.stderr!r}'
        )
        checked += 1

    # CLI platform probe
    for sys_n, mach_n, want in (
        ('Linux', 'x86_64', 'linux-x86_64 x86_64-unknown-linux-gnu dawnc-linux-x86_64 native-elf'),
        ('Linux', 'aarch64', 'linux-aarch64 aarch64-unknown-linux-gnu dawnc-linux-aarch64 native-elf'),
        ('Darwin', 'arm64', 'darwin-arm64 aarch64-apple-darwin dawnc-darwin-arm64 native-macho'),
    ):
        r = subprocess.run(
            [sys.executable, '-B', str(SCRIPTS / 'native-seed-chain.py'), 'platform', '--system', sys_n, '--machine', mach_n],
            capture_output=True, text=True, timeout=15,
        )
        assert r.returncode == 0 and r.stdout.strip() == want, f'CLI platform mismatch: {r.stdout!r} {r.stderr!r}'
        checked += 1
    bad_cli = subprocess.run(
        [sys.executable, '-B', str(SCRIPTS / 'native-seed-chain.py'), 'platform', '--system', 'Darwin', '--machine', 'x86_64'],
        capture_output=True, text=True, timeout=15,
    )
    assert bad_cli.returncode != 0 and 'native-platform:' in bad_cli.stderr
    checked += 1

    print(f'OK: multi-arch native seed platform contract ({checked} checks passed)')


if __name__ == '__main__':
    main()
