#!/usr/bin/env python3
"""Independent Python zlib/gzip/zip oracle fixtures for native inflate contract.

Why this exists alongside probe.dawn: probe.dawn imports java.util.zip, so the
native --skip-jvm leg previously lacked an independent external compressor
differential (levels 0/1/6/9 dynamic/fixed/stored Huffman over real source
text), a 512 MiB compression bomb under a bounded virtual-memory ceiling, and
the 40,000 empty fixed-Huffman block linear-time check. Python's standard
library zlib/gzip/zipfile produces the exact same independent archive formats
with zero JDK dependency.
"""

import gzip
import io
import os
from pathlib import Path
import random
import struct
import sys
import zipfile
import zlib


def raw_deflate(data: bytes, level: int) -> bytes:
    co = zlib.compressobj(level, zlib.DEFLATED, -15)
    return co.compress(data) + co.flush()


def stream_bomb_raw(mb: int) -> bytes:
    """Stream `mb` MiB of 'a' through zlib level 9 without holding the expansion."""
    chunk = b"a" * (1 << 20)
    co = zlib.compressobj(9, zlib.DEFLATED, -15)
    parts = []
    for _ in range(mb):
        out = co.compress(chunk)
        if out:
            parts.append(out)
    parts.append(co.flush())
    return b"".join(parts)


def wrap_gzip_from_raw(raw: bytes, crc32_val: int, isize_mod32: int) -> bytes:
    header = bytes([0x1F, 0x8B, 0x08, 0x00, 0, 0, 0, 0, 0x00, 0xFF])
    trailer = struct.pack("<II", crc32_val & 0xFFFFFFFF, isize_mod32 & 0xFFFFFFFF)
    return header + raw + trailer


def wrap_zip_from_raw(raw: bytes, crc32_val: int, uncomp_size: int) -> bytes:
    """Build a valid single-entry ZIP archive around pre-compressed raw deflate."""
    name = b"bomb"
    comp_size = len(raw)
    local_hdr = struct.pack(
        "<IHHHHHIIIHH",
        0x04034B50,
        20,
        0,
        8,  # DEFLATE
        0,
        0,
        crc32_val & 0xFFFFFFFF,
        comp_size,
        uncomp_size & 0xFFFFFFFF,
        len(name),
        0,
    )
    cd_offset = len(local_hdr) + len(name) + comp_size
    cd_hdr = struct.pack(
        "<IHHHHHHIIIHHHHHII",
        0x02014B50,
        20,
        20,
        0,
        8,
        0,
        0,
        crc32_val & 0xFFFFFFFF,
        comp_size,
        uncomp_size & 0xFFFFFFFF,
        len(name),
        0,
        0,
        0,
        0,
        0,
        0,
    )
    cd_size = len(cd_hdr) + len(name)
    eocd = struct.pack(
        "<IHHHHIIH",
        0x06054B50,
        0,
        0,
        1,
        1,
        cd_size,
        cd_offset,
        0,
    )
    return local_hdr + name + raw + cd_hdr + name + eocd


def empty_fixed_blocks(count: int) -> bytes:
    """Emit `count` empty RFC 1951 fixed-Huffman blocks (10 bits each)."""
    # Each block: BFINAL (1 bit), BTYPE=01 (2 bits: 1 then 0), EOB=0000000 (7 bits).
    # LSB-first value: non-final = 0b0000000_01_0 = 0x002; final = 0b0000000_01_1 = 0x003.
    buf = bytearray()
    bitbuf = 0
    nbits = 0
    for i in range(count):
        val = 0x003 if i == count - 1 else 0x002
        bitbuf |= val << nbits
        nbits += 10
        while nbits >= 8:
            buf.append(bitbuf & 0xFF)
            bitbuf >>= 8
            nbits -= 8
    if nbits > 0:
        buf.append(bitbuf & 0xFF)
    return bytes(buf)


def build_zip(entries: list[tuple[str, bytes, int]]) -> bytes:
    bio = io.BytesIO()
    with zipfile.ZipFile(bio, "w") as zf:
        for name, data, method in entries:
            zi = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
            zi.compress_type = method
            zf.writestr(zi, data)
    return bio.getvalue()


def main() -> None:
    if len(sys.argv) != 3:
        raise SystemExit("usage: zlib_oracle.py <out-dir> <real-source-file>")
    out_dir = Path(sys.argv[1])
    src_file = Path(sys.argv[2])
    out_dir.mkdir(parents=True, exist_ok=True)

    rng = random.Random(20260731)
    big_text = src_file.read_bytes()
    payloads = [
        ("empty", b""),
        ("one", b"Z"),
        ("repeat", b"dawn-inflate-repeat-" * 4096),
        ("random", bytes(rng.getrandbits(8) for _ in range(32768))),
        ("source", big_text),
    ]

    manifest_lines = []
    for name, data in payloads:
        (out_dir / f"{name}.raw").write_bytes(data)
        crc = zlib.crc32(data) & 0xFFFFFFFF
        manifest_lines.append(f"crc\t{name}.raw\t{crc}")
        for level in (0, 1, 6, 9):
            df = raw_deflate(data, level)
            df_name = f"{name}.L{level}.deflate"
            (out_dir / df_name).write_bytes(df)
            manifest_lines.append(f"deflate\t{df_name}\t{name}.raw")

            gz = gzip.compress(data, compresslevel=level, mtime=0)
            gz_name = f"{name}.L{level}.gz"
            (out_dir / gz_name).write_bytes(gz)
            manifest_lines.append(f"gzip\t{gz_name}\t{name}.raw")

    # Multi-entry zip archive mixing STORED and DEFLATED entries.
    multi_zip = build_zip([
        ("empty.txt", b"", zipfile.ZIP_STORED),
        ("one.txt", b"Z", zipfile.ZIP_DEFLATED),
        ("source.dawn", big_text, zipfile.ZIP_DEFLATED),
        ("random.bin", payloads[3][1], zipfile.ZIP_STORED),
    ])
    (out_dir / "multi.zip").write_bytes(multi_zip)
    manifest_lines.append("zip\tmulti.zip\tempty.txt\tempty.raw")
    manifest_lines.append("zip\tmulti.zip\tone.txt\tone.raw")
    manifest_lines.append("zip\tmulti.zip\tsource.dawn\tsource.raw")
    manifest_lines.append("zip\tmulti.zip\trandom.bin\trandom.raw")

    # Negative control: flip one bit inside the gzip payload of source.L6.gz.
    good_gz = bytearray((out_dir / "source.L6.gz").read_bytes())
    good_gz[len(good_gz) // 2] ^= 0x01
    (out_dir / "corrupt.gz").write_bytes(bytes(good_gz))
    manifest_lines.append("reject_gzip\tcorrupt.gz")

    (out_dir / "manifest.tsv").write_text("\n".join(manifest_lines) + "\n", encoding="utf-8")

    # 512 MiB compression bomb fixtures (deflate, gzip, concatenated gzip, zip).
    mb = 512
    chunk = b"a" * (1 << 20)
    bomb_crc = 0
    for _ in range(mb):
        bomb_crc = zlib.crc32(chunk, bomb_crc)
    bomb_raw = stream_bomb_raw(mb)
    bomb_gz = wrap_gzip_from_raw(bomb_raw, bomb_crc, (mb << 20) & 0xFFFFFFFF)
    small_gz = gzip.compress(b"hi", compresslevel=6, mtime=0)
    bomb_zip = wrap_zip_from_raw(bomb_raw, bomb_crc, mb << 20)
    (out_dir / "bomb.deflate").write_bytes(bomb_raw)
    (out_dir / "bomb.gz").write_bytes(bomb_gz)
    (out_dir / "bomb_pair.gz").write_bytes(small_gz + bomb_gz)
    (out_dir / "bomb.zip").write_bytes(bomb_zip)

    # 40,000 empty fixed-Huffman blocks (security audit item 6).
    (out_dir / "empty_fixed.deflate").write_bytes(empty_fixed_blocks(40000))


if __name__ == "__main__":
    main()
