#!/usr/bin/env bash
# Dual C-compiler native bootstrap equivalence proof (clang vs gcc), zero JDK.
#
# Why this exists: replacing the dual-JDK JAR comparison in the release chain
# requires an independent second C compiler cross-check. Because clang and gcc
# generate different machine code, ELF(B_clang) != ELF(B_gcc) by construction.
# The sound equivalence oracle therefore verifies four invariants from the same
# locked native seed S (scripts/native-seed-lock.json):
#
#   1. Clang self-fixpoint:   S -> A_clang -> B_clang -> C_clang,
#                             ELF(B_clang) == ELF(C_clang) and
#                             emit_C(B_clang) == emit_C(C_clang).
#   2. GCC self-fixpoint:     S -> A_gcc -> B_gcc -> C_gcc,
#                             ELF(B_gcc) == ELF(C_gcc) and
#                             emit_C(B_gcc) == emit_C(C_gcc).
#   3. Cross-compiler C eq:   emit_C(B_clang) == emit_C(B_gcc) byte for byte
#                             across whole.c, info.c, and every units/tu*.c.
#   4. Cross-stage closure:   clang(emit_C(B_gcc)) == ELF(B_clang) and
#                             gcc(emit_C(B_clang)) == ELF(B_gcc).
#
#   ./scripts/dual-cc-fixpoint.sh [--clang PATH] [--gcc PATH] [--jobs N]
#                                 [--qualification] [--static|--no-static] [--inline-rc]
#                                 [--keep-dir DIR] [--write-proof FILE]
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

# Enforce zero JDK involvement across every subprocess.
export JAVA_HOME=/nonexistent
unset DAWN_SEED DAWN_SEED_CHAIN DAWN_NATIVE_SEED_LOCK

clang_bin=""
gcc_bin=""
jobs="${DAWN_CC_JOBS:-4}"
qual_flag=()
static_flag=(--static)
inline_flag=()
keep_dir=""
proof_out=""

while [ $# -gt 0 ]; do
  case $1 in
    --clang) clang_bin=${2:?--clang requires a path}; shift 2 ;;
    --clang=*) clang_bin=${1#--clang=}; shift ;;
    --gcc) gcc_bin=${2:?--gcc requires a path}; shift 2 ;;
    --gcc=*) gcc_bin=${1#--gcc=}; shift ;;
    --jobs) jobs=${2:?--jobs requires an integer}; shift 2 ;;
    --jobs=*) jobs=${1#--jobs=}; shift ;;
    --qualification) qual_flag=(--qualification); shift ;;
    --static) static_flag=(--static); shift ;;
    --no-static) static_flag=(); shift ;;
    --inline-rc) inline_flag=(--inline-rc); shift ;;
    --keep-dir) keep_dir=${2:?--keep-dir requires a directory}; shift 2 ;;
    --write-proof) proof_out=${2:?--write-proof requires a file path}; shift 2 ;;
    --write-proof=*) proof_out=${1#--write-proof=}; shift ;;
    *)
      echo "usage: $0 [--clang PATH] [--gcc PATH] [--jobs N] [--qualification] [--static|--no-static] [--inline-rc] [--keep-dir DIR] [--write-proof FILE]" >&2
      exit 2
      ;;
  esac
done

case "$jobs" in
  ''|*[!0-9]*|0) echo "FAIL: --jobs must be a positive integer, got '$jobs'" >&2; exit 2 ;;
esac

if [ -z "$clang_bin" ]; then
  clang_bin=$(command -v clang-18 2>/dev/null || command -v clang 2>/dev/null || true)
fi
if [ -z "$gcc_bin" ]; then
  gcc_bin=$(command -v gcc-13 2>/dev/null || command -v gcc 2>/dev/null || true)
fi
if [ -z "$clang_bin" ] || [ ! -x "$clang_bin" ]; then
  echo "FAIL: clang executable not found (pass --clang PATH)" >&2
  exit 1
fi
if [ -z "$gcc_bin" ] || [ ! -x "$gcc_bin" ]; then
  echo "FAIL: gcc executable not found (pass --gcc PATH)" >&2
  exit 1
fi

start_epoch=$(date +%s)

if [ -n "$keep_dir" ]; then
  mkdir -p "$keep_dir"
  work="$keep_dir"
else
  work=$(mktemp -d "${TMPDIR:-/tmp}/dawn-dual-cc.XXXXXX")
  trap 'rm -rf "${work:?}"' EXIT
fi

echo "=== dual-cc-fixpoint: compilers and seed ==="
echo "clang: $clang_bin ($("$clang_bin" --version | head -n 1))"
echo "gcc:   $gcc_bin ($("$gcc_bin" --version | head -n 1))"
echo "jobs:  $jobs  qual: ${qual_flag[*]:-off}  static: ${static_flag[*]:-none}  inline-rc: ${inline_flag[*]:-off}"

python3 -B "$root/scripts/native-seed-chain.py" check
seed_elf=$(python3 -B "$root/scripts/native-seed-chain.py" seed)
echo "seed:  $seed_elf"

python3 -B "$root/scripts/native-seed-chain.py" prepare-pair \
  --lock "$root/scripts/native-seed-lock.json" \
  --out "$work/seed-tree" >/dev/null
entry=$(python3 -B "$root/scripts/native-source-tree.py" "$work/source")

sha_file() {
  sha256sum "$1" | awk '{print $1}'
}

# Canonical directory digest of emitted C artifacts (whole.c, info.c, units/*).
emit_digest() {
  local dir="$1"
  (
    cd "$dir"
    {
      sha256sum whole.c info.c
      find units -maxdepth 1 -type f | LC_ALL=C sort | xargs sha256sum
    } | sha256sum | awk '{print $1}'
  )
}

compare_emit_dirs() {
  local label="$1"
  local left="$2"
  local right="$3"
  cmp -s "$left/whole.c" "$right/whole.c" || { echo "FAIL: $label: whole.c differs" >&2; exit 1; }
  cmp -s "$left/info.c" "$right/info.c" || { echo "FAIL: $label: info.c differs" >&2; exit 1; }
  local llist rlist
  llist=$(cd "$left/units" && find . -maxdepth 1 -type f | LC_ALL=C sort)
  rlist=$(cd "$right/units" && find . -maxdepth 1 -type f | LC_ALL=C sort)
  if [ "$llist" != "$rlist" ]; then
    echo "FAIL: $label: units file list differs" >&2
    exit 1
  fi
  local f
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    cmp -s "$left/units/$f" "$right/units/$f" || { echo "FAIL: $label: units/$f differs" >&2; exit 1; }
  done <<< "$llist"
}

emit_stage() {
  local emitter="$1"
  local std_dir="$2"
  local out_dir="$3"
  mkdir -p "$out_dir/units"
  # Run from $work/source so build-info and source paths are checkout-independent.
  (
    cd "$work/source"
    env -i PATH=/usr/bin:/bin HOME="$out_dir" TMPDIR="$out_dir" LANG=C.UTF-8 LC_ALL=C.UTF-8 TZ=UTC \
      "$emitter" emitc --std "$std_dir" "$entry" \
      -o "$out_dir/whole.c" \
      --build-info "$out_dir/info.c" \
      --split "$out_dir/units"
  )
}

compile_stage() {
  local family="$1"
  local cc_path="$2"
  local rt_dir="$3"
  local emit_dir="$4"
  local out_bin="$5"
  local cc_dir
  cc_dir=$(dirname "$cc_path")
  # Match native_seed/builder.py run_stage() clean compilation environment so
  # primary clang ELFs are byte-for-byte identical to the release chain.
  env -i PATH="$cc_dir:/usr/bin:/bin" HOME="$emit_dir" TMPDIR="$emit_dir" \
    LANG=C.UTF-8 LC_ALL=C.UTF-8 TZ=UTC CC="$cc_path" CC_JOBS="$jobs" \
    /usr/bin/bash "$root/scripts/cc-units.sh" \
    --cc-family "$family" \
    "${qual_flag[@]+"${qual_flag[@]}"}" \
    "${static_flag[@]+"${static_flag[@]}"}" \
    "${inline_flag[@]+"${inline_flag[@]}"}" \
    --runtime "$rt_dir" \
    -o "$out_bin" \
    "$emit_dir/units" "$emit_dir/info.c"
}

run_chain() {
  local family="$1"
  local cc_path="$2"
  local base="$work/$family"
  mkdir -p "$base"

  echo "=== [$family] Stage A (seed -> A_$family) ==="
  local t0=$(date +%s)
  emit_stage "$seed_elf" "$work/seed-tree/std" "$base/A"
  compile_stage "$family" "$cc_path" "$work/seed-tree/runtime/c" "$base/A" "$base/A/dawnc"
  echo "[$family] Stage A done ($(( $(date +%s) - t0 ))s) elf=$(sha_file "$base/A/dawnc")"

  echo "=== [$family] Stage B (A_$family -> B_$family) ==="
  t0=$(date +%s)
  emit_stage "$base/A/dawnc" "$root/std" "$base/B"
  compile_stage "$family" "$cc_path" "$root/runtime/c" "$base/B" "$base/B/dawnc"
  echo "[$family] Stage B done ($(( $(date +%s) - t0 ))s) elf=$(sha_file "$base/B/dawnc") emit=$(emit_digest "$base/B")"

  echo "=== [$family] Stage C (B_$family -> C_$family) ==="
  t0=$(date +%s)
  emit_stage "$base/B/dawnc" "$root/std" "$base/C"
  compile_stage "$family" "$cc_path" "$root/runtime/c" "$base/C" "$base/C/dawnc"
  echo "[$family] Stage C done ($(( $(date +%s) - t0 ))s) elf=$(sha_file "$base/C/dawnc") emit=$(emit_digest "$base/C")"
}

run_chain clang "$clang_bin"
run_chain gcc "$gcc_bin"

echo "=== Invariant 1: Clang self-fixpoint (B_clang == C_clang) ==="
compare_emit_dirs "invariant-1 emit_C(B_clang) vs emit_C(C_clang)" "$work/clang/B" "$work/clang/C"
cmp -s "$work/clang/B/dawnc" "$work/clang/C/dawnc" || {
  echo "FAIL: invariant-1: ELF(B_clang) != ELF(C_clang)" >&2
  exit 1
}
echo "PASS Invariant 1: ELF(B_clang) == ELF(C_clang) and emit_C(B_clang) == emit_C(C_clang)"

echo "=== Invariant 2: GCC self-fixpoint (B_gcc == C_gcc) ==="
compare_emit_dirs "invariant-2 emit_C(B_gcc) vs emit_C(C_gcc)" "$work/gcc/B" "$work/gcc/C"
cmp -s "$work/gcc/B/dawnc" "$work/gcc/C/dawnc" || {
  echo "FAIL: invariant-2: ELF(B_gcc) != ELF(C_gcc)" >&2
  exit 1
}
echo "PASS Invariant 2: ELF(B_gcc) == ELF(C_gcc) and emit_C(B_gcc) == emit_C(C_gcc)"

echo "=== Invariant 3: Cross-compiler C equivalence (emit_C(B_clang) == emit_C(B_gcc)) ==="
# B_clang's emitted C is stored in $work/clang/C; B_gcc's emitted C is stored in $work/gcc/C.
compare_emit_dirs "invariant-3 emit_C(B_clang) vs emit_C(B_gcc)" "$work/clang/C" "$work/gcc/C"
echo "PASS Invariant 3: emit_C(B_clang) == emit_C(B_gcc) byte for byte"

echo "=== Invariant 4: Cross-stage mutual closure ==="
mkdir -p "$work/cross"
t0=$(date +%s)
compile_stage clang "$clang_bin" "$root/runtime/c" "$work/gcc/C" "$work/cross/dawnc-cross-clang"
cmp -s "$work/cross/dawnc-cross-clang" "$work/clang/B/dawnc" || {
  echo "FAIL: invariant-4: clang(emit_C(B_gcc)) != ELF(B_clang)" >&2
  exit 1
}
compile_stage gcc "$gcc_bin" "$root/runtime/c" "$work/clang/C" "$work/cross/dawnc-cross-gcc"
cmp -s "$work/cross/dawnc-cross-gcc" "$work/gcc/B/dawnc" || {
  echo "FAIL: invariant-4: gcc(emit_C(B_clang)) != ELF(B_gcc)" >&2
  exit 1
}
echo "PASS Invariant 4: clang(emit_C(B_gcc)) == ELF(B_clang) and gcc(emit_C(B_clang)) == ELF(B_gcc) ($(( $(date +%s) - t0 ))s)"

echo "=== Smoke check: B_gcc version -m and native run ==="
b_gcc_ver=$("$work/gcc/B/dawnc" --version)
echo "B_gcc --version: $b_gcc_ver"
"$work/gcc/B/dawnc" version -m "$work/gcc/B/dawnc" | tail -n 2
mkdir -p "$work/smoke"
cat >"$work/smoke/hello.dawn" <<'EOF'
use std/str

pub fn main() -> Unit !io = {
  println(join(map(sort([3, 1, 2]), x => "${x}"), ","))
  println(str.to_upper("dual-cc"))
}
EOF
smoke_out=$(CC="$gcc_bin" "$work/gcc/B/dawnc" run "$work/smoke/hello.dawn")
expected_smoke=$(printf '1,2,3\nDUAL-CC')
if [ "$smoke_out" != "$expected_smoke" ]; then
  echo "FAIL: B_gcc smoke output mismatch: got '$smoke_out'" >&2
  exit 1
fi
echo "PASS B_gcc smoke check"

b_clang_sha=$(sha_file "$work/clang/B/dawnc")
c_clang_sha=$(sha_file "$work/clang/C/dawnc")
b_gcc_sha=$(sha_file "$work/gcc/B/dawnc")
c_gcc_sha=$(sha_file "$work/gcc/C/dawnc")
cross_clang_sha=$(sha_file "$work/cross/dawnc-cross-clang")
cross_gcc_sha=$(sha_file "$work/cross/dawnc-cross-gcc")
emit_c_clang_sha=$(emit_digest "$work/clang/C")
emit_c_gcc_sha=$(emit_digest "$work/gcc/C")

if [ -n "$proof_out" ]; then
  python3 -B - "$proof_out" \
    "$b_clang_sha" "$c_clang_sha" "$b_gcc_sha" "$c_gcc_sha" \
    "$cross_clang_sha" "$cross_gcc_sha" "$emit_c_clang_sha" "$emit_c_gcc_sha" <<'PYEOF'
import json
from pathlib import Path
import sys

out = Path(sys.argv[1])
out.parent.mkdir(parents=True, exist_ok=True)
payload = {
    "primary_family": "clang",
    "secondary_family": "gcc",
    "b_clang_sha256": sys.argv[2],
    "c_clang_sha256": sys.argv[3],
    "b_gcc_sha256": sys.argv[4],
    "c_gcc_sha256": sys.argv[5],
    "cross_clang_sha256": sys.argv[6],
    "cross_gcc_sha256": sys.argv[7],
    "emit_c_clang_sha256": sys.argv[8],
    "emit_c_gcc_sha256": sys.argv[9],
}
out.write_bytes((json.dumps(payload, sort_keys=True, separators=(",", ":")) + "\n").encode("utf-8"))
PYEOF
  echo "wrote dual_cc_cross_check proof: $proof_out"
fi

total_s=$(( $(date +%s) - start_epoch ))
echo "=== DUAL-CC FIXPOINT SUMMARY (${total_s}s) ==="
echo "B_clang_sha256=$b_clang_sha"
echo "C_clang_sha256=$c_clang_sha"
echo "B_gcc_sha256=$b_gcc_sha"
echo "C_gcc_sha256=$c_gcc_sha"
echo "cross_clang_sha256=$cross_clang_sha"
echo "cross_gcc_sha256=$cross_gcc_sha"
echo "emit_C_clang_sha256=$emit_c_clang_sha"
echo "emit_C_gcc_sha256=$emit_c_gcc_sha"
echo "OK: all 4 dual-cc invariants verified in ${total_s}s (zero JDK)"
