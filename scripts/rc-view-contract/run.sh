#!/usr/bin/env bash
# The borrowed-view contract: what makes a view safe, and that it is cheap.
#
#   ./scripts/rc-view-contract/run.sh
#   ./scripts/rc-view-contract/run.sh --dawnc <native dawnc>
#
# A view (selfhost/src/c/views.dawn) is a local with no count of its own, read
# out of a borrowed parameter. Taking the count away is the whole saving --
# `sum`'s children and `std/pvec.leaf_for`'s trie walk go from a dup and a drop
# per step to none -- and it is also the whole risk: a view that outlives what
# it reads, or one that is released though it never took a reference, prints
# the right bytes until the allocator reuses the block.
#
# Two kinds of assertion, because the two failures look different:
#
#   output          the probe runs under AddressSanitizer and LeakSanitizer
#                   and prints the expected lines. The oracle for every way
#                   a view can be wrong at run time.
#   sum_bare, leaf_for_bare, wrap_counted
#                   the emitted C of three functions. The saving is not
#                   observable in the output, so it is pinned in the text:
#                   `sum` and the trie walk carry no dup, drop or own-slot,
#                   and a projection of an OWNED parameter is still copied.
#
# Then one private compiler per mutation (mutate.py), each taking away one of
# the four things that keep a view safe, and the red set each one produces has
# to be exactly the one matrix.txt records, with the owner red under its own
# mutant. "The green of a gate that has never seen a red is not evidence".
set -euo pipefail

# JVM C emitter and independent native oracle; keep this consumer independent of the default chain.
export DAWN_SEED_CHAIN=jar

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/native_driver_contract.sh
source "$root/scripts/native_driver_contract.sh"
here="$root/scripts/rc-view-contract"
cc_bin="${CC:-cc}"

dawnc="${DAWNC_BIN:-}"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dawnc)
      [ "$#" -ge 2 ] && [ -n "$2" ] || { echo "usage: run.sh [--dawnc <native dawnc>]" >&2; exit 2; }
      dawnc="$2"
      shift 2
      ;;
    --dawnc=*)
      dawnc="${1#--dawnc=}"
      [ -n "$dawnc" ] || { echo "usage: run.sh [--dawnc <native dawnc>]" >&2; exit 2; }
      shift
      ;;
    *)
      echo "usage: run.sh [--dawnc <native dawnc>]" >&2
      exit 2
      ;;
  esac
done

if [ -n "$dawnc" ]; then
  dawnc="$(dawn_resolve_native_driver "$root" "$dawnc")"
  unset DAWN_SEED_CHAIN DAWN_SEED
  emitc_subcmd="emitc"
else
  emitc_subcmd="__emitc"
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

default_jobs() {
  python3 - <<'PY'
import os
try:
    n = len(os.sched_getaffinity(0))
except AttributeError:
    n = os.cpu_count() or 1
print(max(1, min(4, n)))
PY
}

jobs="${DAWN_RC_VIEW_JOBS:-$(default_jobs)}"
case "$jobs" in
  ''|*[!0-9]*|0) fail "invalid DAWN_RC_VIEW_JOBS: $jobs (must be a positive integer)" ;;
esac

if [ "${BASH_VERSINFO[0]:-0}" -gt 4 ] || \
    { [ "${BASH_VERSINFO[0]:-0}" -eq 4 ] && [ "${BASH_VERSINFO[1]:-0}" -ge 3 ]; }; then
  has_wait_n=1
else
  has_wait_n=0
fi

pool_pids=()

pool_wait_one() {
  while [ "${#pool_pids[@]}" -ge "$jobs" ]; do
    if [ "$has_wait_n" = 1 ]; then
      wait -n 2>/dev/null || true
    else
      sleep 0.1
    fi
    local alive=() pid
    for pid in "${pool_pids[@]}"; do
      if kill -0 "$pid" 2>/dev/null; then
        alive+=("$pid")
      fi
    done
    pool_pids=("${alive[@]}")
  done
}

pool_spawn() {
  local dir=$1
  shift
  mkdir -p "$dir/tmp"
  pool_wait_one
  (
    set +e
    (
      set -euo pipefail
      export TMPDIR="$dir/tmp"
      "$@"
    ) > "$dir/out" 2> "$dir/err"
    printf '%s\n' "$?" > "$dir/rc"
  ) &
  pool_pids+=("$!")
}

pool_drain() {
  local pid
  for pid in "${pool_pids[@]}"; do
    wait "$pid" 2>/dev/null || true
  done
  pool_pids=()
}

observed="$work/observed.txt"
: > "$observed"

cc_asan_flags=(-std=c11 -g -O0 -fno-omit-frame-pointer -fwrapv -fexceptions
  -fno-strict-aliasing -ffp-contract=off -fsanitize=address -pthread -w)

# Precompile untouched dawn_rt.c once with ASan so clean + all 5 mutant legs
# link it directly without rebuilding dawn_rt.c six separate times.
"$cc_bin" "${cc_asan_flags[@]}" -I "$root/runtime/c" \
  -c -o "$work/dawn_rt_asan.o" "$root/runtime/c/dawn_rt.c"

# The three emitted symbols. Module `probe`, and std/pvec's `leaf_for`, whose
# `_` is escaped to `_1` by the emitter's mangling.
SUM_SYM=dawn_probe__sum
WRAP_SYM=dawn_probe__read_1wrap
LEAF_SYM=dawn_std_2pvec__leaf_1for

# judge <label> <compiler> <outdir> <obs-file>: one leg. Appends
# `red <label> <assertion>` lines to <obs-file> for the mutants, and fails on
# a red clean leg.
judge() {
  local label="$1" compiler="$2" dir="$3" obs="$4"
  mkdir -p "$dir"
  : > "$obs"
  local red_or_fail
  red_or_fail() {
    local assertion="$1" detail="$2"
    if [ -z "$label" ]; then
      echo "     $assertion  FAIL"
      [ -z "$detail" ] || printf '%s\n' "$detail" | sed -n '1,15p' >&2
      fail "$assertion is red on the production compiler"
    fi
    echo "     $assertion  red"
    printf 'red\t%s\t%s\n' "$label" "$assertion" >> "$obs"
  }

  if ! "$compiler" "$emitc_subcmd" "$here/probe.dawn" -o "$dir/probe.c" > "$dir/emit.out" 2>&1; then
    red_or_fail emits "$(tail -5 "$dir/emit.out")"
    return 0
  fi
  echo "     emits  ok"

  if ! "$cc_bin" "${cc_asan_flags[@]}" \
      -I "$root/runtime/c" -o "$dir/probe" "$dir/probe.c" "$work/dawn_rt_asan.o" -lm \
      > "$dir/cc.out" 2>&1; then
    red_or_fail output "$(tail -5 "$dir/cc.out")"
  else
    local rc=0
    ( ASAN_OPTIONS=detect_leaks=1 timeout 300 "$dir/probe" \
        > "$dir/out.txt" 2> "$dir/err.txt" < /dev/null ) || rc=$?
    if [ "$rc" -eq 0 ] && ! grep -Eq 'ERROR: (Address|Leak)Sanitizer' "$dir/err.txt" &&
        diff -q "$here/expected.txt" "$dir/out.txt" > /dev/null; then
      echo "     output  ok"
    else
      red_or_fail output "exit $rc: $(head -12 "$dir/err.txt")"
    fi
  fi

  local rule sym why
  for spec in "sum_bare:$SUM_SYM:bare" "leaf_for_bare:$LEAF_SYM:leaf_for" "wrap_counted:$WRAP_SYM:counted"; do
    IFS=: read -r rule sym why <<< "$spec"
    local rc=0
    why="$(python3 "$here/check_c.py" "$dir/probe.c" "$sym" "$why")" || rc=$?
    if [ "$rc" -eq 0 ]; then
      echo "     $rule  ok"
    elif [ "$rc" -eq 1 ]; then
      red_or_fail "$rule" "$why"
    else
      fail "check_c.py could not judge $rule: $why"
    fi
  done
}

# The roster the matrix names has to be the roster this script checks.
awk -F '\t' '$1 == "assert" { print $2 }' "$here/matrix.txt" > "$work/roster.txt"
printf 'emits\noutput\nsum_bare\nleaf_for_bare\nwrap_counted\n' > "$work/ran.txt"
diff -u "$work/roster.txt" "$work/ran.txt" ||
  fail "matrix.txt names a different assertion roster than run.sh checks"
mutations=(
  views-of-owned-roots views-of-owned-roots-blind views-in-the-ledger
  views-in-the-frame elements-uncounted
)
awk -F '\t' '$1 == "role" { print $2 }' "$here/matrix.txt" > "$work/mutants.txt"
printf '%s\n' "${mutations[@]}" > "$work/mutants.ran.txt"
diff -u "$work/mutants.txt" "$work/mutants.ran.txt" ||
  fail "matrix.txt names a different mutant roster than run.sh executes"

if [ -n "$dawnc" ]; then
  compiler_cli="$dawnc"
  mkdir -p "$work/mutant-o0-cache"
  CC="$cc_bin" python3 -B "$root/scripts/cc-mutant-units.py" \
    --opt O0 --runtime "$root/runtime/c" \
    --compile-rt-obj "$work/dawn_rt_o0.o"
else
  # Warm the selfhost JAR once and launch it directly with C1+SerialGC to avoid
  # repeated launcher checksums and C2 contention across mutant builds.
  "$root/bin/dawn" --version > /dev/null
  java_bin="$(DAWN_LAUNCHER_PRINT_JAVA=1 "$root/bin/dawn" --version 2>/dev/null || true)"
  compiler_cli="$root/bin/dawn"
  if [ -n "$java_bin" ] && [ -x "$java_bin" ] && [ -f "$root/build/dawn-selfhost.jar" ]; then
    compiler_cli="$work/compiler-cli"
    cat > "$compiler_cli" <<EOF
#!/bin/sh
export DAWN_STD="$root/std"
export JDK_JAVA_OPTIONS="\${JDK_JAVA_OPTIONS:--XX:TieredStopAtLevel=1}"
exec "$java_bin" -XX:-UsePerfData -Xss512m -Xmx2g -XX:+UseSerialGC -XX:TieredStopAtLevel=1 -Djava.io.tmpdir="\${TMPDIR:-$work}" -jar "$root/build/dawn-selfhost.jar" "\$@"
EOF
    chmod +x "$compiler_cli"
  else
    java_bin="java"
  fi
fi

run_mutant_task() {
  local m="$1" mdir="$work/$1/compiler"
  mkdir -p "$mdir" "$work/$m/task"
  if [ -n "$dawnc" ]; then
    local entry
    entry="$(python3 -B "$root/scripts/native-source-tree.py" "$mdir/src")"
    python3 "$here/mutate.py" "$m" "$mdir/src"
    mkdir -p "$mdir/c"
    if ! "$dawnc" emitc "$entry" --split "$mdir/c" > "$mdir/build.out" 2>&1 ||
        ! CC="$cc_bin" python3 -B "$root/scripts/cc-mutant-units.py" \
          --opt O0 --cache-dir "$work/mutant-o0-cache" \
          --rt-obj "$work/dawn_rt_o0.o" --jobs 1 \
          --runtime "$root/runtime/c" -o "$mdir/dawn" "$mdir/c" \
          >> "$mdir/build.out" 2>&1; then
      cat "$mdir/build.out" >&2
      echo "FAIL: $m did not compile" >&2
      return 1
    fi
    rm -rf "$mdir/c" "$mdir/src"
  else
    cp -R "$root/selfhost" "$mdir/selfhost"
    cp -R "$root/compiler-plan" "$mdir/compiler-plan"
    ln -s "$root/packages" "$mdir/packages"
    python3 "$here/mutate.py" "$m" "$mdir"
    if ! "$compiler_cli" build "$mdir/selfhost" -o "$mdir/compiler.jar" > "$mdir/build.out" 2>&1; then
      cat "$mdir/build.out" >&2
      echo "FAIL: $m did not compile" >&2
      return 1
    fi
    printf '#!/bin/sh\nexport DAWN_STD="%s"\nexec "%s" -XX:-UsePerfData -Xss512m -Xmx2g -XX:+UseSerialGC -XX:TieredStopAtLevel=1 -Djava.io.tmpdir="${TMPDIR:-%s}" -jar "%s" "$@"\n' \
      "$root/std" "$java_bin" "$work" "$mdir/compiler.jar" > "$mdir/dawn"
    chmod +x "$mdir/dawn"
  fi
  judge "$m" "$mdir/dawn" "$work/$m/out" "$work/$m/task/obs.txt"
}

run_clean_task() {
  mkdir -p "$work/clean-task"
  judge "" "$compiler_cli" "$work/clean" "$work/clean-task/obs.txt"
}

# Launch all 5 mutant build+judge tasks first (longest), then the clean judge
# task inside the bounded worker pool; replay logs and merge observed red sets
# in exact original declaration order.
for m in "${mutations[@]}"; do
  pool_spawn "$work/$m/task" run_mutant_task "$m"
done
pool_spawn "$work/clean-task" run_clean_task
pool_drain

echo "== clean =="
if [ -s "$work/clean-task/out" ]; then cat "$work/clean-task/out"; fi
if [ -s "$work/clean-task/err" ]; then cat "$work/clean-task/err" >&2; fi
if [ ! -f "$work/clean-task/rc" ] || [ "$(cat "$work/clean-task/rc")" != 0 ]; then
  fail "clean leg failed"
fi

echo "== mutants =="
for m in "${mutations[@]}"; do
  echo "  $m"
  if [ -s "$work/$m/task/out" ]; then cat "$work/$m/task/out"; fi
  if [ -s "$work/$m/task/err" ]; then cat "$work/$m/task/err" >&2; fi
  if [ ! -f "$work/$m/task/rc" ] || [ "$(cat "$work/$m/task/rc")" != 0 ]; then
    fail "mutant $m failed"
  fi
  cat "$work/$m/task/obs.txt" >> "$observed"
  # a mutant that emitted C must have emitted different C
  if [ -f "$work/$m/out/probe.c" ] && cmp -s "$work/clean/probe.c" "$work/$m/out/probe.c"; then
    fail "$m changed no emitted C: the mutation never engaged"
  fi
done

awk -F '\t' '$1 == "red" { print }' "$here/matrix.txt" | LC_ALL=C sort > "$work/expected.txt"
LC_ALL=C sort -o "$observed" "$observed"
diff -u "$work/expected.txt" "$observed" || fail "the observed red set differs from matrix.txt"

# an owner has to be red under its own mutant
while IFS=$'\t' read -r _ mutation owner; do
  [ "$(grep -Fxc "$(printf 'red\t%s\t%s' "$mutation" "$owner")" "$observed")" -eq 1 ] ||
    fail "$mutation does not redden the assertion it owns"
done < <(awk -F '\t' '$1 == "owner" { print }' "$here/matrix.txt")

echo "rc view contract ok"
