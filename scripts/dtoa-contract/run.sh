#!/usr/bin/env bash
# Ties std/fmt's Float rendering to its shortest-round-trip oracle (spec 4.3).
#
#   ./scripts/dtoa-contract/run.sh [n]
#   ./scripts/dtoa-contract/run.sh --dawnc <native dawnc> [--skip-jvm] [n]
#   ./scripts/dtoa-contract/run.sh --jvm-only [n]
#
# Under --dawnc / --skip-jvm, the native backend is verified with zero JDK
# dependency using scripts/dtoa-contract/oracle.py (Python shortest-round-trip
# formatted under spec 4.3, cross-checked bit-for-bit against JDK 21 Schubfach)
# plus a live oracle-mutation negative control. Under --jvm-only or default,
# the JVM backend is checked against JDK 19+ Double.toString (Oracle.java).
set -euo pipefail

# JVM C emitter and independent native oracle; keep this consumer independent of the default chain.
export DAWN_SEED_CHAIN=jar

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/native_driver_contract.sh
source "$root/scripts/native_driver_contract.sh"
here="$root/scripts/dtoa-contract"
cc_bin="${CC:-cc}"

dawnc="${DAWNC_BIN:-}"
skip_jvm=0
jvm_only=0
n="200000"
n_set=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --dawnc)
      [ "$#" -ge 2 ] && [ -n "$2" ] || { echo "usage: run.sh [--dawnc <native dawnc>] [--skip-jvm | --jvm-only] [n]" >&2; exit 2; }
      dawnc="$2"
      shift 2
      ;;
    --dawnc=*)
      dawnc="${1#--dawnc=}"
      [ -n "$dawnc" ] || { echo "usage: run.sh [--dawnc <native dawnc>] [--skip-jvm | --jvm-only] [n]" >&2; exit 2; }
      shift
      ;;
    --skip-jvm)
      skip_jvm=1
      shift
      ;;
    --jvm-only)
      jvm_only=1
      shift
      ;;
    [0-9]*)
      if [ "$n_set" -eq 1 ]; then
        echo "usage: run.sh [--dawnc <native dawnc>] [--skip-jvm | --jvm-only] [n]" >&2
        exit 2
      fi
      n="$1"
      n_set=1
      shift
      ;;
    *)
      echo "usage: run.sh [--dawnc <native dawnc>] [--skip-jvm | --jvm-only] [n]" >&2
      exit 2
      ;;
  esac
done

if [ "$skip_jvm" -eq 1 ] && [ "$jvm_only" -eq 1 ]; then
  echo "error: --skip-jvm and --jvm-only are mutually exclusive" >&2
  exit 2
fi
if [ "$jvm_only" -eq 1 ] && [ -n "$dawnc" ]; then
  echo "error: --jvm-only cannot be combined with --dawnc / DAWNC_BIN" >&2
  exit 2
fi

if [ -n "$dawnc" ]; then
  dawnc="$(dawn_resolve_native_driver "$root" "$dawnc")"
  unset DAWN_SEED_CHAIN DAWN_SEED
  skip_jvm=1
elif [ "$skip_jvm" -eq 1 ]; then
  dawnc="$(dawn_ensure_native_driver "$root")"
  unset DAWN_SEED_CHAIN DAWN_SEED
fi

run_jvm=1
run_native=1
if [ "$skip_jvm" -eq 1 ]; then
  run_jvm=0
fi
if [ "$jvm_only" -eq 1 ]; then
  run_native=0
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

check() { # label, output
  if [ "$(printf '%s\n' "$2" | tail -n 1 | sed 's/^[0-9]* samples, //')" \
    != "0 dtoa mismatches, 0 rebuild mismatches, 0 open roundtrips" ]; then
    printf '%s\n' "$2" | tail -20 >&2
    echo "FAIL: $1 disagrees with the shortest-round-trip oracle or leaves a roundtrip open" >&2
    exit 1
  fi
  echo "OK   $1 ($(printf '%s\n' "$2" | tail -n 1))"
}

if [ "$run_jvm" -eq 1 ]; then
  feature=$(java -XX:-UsePerfData -version 2>&1 | sed -n 's/.*version "\([0-9]*\).*/\1/p' | sed -n 1p)
  if [ -z "$feature" ] || [ "$feature" -lt 19 ]; then
    echo "FAIL: JDK ${feature:-?} has the pre-2022 FloatingDecimal (or no java at" >&2
    echo "      all); the oracle needs 19+. Run this under the repository's JDK." >&2
    exit 1
  fi
  javac -d "$work" "$here/Oracle.java"
  java -XX:-UsePerfData -cp "$work" Oracle "$n" 20260731 > "$work/oracle-jvm.tsv"
  "$root/bin/dawn" --version > /dev/null
  out_jvm="$("$root/bin/dawn" run "$here/probe.dawn" -- "$work/oracle-jvm.tsv")"
  check jvm "$out_jvm"
fi

if [ "$run_native" -eq 1 ]; then
  if [ "$run_jvm" -eq 1 ]; then
    oracle_tsv="$work/oracle-jvm.tsv"
  else
    python3 -B "$here/oracle.py" --self-test
    python3 -B "$here/oracle.py" "$n" 20260731 > "$work/oracle-py.tsv"
    oracle_tsv="$work/oracle-py.tsv"
  fi
  dawn_emitc "$root" "$dawnc" "$here/probe.dawn" -o "$work/probe.c"
  "$cc_bin" -std=c11 -O2 -fwrapv -fexceptions -fno-strict-aliasing -ffp-contract=off -pthread \
    -I "$root/runtime/c" \
    -o "$work/probe" "$work/probe.c" "$root/runtime/c/dawn_rt.c" -lm
  out_native="$("$work/probe" "$oracle_tsv")"
  check native "$out_native"

  # Live negative control: perturb one oracle answer by 1 ULP-visible digit
  # (0.1 -> 0.10000000000000001) and require the native probe to report a
  # dtoa mismatch rather than stay green.
  python3 - "$oracle_tsv" "$work/mutant.tsv" <<'PY'
from pathlib import Path
import sys

lines = Path(sys.argv[1]).read_text(encoding="utf-8").splitlines()
replaced = 0
out = []
for line in lines:
    if not replaced and line.endswith("\t0.1"):
        out.append(line[:-3] + "0.10000000000000001")
        replaced = 1
    else:
        out.append(line)
if replaced != 1:
    raise SystemExit("FAIL: dtoa negative-control anchor (0.1) missing from oracle TSV")
Path(sys.argv[2]).write_text("\n".join(out) + "\n", encoding="utf-8")
PY
  mutant_out="$("$work/probe" "$work/mutant.tsv")"
  if ! printf '%s\n' "$mutant_out" | tail -n 1 | grep -Fq "1 dtoa mismatches"; then
    printf '%s\n' "$mutant_out" | tail -20 >&2
    echo "FAIL: dtoa negative control did not detect perturbed oracle row" >&2
    exit 1
  fi
  echo "OK   native negative control (perturbed 0.1 row detected: 1 dtoa mismatch)"
fi

if [ "$jvm_only" -eq 1 ]; then
  echo "dtoa contract ok (JVM-only leg)"
elif [ "$skip_jvm" -eq 1 ]; then
  echo "dtoa contract ok (--dawnc/--skip-jvm: zero-JDK Python spec 4.3 oracle + native + negative control)"
else
  echo "dtoa contract ok"
fi
