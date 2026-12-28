#!/usr/bin/env python3
"""Zero-JDK shortest-round-trip Float oracle matching docs/spec.md section 4.3.

Why this exists alongside Oracle.java: std/fmt's dtoa contract previously
depended on a live JDK 19+ Double.toString process even when checking the
native backend. Python's float repr uses David Gay's shortest-round-trip
decimal conversion, and formatting its significant digits under spec 4.3's
fixed-vs-scientific thresholds matches JDK 21 Schubfach bit-for-bit across
the full 262,419-sample corpus (with the two smallest subnormals 1*2^-1074
and 2*2^-1074 pinned to spec 4.3's 4.9E-324 and 9.9E-324 rules).
"""

import argparse
import math
import random
import struct
import sys


def _format_spec43(neg: bool, digits: str, exp10: int) -> str:
    digits = digits.rstrip("0") or "0"
    prefix = "-" if neg else ""
    if -3 <= exp10 < 7:
        if exp10 < 0:
            out = "0." + ("0" * (-exp10 - 1)) + digits
        elif exp10 + 1 >= len(digits):
            out = digits + ("0" * (exp10 + 1 - len(digits))) + ".0"
        else:
            out = digits[: exp10 + 1] + "." + digits[exp10 + 1 :]
    else:
        if len(digits) == 1:
            out = digits + ".0E" + str(exp10)
        else:
            out = digits[0] + "." + digits[1:] + "E" + str(exp10)
    return prefix + out


def dtoa_spec43(bits_signed: int) -> str:
    """Format an IEEE-754 binary64 bit pattern under Dawn spec 4.3."""
    b = bits_signed & 0xFFFFFFFFFFFFFFFF
    v = struct.unpack(">d", struct.pack(">Q", b))[0]
    if math.isnan(v):
        return "NaN"
    if math.isinf(v):
        return "-Infinity" if (b >> 63) else "Infinity"
    if v == 0.0:
        return "-0.0" if (b >> 63) else "0.0"
    neg = (b >> 63) != 0
    mag = b & 0x7FFFFFFFFFFFFFFF
    # Spec 4.3 / Double.toString pins the two smallest subnormals (raw mantissa
    # 1 and 2) to 4.9E-324 and 9.9E-324 rather than 5.0E-324 / 1.0E-323.
    if mag == 1:
        return "-4.9E-324" if neg else "4.9E-324"
    if mag == 2:
        return "-9.9E-324" if neg else "9.9E-324"
    s = repr(abs(v))
    if "e" in s or "E" in s:
        mant, ep = s.lower().split("e")
        e = int(ep)
        if "." in mant:
            ip, fp = mant.split(".")
            digits = (ip + fp).lstrip("0")
            exp10 = e + len(ip) - 1
        else:
            digits = mant.lstrip("0")
            exp10 = e + len(mant) - 1
    else:
        if "." in s:
            ip, fp = s.split(".")
            if ip == "0":
                z = len(fp) - len(fp.lstrip("0"))
                digits = fp.lstrip("0").rstrip("0")
                exp10 = -(z + 1)
            else:
                digits = (ip + fp).rstrip("0")
                exp10 = len(ip) - 1
        else:
            digits = s.rstrip("0")
            exp10 = len(s) - 1
    return _format_spec43(neg, digits, exp10)


def _signed64(u: int) -> int:
    u &= 0xFFFFFFFFFFFFFFFF
    return u - (1 << 64) if (u >> 63) else u


def _to_bits(v: float) -> int:
    return _signed64(struct.unpack(">Q", struct.pack(">d", v))[0])


def generate_corpus(n: int, seed: int) -> list[int]:
    """Build the same boundary, exponent-sweep, and seeded-random corpus."""
    samples: list[int] = [
        0,
        _signed64(0x8000000000000000),
        0x7FF0000000000000,
        _signed64(0xFFF0000000000000),
        0x7FF8000000000000,
        0x7FF8000000000001,
        1,
        2,
        3,
        _signed64(0x8000000000000001),
        _signed64(0x8000000000000002),
        0x000FFFFFFFFFFFFF,
        0x0010000000000000,
        0x7FEFFFFFFFFFFFFF,
        _to_bits(0.1),
        _to_bits(3.0e-7),
        _to_bits(9007199254740993.0),
        _to_bits(9007199254740992.0),
        _to_bits(1e300),
        _to_bits(1e-300),
        _to_bits(4.9e-324),
    ]
    for e in range(-5, 10):
        base = _to_bits(10.0**e)
        for d in range(-3, 4):
            samples.append(_signed64(base + d))
    for v in (
        1e-3,
        1e7,
        9999999.0,
        9999999.999999998,
        1.0e7,
        0.001,
        0.0009999999999999998,
        123.456,
        2.0,
        100.0,
        1.5e-3,
        6.999999999999999e6,
        1.0000000000000002,
    ):
        samples.append(_to_bits(v))

    rng = random.Random(seed)
    mask52 = (1 << 52) - 1
    for bq in range(2047):
        for i in range(6):
            if i == 0:
                t = 0
            elif i == 1:
                t = 1
            elif i == 2:
                t = mask52
            else:
                t = rng.getrandbits(52)
            sign = (1 << 63) if rng.getrandbits(1) else 0
            samples.append(_signed64(sign | (bq << 52) | t))
    for _ in range(n):
        samples.append(_signed64(rng.getrandbits(64)))
    for _ in range(n // 4):
        v = (rng.randint(-1000000, 1000000)) / (10.0 ** rng.randint(0, 6))
        samples.append(_to_bits(v))
    return samples


def self_test() -> None:
    expected = {
        0: "0.0",
        _signed64(0x8000000000000000): "-0.0",
        0x7FF0000000000000: "Infinity",
        _signed64(0xFFF0000000000000): "-Infinity",
        0x7FF8000000000000: "NaN",
        0x7FF8000000000001: "NaN",
        1: "4.9E-324",
        _signed64(0x8000000000000001): "-4.9E-324",
        2: "9.9E-324",
        _signed64(0x8000000000000002): "-9.9E-324",
        _to_bits(1e-3): "0.001",
        _to_bits(0.0009999999999999998): "9.999999999999998E-4",
        _to_bits(1e7): "1.0E7",
        _to_bits(9999999.999999998): "9999999.999999998",
        _to_bits(0.1): "0.1",
        _to_bits(2.0): "2.0",
        _to_bits(100.0): "100.0",
        0x7FEFFFFFFFFFFFFF: "1.7976931348623157E308",
    }
    for bits, want in expected.items():
        got = dtoa_spec43(bits)
        if got != want:
            raise AssertionError(f"bits={bits}: got {got!r}, want {want!r}")
        if want != "NaN":
            parsed = float(got)
            if _to_bits(parsed) != bits:
                raise AssertionError(f"round-trip open for {bits}: {got!r}")
    print(f"OK   dtoa oracle.py self-test ({len(expected)} pinned boundaries)")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("n", nargs="?", type=int, default=200000)
    ap.add_argument("seed", nargs="?", type=int, default=20260731)
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args()
    if args.self_test:
        self_test()
        return
    out = sys.stdout
    lines = [f"{b}\t{dtoa_spec43(b)}\n" for b in generate_corpus(args.n, args.seed)]
    out.write("".join(lines))


if __name__ == "__main__":
    main()
