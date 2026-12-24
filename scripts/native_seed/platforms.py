"""Authoritative multi-architecture native platform registry and binary checks.

Why one registry instead of per-script (system, machine) conditionals:
The launcher, seed lock verifier, release assembler, and standalone installer
all answer the same question: which native target triple, release asset name,
and binary container format belong to a host platform. Keeping the table and
the ELF/Mach-O container validators in one module prevents a target from being
accepted by the launcher while refused by the lock chain or vice versa.

Supported native targets (Phase C):
  - linux-x86_64   -> x86_64-unknown-linux-gnu   (dawnc-linux-x86_64, ELF64 EM_X86_64)
  - linux-aarch64  -> aarch64-unknown-linux-gnu  (dawnc-linux-aarch64, ELF64 EM_AARCH64)
  - darwin-arm64   -> aarch64-apple-darwin       (dawnc-darwin-arm64, Mach-O 64 ARM64)
"""

from dataclasses import dataclass
import platform
import struct

try:
    from native_seed.contract import require
except ModuleNotFoundError:
    from native_seed.policy import require as _policy_require

    def require(ok, code, detail):
        _policy_require(ok, f'{code}: {detail}')


ELF_MAGIC = b'\x7fELF'
MACHO_MAGIC_64 = b'\xcf\xfa\xed\xfe'  # MH_MAGIC_64 little-endian (0xfeedfacf)
MACHO_FAT_BE = b'\xca\xfe\xba\xbe'
MACHO_FAT_LE = b'\xbe\xba\xfe\xca'

EM_X86_64 = 62
EM_AARCH64 = 183

CPU_TYPE_ARM64 = 0x0100000c
MH_EXECUTE = 2
LC_REQ_DYLD = 0x80000000
LC_UNIXTHREAD = 0x5
LC_LOAD_DYLIB = 0xc
LC_LOAD_WEAK_DYLIB = 0x18 | LC_REQ_DYLD
LC_REEXPORT_DYLIB = 0x1f | LC_REQ_DYLD
LC_SEGMENT_64 = 0x19
LC_MAIN = 0x28 | LC_REQ_DYLD

ALLOWED_DARWIN_DYLIBS = frozenset({'/usr/lib/libSystem.B.dylib'})


@dataclass(frozen=True)
class PlatformSpec:
    key: str
    target: str
    asset: str
    kind: str
    system: str
    machines: tuple
    elf_machine: int | None
    macho_cputype: int | None


LINUX_X86_64 = PlatformSpec(
    key='linux-x86_64',
    target='x86_64-unknown-linux-gnu',
    asset='dawnc-linux-x86_64',
    kind='native-elf',
    system='Linux',
    machines=('x86_64', 'amd64'),
    elf_machine=EM_X86_64,
    macho_cputype=None,
)

LINUX_AARCH64 = PlatformSpec(
    key='linux-aarch64',
    target='aarch64-unknown-linux-gnu',
    asset='dawnc-linux-aarch64',
    kind='native-elf',
    system='Linux',
    machines=('aarch64', 'arm64'),
    elf_machine=EM_AARCH64,
    macho_cputype=None,
)

DARWIN_ARM64 = PlatformSpec(
    key='darwin-arm64',
    target='aarch64-apple-darwin',
    asset='dawnc-darwin-arm64',
    kind='native-macho',
    system='Darwin',
    machines=('arm64', 'aarch64'),
    elf_machine=None,
    macho_cputype=CPU_TYPE_ARM64,
)

PLATFORMS = (LINUX_X86_64, LINUX_AARCH64, DARWIN_ARM64)
BY_KEY = {spec.key: spec for spec in PLATFORMS}
BY_TARGET = {spec.target: spec for spec in PLATFORMS}
BY_ASSET = {spec.asset: spec for spec in PLATFORMS}


def resolve_platform(identifier):
    """Resolve a canonical platform key (`linux-aarch64`), Rust-style target
    triple (`aarch64-unknown-linux-gnu`), or release asset name."""
    if identifier in BY_KEY:
        return BY_KEY[identifier]
    if identifier in BY_TARGET:
        return BY_TARGET[identifier]
    if identifier in BY_ASSET:
        return BY_ASSET[identifier]
    require(False, 'seed-target', f'unsupported native platform target: {identifier!r}')


def detect_host_platform(system=None, machine=None):
    """Detect the current host as one of the supported native PlatformSpecs.

    Fails closed on unsupported operating systems or architectures (for example
    Windows, 32-bit Linux, or Intel macOS) with guidance to select the explicit
    JVM chain.
    """
    sys_name = platform.system() if system is None else system
    mach = (platform.machine() if machine is None else machine).lower()
    for spec in PLATFORMS:
        if spec.system == sys_name and mach in spec.machines:
            return spec
    require(
        False,
        'native-platform',
        f'unsupported platform ({sys_name}, {mach}); supported native platforms are '
        f'{", ".join(spec.key for spec in PLATFORMS)}; select DAWN_SEED_CHAIN=jar for other platforms',
    )


def verify_elf_for(data, expected_machine=EM_X86_64):
    """Verify a static little-endian ELF64 executable for `expected_machine`."""
    require(len(data) >= 64 and data[:7] == b'\x7fELF\x02\x01\x01',
            'seed-target', 'expected little-endian ELF64')
    h = struct.unpack_from('<HHIQQQIHHHHHH', data, 16)
    kind, machine, version, entry, phoff, shoff, _, ehsize, phsize, phnum, shsize, shnum, _ = h
    arch_label = 'Linux x86_64' if expected_machine == EM_X86_64 else (
        'Linux aarch64' if expected_machine == EM_AARCH64 else f'ELF machine {expected_machine}'
    )
    require(kind in (2, 3) and machine == expected_machine and version == 1 and ehsize == 64,
            'seed-target', f'expected {arch_label} ELF executable (got machine={machine})')
    require(phnum > 0 and phsize == 56 and phoff + phnum * phsize <= len(data),
            'seed-target', 'truncated ELF program headers')
    require(shnum > 0 and shsize == 64 and shoff + shnum * shsize <= len(data),
            'seed-target', 'truncated ELF section headers')
    executable_entry = False
    for index in range(phnum):
        pkind, flags, offset, address, _, size, memsize, _ = struct.unpack_from(
            '<IIQQQQQQ', data, phoff + index * phsize)
        require(offset + size <= len(data) and size <= memsize,
                'seed-target', 'truncated ELF segment')
        require(pkind != 3, 'seed-target', 'ELF interpreter forbidden')
        if pkind == 1 and flags & 1 and address <= entry < address + memsize:
            executable_entry = True
        if pkind == 2:
            require(size % 16 == 0, 'seed-target', 'invalid dynamic segment')
            for pos in range(offset, offset + size, 16):
                require(struct.unpack_from('<qQ', data, pos)[0] != 1,
                        'seed-target', 'shared library dependency forbidden')
    require(executable_entry, 'seed-target', 'entry point must be executable')
    for index in range(shnum):
        _, skind, _, _, offset, size, _, _, _, _ = struct.unpack_from(
            '<IIQQQQIIQQ', data, shoff + index * shsize)
        require(skind == 8 or offset + size <= len(data), 'seed-target', 'truncated ELF section')


def verify_macho_arm64(data):
    """Verify a 64-bit little-endian ARM64 Mach-O executable (no universal fat
    binaries and no non-system dynamic library dependencies)."""
    require(len(data) >= 32, 'seed-target', 'truncated Mach-O header')
    magic = data[:4]
    require(magic not in (MACHO_FAT_BE, MACHO_FAT_LE),
            'seed-target', 'universal Mach-O fat binaries are forbidden; expected arm64 slice')
    require(magic == MACHO_MAGIC_64, 'seed-target', 'expected little-endian 64-bit Mach-O executable')
    _, cputype, _, filetype, ncmds, sizeofcmds, _, _ = struct.unpack_from('<IIIIIIII', data, 0)
    require(cputype == CPU_TYPE_ARM64 and filetype == MH_EXECUTE,
            'seed-target', f'expected macOS arm64 Mach-O executable (got cputype={cputype:#x}, filetype={filetype})')
    require(ncmds > 0 and sizeofcmds >= 8 and 32 + sizeofcmds <= len(data),
            'seed-target', 'truncated Mach-O load commands')
    pos = 32
    end = 32 + sizeofcmds
    has_text = False
    has_entry = False
    for _ in range(ncmds):
        require(pos + 8 <= end, 'seed-target', 'truncated Mach-O load command header')
        cmd, cmdsize = struct.unpack_from('<II', data, pos)
        require(cmdsize >= 8 and cmdsize % 4 == 0 and pos + cmdsize <= end,
                'seed-target', 'invalid Mach-O load command size')
        if cmd == LC_SEGMENT_64:
            require(cmdsize >= 72, 'seed-target', 'truncated LC_SEGMENT_64')
            segname = data[pos + 8:pos + 24].split(b'\x00', 1)[0]
            _, _, fileoff, filesize = struct.unpack_from('<QQQQ', data, pos + 24)
            require(fileoff + filesize <= len(data), 'seed-target', 'truncated Mach-O segment')
            if segname == b'__TEXT':
                has_text = True
        elif cmd in (LC_MAIN, LC_UNIXTHREAD):
            has_entry = True
        elif cmd in (LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_REEXPORT_DYLIB):
            require(cmdsize >= 24, 'seed-target', 'truncated Mach-O dylib load command')
            name_off = struct.unpack_from('<I', data, pos + 8)[0]
            require(24 <= name_off < cmdsize, 'seed-target', 'invalid Mach-O dylib name offset')
            raw_name = data[pos + name_off:pos + cmdsize].split(b'\x00', 1)[0]
            try:
                dylib = raw_name.decode('ascii')
            except UnicodeError as exc:
                require(False, 'seed-target', f'non-ASCII Mach-O dylib path: {exc}')
            require(dylib in ALLOWED_DARWIN_DYLIBS,
                    'seed-target', f'non-system Mach-O dylib dependency forbidden: {dylib}')
        pos += cmdsize
    require(has_text, 'seed-target', 'Mach-O executable missing __TEXT segment')
    require(has_entry, 'seed-target', 'Mach-O executable missing entry point (LC_MAIN)')


def verify_binary(data, target=None):
    """Verify binary container and CPU architecture for `target` (defaults to
    the Tier 1 `x86_64-unknown-linux-gnu` target)."""
    spec = LINUX_X86_64 if target is None else resolve_platform(target)
    if spec.kind == 'native-elf':
        verify_elf_for(data, expected_machine=spec.elf_machine)
    elif spec.kind == 'native-macho':
        verify_macho_arm64(data)
    else:
        require(False, 'seed-target', f'unknown binary kind: {spec.kind}')
