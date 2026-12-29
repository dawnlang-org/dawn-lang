#!/usr/bin/env bash
# The contract of the io primitives (docs/io-prims-design.md), run on both
# backends, with its negative controls.
#
# The batch adds stdout bytes with a flush, append, range read, file size, disk
# space and sleep, each a primitive the JVM runtime and the C runtime implement
# separately. Two implementations of one meaning drift, so this holds them to
# one answer:
#
#   probe.dawn     every primitive through std/io, errors included (a missing
#                  file, a directory, a range past the end, a negative range,
#                  an append under a file), and the order of stdout bytes
#                  against text and against a child process. Its transcript has
#                  to equal expected.txt on the JVM backend, on the native
#                  backend at -O2, and on the native backend under ASan, LSan
#                  and UBSan. expected.txt is written by hand from the design,
#                  not recorded from a run.
#   streams        a 256 MiB body appended in 64 KiB blocks from stdin, a 256 MiB
#                  file streamed out in 64 KiB range reads, and a program that
#                  flushes and then blocks. The first two are held to the bytes
#                  (SHA-256) and to a peak resident set that is a few blocks
#                  and not the file; the third to the bytes arriving while the
#                  program is still blocked and the unflushed tail arriving at
#                  exit (io_check.py has the claims).
#
# Then the controls. A contract that has only ever been green has not shown it
# can see, so each of these breaks something on a private copy and requires red:
#
#   no-flush            flush_stdout does nothing (native: ready never arrives)
#   append-truncates    an append replaces the file
#   range-off-by-one    a range read starts one byte late
#   std-append-truncates, std-range-off-by-one
#                       the same two one layer up, where the JVM backend sees
#                       them (run through `dawn run --std <copy>`)
#   slurp               not a mutation: the program that holds the whole body
#                       before writing it. Its peak resident set must exceed
#                       the bound the append program stays under (native), and
#                       it must die under a 64 MiB JVM heap, which is what shows
#                       the memory claims above could have failed.
#
# A mutation that does not apply fails the script rather than silently testing
# nothing, and mutation-anchor-preflight proves each anchor in mutate.py
# exactly-once before any build.
#
#   scripts/io-prims-contract/run.sh
#   scripts/io-prims-contract/run.sh --dawnc <native dawnc>
#   IO_CONTRACT_MB=32 scripts/io-prims-contract/run.sh   # smaller body
#
# It needs a JVM toolchain (./bin/dawn, which also emits the C of the native
# side: `__emitc`, as mem-contract does) and a `cc`, with sanitizers for the
# ASan leg; no native driver.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=scripts/native_driver_contract.sh
source "$ROOT/scripts/native_driver_contract.sh"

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
  dawnc="$(dawn_resolve_native_driver "$ROOT" "$dawnc")"
else
  dawnc="$(dawn_ensure_native_driver "$ROOT")"
fi
unset DAWN_SEED_CHAIN DAWN_SEED

cd "$ROOT"
HERE=scripts/io-prims-contract

MB=${IO_CONTRACT_MB:-256}
CC_BIN=${CC:-cc}

OUT=$(mktemp -d "${TMPDIR:-/tmp}/io-prims-contract.XXXXXX")
trap 'rm -rf "$OUT"' EXIT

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

JOBS="${DAWN_IO_PRIMS_JOBS:-$(default_jobs)}"
case "$JOBS" in
  ''|*[!0-9]*|0) echo "FAIL: invalid DAWN_IO_PRIMS_JOBS: $JOBS" >&2; exit 2 ;;
esac

if [ "${BASH_VERSINFO[0]:-0}" -gt 4 ] || \
    { [ "${BASH_VERSINFO[0]:-0}" -eq 4 ] && [ "${BASH_VERSINFO[1]:-0}" -ge 3 ]; }; then
  has_wait_n=1
else
  has_wait_n=0
fi

pool_pids=()

pool_wait_one() {
  while [ "${#pool_pids[@]}" -ge "$JOBS" ]; do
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
  if [ -f "$dir/rc" ]; then rc="$(cat "$dir/rc")"; fi
  if [ -s "$dir/out" ]; then cat "$dir/out"; fi
  if [ -s "$dir/err" ]; then cat "$dir/err" >&2; fi
  if [ "$rc" != 0 ]; then
    echo "FAIL: io-prims task $label exited with status ${rc:-missing}" >&2
    return 1
  fi
}

compiler_cli="$ROOT/bin/dawn"
if [ -z "$dawnc" ]; then
  ./bin/dawn --version > /dev/null
  JAVA=$(DAWN_LAUNCHER_PRINT_JAVA=1 ./bin/dawn)
  if [ -n "$JAVA" ] && [ -x "$JAVA" ] && [ -f "$ROOT/build/dawn-selfhost.jar" ]; then
    compiler_cli="$OUT/compiler-cli"
    cat > "$compiler_cli" <<EOF
#!/bin/sh
export DAWN_STD="\${DAWN_STD:-$ROOT/std}"
exec "$JAVA" -XX:-UsePerfData -XX:+UseSerialGC -XX:TieredStopAtLevel=1 -Djava.io.tmpdir="\${TMPDIR:-$OUT}" -Xss512m -Xmx2g -jar "$ROOT/build/dawn-selfhost.jar" "\$@"
EOF
    chmod +x "$compiler_cli"
  fi
fi
CHECK=(python3 -I "$HERE/io_check.py")

CFLAGS=(-std=c11 -fwrapv -fexceptions -fno-strict-aliasing -ffp-contract=off -pthread
  -Wall -Wextra -Werror
  -Wno-unused-variable -Wno-unused-but-set-variable
  -Wno-unused-parameter -Wno-unused-label -Wno-parentheses-equality)

emit_c() {
  if [ -n "$dawnc" ]; then
    dawn_emitc "$ROOT" "$dawnc" "$@"
  else
    "$compiler_cli" __emitc "$@"
  fi
}

# native <emitted.c> <runtime-dir> <out> [san] [prebuilt-rt-obj] [extra-src]:
# link against the runtime in <runtime-dir>, reusing precompiled dawn_rt.o when available.
native() {
  local src=$1 rt=$2 out=$3 san=${4:-} rt_obj=${5:-} extra=${6:-}
  if [ -z "$rt_obj" ]; then
    if [ "$rt" = "$ROOT/runtime/c" ]; then
      if [ -n "$san" ]; then
        rt_obj="$OUT/dawn_rt_san.o"
      else
        rt_obj="$OUT/dawn_rt_o1.o"
      fi
    else
      rt_obj="$rt/dawn_rt.c"
    fi
  fi
  local extra_args=()
  if [ -n "$extra" ]; then
    extra_args=("$extra")
  fi
  if [ -n "$san" ]; then
    "$CC_BIN" "${CFLAGS[@]}" -I "$rt" -O1 -g -fsanitize=address,undefined -fno-sanitize-recover=undefined \
      -o "$out" "$src" "${extra_args[@]}" "$rt_obj" -lm
  else
    "$CC_BIN" "${CFLAGS[@]}" -I "$rt" -O1 -o "$out" "$src" "${extra_args[@]}" "$rt_obj" -lm
  fi
}

# the sanitizers must exist, or the leg below is green about nothing
printf 'int main(void) { return 0; }\n' > "$OUT/san_probe.c"
if ! "$CC_BIN" -fsanitize=address,undefined -o "$OUT/san_probe" "$OUT/san_probe.c" \
  > "$OUT/san_probe.err" 2>&1 || ! "$OUT/san_probe"; then
  cat "$OUT/san_probe.err" >&2
  echo "FAIL: $CC_BIN cannot build and run with -fsanitize=address,undefined"
  exit 1
fi

# ---- Wave 1: precompile shared runtime objects + emit/build probes & streams
tasks1="$OUT/wave1"
pool_spawn "$tasks1/rt-o1" "$CC_BIN" "${CFLAGS[@]}" -I "$ROOT/runtime/c" -O1 -c \
  -o "$OUT/dawn_rt_o1.o" "$ROOT/runtime/c/dawn_rt.c"
pool_spawn "$tasks1/rt-san" "$CC_BIN" "${CFLAGS[@]}" -I "$ROOT/runtime/c" -O1 -g \
  -fsanitize=address,undefined -fno-sanitize-recover=undefined -c \
  -o "$OUT/dawn_rt_san.o" "$ROOT/runtime/c/dawn_rt.c"

run_probe_jvm_task() {
  "$compiler_cli" run "$HERE/probe.dawn" > "$OUT/probe-jvm.txt"
  if ! diff -u "$HERE/expected.txt" "$OUT/probe-jvm.txt"; then
    echo "FAIL: the JVM run of the probe disagrees with expected.txt"
    exit 1
  fi
  echo "OK   probe on the JVM"
}

run_streams_jvm_build_task() {
  "$compiler_cli" build "$HERE/streams" -o "$OUT/streams.jar" > "$OUT/streams-jvm-build.txt" 2>&1 || {
    cat "$OUT/streams-jvm-build.txt"
    echo "FAIL: the JVM streams program did not build"
    exit 1
  }
}

if [ -z "$dawnc" ]; then
  pool_spawn "$tasks1/probe-jvm" run_probe_jvm_task
  pool_spawn "$tasks1/streams-jvm-build" run_streams_jvm_build_task
fi
pool_spawn "$tasks1/probe-emitc" emit_c "$HERE/probe.dawn" -o "$OUT/probe.c"
pool_spawn "$tasks1/streams-emitc" emit_c "$HERE/streams" -o "$OUT/streams.c"
pool_drain

for t in rt-o1 rt-san probe-emitc streams-emitc; do
  task_replay "$tasks1/$t" "$t" || exit 1
done
if [ -z "$dawnc" ]; then
  task_replay "$tasks1/streams-jvm-build" streams-jvm-build || exit 1
fi

# ---- Wave 2: link & run native/san probes, link native/san streams ----------
tasks2="$OUT/wave2"
run_probe_native_task() {
  native "$OUT/probe.c" "$ROOT/runtime/c" "$OUT/probe-native"
  "$OUT/probe-native" > "$OUT/probe-native.txt"
  if ! diff -u "$HERE/expected.txt" "$OUT/probe-native.txt"; then
    echo "FAIL: the native run of the probe disagrees with expected.txt"
    exit 1
  fi
  echo "OK   probe on native"
}

run_probe_asan_task() {
  native "$OUT/probe.c" "$ROOT/runtime/c" "$OUT/probe-asan" san
  if ! ASAN_OPTIONS=detect_leaks=1 "$OUT/probe-asan" > "$OUT/probe-asan.txt" 2> "$OUT/probe-asan.err"; then
    cat "$OUT/probe-asan.err"
    echo "FAIL: the sanitized native probe reported an error"
    exit 1
  fi
  if ! diff -u "$HERE/expected.txt" "$OUT/probe-asan.txt"; then
    echo "FAIL: the sanitized native probe disagrees with expected.txt"
    exit 1
  fi
  echo "OK   probe on native under ASan, LSan and UBSan"
}

pool_spawn "$tasks2/probe-native" run_probe_native_task
pool_spawn "$tasks2/probe-asan" run_probe_asan_task
pool_spawn "$tasks2/streams-native" native "$OUT/streams.c" "$ROOT/runtime/c" "$OUT/streams-native" "" "" "$HERE/streams/src/tty_ffi.c"
pool_spawn "$tasks2/streams-asan" native "$OUT/streams.c" "$ROOT/runtime/c" "$OUT/streams-asan" san "" "$HERE/streams/src/tty_ffi.c"
pool_drain

echo "== probe: expected.txt on the JVM, on native, on native under sanitizers =="
if [ -z "$dawnc" ]; then
  task_replay "$tasks1/probe-jvm" probe-jvm || exit 1
fi
task_replay "$tasks2/probe-native" probe-native || exit 1
task_replay "$tasks2/probe-asan" probe-asan || exit 1
task_replay "$tasks2/streams-native" streams-native || exit 1
task_replay "$tasks2/streams-asan" streams-asan || exit 1

# ---- Wave 3: streams checks + negative controls in one bounded pool ---------
mutant() {
  local t="$OUT/ctl-$1"
  mkdir -p "$t/runtime"
  cp -R runtime/c "$t/runtime/c"
  cp -R std "$t/std"
  python3 -I "$HERE/mutate.py" "$1" "$t"
  echo "$t"
}

# Compile each mutant runtime's dawn_rt.c once into dawn_rt.o and link both
# streams and probe from that object.
control_native() {
  local name=$1 t
  t=$(mutant "$name")
  "$CC_BIN" "${CFLAGS[@]}" -I "$t/runtime/c" -O1 -c \
    -o "$t/dawn_rt.o" "$t/runtime/c/dawn_rt.c"
  native "$OUT/streams.c" "$t/runtime/c" "$t/streams" "" "$t/dawn_rt.o" "$HERE/streams/src/tty_ffi.c"
  native "$OUT/probe.c" "$t/runtime/c" "$t/probe" "" "$t/dawn_rt.o"
  echo "$t"
}

run_ctl_no_flush() {
  local t
  t=$(control_native no-flush)
  if "${CHECK[@]}" ready -- "$t/streams" > "$OUT/ctl-no-flush.txt" 2>&1; then
    cat "$OUT/ctl-no-flush.txt"
    echo "FAIL: control no-flush: ready stayed green with flush_stdout doing nothing"
    exit 1
  fi
  grep -q "^FAIL ready" "$OUT/ctl-no-flush.txt" || { cat "$OUT/ctl-no-flush.txt"; echo "FAIL: control no-flush did not fail on the ready claim"; exit 1; }
  echo "OK   control: no-flush turns ready red"
}

run_ctl_append_truncates() {
  local t
  t=$(control_native append-truncates)
  "$t/probe" > "$t/probe.txt" 2>/dev/null || true
  if diff -q "$HERE/expected.txt" "$t/probe.txt" > /dev/null; then
    echo "FAIL: control append-truncates: the probe stayed green with append replacing the file"
    exit 1
  fi
  if "${CHECK[@]}" append --mb 16 -- "$t/streams" > "$t/append.txt" 2>&1; then
    cat "$t/append.txt"
    echo "FAIL: control append-truncates: the append drive stayed green"
    exit 1
  fi
  grep -q "^FAIL append" "$t/append.txt" || { cat "$t/append.txt"; echo "FAIL: control append-truncates did not fail on the append claim"; exit 1; }
  echo "OK   control: append-truncates turns the probe and the append drive red"
}

run_ctl_range_off_by_one() {
  local t
  t=$(control_native range-off-by-one)
  "$t/probe" > "$t/probe.txt" 2>/dev/null || true
  if diff -q "$HERE/expected.txt" "$t/probe.txt" > /dev/null; then
    echo "FAIL: control range-off-by-one: the probe stayed green with every range one byte late"
    exit 1
  fi
  if "${CHECK[@]}" range --mb 16 -- "$t/streams" > "$t/range.txt" 2>&1; then
    cat "$t/range.txt"
    echo "FAIL: control range-off-by-one: the range drive stayed green"
    exit 1
  fi
  grep -q "^FAIL range" "$t/range.txt" || { cat "$t/range.txt"; echo "FAIL: control range-off-by-one did not fail on the range claim"; exit 1; }
  echo "OK   control: range-off-by-one turns the probe and the range drive red"
}

run_ctl_close_stdout_noop() {
  local t
  t=$(control_native close-stdout-noop)
  if "${CHECK[@]}" halfclose -- "$t/streams" > "$OUT/ctl-close-stdout-noop.txt" 2>&1; then
    cat "$OUT/ctl-close-stdout-noop.txt"
    echo "FAIL: control close-stdout-noop: halfclose stayed green without shutdown(1, SHUT_WR)"
    exit 1
  fi
  grep -q "^FAIL halfclose" "$OUT/ctl-close-stdout-noop.txt" || { cat "$OUT/ctl-close-stdout-noop.txt"; echo "FAIL: control close-stdout-noop did not fail on halfclose"; exit 1; }
  echo "OK   control: close-stdout-noop turns halfclose red"
}

run_ctl_close_stdout_fifo() {
  local t
  t=$(control_native close-stdout-fifo-raw-close)
  if "${CHECK[@]}" pipeclose -- "$t/streams" > "$OUT/ctl-close-stdout-fifo.txt" 2>&1; then
    cat "$OUT/ctl-close-stdout-fifo.txt"
    echo "FAIL: control close-stdout-fifo-raw-close: pipeclose stayed green with raw close(1)"
    exit 1
  fi
  grep -q "^FAIL pipeclose" "$OUT/ctl-close-stdout-fifo.txt" || { cat "$OUT/ctl-close-stdout-fifo.txt"; echo "FAIL: control close-stdout-fifo-raw-close did not fail on pipeclose"; exit 1; }
  echo "OK   control: close-stdout-fifo-raw-close turns pipeclose red"
}

run_ctl_no_tty_lbf() {
  local t
  t=$(control_native no-tty-lbf)
  if "${CHECK[@]}" ttyline --timeout 1.5 -- "$t/streams" > "$OUT/ctl-no-tty-lbf.txt" 2>&1; then
    cat "$OUT/ctl-no-tty-lbf.txt"
    echo "FAIL: control no-tty-lbf: ttyline stayed green with _IOFBF on PTY"
    exit 1
  fi
  grep -q "^FAIL ttyline" "$OUT/ctl-no-tty-lbf.txt" || { cat "$OUT/ctl-no-tty-lbf.txt"; echo "FAIL: control no-tty-lbf did not fail on ttyline"; exit 1; }
  echo "OK   control: no-tty-lbf turns ttyline red"
}

run_ctl_no_tty_stdin_flush() {
  local t
  t=$(control_native no-tty-stdin-flush)
  if "${CHECK[@]}" ttystdinprompt --timeout 1.5 -- "$t/streams" > "$OUT/ctl-no-tty-stdin-flush.txt" 2>&1; then
    cat "$OUT/ctl-no-tty-stdin-flush.txt"
    echo "FAIL: control no-tty-stdin-flush: ttystdinprompt stayed green without stdin pre-block stdout flush"
    exit 1
  fi
  grep -q "^FAIL ttystdinprompt" "$OUT/ctl-no-tty-stdin-flush.txt" || { cat "$OUT/ctl-no-tty-stdin-flush.txt"; echo "FAIL: control no-tty-stdin-flush did not fail on ttystdinprompt"; exit 1; }
  echo "OK   control: no-tty-stdin-flush turns ttystdinprompt red"
}

run_ctl_no_tty_readline_flush() {
  local t
  t=$(control_native no-tty-readline-flush)
  if "${CHECK[@]}" ttyhalfline --timeout 1.5 -- "$t/streams" > "$OUT/ctl-no-tty-readline-flush.txt" 2>&1; then
    cat "$OUT/ctl-no-tty-readline-flush.txt"
    echo "FAIL: control no-tty-readline-flush: ttyhalfline stayed green without read_line entry stdout flush"
    exit 1
  fi
  grep -q "^FAIL ttyhalfline" "$OUT/ctl-no-tty-readline-flush.txt" || { cat "$OUT/ctl-no-tty-readline-flush.txt"; echo "FAIL: control no-tty-readline-flush did not fail on ttyhalfline"; exit 1; }
  echo "OK   control: no-tty-readline-flush turns ttyhalfline red"
}

run_ctl_pipe_uses_lbf() {
  local t
  t=$(control_native pipe-uses-lbf)
  if "${CHECK[@]}" pipebuf --timeout 2.0 -- "$t/streams" > "$OUT/ctl-pipe-uses-lbf.txt" 2>&1; then
    cat "$OUT/ctl-pipe-uses-lbf.txt"
    echo "FAIL: control pipe-uses-lbf: pipebuf stayed green with _IOLBF on a pipe"
    exit 1
  fi
  grep -q "^FAIL pipebuf" "$OUT/ctl-pipe-uses-lbf.txt" || { cat "$OUT/ctl-pipe-uses-lbf.txt"; echo "FAIL: control pipe-uses-lbf did not fail on pipebuf"; exit 1; }
  echo "OK   control: pipe-uses-lbf turns pipebuf red"
}

run_ctl_std() {
  local m=$1 t
  t=$(mutant "$m")
  if [ -z "$dawnc" ]; then
    "$compiler_cli" run --std "$t/std" "$HERE/probe.dawn" > "$t/probe-jvm.txt" 2>"$t/probe-jvm.err" || true
    if diff -q "$HERE/expected.txt" "$t/probe-jvm.txt" > /dev/null; then
      echo "FAIL: control $m: the JVM probe stayed green"
      exit 1
    fi
  fi
  emit_c --std "$t/std" "$HERE/probe.dawn" -o "$t/probe.c"
  native "$t/probe.c" "$ROOT/runtime/c" "$t/probe-native"
  "$t/probe-native" > "$t/probe-native.txt" 2>/dev/null || true
  if diff -q "$HERE/expected.txt" "$t/probe-native.txt" > /dev/null; then
    echo "FAIL: control $m: the native probe stayed green"
    exit 1
  fi
  if [ -z "$dawnc" ]; then
    echo "OK   control: $m turns the probe red on both backends"
  else
    echo "OK   control: $m turns the probe red on native (--dawnc: JVM leg skipped)"
  fi
}

run_slurp_ctl() {
  "${CHECK[@]}" slurp --mb "$MB" --min-rss-mb 200 -- "$OUT/streams-native"
  if [ -z "$dawnc" ]; then
    "${CHECK[@]}" slurp --mb "$MB" --expect-fail -- "${JVM_PROG[@]}"
    echo "OK   control: slurp holds the body (native peak over 200 MiB, JVM dies under 64 MiB)"
  else
    echo "OK   control: slurp holds the body (native peak over 200 MiB; JVM leg skipped under --dawnc)"
  fi
}

run_asan_check() {
  ASAN_OPTIONS=detect_leaks=1 "${CHECK[@]}" "$@"
}

tasks3="$OUT/wave3"
stream_order=()
ctl_order=()

if [ -z "$dawnc" ]; then
  # The JVM runs under a 64 MiB heap: a body held whole would not fit, so a pass
  # is the claim.
  JVM_PROG=("$JAVA" -XX:-UsePerfData -Xmx64m -jar "$OUT/streams.jar")
  pool_spawn "$tasks3/jvm-append" "${CHECK[@]}" append --mb "$MB" -- "${JVM_PROG[@]}"
  pool_spawn "$tasks3/jvm-range" "${CHECK[@]}" range --mb "$MB" -- "${JVM_PROG[@]}"
  pool_spawn "$tasks3/jvm-ready" "${CHECK[@]}" ready -- "${JVM_PROG[@]}"
  pool_spawn "$tasks3/jvm-close" "${CHECK[@]}" jvmclose -- "${JVM_PROG[@]}"
  stream_order+=(jvm-ready jvm-close jvm-append jvm-range)
fi

pool_spawn "$tasks3/ctl-std-append" run_ctl_std std-append-truncates
pool_spawn "$tasks3/ctl-std-range" run_ctl_std std-range-off-by-one
pool_spawn "$tasks3/ctl-no-flush" run_ctl_no_flush
pool_spawn "$tasks3/ctl-append-truncates" run_ctl_append_truncates
pool_spawn "$tasks3/ctl-range-off-by-one" run_ctl_range_off_by_one
pool_spawn "$tasks3/ctl-close-noop" run_ctl_close_stdout_noop
pool_spawn "$tasks3/ctl-close-fifo" run_ctl_close_stdout_fifo
pool_spawn "$tasks3/ctl-no-tty-lbf" run_ctl_no_tty_lbf
pool_spawn "$tasks3/ctl-no-tty-stdin-flush" run_ctl_no_tty_stdin_flush
pool_spawn "$tasks3/ctl-no-tty-readline-flush" run_ctl_no_tty_readline_flush
pool_spawn "$tasks3/ctl-pipe-uses-lbf" run_ctl_pipe_uses_lbf
pool_spawn "$tasks3/ctl-slurp" run_slurp_ctl
ctl_order+=(ctl-slurp ctl-no-flush ctl-append-truncates ctl-range-off-by-one ctl-close-noop ctl-close-fifo ctl-no-tty-lbf ctl-no-tty-stdin-flush ctl-no-tty-readline-flush ctl-pipe-uses-lbf ctl-std-append ctl-std-range)

pool_spawn "$tasks3/nat-append" "${CHECK[@]}" append --mb "$MB" --max-rss-mb 32 -- "$OUT/streams-native"
pool_spawn "$tasks3/nat-range" "${CHECK[@]}" range --mb "$MB" --max-rss-mb 32 -- "$OUT/streams-native"
pool_spawn "$tasks3/nat-ready" "${CHECK[@]}" ready -- "$OUT/streams-native"
pool_spawn "$tasks3/nat-halfclose" "${CHECK[@]}" halfclose -- "$OUT/streams-native"
pool_spawn "$tasks3/nat-pipeclose" "${CHECK[@]}" pipeclose -- "$OUT/streams-native"
pool_spawn "$tasks3/nat-ttyprompt" "${CHECK[@]}" ttyprompt -- "$OUT/streams-native"
pool_spawn "$tasks3/nat-ttyhalfline" "${CHECK[@]}" ttyhalfline -- "$OUT/streams-native"
pool_spawn "$tasks3/nat-ttystdinprompt" "${CHECK[@]}" ttystdinprompt -- "$OUT/streams-native"
pool_spawn "$tasks3/nat-ttyline" "${CHECK[@]}" ttyline -- "$OUT/streams-native"
pool_spawn "$tasks3/nat-ttyffi" "${CHECK[@]}" ttyffi -- "$OUT/streams-native"
pool_spawn "$tasks3/nat-pipebuf" "${CHECK[@]}" pipebuf -- "$OUT/streams-native"
stream_order+=(nat-ready nat-halfclose nat-pipeclose nat-ttyprompt nat-ttyhalfline nat-ttystdinprompt nat-ttyline nat-ttyffi nat-pipebuf nat-append nat-range)

# under the sanitizers the quarantine inflates the resident set, so only the bytes are held
pool_spawn "$tasks3/asan-append" run_asan_check append --mb 32 -- "$OUT/streams-asan"
pool_spawn "$tasks3/asan-range" run_asan_check range --mb 32 -- "$OUT/streams-asan"
pool_spawn "$tasks3/asan-ready" run_asan_check ready -- "$OUT/streams-asan"
pool_spawn "$tasks3/asan-halfclose" run_asan_check halfclose -- "$OUT/streams-asan"
pool_spawn "$tasks3/asan-pipeclose" run_asan_check pipeclose -- "$OUT/streams-asan"
pool_spawn "$tasks3/asan-ttyprompt" run_asan_check ttyprompt -- "$OUT/streams-asan"
pool_spawn "$tasks3/asan-ttyhalfline" run_asan_check ttyhalfline -- "$OUT/streams-asan"
pool_spawn "$tasks3/asan-ttystdinprompt" run_asan_check ttystdinprompt -- "$OUT/streams-asan"
pool_spawn "$tasks3/asan-ttyline" run_asan_check ttyline -- "$OUT/streams-asan"
pool_spawn "$tasks3/asan-ttyffi" run_asan_check ttyffi -- "$OUT/streams-asan"
pool_spawn "$tasks3/asan-pipebuf" run_asan_check pipebuf -- "$OUT/streams-asan"
stream_order+=(asan-ready asan-halfclose asan-pipeclose asan-ttyprompt asan-ttyhalfline asan-ttystdinprompt asan-ttyline asan-ttyffi asan-pipebuf asan-append asan-range)

pool_drain

echo "== streams: ${MB} MiB bodies, in 64 KiB blocks =="
for t in "${stream_order[@]}"; do
  task_replay "$tasks3/$t" "$t" || exit 1
done

echo "== negative controls =="
for t in "${ctl_order[@]}"; do
  task_replay "$tasks3/$t" "$t" || exit 1
done

if [ -n "$dawnc" ]; then
  echo "io primitives contract: OK (--dawnc: native, ASan/LSan/UBSan, 12 native controls; JVM legs skipped under --dawnc)"
else
  echo "io primitives contract: OK"
fi
