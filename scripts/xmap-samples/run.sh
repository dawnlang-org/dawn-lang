#!/usr/bin/env bash
# The Playground's starter programs map with no gap, and the check that says so
# can go red.
#
#     scripts/xmap-samples/run.sh
#
# Why. The online compile view (docs/playground-compile-design.md) pairs a
# visitor's code with the C and bytecode it compiles to using packages/xmap,
# and drops the lines of any call a compiler's side table has no place for.
# That is the right thing for code nobody has checked, and it hides a defect
# in a compiler's table for the code somebody has: the programs a visitor
# starts from (site/play-ui/samples, all of them, the tileir one recorded as
# the project the Playground stages it as). So they are held to a mapping with none:
# `explore_strict` refuses a program with a gap, and a gap here is a defect of
# a compiler's side table to file, not a state to live with. #
# What it runs, in order:
#
#   1. scripts/xmap-samples/record.py asks each compiler for its account of the
#      samples, and scripts/xmap-samples pairs each with the package, strictly.
#   2. the controls. A check that has only ever been green has not been shown
#      to see anything. Each one below changes a thing the gate rests on and
#      requires it to go red, in the words it should use: the package drops one
#      `out` row (its own tests, which pin the `.xmap` of a program, must
#      fail), its strict entry stops refusing (a defective input must stop
#      being refused), and three defects are put into real maps (a call that
#      moved one place, a pc range outside its method, a name that is not at
#      its span) and must each be refused by the package in the words that name
#      the fault. And the package forgets how an operator on tiles is named
#      (`a * b` is `impl mul`, its name at the `*`): the flash attention sample
#      must then be refused, so the tileir sample is shown to be what holds
#      that half of the package (docs/playground-compile-design.md K8).
#
# When this replaced record.py's own Python pairing, the package and the
# script were compared on the same raw material, byte for byte, for the 11
# samples and the page's two programs (the commit that removed the script says
# which commit had both).
#
# `--no-controls` runs step 1 only. The controls build the checker against two
# mutated copies of the package and run it four more times.
set -euo pipefail

# JVM CLI regression oracle; keep this consumer independent of the default chain.
export DAWN_SEED_CHAIN=jar
cd "$(dirname "$0")/../.."
ROOT="$PWD"
DAWN="${DAWN_BIN:-$ROOT/bin/dawn}"
CONTROLS=1
[ "${1:-}" = "--no-controls" ] && CONTROLS=0

W="$(mktemp -d)"
trap 'rm -rf "${W:?}"' EXIT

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

jobs="${DAWN_XMAP_SAMPLES_JOBS:-$(default_jobs)}"
case "$jobs" in
  ''|*[!0-9]*|0) fail "invalid DAWN_XMAP_SAMPLES_JOBS: $jobs" ;;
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
  if [ -f "$dir/rc" ]; then rc="$(cat "$dir/rc")"; fi
  if [ -s "$dir/out" ]; then cat "$dir/out"; fi
  if [ -s "$dir/err" ]; then cat "$dir/err" >&2; fi
  if [ "$rc" != 0 ]; then
    fail "xmap-samples task $label exited with status ${rc:-missing}"
  fi
}

# Warm build/dawn-selfhost.jar once and run with C1 + SerialGC to avoid
# repeated launcher checksums and C2 thread contention.
"$DAWN" --version > /dev/null
java_bin="${JAVA_HOME:+$JAVA_HOME/bin/}java"
command -v "$java_bin" > /dev/null || java_bin="java"
compiler_cli="$DAWN"
use_direct_jar=0
if [ -z "${DAWN_BIN:-}" ] && [ -f "$ROOT/build/dawn-selfhost.jar" ]; then
  resolved="$(DAWN_LAUNCHER_PRINT_JAVA=1 "$DAWN" | tail -n 1)"
  if [ -n "$resolved" ] && [ -x "$resolved" ]; then
    java_bin="$resolved"
    use_direct_jar=1
    compiler_cli="$W/compiler-cli"
    cat > "$compiler_cli" <<EOF
#!/bin/sh
export DAWN_STD="$ROOT/std"
exec "$java_bin" -XX:-UsePerfData -XX:+UseSerialGC -XX:TieredStopAtLevel=1 -Djava.io.tmpdir="\${TMPDIR:-$W}" -Xss512m -Xmx2g -jar "$ROOT/build/dawn-selfhost.jar" "\$@"
EOF
    chmod +x "$compiler_cli"
  fi
fi

# Compile scripts/xmap-samples once into a reusable JAR so all 6 unmutated
# invocations (mod, c-only, whole, moved, pc, renamed) execute directly without
# recompiling packages/xmap six times.
xmap_jar="$W/xmap-cli.jar"
run_xmap_jar() {
  local raw="$1" out="$2"
  shift 2
  mkdir -p "$out"
  "$java_bin" -XX:-UsePerfData -XX:+UseSerialGC -XX:TieredStopAtLevel=1 \
    -Djava.io.tmpdir="${TMPDIR:-$W}" -Xss512m -Xmx2g \
    -jar "$xmap_jar" "$raw" "$out" "$@"
}

# One run of a mutated checker project over one raw directory.
check_run() {
  local proj="$1" raw="$2" out="$3"
  shift 3
  mkdir -p "$out"
  "$compiler_cli" run "$proj" -- "$raw" "$out" "$@"
}

echo "== recording the Playground's starter programs =="
# Build xmap-cli.jar in parallel with sample recording (or right after).
( "$compiler_cli" build scripts/xmap-samples -o "$xmap_jar" > "$W/xmap-build.log" 2>&1 ) &
build_pid=$!
python3 scripts/xmap-samples/record.py --samples "$W/raw"
if ! wait "$build_pid"; then
  cat "$W/xmap-build.log" >&2
  fail "could not build scripts/xmap-samples"
fi

# ---- prepare mutated copies & defective inputs upfront ----------------------
mutated() {
  local name="$1" file="$2" from="$3" to="$4"
  mkdir -p "$W/$name/pkg" "$W/$name/cli"
  cp -R packages/xmap/dawn.toml packages/xmap/src "$W/$name/pkg/"
  cp -R scripts/xmap-samples/src "$W/$name/cli/"
  printf 'schema = 1\nname = "xmap_samples"\n\n[deps]\nxmap = "%s"\n' "$W/$name/pkg" >"$W/$name/cli/dawn.toml"
  python3 - "$W/$name/pkg/src/$file" "$from" "$to" <<'PY'
import sys
p, a, b = sys.argv[1:]
s = open(p, encoding="utf-8").read()
if s.count(a) != 1:
    sys.exit(f"the mutation's text is in {p} {s.count(a)} times, not once")
open(p, "w", encoding="utf-8").write(s.replace(a, b))
PY
}

defective() {
  local name="$1" files="$2" py="$3"
  mkdir -p "$W/$name"
  cp -R "$W/raw/shapes" "$W/$name/shapes"
  printf 'shapes\n' >"$W/$name/programs.txt"
  for f in $files; do
    python3 - "$W/$name/shapes" "$f" <<PY
import sys
d, f = sys.argv[1:]
def load(n):
    return [l.rstrip("\n").split("\t") for l in open(f"{d}/{n}", encoding="utf-8")]
lo0 = next(r[6] for r in load("c.dawnmap") if r[0] == "call" and r[5] == "shapes" and r[6] not in ("-", "?"))
rows = load(f)
mine = [r for r in rows if r[0] == "call" and r[5] == "shapes" and r[6] == lo0]
$py
open(f"{d}/{f}", "w", encoding="utf-8").write("".join("\t".join(r) + "\n" for r in rows))
PY
  done
}

run_mod_task() {
  run_xmap_jar "$W/raw" "$W/mod" --strict >"$W/mod.log" || {
    cat "$W/mod.log" >&2
    fail "the package refuses a program (a gap, or an unreadable map)"
  }
  grep -q '^gaps .* [1-9]' "$W/mod.log" && fail "a program has gaps"
  local n want
  n="$(grep -c '^gaps .* 0$' "$W/mod.log")"
  want="$(find site/play-ui/samples -maxdepth 1 -name '*.dawn' | wc -l | tr -d ' ')"
  [ "$n" = "$want" ] || fail "expected $want programs with no gap, got $n"
  echo "ok: $n programs, no gap"
}

run_c_only_task() {
  run_xmap_jar "$W/raw" "$W/c-only" --strict --c-only >"$W/c-only.log" || {
    cat "$W/c-only.log" >&2
    fail "C-only mapping has a local gap"
  }
}

run_drop_task() {
  if "$compiler_cli" test "$W/drop/pkg" >"$W/drop.log" 2>&1; then
    fail "control: a package that drops an out row still passes its tests"
  fi
  grep -q 'FAIL' "$W/drop.log" || { cat "$W/drop.log" >&2; fail "control: the mutated package did not fail by a test"; }
  echo "ok: a package that drops an out row fails its own tests"
}

run_whole_task() {
  run_xmap_jar "$W/whole" "$W/out-whole" --strict >/dev/null 2>&1 || fail "the undamaged input was refused"
}

run_refused_task() {
  local label="$1" words="$2"
  if run_xmap_jar "$W/$label" "$W/out-$label" --strict >"$W/$label.log" 2>&1; then
    fail "control $label: the defective input was not refused"
  fi
  grep -q "$words" "$W/$label.log" || { cat "$W/$label.log" >&2; fail "control $label: refused, but not in the words '$words'"; }
  echo "ok: $label is refused ($words)"
}

run_noop_task() {
  if check_run "$W/noop/cli" "$W/attn" "$W/out-noop" --strict >"$W/noop.log" 2>&1; then
    fail "control: a package that does not name an operator call still maps the flash attention sample"
  fi
  grep -q "which is no identifier" "$W/noop.log" || { cat "$W/noop.log" >&2; fail "control: refused, but not in the words 'which is no identifier'"; }
  echo "ok: a package that does not name an operator call refuses the flash attention sample"
}

run_lax_task() {
  if check_run "$W/lax/cli" "$W/moved" "$W/out-lax" --strict >/dev/null 2>&1; then
    echo "ok: with the strict entry weakened, a defective input is no longer refused (so the controls above can see it)"
  else
    fail "control: a weakened strict entry still refuses the defective input"
  fi
}

tasks_dir="$W/tasks"

if [ "$CONTROLS" = 1 ]; then
  mutated drop xmap.dawn \
    '      rows = rows ++ [out_row(p.kind, c.id, p.outs[c.id])]' \
    '      let kept: List[String] = if c.id == 1 { [] } else { [out_row(p.kind, c.id, p.outs[c.id])] }
      rows = rows ++ kept'
  defective moved c.dawnmap "mine[0][6] = str(int(lo0) + 1)"
  defective pc jvm.dawnmap "mine[0][3] = '100000'"
  defective renamed "c.dawnmap jvm.dawnmap" "
for r in mine:
    r[8] = str(int(r[7]) - 1)"
  mkdir -p "$W/whole"
  printf 'shapes\n' >"$W/whole/programs.txt"
  cp -R "$W/raw/shapes" "$W/whole/shapes"
  [ -d "$W/raw/flash_attn" ] || fail "the flash attention sample was not recorded"
  mutated noop table.dawn \
    'let named: Option[(String, Int)] = if cw != "" && cw == what_of(j_what(j, module, k)) { unspelled_name(src, lo, hi, nlo, cw) } else { None }' \
    'let named: Option[(String, Int)] = None'
  mkdir -p "$W/attn"
  printf 'flash_attn\n' >"$W/attn/programs.txt"
  cp -R "$W/raw/flash_attn" "$W/attn/flash_attn"
  mutated lax xmap.dawn \
    'pub fn strict(b: Built) -> Result[Built, String] = if len(b.gaps) == 0 { Ok(b) } else { Err(b.gaps[0]) }' \
    'pub fn strict(b: Built) -> Result[Built, String] = Ok(b)'

  # Schedule the 3 mutated package builds/tests first (longest), alongside all
  # 6 precompiled xmap-cli.jar runs; replay outputs in exact original order.
  pool_spawn "$tasks_dir/drop" run_drop_task
  pool_spawn "$tasks_dir/noop" run_noop_task
  pool_spawn "$tasks_dir/lax" run_lax_task
  pool_spawn "$tasks_dir/mod" run_mod_task
  pool_spawn "$tasks_dir/c-only" run_c_only_task
  pool_spawn "$tasks_dir/whole" run_whole_task
  pool_spawn "$tasks_dir/moved" run_refused_task moved "and not in the other"
  pool_spawn "$tasks_dir/pc" run_refused_task pc "are outside its method's code"
  pool_spawn "$tasks_dir/renamed" run_refused_task renamed "which is no identifier"
else
  pool_spawn "$tasks_dir/mod" run_mod_task
  pool_spawn "$tasks_dir/c-only" run_c_only_task
fi

pool_drain

echo "== every program maps with no gap =="
task_replay "$tasks_dir/mod" mod

echo "== C-only tables map independently with no gap =="
task_replay "$tasks_dir/c-only" c-only
python3 scripts/xmap-samples/compare-c.py "$W/mod" "$W/c-only"

[ "$CONTROLS" = 0 ] && { echo "OK: every program maps with no gap (controls skipped)"; exit 0; }

for t in drop whole moved pc renamed noop lax; do
  task_replay "$tasks_dir/$t" "$t"
done
echo "OK: every program maps with no gap, and each control went red"
