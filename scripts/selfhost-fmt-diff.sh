#!/usr/bin/env bash
# Differential for the formatter against the previous release (the N-1 oracle
# since kotlin-final): HEAD `dawn fmt` must agree byte for byte — over the
# already-formatted corpus (the fixed point) and over mangled copies (leading
# indentation stripped, intra-line space runs squeezed), which exercise real
# reflow work. An intentional formatter change lands with an `Emit-Change:`
# line in its commit message.
#
# `DAWN_SELF` names the toolchain under test; it defaulted to ./bin/dawn with
# no way to say otherwise, so this gate only ever saw the JVM backend. The
# native driver grew `fmt` in K-B2 and scripts/native-cli-diff.sh runs this
# same script with DAWN_SELF pointed at the native binary — which is what
# makes the oracle cover both backends rather than one.
#
# The differential domain is the live path intersection of HEAD and N-1. A
# file introduced with new syntax has no N-1 formatting answer, and a deleted
# file has no HEAD bytes; both path differences are counted and reported rather
# than copied, silently skipped, or replaced with an empty shell. Existing
# paths modified to use new syntax remain in the intersection and still turn
# the gate red.
set -euo pipefail

# JVM CLI regression oracle; keep this consumer independent of the default chain.
export DAWN_SEED_CHAIN=jar
cd "$(dirname "$0")/.."
ROOT=$(pwd)
# shellcheck source=scripts/native_driver_contract.sh
source "$ROOT/scripts/native_driver_contract.sh"

NATIVE_SEED_MODE="${DAWN_DIFF_NATIVE:-0}"
NATIVE_SEED_BIN="${DAWN_NATIVE_SEED_BIN:-}"
HEAD_DAWNC="${DAWNC_BIN:-}"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --native-seed)
      NATIVE_SEED_MODE=1
      if [ "$#" -ge 2 ] && [ -n "$2" ] && [ "${2#-}" = "$2" ]; then
        NATIVE_SEED_BIN="$2"
        shift 2
      else
        shift
      fi
      ;;
    --native-seed=*)
      NATIVE_SEED_MODE=1
      NATIVE_SEED_BIN="${1#--native-seed=}"
      [ -n "$NATIVE_SEED_BIN" ] || { echo "usage: selfhost-fmt-diff.sh [--native-seed [<seed-dawnc>]] [--dawnc <head-dawnc>]" >&2; exit 2; }
      shift
      ;;
    --dawnc)
      [ "$#" -ge 2 ] && [ -n "$2" ] || { echo "usage: selfhost-fmt-diff.sh [--native-seed [<seed-dawnc>]] [--dawnc <head-dawnc>]" >&2; exit 2; }
      HEAD_DAWNC="$2"
      shift 2
      ;;
    --dawnc=*)
      HEAD_DAWNC="${1#--dawnc=}"
      [ -n "$HEAD_DAWNC" ] || { echo "usage: selfhost-fmt-diff.sh [--native-seed [<seed-dawnc>]] [--dawnc <head-dawnc>]" >&2; exit 2; }
      shift
      ;;
    *)
      echo "usage: selfhost-fmt-diff.sh [--native-seed [<seed-dawnc>]] [--dawnc <head-dawnc>]" >&2
      exit 2
      ;;
  esac
done

if [ "$NATIVE_SEED_MODE" = "1" ]; then
  unset DAWN_SEED_CHAIN DAWN_SEED
  if [ -n "$HEAD_DAWNC" ]; then
    HEAD_DAWNC="$(dawn_resolve_native_driver "$ROOT" "$HEAD_DAWNC")"
  elif [ -n "${DAWN_SELF:-}" ]; then
    HEAD_DAWNC="$(dawn_resolve_native_driver "$ROOT" "$DAWN_SELF")"
  else
    HEAD_DAWNC="$(dawn_ensure_native_driver "$ROOT")"
  fi
else
  . scripts/seedjar.sh
  # EMITCHANGE_MODE=range turns "the seed" into the change's base toolchain
  # (scripts/emitrange.sh); the rest of the script is unchanged.
  . scripts/emitrange.sh
  range_enter
fi

detect_jobs() {
  local raw="${DAWN_DIFF_JOBS:-}"
  if [ -n "$raw" ]; then
    case "$raw" in
      ''|*[!0-9]*) echo "error: DAWN_DIFF_JOBS must be a positive integer: $raw" >&2; exit 2 ;;
    esac
    [ "$raw" -ge 1 ] || { echo "error: DAWN_DIFF_JOBS must be >= 1: $raw" >&2; exit 2; }
    printf '%s\n' "$raw"
    return
  fi
  local n=4
  if command -v python3 >/dev/null 2>&1; then
    n="$(python3 -c 'import os; print(len(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else (os.cpu_count() or 1))' 2>/dev/null || echo 4)"
  elif command -v nproc >/dev/null 2>&1; then
    n="$(nproc 2>/dev/null || echo 4)"
  fi
  [ "$n" -gt 8 ] && n=8
  [ "$n" -lt 1 ] && n=1
  printf '%s\n' "$n"
}

JOBS="$(detect_jobs)"

OUT=${TMPDIR:-/tmp}/selfhost-fmt-diff.$$
mkdir -p "$OUT/k" "$OUT/d"
trap 'rm -rf "$OUT"' EXIT

if [ "$NATIVE_SEED_MODE" = "1" ]; then
  seed_args=(resolve --repo "$ROOT" --out-tree "$OUT/seed-tree")
  if [ -n "$NATIVE_SEED_BIN" ]; then
    seed_args+=(--seed "$NATIVE_SEED_BIN")
  fi
  SEED_INFO="$(python3 -B "$ROOT/scripts/native_seed_diff.py" "${seed_args[@]}")"
  SEED_NATIVE="$(printf '%s\n' "$SEED_INFO" | sed -n 's/^seed_bin=//p')"
  TAG="$(printf '%s\n' "$SEED_INFO" | sed -n 's/^seed_tag=//p')"
  DAWN="$SEED_NATIVE"
  SELF="$HEAD_DAWNC"
  SELF_RUN=("$HEAD_DAWNC")
else
  TAG=${RANGE_TAG:-$(tr -d ' \n' < scripts/seed-release.txt)}
  SEEDJAR="$(seed_jar)"
  SEEDJAVA="$(seed_java)"
  printf '#!/bin/sh\nexec "%s" -XX:-UsePerfData -Xss512m -Xmx2g -XX:+UseSerialGC -jar "%s" "$@"\n' "$SEEDJAVA" "$SEEDJAR" > "$OUT/seed-cli"
  chmod +x "$OUT/seed-cli"
  DAWN=${DAWN_BIN:-"$OUT/seed-cli"}
  SELF=${DAWN_SELF:-./bin/dawn}
  ./bin/dawn --version > /dev/null
  SELF_RUN=("$SELF")
  if [ -z "${DAWN_SELF:-}" ]; then
    HEAD_JAVA="$(DAWN_LAUNCHER_PRINT_JAVA=1 ./bin/dawn)"
    HEAD_JAR="$ROOT/build/dawn-selfhost.jar"
    printf '#!/bin/sh\nDAWN_STD="${DAWN_STD:-%s}" exec "%s" -XX:-UsePerfData -Xss512m -Xmx2g -XX:+UseSerialGC -jar "%s" "$@"\n' \
      "$ROOT/std" "$HEAD_JAVA" "$HEAD_JAR" > "$OUT/head-cli"
    chmod +x "$OUT/head-cli"
    SELF_RUN=("$OUT/head-cli")
  fi
fi

CURRENT="$OUT/current-files"
PREVIOUS="$OUT/previous-files"
SHARED="$OUT/shared-files"
: > "$CURRENT"
while IFS= read -r -d '' f; do
  if [ -f "$f" ]; then
    printf '%s\n' "$f" >> "$CURRENT"
  elif ! git ls-files --deleted --error-unmatch -- "$f" > /dev/null 2>&1; then
    echo "ERROR: tracked Dawn corpus entry is unreadable: $f" >&2
    exit 1
  fi
done < <(git ls-files -z '*.dawn')
git ls-tree -r --name-only "$TAG" | sed -n '/\.dawn$/p' > "$PREVIOUS"
comm -12 "$CURRENT" "$PREVIOUS" > "$SHARED"
current_only=$(comm -23 "$CURRENT" "$PREVIOUS" | wc -l | tr -d ' ')
previous_only=$(comm -13 "$CURRENT" "$PREVIOUS" | wc -l | tr -d ' ')

SHARDS=1
if [ "$JOBS" -ge 4 ]; then
  SHARDS=$((JOBS / 2))
  [ "$SHARDS" -gt 4 ] && SHARDS=4
  for ((s = 0; s < SHARDS; s++)); do
    mkdir -p "$OUT/k/s$s" "$OUT/d/s$s"
  done
fi

# Copy and mangle every shared file in one Python pass instead of spawning
# 4 subprocesses (cp/sed/cp/cp) per file across ~1,350 corpus entries.
i="$(python3 - "$SHARED" "$OUT/k" "$OUT/d" "$SHARDS" <<'PY'
import pathlib, re, sys

shared_path = pathlib.Path(sys.argv[1])
k_root = pathlib.Path(sys.argv[2])
d_root = pathlib.Path(sys.argv[3])
shards = int(sys.argv[4])
lead_ws = re.compile(rb'^[ \t\v\f\r]+', re.M)
space_run = re.compile(rb'   +')

count = 0
for line in shared_path.read_text(encoding='utf-8').splitlines():
    if not line:
        continue
    count += 1
    raw = pathlib.Path(line).read_bytes()
    mangled = space_run.sub(b' ', lead_ws.sub(b'', raw))
    if shards > 1:
        sub = f's{count % shards}'
        k_dir = k_root / sub
        d_dir = d_root / sub
    else:
        k_dir = k_root
        d_dir = d_root
    (k_dir / f'{count}.dawn').write_bytes(raw)
    (k_dir / f'm{count}.dawn').write_bytes(mangled)
    (d_dir / f'{count}.dawn').write_bytes(raw)
    (d_dir / f'm{count}.dawn').write_bytes(mangled)
print(count)
PY
)"

# Both sides may legitimately refuse: scripts/grammar-corpus/reject/ is corpus
# that must not lex, and the differential domain is a path intersection, so a
# reject file enters it one release after it lands. Until v0.63.0 none ever
# had, and the assumption that `fmt` exits 0 went unnoticed -- under `set -e`
# the first refusal killed this script at the invocation below, before a single
# byte was compared. The gate was green because it had never met its own
# corpus, which is the one reason a green says nothing.
#
# Refusal is behavior, so it is part of what the two toolchains must agree on:
# same exit status, same diagnostics (modulo the tree each ran over), and the
# refused files left unchanged so the byte comparison below still means what it
# says.
k_status=0
d_status=0
if [ "$SHARDS" -gt 1 ]; then
  k_pids=()
  d_pids=()
  for ((s = 0; s < SHARDS; s++)); do
    (
      rc=0
      "$DAWN" fmt "$OUT/k/s$s" > "$OUT/k-s$s.log" 2>&1 || rc=$?
      printf '%s\n' "$rc" > "$OUT/k-s$s.status"
    ) &
    k_pids+=("$!")
    (
      rc=0
      "${SELF_RUN[@]}" fmt "$OUT/d/s$s" > "$OUT/d-s$s.log" 2>&1 || rc=$?
      printf '%s\n' "$rc" > "$OUT/d-s$s.status"
    ) &
    d_pids+=("$!")
  done
  for pid in "${k_pids[@]}" "${d_pids[@]}"; do
    wait "$pid" || true
  done
  : > "$OUT/k.log"
  : > "$OUT/d.log"
  for ((s = 0; s < SHARDS; s++)); do
    cat "$OUT/k-s$s.log" >> "$OUT/k.log"
    cat "$OUT/d-s$s.log" >> "$OUT/d.log"
    ks="$(cat "$OUT/k-s$s.status")"
    ds="$(cat "$OUT/d-s$s.status")"
    if [ "$ks" -ne "$ds" ]; then
      echo "FAIL: $TAG exited $ks but $SELF exited $ds over shard s$s of the same corpus" >&2
      echo "--- $TAG ---" >&2
      head -20 "$OUT/k-s$s.log" >&2
      echo "--- $SELF ---" >&2
      head -20 "$OUT/d-s$s.log" >&2
      exit 1
    fi
    if [ "$k_status" -eq 0 ] && [ "$ks" -ne 0 ]; then
      k_status="$ks"
      d_status="$ds"
    fi
  done
elif [ "$JOBS" -ge 2 ]; then
  (
    rc=0
    "$DAWN" fmt "$OUT/k" > "$OUT/k.log" 2>&1 || rc=$?
    printf '%s\n' "$rc" > "$OUT/k.status"
  ) &
  k_pid=$!
  (
    rc=0
    "${SELF_RUN[@]}" fmt "$OUT/d" > "$OUT/d.log" 2>&1 || rc=$?
    printf '%s\n' "$rc" > "$OUT/d.status"
  ) &
  d_pid=$!
  wait "$k_pid" || true
  wait "$d_pid" || true
  k_status="$(cat "$OUT/k.status")"
  d_status="$(cat "$OUT/d.status")"
else
  "$DAWN" fmt "$OUT/k" > "$OUT/k.log" 2>&1 || k_status=$?
  "${SELF_RUN[@]}" fmt "$OUT/d" > "$OUT/d.log" 2>&1 || d_status=$?
fi

if [ "$k_status" -ne "$d_status" ]; then
  echo "FAIL: $TAG exited $k_status but $SELF exited $d_status over the same corpus" >&2
  echo "--- $TAG ---" >&2
  head -20 "$OUT/k.log" >&2
  echo "--- $SELF ---" >&2
  head -20 "$OUT/d.log" >&2
  exit 1
fi

# What each formatter *says* must agree, except for the one line that only
# restates the bytes: `formatted <file>` is printed exactly when the output
# differs from the input, so which files each side rewrote is already in the
# tree comparison below -- where a declared `Emit-Change(fmt)` can answer for
# it. Compared here as well, a formatter change that the previous release
# would undo on already-formatted files (the syntax window's line-leading `|`
# and trailing-`|` rules did) could never be declared: this check ran first
# and failed without consulting the declaration. Diagnostics and every other
# line stay strict.
#
# Strict, but declarable: a change to what the formatter refuses moves the
# diagnostics, and until this answered to `Emit-Change(fmt)` such a change
# could only land by turning the gate red for a whole seed window. Deleting
# the `$name` migration was the first: N-1 rewrote the reject corpus's
# `$name` file and said nothing, HEAD refuses it with the lexer's diagnostic.
. scripts/emitchange.sh
emitchange_load
logs_differ=0
sed -e "s|$OUT/k/s[0-9][0-9]*/|<corpus>/|g" -e "s|$OUT/k/|<corpus>/|g" "$OUT/k.log" | grep -v '^formatted <corpus>/' > "$OUT/k.log.norm" || true
sed -e "s|$OUT/d/s[0-9][0-9]*/|<corpus>/|g" -e "s|$OUT/d/|<corpus>/|g" "$OUT/d.log" | grep -v '^formatted <corpus>/' > "$OUT/d.log.norm" || true
if ! diff "$OUT/k.log.norm" "$OUT/d.log.norm" > "$OUT/log-diff.txt"; then
  logs_differ=1
  emit_gate "fmt" 1 "diagnostics" || {
    echo "FAIL: $TAG and $SELF disagree on what they say about the corpus" >&2
    head -40 "$OUT/log-diff.txt" >&2
    exit 1
  }
fi

if diff -r "$OUT/k" "$OUT/d" > "$OUT/diff.txt" 2>&1; then
  emit_gate "fmt" 0
else
  emit_gate "fmt" 1 || { head -40 "$OUT/diff.txt"; exit 1; }
fi
refused=$(grep -c '^error: ' "$OUT/k.log" || true)
said="the same $refused diagnostic(s)"
if [ "$logs_differ" = 1 ]; then
  said="$refused vs $(grep -c '^error: ' "$OUT/d.log" || true) declared diagnostic(s)"
fi
echo "OK: $SELF agrees with $TAG over $i shared live files (plus mangled copies; \
both exited $k_status with $said; $current_only HEAD-only \
and $previous_only N-1-only path(s) reported outside the differential domain)"
