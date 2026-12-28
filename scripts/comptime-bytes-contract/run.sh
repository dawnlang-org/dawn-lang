#!/usr/bin/env bash
# The same std builders run in CTFE and at runtime. Embedded independent
# oracles judge the values; cross-backend agreement alone is insufficient.
# The native-host leg reuses the compiler native-selfhost-tests already built.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
# shellcheck source=scripts/native_driver_contract.sh
source "$root/scripts/native_driver_contract.sh"
here="$root/scripts/comptime-bytes-contract"
mode=${1:---native-host}
case "$mode" in all|--native-host) ;; *) exit 2 ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/comptime-bytes.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 "$here/generate.py" "$work/project"
printf 'byte literals ok\n' > "$work/expected"

fail() { echo "FAIL: $*" >&2; exit 1; }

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

jobs="${DAWN_COMPTIME_BYTES_JOBS:-$(default_jobs)}"
case "$jobs" in
  ''|*[!0-9]*|0) fail "invalid DAWN_COMPTIME_BYTES_JOBS: $jobs" ;;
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

task_replay() {
  local dir=$1 label=$2 rc=""
  if [ -f "$dir/rc" ]; then
    rc="$(cat "$dir/rc")"
  fi
  if [ -s "$dir/out" ]; then
    cat "$dir/out"
  fi
  if [ -s "$dir/err" ]; then
    cat "$dir/err" >&2
  fi
  if [ "$rc" != 0 ]; then
    echo "FAIL: comptime-bytes task $label exited with status ${rc:-missing}" >&2
    return 1
  fi
}

java_bin="java"
if [ "$mode" = --native-host ]; then
  if [ -n "${DAWNC_BIN:-}" ]; then
    compiler="$(dawn_resolve_native_driver "$root" "$DAWNC_BIN")"
  else
    compiler="$(dawn_ensure_native_driver "$root")"
  fi
  unset DAWN_SEED_CHAIN DAWN_SEED
  run_compiler() {
    "$compiler" "$@"
  }
else
  "$root/bin/dawn" --version > /dev/null
  java_bin="$(DAWN_LAUNCHER_PRINT_JAVA=1 "$root/bin/dawn")"
  host_jar="$root/build/dawn-selfhost.jar"
  run_compiler() {
    local tdir="${TMPDIR:-$work}"
    DAWN_STD="$root/std" \
      JDK_JAVA_OPTIONS="${JDK_JAVA_OPTIONS:--XX:TieredStopAtLevel=1}" \
      "$java_bin" -XX:-UsePerfData -XX:+UseSerialGC -XX:TieredStopAtLevel=1 \
      -Djava.io.tmpdir="$tdir" -Xss512m -Xmx2g \
      -jar "$host_jar" "$@"
  }
fi

# Quotas and semantic refusals have to fail in their own words. A syntax or
# import error is a broken fixture rather than evidence of a preserved gate.
expect_refusal() {
  local file=$1 reason=$2 out_file=$3
  if run_compiler check "$file" > "$out_file" 2>&1; then fail "accepted $file"; fi
  grep -Fq "$reason" "$out_file" || { cat "$out_file" >&2; fail "wrong refusal: $reason"; }
}

run_native_host_task() {
  run_compiler run "$work/project" > "$work/native-host.out"
  diff -u "$work/expected" "$work/native-host.out"
}

run_jvm_task() {
  run_compiler run "$work/project" > "$work/jvm.out"
  diff -u "$work/expected" "$work/jvm.out"
}

run_verify_task() {
  mkdir -p "$work/verify" "$work/classes"
  run_compiler __emit "$work/project" -o "$work/classes" > /dev/null
  javac -d "$work/verify" "$root/scripts/classfile-verify/Verify.java" "$root/scripts/classfile-verify/AccessCheck.java"
  "$java_bin" -XX:-UsePerfData --add-exports java.base/jdk.internal.vm=ALL-UNNAMED \
    -cp "$work/verify:$root/build/dawn-selfhost.jar" Verify "$work/classes" | tee "$work/verify.out"
  grep -Fq '0 not initializable, 0 illegal' "$work/verify.out" || fail 'a literal holder did not initialize'
}

run_asan_task() {
  run_compiler __emitc "$work/project" -o "$work/probe.c"
  "${CC:-cc}" -std=c11 -O1 -fwrapv -fexceptions -fno-strict-aliasing -ffp-contract=off -pthread \
    -fsanitize=address -I "$root/runtime/c" -o "$work/probe" "$work/probe.c" "$root/runtime/c/dawn_rt.c" -lm
  ASAN_OPTIONS=detect_leaks=1 "$work/probe" > "$work/c.out"
  diff -u "$work/expected" "$work/c.out"
}

run_mutant_task() {
  local mutation=$1 mdir="$work/mut-$1"
  mkdir -p "$mdir"
  cp -R "$root/compiler-plan" "$mdir/compiler-plan"
  cp -R "$root/selfhost" "$mdir/selfhost"
  python3 -B "$root/scripts/native-source-tree.py" --link-compiler-packages "$mdir" > /dev/null
  python3 "$here/mutate.py" "$mutation" "$mdir"
  if ! run_compiler build "$mdir/selfhost" -o "$mdir/compiler.jar" > "$mdir/build.out" 2>&1; then
    cat "$mdir/build.out" >&2; fail "$mutation compiler did not build"
  fi
  if [ "$mutation" = allocation-guard ]; then
    # With only the allocation guard removed, bounded individual blobs
    # can accumulate more than the fold's logical budget and still finish.
    if ! "$java_bin" -XX:-UsePerfData -XX:+UseSerialGC -XX:TieredStopAtLevel=1 \
        -Djava.io.tmpdir="$TMPDIR" -Xss512m -Xmx2g \
        -jar "$mdir/compiler.jar" check --std "$root/std" \
        "$work/allocation.dawn" > "$mdir/mutant.out" 2>&1; then
      cat "$mdir/mutant.out" >&2; fail 'allocation mutant missed its owning refusal'
    fi
  else
    if JDK_JAVA_OPTIONS="${JDK_JAVA_OPTIONS:--XX:TieredStopAtLevel=1}" \
        "$java_bin" -XX:-UsePerfData -XX:+UseSerialGC -XX:TieredStopAtLevel=1 \
        -Djava.io.tmpdir="$TMPDIR" -Xss512m -Xmx2g \
        -jar "$mdir/compiler.jar" run --std "$root/std" \
        "$work/project" > "$mdir/mutant.out" 2>&1; then fail 'empty literal payload stayed green'; fi
    grep -Fq 'literal mismatch' "$mdir/mutant.out" || { cat "$mdir/mutant.out" >&2; fail 'literal mutant failed elsewhere'; }
  fi
  echo "PASS  comptime Bytes $mutation control"
}

tasks_dir="$work/tasks"
ordered_tasks=()

if [ "$mode" = all ]; then
  # Schedule longest selfhost mutant builds first to minimize tail idle time,
  # then clean legs and refusal checks; replay everything in original order.
  pool_spawn "$tasks_dir/mut-allocation-guard" run_mutant_task allocation-guard
  pool_spawn "$tasks_dir/mut-byte-emitter" run_mutant_task byte-emitter
  pool_spawn "$tasks_dir/clean-jvm" run_jvm_task
  pool_spawn "$tasks_dir/clean-verify" run_verify_task
  pool_spawn "$tasks_dir/clean-asan" run_asan_task
  ordered_tasks+=(clean-jvm clean-verify clean-asan)
else
  pool_spawn "$tasks_dir/clean-native-host" run_native_host_task
  ordered_tasks+=(clean-native-host)
fi

pool_spawn "$tasks_dir/refusal-oversized" expect_refusal "$work/oversized.dawn" \
  'Bytes size limit: requested 1048577 bytes (limit 1048576)' "$tasks_dir/refusal-oversized/check.out"
pool_spawn "$tasks_dir/refusal-allocation" expect_refusal "$work/allocation.dawn" \
  'logical allocation limit' "$tasks_dir/refusal-allocation/check.out"
ordered_tasks+=(refusal-oversized refusal-allocation)

for name in io function cursor hamt; do
  reason=$(python3 - "$work/refusals.json" "$name" <<'PY'
import json, sys
print(json.load(open(sys.argv[1]))[sys.argv[2]])
PY
)
  pool_spawn "$tasks_dir/refusal-$name" expect_refusal "$work/$name.dawn" \
    "$reason" "$tasks_dir/refusal-$name/check.out"
  ordered_tasks+=("refusal-$name")
done

if [ "$mode" = all ]; then
  ordered_tasks+=(mut-allocation-guard mut-byte-emitter)
fi

pool_drain

failed=0
for t in "${ordered_tasks[@]}"; do
  if ! task_replay "$tasks_dir/$t" "$t"; then
    failed=1
  fi
done
if [ "$failed" != 0 ]; then
  exit 1
fi
echo "PASS  comptime Bytes values, quotas and refusals ($mode)"
