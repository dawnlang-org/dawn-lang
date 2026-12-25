#!/usr/bin/env bash
# Grammar accept/reject corpus (TEST-04). See README.md in this directory for
# what it does and does not claim.
#
#   ./scripts/grammar-corpus/run.sh
#   ./scripts/grammar-corpus/run.sh --dawnc <native dawnc>
#
# Nothing to re-record: a case carries its own expectation in its header, so
# there is no golden file and no `--record`. checker-corpus, which does have
# one, is the neighbour to reach for when the expectation is a diagnostic
# stream rather than a verdict.
#
# accept/ must parse with no diagnostics. reject/ must be rejected, and for the
# reason its header declares: the leading `# expect: <substring>` lines pin the
# diagnostic sequence, one line per diagnostic, in order. `dawn __parse` prints
# diagnostics as `!`-led lines and exits 0 either way, so the verdict is read
# from the output, not the status.
#
# The sequence is the expectation, not "some line matched" (GOV-06). The old
# harness accepted a case when *any* diagnostic contained the substring, which
# meant a fixture could grow an unrelated leading syntax error, or a precise
# diagnostic could decay into three noisy ones, and the case stayed green --
# the two regressions a reject corpus exists to catch. So a case declares every
# diagnostic it expects: extra ones are a failure, a missing one is a failure,
# and the order is part of the claim.
#
# `--selftest` (and the pass that runs by default) checks the harness itself
# against mutations of a passing case. A checker that has never been shown to
# fail is indistinguishable from one that cannot.
set -euo pipefail

# JVM CLI regression oracle; keep this consumer independent of the default chain.
export DAWN_SEED_CHAIN=jar
repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=scripts/native_driver_contract.sh
source "$repo_root/scripts/native_driver_contract.sh"
cd "$repo_root"
here=${GRAMMAR_CORPUS_DIR:-scripts/grammar-corpus}

dawnc="${DAWNC_BIN:-}"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dawnc)
      [ "$#" -ge 2 ] && [ -n "$2" ] || { echo "usage: run.sh [--dawnc <native dawnc>]" >&2; exit 2; }
      dawnc="$2"
      shift 2
      ;;
    *)
      echo "usage: run.sh [--dawnc <native dawnc>]" >&2
      exit 2
      ;;
  esac
done

if [ -n "$dawnc" ]; then
  dawnc="$(dawn_resolve_native_driver "$repo_root" "$dawnc")"
  unset DAWN_SEED_CHAIN DAWN_SEED
  run_compiler() {
    "$dawnc" "$@"
  }
else
  if [ -z "${DAWN_GRAMMAR_CORPUS_JAVA:-}" ]; then
    ./bin/dawn --version > /dev/null
    DAWN_GRAMMAR_CORPUS_JAVA="$(DAWN_LAUNCHER_PRINT_JAVA=1 ./bin/dawn)"
    export DAWN_GRAMMAR_CORPUS_JAVA
  fi
  grammar_jvm_opts=(-XX:-UsePerfData -XX:+UseSerialGC -XX:TieredStopAtLevel=1 -Xss512m -Xmx2g)
  run_compiler() {
    DAWN_SELFHOST_CP="" "$DAWN_GRAMMAR_CORPUS_JAVA" "${grammar_jvm_opts[@]}" \
      -jar "$repo_root/build/dawn-selfhost.jar" "$@"
  }
fi

shopt -s nullglob
acc=("$here"/accept/*.dawn)
rej=("$here"/reject/*.dawn)
shopt -u nullglob

# Batch all accept and reject files through multi-file `__parse` (just like
# `__marks` below) instead of paying ~133 cold JVM startups in a shell loop,
# while holding every case to the exact diagnostic text, count, and order.
fail=0
n_ok=0
if [ "${#acc[@]}" -gt 0 ]; then
  acc_out="$(mktemp)"
  run_compiler __parse "${acc[@]}" > "$acc_out" 2>&1 || true
  if ! n_ok="$(python3 -B - "$acc_out" "${acc[@]}" <<'PY'
from pathlib import Path
import sys

out_path = Path(sys.argv[1])
files = sys.argv[2:]
lines = out_path.read_text(encoding="utf-8", errors="replace").splitlines()
sections = []
cur = None
idx = 0
for line in lines:
    if idx < len(files) and line == f"== {files[idx]} ==":
        if cur is not None:
            sections.append(cur)
        cur = []
        idx += 1
    elif cur is not None:
        cur.append(line)
if cur is not None:
    sections.append(cur)
if len(sections) != len(files):
    print(f"FAIL accept: expected {len(files)} parse sections, got {len(sections)}", file=sys.stderr)
    sys.exit(1)

fail = 0
ok = 0
for f, body in zip(files, sections):
    diags = [ln for ln in body if ln.startswith("!")]
    if diags:
        print(f"FAIL accept {Path(f).name} did not parse:", file=sys.stderr)
        for d in diags[:5]:
            print(d, file=sys.stderr)
        fail = 1
    else:
        ok += 1
print(ok)
sys.exit(fail)
PY
)"; then
    fail=1
  fi
  rm -f "$acc_out"
fi

n_rej=0
if [ "${#rej[@]}" -gt 0 ]; then
  rej_out="$(mktemp)"
  run_compiler __parse "${rej[@]}" > "$rej_out" 2>&1 || true
  if ! n_rej="$(python3 -B - "$rej_out" "${rej[@]}" <<'PY'
from pathlib import Path
import sys

out_path = Path(sys.argv[1])
files = sys.argv[2:]
lines = out_path.read_text(encoding="utf-8", errors="replace").splitlines()
sections = []
cur = None
idx = 0
for line in lines:
    if idx < len(files) and line == f"== {files[idx]} ==":
        if cur is not None:
            sections.append(cur)
        cur = []
        idx += 1
    elif cur is not None:
        cur.append(line)
if cur is not None:
    sections.append(cur)
if len(sections) != len(files):
    print(f"FAIL reject: expected {len(files)} parse sections, got {len(sections)}", file=sys.stderr)
    sys.exit(1)

fail = 0
ok = 0
for f, body in zip(files, sections):
    p = Path(f)
    name = p.name
    want = []
    for raw in p.read_text(encoding="utf-8").splitlines():
        if raw.startswith("# expect: "):
            want.append(raw[len("# expect: "):])
        else:
            break
    if not want:
        print(f"FAIL reject {name} has no leading '# expect: <substring>' line", file=sys.stderr)
        fail = 1
        continue
    got = [ln for ln in body if ln.startswith("!")]
    if not got:
        print(f"FAIL reject {name} parsed cleanly; it must be rejected", file=sys.stderr)
        fail = 1
        continue
    if len(got) != len(want):
        print(f"FAIL reject {name} reported {len(got)} diagnostic(s), the header declares {len(want)}", file=sys.stderr)
        print("     a cascade or a new error is a change to what this case claims; declare every", file=sys.stderr)
        print("     diagnostic with its own '# expect:' line, in order, or fix the parser", file=sys.stderr)
        for g in got:
            print(f"     got: {g}", file=sys.stderr)
        fail = 1
        continue
    mismatch = 0
    for i, (w, g) in enumerate(zip(want, got), 1):
        if w not in g:
            print(f"FAIL reject {name} diagnostic {i} is not the one declared", file=sys.stderr)
            print(f"     want a diagnostic containing: {w}", file=sys.stderr)
            print(f"     got: {g}", file=sys.stderr)
            mismatch = 1
    if mismatch:
        fail = 1
    else:
        ok += 1
print(ok)
sys.exit(fail)
PY
)"; then
    fail=1
  fi
  rm -f "$rej_out"
fi

# The parser's repair marks (docs/parser-recovery-design.md section 6): a file
# that parses cleanly was never repaired, and a rejected one was repaired or
# lost something. `__marks` prints one line per file, so one call covers each
# directory.
marks_clean='damaged=	lost=false'
if [ "${#acc[@]}" -gt 0 ]; then
  while IFS= read -r line; do
    case "$line" in
      *"$marks_clean") ;;
      *) echo "FAIL accept ${line%%	*} carries a repair mark: ${line#*	}" >&2; fail=1 ;;
    esac
  done < <(run_compiler __marks "${acc[@]}" 2>&1)
fi
if [ "${#rej[@]}" -gt 0 ]; then
  while IFS= read -r line; do
    case "$line" in
      *"$marks_clean") echo "FAIL reject ${line%%	*} carries no repair mark" >&2; fail=1 ;;
    esac
  done < <(run_compiler __marks "${rej[@]}" 2>&1)
fi

if [ "$fail" != 0 ]; then
  echo "FAIL: grammar corpus" >&2
  exit 1
fi
echo "OK: grammar corpus -- $n_ok accepted, $n_rej rejected for the stated reason"

# ---- the harness against itself ----------------------------------------------
# Four mutations of one passing case. Each is a way the corpus could rot, and
# each was green under the pre-GOV-06 harness except the last.
if [ -n "${GRAMMAR_CORPUS_DIR:-}" ]; then
  exit 0
fi

st=$(mktemp -d)
trap 'rm -rf "$st"' EXIT

# The body: `alias` is a keyword, so this reports two diagnostics in a fixed
# order -- a name error, then a cascade at the use of the same word.
body='fn f() -> Int = {
  let alias = 1
  alias
}'
d1='`alias` is a reserved word and cannot be used as a variable name'
d2='expected an expression, found `alias`'

case_dir() { # name; echoes the corpus root
  mkdir -p "$st/$1/accept" "$st/$1/reject"
  printf '%s' "$st/$1"
}

expect_verdict() { # name, want-exit, why
  local root want why status
  root="$st/$1"; want=$2; why=$3
  status=0
  if [ -n "$dawnc" ]; then
    GRAMMAR_CORPUS_DIR="$root" "$0" --dawnc "$dawnc" > "$st/$1.log" 2>&1 || status=$?
  else
    GRAMMAR_CORPUS_DIR="$root" "$0" > "$st/$1.log" 2>&1 || status=$?
  fi
  if [ "$status" != "$want" ]; then
    echo "FAIL selftest: $why (harness exited $status, expected $want)" >&2
    sed -n '1,10p' "$st/$1.log" >&2
    fail=1
  else
    echo "OK   selftest: $why"
  fi
}

root=$(case_dir declared)
printf '# expect: %s\n# expect: %s\n%s\n' "$d1" "$d2" "$body" > "$root/reject/c.dawn"
expect_verdict declared 0 "a case that declares both of its diagnostics passes"

root=$(case_dir undeclared)
printf '# expect: %s\n%s\n' "$d1" "$body" > "$root/reject/c.dawn"
expect_verdict undeclared 1 "an undeclared extra diagnostic fails"

root=$(case_dir reordered)
printf '# expect: %s\n# expect: %s\n%s\n' "$d2" "$d1" "$body" > "$root/reject/c.dawn"
expect_verdict reordered 1 "the declared order is part of the claim"

root=$(case_dir unparsable_accept)
printf '%s\n' "$body" > "$root/accept/c.dawn"
expect_verdict unparsable_accept 1 "an accept case that does not parse fails"

[ "$fail" = 0 ] || { echo "FAIL: the grammar corpus harness does not catch what it claims to" >&2; exit 1; }
