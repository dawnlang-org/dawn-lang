#!/usr/bin/env bash
# Java Object may widen to Object, but it may narrow only through checked cast.
#
# The public legs pin checker rejection and the interop paths that remain. Two
# source mutants then compile and execute private selfhost copies: restoring
# the checker exception fails its unit test, while restoring an unreachable
# backend CHECKCAST is caught by the structural half of this contract.
#
#   ./scripts/java-narrowing-contract/run.sh
#
# `rejected.expected` is one `D` line: the diagnostic the checker must produce,
# span and candidate list included. No `--record`; when the wording moves on
# purpose, copy the line the failure prints into the file.
set -euo pipefail

# JVM CLI regression oracle; keep this consumer independent of the default chain.
export DAWN_SEED_CHAIN=jar

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
dawn=${DAWN_BIN:-"$root/bin/dawn"}
here="$root/scripts/java-narrowing-contract"
work=$(mktemp -d "${TMPDIR:-/tmp}/java-narrowing-contract.XXXXXX")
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

jobs="${DAWN_JAVA_NARROWING_JOBS:-$(default_jobs)}"
case "$jobs" in
  ''|*[!0-9]*|0) fail "invalid DAWN_JAVA_NARROWING_JOBS: $jobs (must be a positive integer)" ;;
esac

"$dawn" --version > /dev/null

# Warm the selfhost JAR once and reuse the exact JDK resolved by the launcher
# with C1/SerialGC for the short-lived compiler driver JVM so concurrent
# mutant test runs avoid C2/G1 thread contention; pre-setting
# DAWN_SELFHOST_CP="" on `dawn test` skips the redundant maybe_with_deps
# re-exec JVM (build/dawn-selfhost.jar already bundles [java-deps]), while
# compiled test suites still execute in their own child JVM with default C2.
compiler_cli="$dawn"
if [ -z "${DAWN_BIN:-}" ] && [ -f "$root/build/dawn-selfhost.jar" ]; then
  java_bin=$(DAWN_LAUNCHER_PRINT_JAVA=1 "$dawn" --version 2>/dev/null || true)
  if [ -n "$java_bin" ] && [ -x "$java_bin" ]; then
    real_jar=$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$root/build/dawn-selfhost.jar")
    compiler_cli="$work/compiler-cli"
    cat > "$compiler_cli" <<EOF
#!/bin/sh
export DAWN_STD="$root/std"
if [ "\${1:-}" = "test" ] && [ -z "\${DAWN_SELFHOST_CP+x}" ]; then
  export DAWN_SELFHOST_CP=""
fi
exec "$java_bin" -XX:-UsePerfData -Xss512m -Xmx2g -XX:+UseSerialGC -XX:TieredStopAtLevel=1 -Djava.io.tmpdir="\${TMPDIR:-$work}" -jar "$real_jar" "\$@"
EOF
    chmod +x "$compiler_cli"
  fi
fi

run_public_checks() {
  "$compiler_cli" __check "$here/rejected.dawn" > "$work/rejected.raw"
  grep '^D' "$work/rejected.raw" |
    sed 's|\t[^\t]*/\([^\t/]*\)\t|\t\1\t|' > "$work/rejected.got" || true
  diff -u "$here/rejected.expected" "$work/rejected.got" ||
    fail "Object-to-reference rejection changed"

  local accepted
  accepted=$("$compiler_cli" run "$here/accepted.dawn")
  [ "$accepted" = "ok" ] || fail "accepted interop paths printed: $accepted"

  check_backend_shape "$root/selfhost/src/jvm/help.dawn"
  echo "PASS  Object narrowing is rejected; checked cast and safe bridges run"
}

check_backend_shape() {
  python3 - "$1" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text()
start = text.index("pub fn adapt_java_arg(")
end = text.index("\n}\n\n## `new C[n]`", start) + 2
body = text[start:end]
forbidden = ("TyJava", "OP_CHECKCAST", "visitTypeInsn", "is_assignable", "internal_of")
found = [token for token in forbidden if token in body]
if found:
    raise SystemExit("hidden reference cast in adapt_java_arg: " + ", ".join(found))
PY
}

# The anchors live in mutate.py, one registered mutation per private copy, so
# mutation-anchor-preflight.py proves each one matches exactly once before any
# build, not only when this contract runs.
mutate() { # mutation, selfhost-copy
  python3 "$here/mutate.py" "$1" "$2"
}

isolate_scratch_paths() { # selfhost-copy, scratch-dir
  python3 - "$1" "$2" <<'PY'
from pathlib import Path
import sys

selfhost_copy = Path(sys.argv[1])
scratch_root = sys.argv[2]
prefix = f'"{scratch_root}/dawn-selfhost-'
for path in (selfhost_copy / "src").rglob("*.dawn"):
    if path.name == "stdsrc.dawn":
        continue
    text = path.read_text(encoding="utf-8")
    if '"/tmp/dawn-selfhost-' in text:
        path.write_text(text.replace('"/tmp/dawn-selfhost-', prefix), encoding="utf-8")
PY
}

prep_mutant() { # subdir, mutation
  local dir="$work/$1" mut="$2" scratch="$work/$1/tmp"
  mkdir -p "$dir" "$scratch"
  ln -s "$root/packages" "$dir/packages"
  cp -R "$root/compiler-plan" "$dir/compiler-plan"
  cp -R "$root/selfhost" "$dir/selfhost"
  mutate "$mut" "$dir/selfhost"
  isolate_scratch_paths "$dir/selfhost" "$scratch"
}

run_checker_mutant() {
  prep_mutant checker-work object-scorer-exception
  if TMPDIR="$work/checker-work/tmp" "$compiler_cli" test "$work/checker-work/selfhost" > "$work/checker-mutant.out" 2>&1; then
    fail "restored Object scorer exception stayed green"
  fi
  grep -Fq 'Java Object arguments require checked narrowing' "$work/checker-mutant.out" || {
    cat "$work/checker-mutant.out" >&2
    fail "checker mutant missed its owning test"
  }
  echo "PASS  restored Object scorer exception turns its unit test red"
}

run_backend_mutant() {
  prep_mutant backend-work backend-checkcast
  if ! TMPDIR="$work/backend-work/tmp" "$compiler_cli" test "$work/backend-work/selfhost" > "$work/backend-mutant.out" 2>&1; then
    cat "$work/backend-mutant.out" >&2
    fail "backend CHECKCAST mutant did not compile and run"
  fi
  if check_backend_shape "$work/backend-work/selfhost/src/jvm/help.dawn" > "$work/backend-shape.out" 2>&1; then
    fail "backend CHECKCAST mutant passed the structural gate"
  fi
  grep -Fq 'hidden reference cast in adapt_java_arg' "$work/backend-shape.out" || {
    cat "$work/backend-shape.out" >&2
    fail "backend mutant failed for the wrong structural reason"
  }
  echo "PASS  compilable backend CHECKCAST mutant turns the structure gate red"
}

# Each mutant copy rewrites hardcoded `/tmp/dawn-selfhost-` inline-test scratch
# paths to its own private directory (matching comptime-trace-contract), so
# `checker`, `backend`, and `public` always execute concurrently even when the
# host kernel restricts unprivileged `unshare -r -m` (such as Ubuntu 24.04).
if [ "$jobs" -le 1 ]; then
  run_public_checks
  run_checker_mutant
  run_backend_mutant
else
  pids=()
  running=0
  launch_task() {
    local id=$1
    shift
    mkdir -p "$work/tmp-$id"
    (
      set +e
      (
        set -euo pipefail
        export TMPDIR="$work/tmp-$id"
        "$@"
      ) > "$work/res-$id.out" 2> "$work/res-$id.err"
      echo "$?" > "$work/res-$id.rc"
    ) &
    pids+=($!)
    running=$((running + 1))
    if [ "$running" -ge "$jobs" ]; then
      wait -n || true
      running=$((running - 1))
    fi
  }
  launch_task checker run_checker_mutant
  launch_task backend run_backend_mutant
  launch_task public run_public_checks
  for pid in "${pids[@]}"; do wait "$pid" || true; done
  for id in public checker backend; do
    rc=$(cat "$work/res-$id.rc" 2>/dev/null || echo 1)
    if [ "$rc" -ne 0 ]; then
      cat "$work/res-$id.err" >&2 || true
      exit "$rc"
    fi
    cat "$work/res-$id.out"
  done
fi
