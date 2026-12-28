#!/usr/bin/env bash
# Ties both backends' Unicode answers to the compiler's committed tables.
#
#   ./scripts/unicode-contract/run.sh
#   ./scripts/unicode-contract/run.sh --dawnc <native dawnc> [--skip-jvm]
#   ./scripts/unicode-contract/run.sh --jvm-only
#
# Under --dawnc / --skip-jvm, scripts/unicode-contract/native_probe.dawn runs
# on the native backend with zero JDK dependency, checking table structural
# invariants and every mapped/classified code point plus unmapped samples,
# followed by a live table-mutation negative control.
# Under --jvm-only or default, scripts/unicode-contract/probe.dawn checks the
# JVM backend and cross-checks the tables against JDK Character.
set -euo pipefail

# JVM C emitter and independent native oracle; keep this consumer independent of the default chain.
export DAWN_SEED_CHAIN=jar

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/native_driver_contract.sh
source "$root/scripts/native_driver_contract.sh"
here="$root/scripts/unicode-contract"
cc_bin="${CC:-cc}"

dawnc="${DAWNC_BIN:-}"
skip_jvm=0
jvm_only=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dawnc)
      [ "$#" -ge 2 ] && [ -n "$2" ] || { echo "usage: run.sh [--dawnc <native dawnc>] [--skip-jvm | --jvm-only]" >&2; exit 2; }
      dawnc="$2"
      shift 2
      ;;
    --dawnc=*)
      dawnc="${1#--dawnc=}"
      [ -n "$dawnc" ] || { echo "usage: run.sh [--dawnc <native dawnc>] [--skip-jvm | --jvm-only]" >&2; exit 2; }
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
    *)
      echo "usage: run.sh [--dawnc <native dawnc>] [--skip-jvm | --jvm-only]" >&2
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

if [ "$run_jvm" -eq 1 ]; then
  probe="$here/probe.dawn"
  out="$(DAWN_UNICODE_DIR="$root/selfhost/src/embed" "$root/bin/dawn" run "$probe")"
  if [ "$(printf '%s\n' "$out" | tail -n 1)" != "mismatches 0" ]; then
    printf '%s\n' "$out" >&2
    echo "FAIL: JVM backend disagrees with the compiler's Unicode tables" >&2
    exit 1
  fi
  printf '%s\n' "$out" | sed -n 's/^/PASS  /p' | tail -n 4
fi

if [ "$run_native" -eq 1 ]; then
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' EXIT
  dawn_emitc "$root" "$dawnc" "$here/native_probe.dawn" -o "$work/native_probe.c"
  "$cc_bin" -std=c11 -O2 -fwrapv -fexceptions -fno-strict-aliasing -ffp-contract=off -pthread \
    -I "$root/runtime/c" \
    -o "$work/native_probe" "$work/native_probe.c" "$root/runtime/c/dawn_rt.c" -lm
  out_native="$(DAWN_UNICODE_DIR="$root/selfhost/src/embed" "$work/native_probe")"
  if [ "$(printf '%s\n' "$out_native" | tail -n 1)" != "mismatches 0" ]; then
    printf '%s\n' "$out_native" >&2
    echo "FAIL: native backend disagrees with the compiler's Unicode tables" >&2
    exit 1
  fi
  printf '%s\n' "$out_native" | sed -n 's/^/PASS  /p'

  # Live negative control: mutate one case mapping range and one class range
  # in a private copy of the tables and verify the native probe rejects both.
  mkdir -p "$work/bad_tables"
  cp "$root/selfhost/src/embed/unicode_case.dawn" "$work/bad_tables/unicode_case.dawn"
  cp "$root/selfhost/src/embed/unicode_class.dawn" "$work/bad_tables/unicode_class.dawn"
  python3 - "$work/bad_tables/unicode_case.dawn" "$work/bad_tables/unicode_class.dawn" <<'PY'
from pathlib import Path
import sys

case_p = Path(sys.argv[1])
case_t = case_p.read_text(encoding="utf-8")
old_case = "(0x0061, 0x007A, -32)"
new_case = "(0x0061, 0x007A, -31)"
if case_t.count(old_case) != 1:
    raise SystemExit("FAIL: unicode_case negative-control anchor drifted")
case_p.write_text(case_t.replace(old_case, new_case, 1), encoding="utf-8")

class_p = Path(sys.argv[2])
class_t = class_p.read_text(encoding="utf-8")
old_class = "(0x0030, 0x0039)"
new_class = "(0x0030, 0x0038)"
if class_t.count(old_class) != 1:
    raise SystemExit("FAIL: unicode_class negative-control anchor drifted")
class_p.write_text(class_t.replace(old_class, new_class, 1), encoding="utf-8")
PY
  mutant_out="$(DAWN_UNICODE_DIR="$work/bad_tables" "$work/native_probe")"
  if [ "$(printf '%s\n' "$mutant_out" | tail -n 1)" = "mismatches 0" ]; then
    printf '%s\n' "$mutant_out" >&2
    echo "FAIL: unicode native negative control stayed green" >&2
    exit 1
  fi
  if ! printf '%s\n' "$mutant_out" | grep -Fq "upper 0x0061" ||
     ! printf '%s\n' "$mutant_out" | grep -Fq "class 0x0039"; then
    printf '%s\n' "$mutant_out" >&2
    echo "FAIL: unicode native negative control missed expected case or class mismatch" >&2
    exit 1
  fi
  echo "PASS  native negative control (mutated case 0x0061 and class 0x0039 both detected)"
fi
