#!/usr/bin/env bash
# Contract test for `dawn_ctl_live`, the native runtime's memory oracle for
# dropped continuations (docs/oneshot-design.md 11.10).
#
#   ./scripts/ctl-live-contract/run.sh
#
# ## The debt this discharges
#
# One-shot resumption on the native backend runs every activation on a carrier
# thread, and a continuation nobody resumes is a thread nobody wakes. Reclaiming
# it is the runtime's job, and LeakSanitizer cannot check that job: a parked
# thread's stack is a root, so everything the abandoned frames hold stays
# reachable and a leak of that shape is reported as nothing at all (measured:
# 200 dropped continuations, 800 KB, zero reports -- 3.2, reproduced under this
# mechanism in 11.10). So the runtime counts instead. `dawn_ctl_live` goes up
# when a carrier is spawned and down when it is reclaimed, and a process that
# ends with it non-zero prints a line and exits 70.
#
# A correct program says nothing about that counter. `ctl_resume` and
# `ctl_nested` in the differential corpus run it every time and would go red if
# reclaiming broke -- but they would go equally green if the counter itself were
# deleted, and "never leaked" and "never looked" are the same transcript. Knife
# 5 pinned the counter with four hand-run mutations and wrote down that they
# were hand-run. This is the standing form of two of them.
#
# ## What it does
#
# One small Dawn program (live.dawn), compiled to C once, then built and run
# against several runtimes: the tree's own, and one copy per mutation in
# matrix.txt. Every build answers the roster in matrix.txt -- most of it off a
# plain build, `no_leaks` off a sanitized one -- and the red set is compared
# with the record in both directions.
#
# A second program (refuse.dawn) answers one more assertion, `refusal_by_name`:
# run under `ulimit -v`, it holds more continuations than the address space has
# carrier stacks for, and the runtime has to refuse in one line naming address
# space and exit 1. Plain build only: AddressSanitizer reserves terabytes of
# shadow and cannot run under an address-space limit at all. A recorded red that stays green fails, an
# unrecorded red fails, and a `counted` mutant that reddens nothing fails, which
# is what makes deleting the counter a red rather than a quieter gate.
#
# The two counted mutants are the pair the design argues about. Both lose the
# same memory on the same path; one is invisible to the sanitizer and visible to
# the counter, the other the other way round. Each is therefore the control for
# the other, and the matrix records the green as deliberately as the red.
#
# ## Cost
#
# Two `dawn __emitc`, then three `cc` invocations and three process runs per
# runtime; ~15s locally with six runtimes (2026-10-04). It rides in the
# `contracts` job for the reason the atomic-write step does: it wants both a JVM
# compile and a `cc`, and that job is not the critical path.
set -euo pipefail

DAWNC="${DAWNC_BIN:-}"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dawnc)
      [ "$#" -ge 2 ] || { echo "error: --dawnc requires a path" >&2; exit 2; }
      DAWNC="$2"; shift 2 ;;
    --dawnc=*)
      DAWNC="${1#--dawnc=}"; shift ;;
    *)
      echo "usage: $(basename "$0") [--dawnc <path>]" >&2
      exit 2 ;;
  esac
done

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
. "$root/scripts/native_driver_contract.sh"
if [ -n "$DAWNC" ]; then
  DAWNC="$(dawn_resolve_native_driver "$root" "$DAWNC")"
else
  DAWNC="$(dawn_ensure_native_driver "$root")"
fi
unset DAWN_SEED_CHAIN DAWN_SEED
here="$root/scripts/ctl-live-contract"
cc_bin="${CC:-cc}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# The same three correctness flags the differential builds emitted C with
# (scripts/spike-native/run.sh says why each is correctness rather than tuning),
# and the same four -Wno- flags covering noise a code generator legitimately
# produces.
cflags=(-std=c11 -fwrapv -fexceptions -fno-strict-aliasing -ffp-contract=off -pthread)
warn=(-Wall -Wextra -Werror -Wno-unused-variable -Wno-unused-but-set-variable
  -Wno-unused-parameter -Wno-unused-label -Wno-parentheses-equality)

# Every run of the program is bounded. A broken reclaim is a wait for a baton
# nobody will pass, and a gate that hangs is a gate somebody reruns rather than
# reads.
run_timeout=60

# The address-space limit refuse.dawn runs under, the one array-contract and
# map-reuse-contract use. refuse.dawn says why it runs out where it does.
refuse_vlimit=4000000

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

build_plain() { # runtime-dir output
  "$cc_bin" "${cflags[@]}" -O1 "${warn[@]}" -I "$1" \
    -o "$2" "$work/live.c" "$1/dawn_rt.c" -lm
}

build_refuse() { # runtime-dir output
  "$cc_bin" "${cflags[@]}" -O1 "${warn[@]}" -I "$1" \
    -o "$2" "$work/refuse.c" "$1/dawn_rt.c" -lm
}

# -O0 and frame pointers so a leak report names the Dawn function rather than
# whatever it was inlined into; the answers are read off the plain build.
build_asan() { # runtime-dir output
  "$cc_bin" "${cflags[@]}" -g -O0 -fno-omit-frame-pointer -fsanitize=address \
    "${warn[@]}" -I "$1" -o "$2" "$work/live.c" "$1/dawn_rt.c" -lm
}

# The roster, in the order matrix.txt names it. `dir` holds the three binaries and
# receives the transcripts; the verdicts go to $dir/observed.txt as the same
# `<name> PASS|FAIL` stream whichever build produced them.
observe() { # dir
  local dir="$1" rc=0 arc=0
  : > "$dir/observed.txt"
  set +e
  timeout "$run_timeout" "$dir/plain" > "$dir/out.txt" 2> "$dir/err.txt"
  rc=$?
  set -e
  [ "$rc" -ne 124 ] || fail "the plain build did not finish in ${run_timeout}s"
  [ "$rc" -lt 128 ] || fail "the plain build died on signal $((rc - 128))"

  verdict "$dir" answers "$(diff -q "$here/live.expect" "$dir/out.txt" >/dev/null && echo y)"
  verdict "$dir" exit_status "$([ "$rc" -eq 0 ] && echo y)"
  verdict "$dir" no_live_continuations_at_exit \
    "$(grep -q 'still live at exit' "$dir/err.txt" || echo y)"
  # The two `discard` writes on stderr, and they are on stderr so that these
  # can be read without moving `answers`, which is the control.
  verdict "$dir" releases_ran "$(grep -qx 'released held' "$dir/err.txt" && echo y)"
  verdict "$dir" spent_ticket_refused \
    "$(grep -qxF 'dawn: continuation discarded after it was already used' \
      "$dir/err.txt" && echo y)"

  # The subshell keeps the limit off everything after it.
  set +e
  (ulimit -v "$refuse_vlimit" && exec timeout "$run_timeout" "$dir/refuse") \
    > "$dir/refuse.out" 2> "$dir/refuse.err"
  rc=$?
  set -e
  [ "$rc" -ne 124 ] || fail "the refusal build did not finish in ${run_timeout}s"
  [ "$rc" -lt 128 ] || fail "the refusal build died on signal $((rc - 128))"
  verdict "$dir" refusal_by_name \
    "$([ "$rc" -eq 1 ] && [ ! -s "$dir/refuse.out" ] &&
      cmp -s "$work/refuse.expect.err" "$dir/refuse.err" && echo y)"

  set +e
  ASAN_OPTIONS=detect_leaks=1 timeout "$run_timeout" "$dir/asan" \
    > /dev/null 2> "$dir/asan.err"
  arc=$?
  set -e
  [ "$arc" -ne 124 ] || fail "the sanitized build did not finish in ${run_timeout}s"
  # A death by signal is refused rather than read: the verdict below is the
  # sanitizer's report, and a process killed before it printed one has not
  # answered the question.
  [ "$arc" -lt 128 ] || fail "the sanitized build died on signal $((arc - 128))"
  verdict "$dir" no_leaks \
    "$(grep -Eq 'ERROR: (Address|Leak)Sanitizer' "$dir/asan.err" || echo y)"
}

verdict() { # dir name ok-or-empty
  if [ -n "$3" ]; then
    printf '%s PASS\n' "$2" >> "$1/observed.txt"
  else
    printf '%s FAIL\n' "$2" >> "$1/observed.txt"
  fi
}

field() { # kind [key]
  if [ "$#" -eq 1 ]; then
    awk -F '\t' -v k="$1" '$1 == k { print $2 }' "$here/matrix.txt"
  else
    awk -F '\t' -v k="$1" -v m="$2" '$1 == k && $2 == m { print $3 }' "$here/matrix.txt"
  fi
}

# ---- the roster the matrix names has to be the roster the harness runs ----
field assert > "$work/roster.txt"
[ -s "$work/roster.txt" ] || fail "matrix.txt names no assertions"

echo "== emit =="
dawn_emitc "$root" "$DAWNC" "$here/live.dawn" -o "$work/live.c"
dawn_emitc "$root" "$DAWNC" "$here/refuse.dawn" -o "$work/refuse.c"
printf '%s\n' "dawn: cannot make a continuation carrier: each live continuation reserves 512 MiB of address space (is \`ulimit -v\` set?)" \
  > "$work/refuse.expect.err"

echo "== baseline =="
mkdir -p "$work/base"
build_plain "$root/runtime/c" "$work/base/plain"
build_asan "$root/runtime/c" "$work/base/asan"
build_refuse "$root/runtime/c" "$work/base/refuse"
observe "$work/base"
cat "$work/base/observed.txt"
awk '{ print $1 }' "$work/base/observed.txt" > "$work/ran.txt"
diff -u "$work/roster.txt" "$work/ran.txt" ||
  fail "matrix.txt names a different roster than run.sh observes"
if grep -q ' FAIL$' "$work/base/observed.txt"; then
  cat "$work/base/err.txt" "$work/base/asan.err" "$work/base/refuse.err" >&2
  fail "the unmutated runtime does not satisfy the contract"
fi

# ---- the mutants ----------------------------------------------------------
echo "== mutants =="
observed="$work/observed.txt"
: > "$observed"
while IFS=$'\t' read -r _ mutation role; do
  [ -n "$mutation" ] || continue
  dir="$work/$mutation"
  mkdir -p "$dir"
  cp "$root/runtime/c/dawn_rt.c" "$root/runtime/c/dawn_rt.h" "$root/runtime/c/dawn_rt_internal.h" "$dir/"
  python3 "$here/mutate.py" "$mutation" "$dir"
  cmp -s "$root/runtime/c/dawn_rt.c" "$dir/dawn_rt.c" &&
    fail "$mutation changed nothing"

  build_plain "$dir" "$dir/plain" > "$dir/cc.out" 2>&1 ||
    { cat "$dir/cc.out" >&2; fail "$mutation did not compile"; }
  build_asan "$dir" "$dir/asan" >> "$dir/cc.out" 2>&1 ||
    { cat "$dir/cc.out" >&2; fail "$mutation did not compile"; }
  build_refuse "$dir" "$dir/refuse" >> "$dir/cc.out" 2>&1 ||
    { cat "$dir/cc.out" >&2; fail "$mutation did not compile"; }
  observe "$dir"

  reds="$(awk '$2 == "FAIL" { print $1 }' "$dir/observed.txt")"
  if [ "$role" = benign ]; then
    # The whole claim is a green, so both halves are checked: no assertion
    # reddens, and the program's output is what the unmutated runtime printed.
    [ -z "$reds" ] || { echo "$reds" >&2; fail "$mutation is not benign"; }
    diff -u "$work/base/out.txt" "$dir/out.txt" ||
      fail "$mutation changed an answer nothing here is entitled to move"
    echo "OK   $mutation (benign)"
    continue
  fi
  [ "$role" = counted ] || fail "$mutation has an unknown role '$role'"
  [ -n "$reds" ] || fail "$mutation reddened no assertion"

  # The control may not be the way a mutant reddens: a mutant that stopped the
  # program printing its four lines has broken something other than the
  # property it is named for.
  for c in $(field control); do
    if grep -qx "$c" <<< "$reds"; then fail "$mutation reddened the control $c"; fi
  done
  owner="$(field owner "$mutation")"
  [ -n "$owner" ] || fail "$mutation is counted and owns no assertion"
  grep -qx "$owner" <<< "$reds" ||
    fail "$mutation does not redden the assertion it owns ($owner)"

  # The sentence the counter reaches, where the matrix records one. Without
  # this the roster only says the report stayed quiet, which a runtime that had
  # stopped counting would satisfy just as well.
  says="$(field says "$mutation")"
  if [ -n "$says" ]; then
    grep -qxF "$says" "$dir/err.txt" ||
      { cat "$dir/err.txt" >&2
        fail "$mutation did not print the recorded line: $says"; }
  fi

  while read -r a; do printf 'red\t%s\t%s\n' "$mutation" "$a" >> "$observed"; done \
    <<< "$reds"
  echo "OK   $mutation"
done < <(awk -F '\t' '$1 == "role"' "$here/matrix.txt")

# Both directions, in roster order so the diff is stable: a recorded red that
# stayed green is as much a finding as an unrecorded one.
awk -F '\t' '$1 == "red" { printf "red\t%s\t%s\n", $2, $3 }' "$here/matrix.txt" |
  sort > "$work/recorded.txt"
[ -s "$work/recorded.txt" ] || fail "matrix.txt records no red set at all"
sort "$observed" > "$work/observed.sorted"
diff -u "$work/recorded.txt" "$work/observed.sorted" ||
  fail "the recorded red sets are not the ones observed"

# Domain runtime wire rollback & DomainHandle join ownership safety checks
# under ASan+UBSan+LSan and (when supported by cc_bin) TSan.
"$cc_bin" "${cflags[@]}" -g -O1 -fno-omit-frame-pointer \
  -fsanitize=address,undefined -DDAWN_DOMAIN_TEST_HOOKS \
  "${warn[@]}" -Wno-unused-function -I "$root/runtime/c" \
  -o "$work/domain_safety_asan" \
  "$here/domain_safety.c" "$root/runtime/c/dawn_rt.c" \
  "$root/runtime/c/dawn_rt_domain.c" -lm ||
  fail "domain_safety (ASan+UBSan) did not compile"
timeout "$run_timeout" env ASAN_OPTIONS=detect_leaks=1 \
  UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1 \
  "$work/domain_safety_asan" ||
  fail "domain_safety (ASan+UBSan+LSan) failed"
echo "OK   domain_safety (ASan+UBSan+LSan)"

if "$cc_bin" "${cflags[@]}" -g -O1 -fno-omit-frame-pointer \
  -fsanitize=thread -DDAWN_DOMAIN_TEST_HOOKS \
  "${warn[@]}" -Wno-unused-function -I "$root/runtime/c" \
  -o "$work/domain_safety_tsan" \
  "$here/domain_safety.c" "$root/runtime/c/dawn_rt.c" \
  "$root/runtime/c/dawn_rt_domain.c" -lm 2>/dev/null; then
  tsan_cmd=("$work/domain_safety_tsan")
  if command -v setarch >/dev/null 2>&1; then
    tsan_cmd=(setarch "$(uname -m)" -R "${tsan_cmd[@]}")
  fi
  timeout "$run_timeout" env TSAN_OPTIONS=halt_on_error=1 \
    "${tsan_cmd[@]}" ||
    fail "domain_safety (TSan) failed"
  echo "OK   domain_safety (TSan)"
fi

# Scoped arena guard (Wave 2 R3) & std/shared compact snapshot / typed channel
# (Wave 2 R4) runtime safety checks under ASan+UBSan+LSan and 8-domain TSan.
"$cc_bin" "${cflags[@]}" -g -O1 -fno-omit-frame-pointer \
  -fsanitize=address,undefined -DDAWN_ARENA_TEST_HOOKS -DDAWN_OWN_CHECK \
  "${warn[@]}" -Wno-unused-function -I "$root/runtime/c" \
  -o "$work/arena_safety_asan" \
  "$here/arena_safety.c" "$root/runtime/c/dawn_rt.c" -lm ||
  fail "arena_safety (ASan+UBSan) did not compile"
timeout "$run_timeout" env ASAN_OPTIONS=detect_leaks=1 \
  UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1 \
  "$work/arena_safety_asan" ||
  fail "arena_safety (ASan+UBSan+LSan) failed"
echo "OK   arena_safety (ASan+UBSan+LSan)"

"$cc_bin" "${cflags[@]}" -g -O1 -fno-omit-frame-pointer \
  -fsanitize=address,undefined -DDAWN_DOMAIN_TEST_HOOKS \
  "${warn[@]}" -Wno-unused-function -I "$root/runtime/c" \
  -o "$work/shared_safety_asan" \
  "$here/shared_safety.c" "$root/runtime/c/dawn_rt.c" \
  "$root/runtime/c/dawn_rt_domain.c" -lm ||
  fail "shared_safety (ASan+UBSan) did not compile"
timeout "$run_timeout" env ASAN_OPTIONS=detect_leaks=1 \
  UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1 \
  "$work/shared_safety_asan" ||
  fail "shared_safety (ASan+UBSan+LSan) failed"
echo "OK   shared_safety (ASan+UBSan+LSan)"

if "$cc_bin" "${cflags[@]}" -g -O1 -fno-omit-frame-pointer \
  -fsanitize=thread -DDAWN_DOMAIN_TEST_HOOKS \
  "${warn[@]}" -Wno-unused-function -I "$root/runtime/c" \
  -o "$work/shared_safety_tsan" \
  "$here/shared_safety.c" "$root/runtime/c/dawn_rt.c" \
  "$root/runtime/c/dawn_rt_domain.c" -lm 2>/dev/null; then
  tsan_cmd=("$work/shared_safety_tsan")
  if command -v setarch >/dev/null 2>&1; then
    tsan_cmd=(setarch "$(uname -m)" -R "${tsan_cmd[@]}")
  fi
  timeout "$run_timeout" env TSAN_OPTIONS=halt_on_error=1 \
    "${tsan_cmd[@]}" ||
    fail "shared_safety (TSan) failed"
  echo "OK   shared_safety (TSan)"
fi

# End-to-end compiled Dawn verification: `domain_spawn` capturing an 8-byte
# `BytesView` (direct and nested inside a List) over a 16 MiB backing buffer
# must emit `cap_shapes` and transfer << 16 MiB (< 4096 B) under ASan+UBSan+LSan.
mkdir -p "$work/spawn_compact/src"
cat > "$work/spawn_compact/dawn.toml" <<'EOF'
schema = 1
name = "spawn_compact"

[native]
sources = ["src/probe.c"]
EOF
cat > "$work/spawn_compact/src/probe.c" <<'EOF'
#include <stdint.h>
#include "dawn_ffi.h"
extern uint64_t dawn_dom_last_spawn_wire_bytes(void);
int64_t DAWN_EXTERN(probe_last_spawn_wire_bytes)(void) {
  return (int64_t)dawn_dom_last_spawn_wire_bytes();
}
EOF
cat > "$work/spawn_compact/src/main.dawn" <<'EOF'
use std/bytes
use std/domain
use std/view

fn last_wire_bytes() -> Int !io = extern c "probe_last_spawn_wire_bytes"

fn spawn_generic[T: Sendable](x: T) -> Result[domain.DomainHandle, ForeignError] !domain.Domain =
  domain.domain_spawn(() => {
    let _ = x
    303
  })

fn spawn_list_generic[T: Sendable](xs: List[T]) -> Result[domain.DomainHandle, ForeignError] !domain.Domain =
  domain.domain_spawn(() => len(xs))

fn spawn_mixed_tuple[T: Sendable](v: view.BytesView, x: T) -> Result[domain.DomainHandle, ForeignError] !domain.Domain = {
  let pair: (view.BytesView, T) = (v, x)
  domain.domain_spawn(() => {
    let (a, _b) = pair
    if len(a) == 8 && view.at(a, 0) == 90 && view.at(a, 7) == 90 { 404 } else { -4 }
  })
}

pub fn main() -> Unit !io = {
  var big = bytes.utf8("ZZZZZZZZ")
  var big2 = bytes.utf8("YYYYYYYY")
  var k = 0
  while k < 21 {
    big = big ++ big
    big2 = big2 ++ big2
    k = k + 1
  }
  let v8 = view.slice(view.of(big), 8 * 1024 * 1024, 8 * 1024 * 1024 + 8)
  let v8_b = view.slice(view.of(big2), 4 * 1024 * 1024, 4 * 1024 * 1024 + 8)
  let vs = [v8]
  domain.with_domain_real(() => {
    let h1 = match domain.domain_spawn(() => {
      if len(v8) == 8 && view.at(v8, 0) == 90 && view.at(v8, 7) == 90 { 101 } else { -1 }
    }) {
      Ok(h) -> h
      Err(e) -> panic("spawn1: " ++ e.message)
    }
    let wb1 = last_wire_bytes()
    if wb1 <= 0 || wb1 >= 4096 {
      panic("direct BytesView spawn was not compacted: wire_bytes=" ++ to_string(wb1))
    }
    if domain.domain_join(h1) != Ok(101) { panic("join1 failed") }

    let h2 = match domain.domain_spawn(() => {
      let w = vs[0]
      if len(w) == 8 && view.at(w, 0) == 90 && view.at(w, 7) == 90 { 202 } else { -2 }
    }) {
      Ok(h) -> h
      Err(e) -> panic("spawn2: " ++ e.message)
    }
    let wb2 = last_wire_bytes()
    if wb2 <= 0 || wb2 >= 4096 {
      panic("List[BytesView] spawn was not compacted: wire_bytes=" ++ to_string(wb2))
    }
    if domain.domain_join(h2) != Ok(202) { panic("join2 failed") }

    let h3 = match spawn_generic(v8) {
      Ok(h) -> h
      Err(e) -> panic("spawn3: " ++ e.message)
    }
    let wb3 = last_wire_bytes()
    if wb3 <= 0 || wb3 >= 4096 {
      panic("generic T=BytesView spawn was not compacted: wire_bytes=" ++ to_string(wb3))
    }
    if domain.domain_join(h3) != Ok(303) { panic("join3 failed") }

    let h4 = match spawn_list_generic(vs) {
      Ok(h) -> h
      Err(e) -> panic("spawn4: " ++ e.message)
    }
    let wb4 = last_wire_bytes()
    if wb4 <= 0 || wb4 >= 4096 {
      panic("generic List[T=BytesView] spawn was not compacted: wire_bytes=" ++ to_string(wb4))
    }
    if domain.domain_join(h4) != Ok(1) { panic("join4 failed") }

    let h5 = match spawn_mixed_tuple(v8, v8_b) {
      Ok(h) -> h
      Err(e) -> panic("spawn5: " ++ e.message)
    }
    let wb5 = last_wire_bytes()
    if wb5 <= 0 || wb5 >= 4096 {
      panic("mixed (BytesView, T=BytesView) tuple spawn was not compacted: wire_bytes=" ++ to_string(wb5))
    }
    if domain.domain_join(h5) != Ok(404) { panic("join5 failed") }
  })
}
EOF
dawn_emitc "$root" "$DAWNC" "$work/spawn_compact" -o "$work/spawn_compact.c"
"$cc_bin" "${cflags[@]}" -g -O1 -fno-omit-frame-pointer \
  -fsanitize=address,undefined \
  "${warn[@]}" -Wno-unused-function -Wno-parentheses-equality \
  -I "$root/runtime/c" -o "$work/spawn_compact_asan" \
  "$work/spawn_compact.c" "$work/spawn_compact/src/probe.c" \
  "$root/runtime/c/dawn_rt.c" "$root/runtime/c/dawn_rt_net_linux.c" \
  "$root/runtime/c/dawn_rt_domain.c" -lm ||
  fail "spawn_compact (ASan+UBSan) did not compile"
timeout "$run_timeout" env ASAN_OPTIONS=detect_leaks=1 \
  UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1 \
  "$work/spawn_compact_asan" ||
  fail "spawn_compact (ASan+UBSan+LSan) failed"
echo "OK   spawn_compact (compiled Dawn direct + generic + mixed-tuple BytesView, ASan+UBSan+LSan)"

# End-to-end compiled Dawn verification: module-level structured constants
# (`List[String]`, `List[(String, Int)]` tuples, `Record`, nested ADTs, and
# nested const dependencies) initialized concurrently by 4 worker domains
# before the root domain touches them must survive worker `domain_join()` slab
# teardown under both `-O2` (slab active) and ASan+UBSan+LSan (zero UAF, zero
# race, zero LSan leak).
cat > "$work/const_domain_slab.dawn" <<'EOF'
use std/domain
use std/map

type Leaf =
  | LTag(label: String, weight: Int)

type Entry = { key: String, value: Int }

type Node =
  | NPair(left: Leaf, right: Leaf, items: List[String], entry: Entry)

const C_TAGS: List[String] = ["alpha", "beta", "gamma", "delta"]
const C_LEAF_A: Leaf = LTag("first", 11)
const C_LEAF_B: Leaf = LTag("second", 22)
const C_ENTRY: Entry = Entry { key = "k1", value = 101 }
const C_NODE: Node = NPair(C_LEAF_A, C_LEAF_B, C_TAGS, C_ENTRY)
const C_NESTED: List[Node] = [C_NODE, C_NODE]
const C_PAIRS: List[(String, Int)] = [("k1", 101), ("k2", 202), ("k3", 303)]

fn verify_consts() -> Int = {
  let ok_tags = len(C_TAGS) == 4 && C_TAGS[0] == "alpha" && C_TAGS[3] == "delta"
  let ok_node = match C_NODE {
    NPair(LTag(a, wa), LTag(b, wb), xs, ent) ->
      a == "first" && wa == 11 && b == "second" && wb == 22 &&
      len(xs) == 4 && xs[2] == "gamma" && ent.key == "k1" && ent.value == 101
  }
  let ok_nested = len(C_NESTED) == 2 && match C_NESTED[1] {
    NPair(LTag(a, wa), _, xs, ent) ->
      a == "first" && wa == 11 && xs[1] == "beta" && ent.value == 101
  }
  var m: Map[String, Int] = map.empty()
  for pr in C_PAIRS {
    let (k, v) = pr
    m = map.insert(m, k, v)
  }
  let miss: Option[Int] = None
  let ok_map = map.get(m, "k1") == Some(101) && map.get(m, "k3") == Some(303) &&
    map.get(m, "missing") == miss
  if ok_tags && ok_node && ok_nested && ok_map { 42 } else { -1 }
}

pub fn main() -> Unit !io = {
  domain.with_domain_real(() => {
    var handles: List[domain.DomainHandle] = []
    var i = 0
    while i < 4 {
      match domain.domain_spawn(() => verify_consts()) {
        Ok(h) -> { handles = handles ++ [h] }
        Err(e) -> panic("spawn failed: " ++ e.message)
      }
      i = i + 1
    }
    for h in handles {
      if domain.domain_join(h) != Ok(42) { panic("worker join failed") }
    }
    # All 4 worker domains and their private slabs have been destroyed.
    if verify_consts() != 42 { panic("main post-join verify failed") }
    match domain.domain_spawn(() => verify_consts()) {
      Ok(h5) -> {
        if domain.domain_join(h5) != Ok(42) { panic("worker5 join failed") }
      }
      Err(e) -> panic("spawn5 failed: " ++ e.message)
    }
  })
}
EOF
dawn_emitc "$root" "$DAWNC" "$work/const_domain_slab.dawn" -o "$work/const_domain_slab.c"
"$cc_bin" "${cflags[@]}" -O2 \
  "${warn[@]}" -Wno-unused-function -Wno-parentheses-equality \
  -I "$root/runtime/c" -o "$work/const_domain_slab_o2" \
  "$work/const_domain_slab.c" \
  "$root/runtime/c/dawn_rt.c" "$root/runtime/c/dawn_rt_net_linux.c" \
  "$root/runtime/c/dawn_rt_domain.c" -lm ||
  fail "const_domain_slab (-O2) did not compile"
timeout "$run_timeout" "$work/const_domain_slab_o2" ||
  fail "const_domain_slab (-O2, slab active) failed"
echo "OK   const_domain_slab (compiled Dawn multi-domain const init, -O2 slab)"
"$cc_bin" "${cflags[@]}" -g -O1 -fno-omit-frame-pointer \
  -fsanitize=address,undefined \
  "${warn[@]}" -Wno-unused-function -Wno-parentheses-equality \
  -I "$root/runtime/c" -o "$work/const_domain_slab_asan" \
  "$work/const_domain_slab.c" \
  "$root/runtime/c/dawn_rt.c" "$root/runtime/c/dawn_rt_net_linux.c" \
  "$root/runtime/c/dawn_rt_domain.c" -lm ||
  fail "const_domain_slab (ASan+UBSan) did not compile"
timeout "$run_timeout" env ASAN_OPTIONS=detect_leaks=1 \
  UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1 \
  "$work/const_domain_slab_asan" ||
  fail "const_domain_slab (ASan+UBSan+LSan) failed"
echo "OK   const_domain_slab (compiled Dawn multi-domain const init, ASan+UBSan+LSan)"

echo "ctl-live contract ok"
