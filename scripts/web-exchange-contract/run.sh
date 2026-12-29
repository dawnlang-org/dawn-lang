#!/usr/bin/env bash
# The wire contract of the web package's two servers, built and run, with its
# negative controls, source position/ownership oracle and bounded file round trip.
#
# packages/web has two servers: web_jvm/server on jdk.httpserver, and
# web/exchange, the single-exchange adapter the native backend builds. They
# parse HTTP differently (the JDK parses before any Dawn runs; the adapter is
# Dawn all the way down) and are meant to answer every request the same. That is
# a property of two programs, and two programs drift: a fix to one that nobody
# makes in the other, a chunked-body rule one of them reads differently. This
# builds both sides of one application (contract_app), sends the same raw
# requests to both, and compares the responses byte for byte after the
# differences that belong to the JDK are named and removed (contract.py has
# the list and the reason for each).
#
# Then the controls. A contract that has only ever been green has not shown it
# can see, so this breaks the adapter four ways, on a copy, and requires the
# comparison to go red on the fixture that exists for that rule:
#
#   chunked decoding gone      the chunked request fixtures
#   HEAD writes its body       head-hello
#   dot-segment check gone     dot-segment-plain
#   guard never consulted      guard-refuses
#
# A mutation that does not apply (the line it rewrites has moved) fails the
# script rather than silently testing nothing, and mutation-anchor-preflight
# proves each anchor in mutate.py exactly-once before any build.
#
#   scripts/web-exchange-contract/run.sh <path to dawnc>
#   scripts/web-exchange-contract/run.sh --skip-jvm --dawnc <path to dawnc>
#   WEB_SPILL_MB=32 scripts/web-exchange-contract/run.sh <path to dawnc>   # smaller upload
set -euo pipefail

# JAR build or JVM artifact oracle; keep this consumer independent of the default chain.
export DAWN_SEED_CHAIN=jar
contract_started=$SECONDS
caller_pwd=$(pwd)
cd "$(dirname "$0")/../.."
ROOT=$(pwd)
HERE=scripts/web-exchange-contract
# shellcheck source=scripts/native_driver_contract.sh
source "$ROOT/scripts/native_driver_contract.sh"

SKIP_JVM=0
DAWNC=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --skip-jvm)
      SKIP_JVM=1
      shift
      ;;
    --dawnc)
      [ "$#" -ge 2 ] && [ -n "$2" ] || { echo "usage: run.sh [--skip-jvm] [--dawnc <dawnc> | <dawnc>]" >&2; exit 2; }
      DAWNC="$2"
      shift 2
      ;;
    --dawnc=*)
      DAWNC="${1#--dawnc=}"
      [ -n "$DAWNC" ] || { echo "usage: run.sh [--skip-jvm] [--dawnc <dawnc> | <dawnc>]" >&2; exit 2; }
      shift
      ;;
    -*)
      echo "usage: run.sh [--skip-jvm] [--dawnc <dawnc> | <dawnc>]" >&2
      exit 2
      ;;
    *)
      if [ -n "$DAWNC" ]; then
        echo "usage: run.sh [--skip-jvm] [--dawnc <dawnc> | <dawnc>]" >&2
        exit 2
      fi
      DAWNC="$1"
      shift
      ;;
  esac
done

if [ -z "$DAWNC" ] && [ -n "${DAWNC_BIN:-}" ]; then
  DAWNC="$DAWNC_BIN"
fi
if [ -z "$DAWNC" ]; then
  echo "usage: run.sh [--skip-jvm] [--dawnc <dawnc> | <dawnc>]" >&2
  exit 2
fi
case "$DAWNC" in
  /*) ;;
  *)
    if [ -e "$caller_pwd/$DAWNC" ]; then
      DAWNC="$caller_pwd/$DAWNC"
    else
      DAWNC="$ROOT/$DAWNC"
    fi
    ;;
esac

if [ "$SKIP_JVM" = 1 ]; then
  DAWNC="$(dawn_resolve_native_driver "$ROOT" "$DAWNC")"
  unset DAWN_SEED_CHAIN DAWN_SEED
fi

OUT=$(mktemp -d "${TMPDIR:-/tmp}/web-exchange-contract.XXXXXX")
trap 'rm -rf "${OUT:?}"' EXIT

JAVA=""
if [ "$SKIP_JVM" = 0 ]; then
  JAVA=$(DAWN_LAUNCHER_PRINT_JAVA=1 ./bin/dawn)
fi

detect_cpus() {
  local n=4
  if command -v python3 >/dev/null 2>&1; then
    n="$(python3 -c 'import os; print(len(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else (os.cpu_count() or 1))' 2>/dev/null || echo 4)"
  elif command -v nproc >/dev/null 2>&1; then
    n="$(nproc 2>/dev/null || echo 4)"
  fi
  [ "$n" -ge 1 ] || n=1
  printf '%s\n' "$n"
}

detect_jobs() {
  local raw="${WEB_EXCHANGE_JOBS:-}"
  if [ -n "$raw" ]; then
    case "$raw" in
      ''|*[!0-9]*) echo "error: WEB_EXCHANGE_JOBS must be a positive integer: $raw" >&2; exit 2 ;;
    esac
    [ "$raw" -ge 1 ] || { echo "error: WEB_EXCHANGE_JOBS must be >= 1: $raw" >&2; exit 2; }
    printf '%s\n' "$raw"
    return
  fi
  local n="$1"
  [ "$n" -gt 8 ] && n=8
  [ "$n" -lt 1 ] && n=1
  printf '%s\n' "$n"
}

CPUS="$(detect_cpus)"
JOBS="$(detect_jobs "$CPUS")"
CTL_CC_JOBS=$(( CPUS / JOBS ))
[ "$CTL_CC_JOBS" -ge 1 ] || CTL_CC_JOBS=1
CC_CACHE="$OUT/cc-cache"
mkdir -p "$CC_CACHE"

BATCH_SEQ=0
BATCH_DIR=""
BATCH_PIDS=()
BATCH_RUNNING=0
BATCH_MAX_SLOT=0

batch_init() {
  BATCH_SEQ=$((BATCH_SEQ + 1))
  BATCH_DIR="$OUT/batch-$BATCH_SEQ"
  mkdir -p "$BATCH_DIR"
  BATCH_PIDS=()
  BATCH_RUNNING=0
  BATCH_MAX_SLOT=0
}

batch_spawn_at() { # slot_idx fn args...
  local idx=$1
  shift
  if [ "$idx" -gt "$BATCH_MAX_SLOT" ]; then
    BATCH_MAX_SLOT=$idx
  fi
  local slot="$BATCH_DIR/s-$idx"
  mkdir -p "$slot"
  if [ "$JOBS" -le 1 ]; then
    (
      SLOT="$slot"
      rc=0
      "$@" > "$slot/stdout" 2>&1 || rc=$?
      printf '%s\n' "$rc" > "$slot/rc"
    )
    return 0
  fi
  while [ "$BATCH_RUNNING" -ge "$JOBS" ]; do
    wait -n || true
    BATCH_RUNNING=$((BATCH_RUNNING - 1))
  done
  (
    SLOT="$slot"
    rc=0
    "$@" > "$slot/stdout" 2>&1 || rc=$?
    printf '%s\n' "$rc" > "$slot/rc"
  ) &
  BATCH_PIDS+=("$!")
  BATCH_RUNNING=$((BATCH_RUNNING + 1))
}

batch_emit_at() { # slot_idx text
  local idx=$1
  local text=$2
  if [ "$idx" -gt "$BATCH_MAX_SLOT" ]; then
    BATCH_MAX_SLOT=$idx
  fi
  local slot="$BATCH_DIR/s-$idx"
  mkdir -p "$slot"
  printf '%s\n' "$text" > "$slot/stdout"
  printf '0\n' > "$slot/rc"
}

batch_wait() {
  local pid i slot rc failed=0
  for pid in "${BATCH_PIDS[@]+"${BATCH_PIDS[@]}"}"; do
    wait "$pid" || true
  done
  BATCH_PIDS=()
  BATCH_RUNNING=0
  for ((i = 1; i <= BATCH_MAX_SLOT; i++)); do
    slot="$BATCH_DIR/s-$i"
    if [ -s "$slot/stdout" ]; then
      cat "$slot/stdout"
    fi
    if [ -f "$slot/rc" ]; then
      rc=$(cat "$slot/rc")
      if [ "$rc" != 0 ]; then
        failed=1
      fi
    elif [ -d "$slot" ]; then
      echo "FAIL: batch slot $i exited without recording status"
      failed=1
    fi
  done
  [ "$failed" = 0 ] || exit 1
}

build_jvm_side() {
  ./bin/dawn build "$HERE/jvm" -o "$OUT/jvm.jar" > "$OUT/jvm-build.txt" 2>&1 || { cat "$OUT/jvm-build.txt"; echo "FAIL: JVM side did not build"; exit 1; }
}

build_native_side() {
  DAWN_CC_CACHE_DIR="$CC_CACHE" "$DAWNC" build "$HERE/native" -o "$OUT/native" > "$OUT/native-build.txt" 2>&1 || { cat "$OUT/native-build.txt"; echo "FAIL: native side did not build"; exit 1; }
}

if [ "$SKIP_JVM" = 1 ]; then
  echo "== build native side of the contract application (--skip-jvm) =="
  build_native_side
else
  echo "== build both sides of the contract application =="
  batch_init
  batch_spawn_at 1 build_jvm_side
  batch_spawn_at 2 build_native_side
  batch_wait
fi

# Phase 1 built build/dawn-selfhost.jar; invoke it directly for parallel JVM
# negative controls so concurrent slots avoid Python launcher startup overhead.
run_jvm_build() {
  if [ -f "$ROOT/build/dawn-selfhost.jar" ]; then
    DAWN_STD="$ROOT/std" "$JAVA" -XX:-UsePerfData -Xss512m -Xmx2g \
      -XX:+UseSerialGC -XX:TieredStopAtLevel=1 \
      -jar "$ROOT/build/dawn-selfhost.jar" build "$@"
  else
    ./bin/dawn build "$@"
  fi
}

run_spill() {
  mkdir -p "$SLOT/tmp"
  TMPDIR="$SLOT/tmp" python3 -I "$HERE/spill_memory.py" "$OUT/native" "$@"
}

if [ "$SKIP_JVM" = 1 ]; then
  echo "== the contract: native HTTP/1.1 wire oracle (--skip-jvm) =="
else
  echo "== the contract: one set of raw requests, both servers =="
fi
# These drivers share the fixture application but have independent oracles:
# offsets and close events, then bounded memory and a bidirectional digest.
#
# The memory of an upload. A "stream-body" route's body is appended to a temp
# file in 64 KiB pieces, so the resident set of the process is a few pieces and
# not the body (the adapter used to read it whole and write the file once). 256
# MiB goes through counted and chunked; the peak has to stay under 32 MiB (the
# runtime alone is about 20). The control sends the same body to a route that
# holds it in memory, and its peak has to be over 200 MiB, which is what shows
# the bound above can be exceeded.
SPILL_MB=${WEB_SPILL_MB:-256}
batch_init
if [ "$SKIP_JVM" = 1 ]; then
  batch_spawn_at 4 python3 -I "$HERE/transfer_memory.py" --skip-jvm --native "$OUT/native" --mb "$SPILL_MB"
  batch_spawn_at 1 python3 -I "$HERE/contract.py" --skip-jvm --native "$OUT/native"
  batch_spawn_at 2 python3 "$HERE/positions.py" --skip-jvm --native "$OUT/native"
else
  batch_spawn_at 4 python3 -I "$HERE/transfer_memory.py" --java "$JAVA" --jvm "$OUT/jvm.jar" --native "$OUT/native" --mb "$SPILL_MB"
  batch_spawn_at 1 python3 -I "$HERE/contract.py" --java "$JAVA" --jvm "$OUT/jvm.jar" --native "$OUT/native"
  batch_spawn_at 2 python3 "$HERE/positions.py" --java "$JAVA" --jvm "$OUT/jvm.jar" --native "$OUT/native"
fi
batch_spawn_at 6 run_spill --mb "$SPILL_MB" --route /spill-size --max-rss-mb 32
batch_spawn_at 7 run_spill --mb "$SPILL_MB" --route /spill-size --chunked --max-rss-mb 32
batch_spawn_at 8 run_spill --mb "$SPILL_MB" --route /hold-size --min-rss-mb 200
batch_spawn_at 3 python3 -I "$HERE/finish_stdio.py" "$OUT/native"
batch_emit_at 5 "== a ${SPILL_MB} MiB upload through a stream-body route stays small =="
batch_wait
echo "OK   control: the same body held in memory exceeds the bound"

# A copy of the tree the native side builds from, with one rule of the adapter
# broken by mutate.py (whose anchors the preflight proves exactly-once before any
# build). $1 is the mutation, $2 the fixtures that must go red.
control() {
  local mutation=$1 expect=$2
  local t="$OUT/ctl-$mutation"
  mkdir -p "$t/packages" "$t/scripts/web-exchange-contract"
  cp -R packages/web packages/json "$t/packages/"
  cp -R "$HERE/app" "$HERE/native" "$t/scripts/web-exchange-contract/"
  python3 -I "$HERE/mutate.py" "$mutation" "$t"
  DAWN_CC_CACHE_DIR="$CC_CACHE" DAWN_CC_JOBS="$CTL_CC_JOBS" \
    "$DAWNC" build "$t/scripts/web-exchange-contract/native" -o "$t/native" > "$t/build.txt" 2>&1 || { cat "$t/build.txt"; echo "FAIL: control $mutation did not build"; exit 1; }
  local -a check_cmd=(python3 -I "$HERE/contract.py")
  if [ "$SKIP_JVM" = 1 ]; then
    check_cmd+=(--skip-jvm --native "$t/native" --only "$expect")
  else
    check_cmd+=(--java "$JAVA" --jvm "$OUT/jvm.jar" --native "$t/native" --only "$expect")
  fi
  if "${check_cmd[@]}" > "$t/run.txt" 2>&1; then
    cat "$t/run.txt"
    echo "FAIL: control $mutation: the contract stayed green with the adapter broken"
    exit 1
  fi
  local name
  for name in ${expect//,/ }; do
    grep -q "^FAIL $name:" "$t/run.txt" || { cat "$t/run.txt"; echo "FAIL: control $mutation: fixture $name did not go red"; exit 1; }
  done
  echo "OK   control: $mutation turns the contract red ($expect)"
}

# Position faults are built in each backend. In particular an InputStream
# alone cannot reveal the JVM pump supplying the wrong offset.
position_control() {
  local side=$1 mutation=$2 fixture=$3
  local t="$OUT/ctl-$side-$mutation"
  mkdir -p "$t/packages" "$t/scripts/web-exchange-contract"
  if [ "$SKIP_JVM" = 1 ]; then
    cp -R packages/web packages/json "$t/packages/"
    cp -R "$HERE/app" "$HERE/native" "$t/scripts/web-exchange-contract/"
  else
    cp -R packages/web packages/web-jvm packages/json "$t/packages/"
    cp -R "$HERE/app" "$HERE/native" "$HERE/jvm" "$t/scripts/web-exchange-contract/"
  fi
  python3 -I "$HERE/mutate.py" "$side-$mutation" "$t"
  local jar="$OUT/jvm.jar" binary="$OUT/native"
  if [ "$side" = jvm ]; then
    jar="$t/jvm.jar"
    run_jvm_build "$t/scripts/web-exchange-contract/jvm" -o "$jar" > "$t/build.txt" 2>&1 || { cat "$t/build.txt"; exit 1; }
  else
    binary="$t/native"
    DAWN_CC_CACHE_DIR="$CC_CACHE" DAWN_CC_JOBS="$CTL_CC_JOBS" \
      "$DAWNC" build "$t/scripts/web-exchange-contract/native" -o "$binary" > "$t/build.txt" 2>&1 || { cat "$t/build.txt"; exit 1; }
  fi
  local -a pos_cmd=(python3 "$HERE/positions.py")
  if [ "$SKIP_JVM" = 1 ]; then
    pos_cmd+=(--skip-jvm --native "$binary" --only "$fixture")
  else
    pos_cmd+=(--java "$JAVA" --jvm "$jar" --native "$binary" --only "$fixture")
  fi
  if "${pos_cmd[@]}" > "$t/run.txt" 2>&1; then
    cat "$t/run.txt"
    echo "FAIL: $side-$mutation survived"
    exit 1
  fi
  grep -q "^FAIL $fixture: $side " "$t/run.txt" || { cat "$t/run.txt"; echo "FAIL: missing dedicated failure"; exit 1; }
  echo "OK   control: $side-$mutation turns $fixture red"
}

finish_control() {
  local mutation=$1 case_name=$2
  local t="$OUT/ctl-$mutation"
  mkdir -p "$t/packages" "$t/scripts/web-exchange-contract"
  cp -R packages/web packages/json "$t/packages/"
  cp -R "$HERE/app" "$HERE/native" "$t/scripts/web-exchange-contract/"
  python3 -I "$HERE/mutate.py" "$mutation" "$t"
  DAWN_CC_CACHE_DIR="$CC_CACHE" DAWN_CC_JOBS="$CTL_CC_JOBS" \
    "$DAWNC" build "$t/scripts/web-exchange-contract/native" -o "$t/native" > "$t/build.txt" 2>&1 || { cat "$t/build.txt"; echo "FAIL: control $mutation did not build"; exit 1; }
  if python3 -I "$HERE/finish_stdio.py" "$t/native" --only "$case_name" > "$t/run.txt" 2>&1; then
    cat "$t/run.txt"
    echo "FAIL: control $mutation: finish_stdio stayed green without half-close"
    exit 1
  fi
  grep -q "^FAIL $case_name:" "$t/run.txt" || { cat "$t/run.txt"; echo "FAIL: control $mutation: missing dedicated failure"; exit 1; }
  echo "OK   control: $mutation turns $case_name red"
}

echo "== negative controls =="
batch_init
batch_spawn_at 1 control no-chunked-decoding "chunked-two-chunks,chunked-binary,chunked-over-ceiling"
batch_spawn_at 2 control head-writes-its-body "head-hello,head-stream-sized"
batch_spawn_at 3 control no-dot-segment-check "dot-segment-plain,dot-segment-encoded"
batch_spawn_at 4 control guard-not-consulted "guard-refuses,guard-refuses-without-reading"
batch_spawn_at 5 position_control native offset-stuck offset-advances
batch_spawn_at 6 position_control native offset-plus-one offset-starts-at-zero
batch_spawn_at 7 position_control native no-source-close close-success
batch_spawn_at 8 position_control native head-reads-source head-never-reads
batch_spawn_at 13 finish_control no-finish-halfclose halfclose-drain
if [ "$SKIP_JVM" = 0 ]; then
  batch_spawn_at 9 position_control jvm offset-stuck offset-advances
  batch_spawn_at 10 position_control jvm offset-plus-one offset-starts-at-zero
  batch_spawn_at 11 position_control jvm no-source-close close-success
  batch_spawn_at 12 position_control jvm head-reads-source head-never-reads
fi
batch_wait
if [ "$SKIP_JVM" = 1 ]; then
  echo "web exchange contract (--skip-jvm): OK (wall $((SECONDS - contract_started))s)"
else
  echo "web exchange contract: OK (wall $((SECONDS - contract_started))s)"
fi
