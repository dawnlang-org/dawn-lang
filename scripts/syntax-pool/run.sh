#!/usr/bin/env bash
# Three pieces retain every public fixture; all four run complete private oracles.
# The required union checks actual successful completions against all matrices.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"
# shellcheck source=scripts/mutant-coverage/shard.sh
source "$root/scripts/mutant-coverage/shard.sh"
# shellcheck source=scripts/syntax-pool/pool.sh
source "$root/scripts/syntax-pool/pool.sh"

dawnc="${DAWNC_BIN:-}"
passthrough_args=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dawnc)
      [ "$#" -ge 2 ] && [ -n "$2" ] || { echo "syntax-pool: --dawnc requires a path" >&2; exit 2; }
      dawnc="$2"
      shift 2
      ;;
    --dawnc=*)
      dawnc="${1#--dawnc=}"
      [ -n "$dawnc" ] || { echo "syntax-pool: --dawnc requires a path" >&2; exit 2; }
      shift
      ;;
    *)
      passthrough_args+=("$1")
      shift
      ;;
  esac
done

if [ -n "$dawnc" ]; then
  if [ ! -f "$root/scripts/native_driver_contract.sh" ]; then
    echo "syntax-pool: missing native_driver_contract.sh" >&2
    exit 2
  fi
  # shellcheck source=scripts/native_driver_contract.sh
  source "$root/scripts/native_driver_contract.sh"
  dawnc="$(dawn_resolve_native_driver "$root" "$dawnc")"
  unset DAWN_SEED_CHAIN DAWN_SEED
  export DAWNC_BIN="$dawnc"
fi

shard_parse "${passthrough_args[@]}"
if [ "$shard_total" != 4 ] || [ -n "$shard_plan" ] || [ "${#shard_rest[@]}" -ne 2 ] ||
    [ "${shard_rest[0]:-}" != --plan-id ] || [[ ! "${shard_rest[1]:-}" =~ ^[0-9a-f]{64}$ ]]; then
  echo 'usage: syntax-pool/run.sh [--dawnc PATH] --shard I/4 --plan-id SHA256' >&2
  exit 2
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/syntax-pool.XXXXXX")
cleanup() {
  local status=$?
  syntax_pool_cleanup "$status" || status=$?
  if [ "$status" -ne 0 ]; then
    echo "syntax failure artifacts: $work" >&2
  else
    rm -rf "$work"
  fi
  exit "$status"
}
trap cleanup EXIT
trap 'syntax_pool_signal 129' HUP
trap 'syntax_pool_signal 130' INT
trap 'syntax_pool_signal 143' TERM
syntax_pool_prepare "$work" "${shard_rest[1]}"

# Warm the host launcher once and share the resolved JDK + verified embedded
# std state across all child harnesses (skipped in native --dawnc mode and in
# plan_test.py's mock tree, which intentionally omits bin/dawn).
if [ -n "$dawnc" ]; then
  cc_bin="${CC:-cc}"
  if [ -n "${SYNTAX_POOL_OBJ_CACHE:-}" ]; then
    shared_cc_cache="$SYNTAX_POOL_OBJ_CACHE"
  elif [ -n "${DAWN_MUTANT_CC_CACHE:-}" ]; then
    shared_cc_cache="$DAWN_MUTANT_CC_CACHE"
  elif [ -n "${RUNNER_TEMP:-}" ]; then
    shared_cc_cache="$RUNNER_TEMP/syntax-pool-cc-cache"
  else
    shared_cc_cache="$work/mutant-cc-cache"
  fi
  mkdir -p "$shared_cc_cache" "$shared_cc_cache/runtime-run"
  export SYNTAX_POOL_OBJ_CACHE="$shared_cc_cache"
  export DAWN_MUTANT_CC_CACHE="$shared_cc_cache"
  export DAWN_SYNTAX_POOL_RUNTIME_CC_CACHE="$shared_cc_cache/runtime-run"
  rt_obj_o0="$work/dawn_rt_o0.o"
  CC="$cc_bin" python3 -B "$root/scripts/cc-mutant-units.py" \
    --opt O0 --runtime "$root/runtime/c" --compile-rt-obj "$rt_obj_o0"
  # Pre-warm the content-addressed .o cache once with all available cores
  # before launching 4 parallel mutant lanes, eliminating the 4-way cold-cache
  # thundering herd and reusing warm .o entries across shards via RUNNER_TEMP.
  warm_key="$(python3 -B - "$dawnc" "$cc_bin" "$syntax_pool_input" <<'PY'
import hashlib, os, sys
h = hashlib.sha256()
for part in sys.argv[1:]:
    h.update(part.encode("utf-8"))
    h.update(b"\0")
st = os.stat(sys.argv[1])
h.update(f"{st.st_size}:{st.st_mtime_ns}:O0".encode("utf-8"))
print(h.hexdigest())
PY
)"
  warm_stamp="$shared_cc_cache/.warmed-$warm_key"
  if [ ! -f "$warm_stamp" ]; then
    warm_jobs="$(python3 -c 'import os
c = len(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else (os.cpu_count() or 1)
print(max(1, min(c, 8)))')"
    warm_tree="$work/warmup-tree"
    warm_units="$work/warmup.units"
    warm_bin="$work/warmup-dawnc"
    mkdir -p "$warm_tree"
    cp -R "$root/selfhost" "$warm_tree/selfhost"
    cp -R "$root/compiler-plan" "$warm_tree/compiler-plan"
    ln -s "$root/packages" "$warm_tree/packages"
    python3 - "$warm_tree/selfhost/dawn.toml" <<'PY'
from pathlib import Path
import sys
p = Path(sys.argv[1])
out = []
skipping = False
for line in p.read_text(encoding="utf-8").splitlines(True):
    s = line.strip()
    if s.startswith("["):
        skipping = (s == "[java-deps]")
    if not skipping:
        out.append(line)
p.write_text("".join(out), encoding="utf-8")
PY
    "$dawnc" emitc "$warm_tree/selfhost/src/nmain.dawn" --split "$warm_units" --std "$root/std" \
      > "$work/warmup-emit.out" 2>&1
    CC="$cc_bin" python3 -B "$root/scripts/cc-mutant-units.py" \
      --opt O0 --cache-dir "$shared_cc_cache" --rt-obj "$rt_obj_o0" \
      --jobs "$warm_jobs" --runtime "$root/runtime/c" -o "$warm_bin" "$warm_units" \
      > "$work/warmup-cc.out" 2>&1
    rm -rf "$warm_tree" "$warm_units" "$warm_bin"
    : > "$warm_stamp"
  fi
elif [ -z "${DAWN_BIN:-}" ] && [ -x "$root/bin/dawn" ]; then
  DAWN_SEED_CHAIN=jar "$root/bin/dawn" --version > /dev/null
  DAWN_SYNTAX_POOL_JAVA="$(DAWN_SEED_CHAIN=jar DAWN_LAUNCHER_PRINT_JAVA=1 "$root/bin/dawn")"
  export DAWN_SYNTAX_POOL_JAVA
  if python3 -B - "$root" <<'PY'
import importlib.util
from pathlib import Path
import sys

root = Path(sys.argv[1])
std_dir = root / "std"
embed_path = root / "selfhost" / "src" / "embed" / "stdsrc.dawn"
gen_path = root / "scripts" / "gen-stdsrc.py"
if not (std_dir / "modules.txt").is_file() or not embed_path.is_file() or not gen_path.is_file():
    sys.exit(1)
spec = importlib.util.spec_from_file_location("_syntax_pool_gen_stdsrc", gen_path)
gen = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gen)
gen.STD = std_dir
idx_text = (std_dir / "modules.txt").read_text(encoding="utf-8")
names = gen.index_names(idx_text)
files = ["modules.txt"] + [n + ".dawn" for n in names]
embed_text = embed_path.read_text(encoding="utf-8")
for fname in files:
    fpath = std_dir / fname
    if not fpath.is_file():
        sys.exit(1)
    snippet = f'name == "{fname}" {{\n    Some("{gen.esc(fpath.read_text(encoding="utf-8"))}")'
    if len(embed_text.split(snippet, 1)) != 2:
        sys.exit(1)
if len(embed_text.split(f'"{gen.esc(gen.moved_rows(names))}"', 1)) != 2:
    sys.exit(1)
PY
  then
    export DAWN_SYNTAX_POOL_STD_EMBEDDED=1
  else
    export DAWN_SYNTAX_POOL_STD_EMBEDDED=0
  fi
fi

if [ "$shard_index" -le 3 ]; then
  # Run the three independent public fixture suites concurrently, then replay
  # outputs and enforce exact failing exit codes in declaration order before
  # any private worker lane starts.
  pub_harnesses=(syntax-small-contract pattern-or-contract for-pattern-contract)
  pub_pids=()
  for h in "${pub_harnesses[@]}"; do
    (
      set +e
      case "$h" in
        syntax-small-contract)
          if [ -n "$dawnc" ]; then
            "$root/scripts/syntax-small-contract/run.sh" --dawnc "$dawnc" --fixtures-only
          else
            "$root/scripts/syntax-small-contract/run.sh" --fixtures-only
          fi
          ;;
        pattern-or-contract)
          if [ -n "$dawnc" ]; then
            "$root/scripts/pattern-or-contract/run.sh" --dawnc "$dawnc" --fixtures-only
          else
            "$root/scripts/pattern-or-contract/run.sh" --fixtures-only
          fi
          ;;
        for-pattern-contract)
          if [ -n "$dawnc" ]; then
            "$root/scripts/for-pattern-contract/run.sh" --dawnc "$dawnc" --fixtures-only
          else
            "$root/scripts/for-pattern-contract/run.sh" --fixtures-only
          fi
          ;;
      esac > "$work/pub-$h.out" 2> "$work/pub-$h.err"
      printf '%s\n' "$?" > "$work/pub-$h.rc"
    ) &
    pub_pids+=("$!")
  done
  for pid in "${pub_pids[@]}"; do
    wait "$pid" 2>/dev/null || true
  done
  for h in "${pub_harnesses[@]}"; do
    printf 'BEGIN syntax public %s\n' "$h"
    if [ -s "$work/pub-$h.out" ]; then cat "$work/pub-$h.out"; fi
    if [ -s "$work/pub-$h.err" ]; then cat "$work/pub-$h.err" >&2; fi
    pub_rc="$(cat "$work/pub-$h.rc" 2>/dev/null || echo 1)"
    if [ "$pub_rc" -ne 0 ]; then
      exit "$pub_rc"
    fi
    printf '%s\n' "$h" >> "$syntax_pool_dir/public"
    printf 'END syntax public %s\n' "$h"
  done
fi
syntax_pool_case() {
  case "$1" in
    syntax-small-contract)
      if [ -n "$dawnc" ]; then
        DAWN_MUTANT_RT_OBJ="$rt_obj_o0" DAWN_SYNTAX_SMALL_JOBS=1 \
          "$root/scripts/syntax-small-contract/run.sh" --dawnc "$dawnc" --case-only "$2"
      else
        "$root/scripts/syntax-small-contract/run.sh" --case-only "$2"
      fi
      ;;
    pattern-or-contract)
      if [ -n "$dawnc" ]; then
        DAWN_MUTANT_RT_OBJ="$rt_obj_o0" DAWN_PATTERN_OR_JOBS=1 \
          "$root/scripts/pattern-or-contract/run.sh" --dawnc "$dawnc" --case-only "$2"
      else
        "$root/scripts/pattern-or-contract/run.sh" --case-only "$2"
      fi
      ;;
    for-pattern-contract)
      if [ -n "$dawnc" ]; then
        DAWN_MUTANT_RT_OBJ="$rt_obj_o0" DAWN_FOR_PATTERN_JOBS=1 \
          "$root/scripts/for-pattern-contract/run.sh" --dawnc "$dawnc" --case-only "$2"
      else
        "$root/scripts/for-pattern-contract/run.sh" --case-only "$2"
      fi
      ;;
    *) echo 'FAIL: unknown complete syntax oracle' >&2; return 2 ;;
  esac
}
mkdir "$work/cases"
export TMPDIR="$work/cases"
syntax_pool_run syntax_pool_case
echo 'PASS  complete syntax piece'
