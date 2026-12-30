#!/usr/bin/env bash
# Contract gate for persistent module-level incremental check cache (v2/mod-check,
# docs/mod-check-cache-design.md).
#
# Verifies:
#   0. Cold vs warm build produces byte-identical native binaries (B_cold == B_warm)
#      and populates .dmc cache entries under $DAWN_CACHE_DIR/v2/mod-check/.
#   1. Mutation #1: changing a pub fn signature invalidates downstream callers.
#   2. Mutation #2: changing a private helper that flips FreezeSummary invalidates
#      downstream callers under scoped handlers.
#   3. Mutation #3: changing a cross-module comptime-read fn body (same signature)
#      invalidates the downstream comptime consumer.
#   4. Mutation #4: changing a cross-module comptime-read private const (same
#      signature) invalidates the downstream comptime consumer.
#   5. Mutation #5: changing a fn default parameter expression ($default$k) updates
#      downstream callers (both runtime and comptime).
#   6. Mutation #6: changing a pub opaque type's underlying target (Option[T] ->
#      domain.Chan[T] with identical derive Sendable) invalidates downstream
#      Sendable cycle checks.
#   7. Mutation #7: adding a conflicting impl is rejected by global coherence even
#      when the first declaring module hits v2/mod-check cache.
#   8. Mutation #8: truncating and corrupting .dmc files fails closed silently and
#      produces byte-identical native output.
#   9. Companion .test.dawn edits keep the main module cached while updating test
#      behavior cleanly.
#  10. Lazy ct_world hydration closes over transitive deps + trait defaults in
#      topological order when an unrelated comptime module misses cache first.
#  11. Shared DAWN_CACHE_DIR across two directories reuses .dmc hits cleanly and
#      rewrites src_path so diagnostics never leak the original checkout path.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
dawn_bin="${DAWN_MOD_CACHE_BIN:-$root/bin/dawn}"
work=$(mktemp -d "${TMPDIR:-/tmp}/mod-cache-contract.XXXXXX")
trap 'rm -rf "$work"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

# Ensure DAWN_NO_CACHE is not inherited so v2/mod-check is active unless explicitly disabled.
unset DAWN_NO_CACHE || true
export DAWN_CC_JOBS="${DAWN_CC_JOBS:-2}"

dmc_count() {
  local dir=$1
  find "$dir/v2/mod-check" -name '*.dmc' 2>/dev/null | wc -l | tr -d ' '
}

# ---- 0. Byte-identical B_cold == B_warm + .dmc population ----
proj0="$work/proj0"
cache0="$work/cache0"
mkdir -p "$proj0/src" "$cache0"
cat > "$proj0/dawn.toml" <<'EOF'
schema = 1
name = "mod_cache_p0"
EOF
cat > "$proj0/src/math.dawn" <<'EOF'
pub const SCALE: Int = 7
pub fn compute(x: Int, step: Int = 3) -> Int = x * SCALE + step
EOF
cat > "$proj0/src/main.dawn" <<'EOF'
use std/float
use math
const BASE: Int = comptime { math.compute(5) }
pub fn main() -> Unit !io = {
  let inf_ok = float.INFINITY > 0.0
  let bonus = if inf_ok { math.SCALE } else { 0 }
  println(to_string(BASE + math.compute(2) + bonus))
}
EOF

DAWN_NO_CACHE=1 "$dawn_bin" build "$proj0" -o "$work/b_cold" >/dev/null
"$work/b_cold" > "$work/out_cold"
[ "$(cat "$work/out_cold")" = "62" ] || fail "unexpected cold output: $(cat "$work/out_cold")"

# Populate v2/mod-check via check, then clear v1/check and build warm.
DAWN_CACHE_DIR="$cache0" "$dawn_bin" check "$proj0" >/dev/null
cnt0=$(dmc_count "$cache0")
[ "$cnt0" -ge 2 ] || fail "expected >= 2 .dmc files after check, got $cnt0"
rm -rf "$cache0/v1"
DAWN_CACHE_DIR="$cache0" "$dawn_bin" build "$proj0" -o "$work/b_warm" >/dev/null
cmp -s "$work/b_cold" "$work/b_warm" || fail "B_cold != B_warm"
"$work/b_warm" > "$work/out_warm"
cmp -s "$work/out_cold" "$work/out_warm" || fail "warm output != cold output"
pass "0. B_cold == B_warm byte-identical ($cnt0 .dmc entries)"

# ---- 1. Mutation #1: pub fn signature change ----
proj1="$work/proj1"
cache1="$work/cache1"
mkdir -p "$proj1/src" "$cache1"
cat > "$proj1/dawn.toml" <<'EOF'
schema = 1
name = "mut1"
EOF
cat > "$proj1/src/lib.dawn" <<'EOF'
pub fn answer() -> Int = 42
EOF
cat > "$proj1/src/main.dawn" <<'EOF'
use lib
pub fn main() -> Unit !io = println(to_string(lib.answer() + 1))
EOF
DAWN_CACHE_DIR="$cache1" "$dawn_bin" check "$proj1" >/dev/null
[ "$(dmc_count "$cache1")" -ge 2 ] || fail "Mutation #1 expected >= 2 .dmc files before edit"
rm -rf "$cache1/v1"
cat > "$proj1/src/lib.dawn" <<'EOF'
pub fn answer() -> String = "42"
EOF
if DAWN_CACHE_DIR="$cache1" "$dawn_bin" check "$proj1" >"$work/m1.out" 2>"$work/m1.err"; then
  fail "Mutation #1 (pub fn signature change) falsely passed check"
fi
pass "1. Mutation #1 (pub fn signature change) caught"

# ---- 2. Mutation #2: fn body alters FreezeSummary ----
proj2="$work/proj2"
cache2="$work/cache2"
mkdir -p "$proj2/src" "$cache2"
cat > "$proj2/dawn.toml" <<'EOF'
schema = 1
name = "mut2"
EOF
cat > "$proj2/src/eff.dawn" <<'EOF'
pub effect Log { fn note(s: String) -> Unit }
pub ctl effect Yield { fn pause() -> Unit }
pub type Saved = { k: Option[fn(Unit) -> Saved] }
EOF
cat > "$proj2/src/mid.dawn" <<'EOF'
use eff.{Log, Saved, note}
fn priv_helper() -> Saved !Log = {
  note("ok")
  Saved { k = None }
}
pub fn run() -> Unit !Log = {
  let _ = priv_helper()
  ()
}
EOF
cat > "$proj2/src/main.dawn" <<'EOF'
use std/mem
use eff.{Log}
use mid
pub fn entry() -> Int = {
  with @s <- mem.with_mem()
  let buf = mem.new(1)
  with handle Log { note(_m) => mem.set(buf, 0, 1) }
  mid.run()
  mem.at(buf, 0)
}
pub fn main() -> Unit !io = println(to_string(entry()))
EOF
DAWN_CACHE_DIR="$cache2" "$dawn_bin" check "$proj2" >/dev/null
[ "$(dmc_count "$cache2")" -ge 2 ] || fail "Mutation #2 expected >= 2 .dmc files before edit"
rm -rf "$cache2/v1"
cat > "$proj2/src/mid.dawn" <<'EOF'
use eff.{Log, Yield, Saved, note, pause}
fn priv_helper() -> Saved !Log = {
  with handle Yield { pause() resume k => Saved { k = Some(k) } }
  pause()
  note("after")
  Saved { k = None }
}
pub fn run() -> Unit !Log = {
  let _ = priv_helper()
  ()
}
EOF
if DAWN_CACHE_DIR="$cache2" "$dawn_bin" check "$proj2" >"$work/m2.out" 2>"$work/m2.err"; then
  fail "Mutation #2 (FreezeSummary flip) falsely passed check"
fi
grep -q "may keep the \`Log\` handler alive after this call" "$work/m2.err" || \
  fail "Mutation #2 missing expected FreezeSummary diagnostic: $(cat "$work/m2.err")"
pass "2. Mutation #2 (FreezeSummary flip) caught"

# ---- 3. Mutation #3: cross-module comptime-read fn body ----
proj3="$work/proj3"
cache3="$work/cache3"
mkdir -p "$proj3/src" "$cache3"
cat > "$proj3/dawn.toml" <<'EOF'
schema = 1
name = "mut3"
EOF
cat > "$proj3/src/provider.dawn" <<'EOF'
pub fn magic() -> Int = 100
EOF
cat > "$proj3/src/main.dawn" <<'EOF'
use provider
const VAL: Int = comptime { provider.magic() + 5 }
pub fn main() -> Unit !io = println(to_string(VAL))
EOF
DAWN_CACHE_DIR="$cache3" "$dawn_bin" build "$proj3" -o "$work/m3_a" >/dev/null
[ "$("$work/m3_a")" = "105" ] || fail "Mutation #3 baseline expected 105"
[ "$(dmc_count "$cache3")" -ge 2 ] || fail "Mutation #3 expected >= 2 .dmc files before edit"
rm -rf "$cache3/v1"
cat > "$proj3/src/provider.dawn" <<'EOF'
pub fn magic() -> Int = 200
EOF
DAWN_CACHE_DIR="$cache3" "$dawn_bin" build "$proj3" -o "$work/m3_b" >/dev/null
[ "$("$work/m3_b")" = "205" ] || fail "Mutation #3 stale comptime value: got $("$work/m3_b"), want 205"
pass "3. Mutation #3 (cross-module comptime-read fn body) refreshed"

# ---- 4. Mutation #4: cross-module comptime-read private const ----
proj4="$work/proj4"
cache4="$work/cache4"
mkdir -p "$proj4/src" "$cache4"
cat > "$proj4/dawn.toml" <<'EOF'
schema = 1
name = "mut4"
EOF
cat > "$proj4/src/secret.dawn" <<'EOF'
const PRIV_SEED: Int = 11
pub fn read_seed() -> Int = PRIV_SEED * 3
EOF
cat > "$proj4/src/main.dawn" <<'EOF'
use secret
const DERIVED: Int = comptime { secret.read_seed() }
pub fn main() -> Unit !io = println(to_string(DERIVED))
EOF
DAWN_CACHE_DIR="$cache4" "$dawn_bin" build "$proj4" -o "$work/m4_a" >/dev/null
[ "$("$work/m4_a")" = "33" ] || fail "Mutation #4 baseline expected 33"
[ "$(dmc_count "$cache4")" -ge 2 ] || fail "Mutation #4 expected >= 2 .dmc files before edit"
rm -rf "$cache4/v1"
cat > "$proj4/src/secret.dawn" <<'EOF'
const PRIV_SEED: Int = 29
pub fn read_seed() -> Int = PRIV_SEED * 3
EOF
DAWN_CACHE_DIR="$cache4" "$dawn_bin" build "$proj4" -o "$work/m4_b" >/dev/null
[ "$("$work/m4_b")" = "87" ] || fail "Mutation #4 stale private const comptime value: got $("$work/m4_b"), want 87"
pass "4. Mutation #4 (cross-module comptime-read private const) refreshed"

# ---- 5. Mutation #5: fn default parameter ($default$k) ----
proj5="$work/proj5"
cache5="$work/cache5"
mkdir -p "$proj5/src" "$cache5"
cat > "$proj5/dawn.toml" <<'EOF'
schema = 1
name = "mut5"
EOF
cat > "$proj5/src/defaults.dawn" <<'EOF'
pub fn add_default(x: Int, delta: Int = 10) -> Int = x + delta
EOF
cat > "$proj5/src/main.dawn" <<'EOF'
use defaults
const CT_V: Int = comptime { defaults.add_default(5) }
pub fn main() -> Unit !io = println(to_string(CT_V) ++ ":" ++ to_string(defaults.add_default(5)))
EOF
DAWN_CACHE_DIR="$cache5" "$dawn_bin" build "$proj5" -o "$work/m5_a" >/dev/null
[ "$("$work/m5_a")" = "15:15" ] || fail "Mutation #5 baseline expected 15:15"
[ "$(dmc_count "$cache5")" -ge 2 ] || fail "Mutation #5 expected >= 2 .dmc files before edit"
rm -rf "$cache5/v1"
cat > "$proj5/src/defaults.dawn" <<'EOF'
pub fn add_default(x: Int, delta: Int = 40) -> Int = x + delta
EOF
DAWN_CACHE_DIR="$cache5" "$dawn_bin" build "$proj5" -o "$work/m5_b" >/dev/null
[ "$("$work/m5_b")" = "45:45" ] || fail "Mutation #5 stale default param: got $("$work/m5_b"), want 45:45"
pass "5. Mutation #5 (fn default parameter \$default\$k) refreshed"

# ---- 6. Mutation #6: opaque type underlying target ----
proj6="$work/proj6"
cache6="$work/cache6"
mkdir -p "$proj6/src" "$cache6"
cat > "$proj6/dawn.toml" <<'EOF'
schema = 1
name = "mut6"
EOF
cat > "$proj6/src/link.dawn" <<'EOF'
pub opaque type Link[T] = Option[T] derive Sendable
pub fn empty[T]() -> Link[T] = None
EOF
cat > "$proj6/src/main.dawn" <<'EOF'
use link.{Link}
pub type Node = { next: Option[Link[Node]] } derive Sendable
pub fn main() -> Unit !io = println("ok")
EOF
DAWN_CACHE_DIR="$cache6" "$dawn_bin" check "$proj6" >/dev/null
[ "$(dmc_count "$cache6")" -ge 2 ] || fail "Mutation #6 expected >= 2 .dmc files before edit"
rm -rf "$cache6/v1"
cat > "$proj6/src/link.dawn" <<'EOF'
use std/domain
pub opaque type Link[T] = domain.Chan[T] derive Sendable
EOF
if DAWN_CACHE_DIR="$cache6" "$dawn_bin" check "$proj6" >"$work/m6.out" 2>"$work/m6.err"; then
  fail "Mutation #6 (opaque type underlying target) falsely passed Sendable check"
fi
pass "6. Mutation #6 (opaque type underlying target -> Sendable cycle) caught"

# ---- 7. Mutation #7: cached impl replay + conflicting impl coherence rejection ----
proj7="$work/proj7"
cache7="$work/cache7"
mkdir -p "$proj7/src" "$cache7"
cat > "$proj7/dawn.toml" <<'EOF'
schema = 1
name = "mut7"
EOF
cat > "$proj7/src/boxed.dawn" <<'EOF'
pub type Boxed = { v: Int }
impl Show[Boxed] { fn show(x: Boxed) -> String = "boxed:" ++ to_string(x.v) }
EOF
cat > "$proj7/src/main.dawn" <<'EOF'
use boxed.{Boxed}
pub fn main() -> Unit !io = println(show(Boxed { v = 3 }))
EOF
DAWN_CACHE_DIR="$cache7" "$dawn_bin" build "$proj7" -o "$work/m7_ok" >/dev/null
[ "$("$work/m7_ok")" = "boxed:3" ] || fail "Mutation #7 baseline expected boxed:3"
[ "$(dmc_count "$cache7")" -ge 2 ] || fail "Mutation #7 expected >= 2 .dmc files before edit"
rm -rf "$cache7/v1"
# 7a: warm main.dawn edit still sees cached boxed.dawn's impl Show[Boxed].
cat > "$proj7/src/main.dawn" <<'EOF'
use boxed.{Boxed}
pub fn main() -> Unit !io = println(show(Boxed { v = 9 }))
EOF
DAWN_CACHE_DIR="$cache7" "$dawn_bin" build "$proj7" -o "$work/m7_warm" >/dev/null
[ "$("$work/m7_warm")" = "boxed:9" ] || fail "Mutation #7a warm impl replay expected boxed:9"
# 7b: adding a conflicting impl (derive Show + impl Show[Boxed]) is rejected by coherence.
rm -rf "$cache7/v1"
cat > "$proj7/src/boxed.dawn" <<'EOF'
pub type Boxed = { v: Int } derive Show
impl Show[Boxed] { fn show(x: Boxed) -> String = "boxed:" ++ to_string(x.v) }
EOF
if DAWN_CACHE_DIR="$cache7" "$dawn_bin" check "$proj7" >"$work/m7.out" 2>"$work/m7.err"; then
  fail "Mutation #7 (conflicting impl) falsely passed global coherence check"
fi
grep -q "duplicate impl" "$work/m7.err" || \
  fail "Mutation #7 missing expected duplicate impl diagnostic: $(cat "$work/m7.err")"
pass "7. Mutation #7 (cached impl replay + conflicting impl coherence) caught"

# ---- 8. Mutation #8: truncated and bit-flipped .dmc fails closed ----
cache8="$work/cache8"
cp -r "$cache0" "$cache8"
rm -rf "$cache8/v1"
python3 - "$cache8/v2/mod-check" <<'PY'
import glob, os, sys
files = sorted(glob.glob(os.path.join(sys.argv[1], "*", "*.dmc")))
assert len(files) >= 2, f"expected >=2 dmc files, got {len(files)}"
# Truncate the first .dmc file and flip a byte in the second .dmc file.
with open(files[0], "rb") as f:
    b0 = f.read()
with open(files[0], "wb") as f:
    f.write(b0[:max(1, len(b0) // 2)])
with open(files[1], "rb") as f:
    b1 = bytearray(f.read())
b1[14] ^= 0xFF
with open(files[1], "wb") as f:
    f.write(b1)
PY
DAWN_CACHE_DIR="$cache8" "$dawn_bin" check "$proj0" >/dev/null
DAWN_CACHE_DIR="$cache8" "$dawn_bin" build "$proj0" -o "$work/b_corrupt" >/dev/null
cmp -s "$work/b_cold" "$work/b_corrupt" || fail "Mutation #8 corrupt fallback output != B_cold"
pass "8. Mutation #8 (truncated/corrupted .dmc fail-closed) produces byte-identical B_cold"

# ---- 9. Companion .test.dawn white-box caching & isolation ----
proj9="$work/proj9"
cache9="$work/cache9"
mkdir -p "$proj9/src" "$cache9"
cat > "$proj9/dawn.toml" <<'EOF'
schema = 1
name = "mut9"
EOF
cat > "$proj9/src/calc.dawn" <<'EOF'
fn secret_add(a: Int, b: Int) -> Int = a + b
pub fn pub_calc(x: Int) -> Int = secret_add(x, 1)
EOF
cat > "$proj9/src/calc.test.dawn" <<'EOF'
test "white-box private fn ok" {
  assert secret_add(2, 3) == 5
}
EOF
DAWN_CACHE_DIR="$cache9" "$dawn_bin" test "$proj9" >/dev/null
cnt9_dmc_before=$(dmc_count "$cache9")
[ "$cnt9_dmc_before" -ge 1 ] || fail "expected >= 1 .dmc after companion test"
cat > "$proj9/src/calc.test.dawn" <<'EOF'
test "white-box private fn failing edit" {
  assert secret_add(2, 3) == 999
}
EOF
if DAWN_CACHE_DIR="$cache9" "$dawn_bin" test "$proj9" >"$work/m9.out" 2>"$work/m9.err"; then
  fail "Companion edit failing assertion falsely passed dawn test"
fi
cnt9_dmc_after=$(dmc_count "$cache9")
[ "$cnt9_dmc_after" = "$cnt9_dmc_before" ] || fail "Companion edit unexpectedly rewrote main .dmc count ($cnt9_dmc_before -> $cnt9_dmc_after)"
pass "9. Companion .test.dawn edit preserves main .dmc while updating test outcome"

# ---- 10. Lazy ct_world hydration order & transitive closure (P0-1 regression) ----
proj10="$work/proj10"
cache10="$work/cache10"
mkdir -p "$proj10/src" "$cache10"
cat > "$proj10/dawn.toml" <<'EOF'
schema = 1
name = "mut10"
EOF
cat > "$proj10/src/a.dawn" <<'EOF'
pub fn f(comptime n: Int, x: Int) -> Int = x + n
EOF
cat > "$proj10/src/b.dawn" <<'EOF'
use a
pub type Tag = { v: Int }
impl Show[Tag] { fn show(t: Tag) -> String = "tag:" ++ to_string(t.v) }
pub fn g(x: Int) -> Int = a.f(10, x)
EOF
cat > "$proj10/src/b2_trait.dawn" <<'EOF'
use a
pub trait Extra[T] {
  fn extra(x: T) -> Int = a.f(30, 2)
}
EOF
cat > "$proj10/src/c_indep.dawn" <<'EOF'
pub const X_VAL: Int = comptime { 3 + 4 }
EOF
cat > "$proj10/src/main.dawn" <<'EOF'
use b
use b2_trait.{Extra, extra}
use c_indep
type LocalTag = { v: Int }
impl Extra[LocalTag] {}
const V: Int = comptime { b.g(5) + extra(LocalTag { v = 1 }) + c_indep.X_VAL }
pub fn main() -> Unit !io = println(to_string(V))
EOF
DAWN_CACHE_DIR="$cache10" "$dawn_bin" check "$proj10" >/dev/null
cnt10=$(dmc_count "$cache10")
[ "$cnt10" -ge 5 ] || fail "Case 10 expected >= 5 .dmc files after cold check, got $cnt10"
rm -rf "$cache10/v1"
# Edit independent comptime module c_indep (topo-before main) AND main:
# c_indep triggers lazy hydration first; a MUST be hydrated strictly before b
# and b2_trait so cross-module comptime specializations stay materialized.
cat > "$proj10/src/c_indep.dawn" <<'EOF'
pub const X_VAL: Int = comptime { 3 + 5 }
EOF
cat > "$proj10/src/main.dawn" <<'EOF'
use b
use b2_trait.{Extra, extra}
use c_indep
type LocalTag = { v: Int }
impl Extra[LocalTag] {}
const V: Int = comptime { b.g(6) + extra(LocalTag { v = 1 }) + c_indep.X_VAL }
pub fn main() -> Unit !io = println(to_string(V))
EOF
DAWN_CACHE_DIR="$cache10" "$dawn_bin" check "$proj10" >/dev/null
DAWN_NO_CACHE=1 "$dawn_bin" build "$proj10" -o "$work/p10_cold" >/dev/null
rm -rf "$cache10/v1"
DAWN_CACHE_DIR="$cache10" "$dawn_bin" build "$proj10" -o "$work/p10_warm" >/dev/null
[ "$("$work/p10_cold")" = "56" ] || fail "Case 10 cold expected 56, got $("$work/p10_cold")"
[ "$("$work/p10_warm")" = "56" ] || fail "Case 10 warm expected 56, got $("$work/p10_warm")"
cmp -s "$work/p10_cold" "$work/p10_warm" || fail "Case 10 B_cold != B_warm"
pass "10. Lazy ct_world hydration preserves cross-module comptime specs & trait defaults ($cnt10 .dmc entries)"

# ---- 11. Shared DAWN_CACHE_DIR across two directories rewrites src_path (P1-1) ----
proj11a="$work/dirA_sentinel/proj11"
proj11b="$work/dirB_target/proj11"
cache11="$work/cache11"
mkdir -p "$proj11a/src" "$cache11"
cat > "$proj11a/dawn.toml" <<'EOF'
schema = 1
name = "mut11"
EOF
cat > "$proj11a/src/tr.dawn" <<'EOF'
pub trait Tag[T] { fn tag(x: T) -> Int }
pub type Item = { v: Int }
impl Tag[Item] { fn tag(x: Item) -> Int = x.v }
EOF
cat > "$proj11a/src/main.dawn" <<'EOF'
use tr.{Item, tag}
pub fn main() -> Unit !io = println(to_string(tag(Item { v = 7 })))
EOF
DAWN_CACHE_DIR="$cache11" "$dawn_bin" check "$proj11a" >/dev/null
cnt11_a=$(dmc_count "$cache11")
[ "$cnt11_a" -ge 2 ] || fail "Case 11 expected >= 2 .dmc files after dirA check, got $cnt11_a"
mkdir -p "$work/dirB_target"
cp -r "$proj11a" "$proj11b"
rm -rf "$cache11/v1"
DAWN_CACHE_DIR="$cache11" "$dawn_bin" check "$proj11b" >/dev/null
cnt11_b=$(dmc_count "$cache11")
[ "$cnt11_b" = "$cnt11_a" ] || fail "Case 11 cross-directory check missed cache ($cnt11_a -> $cnt11_b .dmc files)"
rm -rf "$cache11/v1"
DAWN_CACHE_DIR="$cache11" "$dawn_bin" build "$proj11b" -o "$work/p11_b" >/dev/null
[ "$("$work/p11_b")" = "7" ] || fail "Case 11 dirB output expected 7, got $("$work/p11_b")"
# Trigger a diagnostic in dirB against cached tr.dawn and verify dirA path never leaks.
cat > "$proj11b/src/main.dawn" <<'EOF'
use tr.{Tag, Item}
impl Tag[Item] { fn tag(x: Item) -> Int = x.v + 1 }
pub fn main() -> Unit !io = println("bad")
EOF
rm -rf "$cache11/v1"
if DAWN_CACHE_DIR="$cache11" "$dawn_bin" check "$proj11b" >"$work/m11.out" 2>"$work/m11.err"; then
  fail "Case 11 invalid impl in dirB falsely passed check"
fi
if grep -q "dirA_sentinel" "$work/m11.err"; then
  fail "Case 11 leaked dirA path in dirB diagnostic: $(cat "$work/m11.err")"
fi
grep -q "dirB_target" "$work/m11.err" || fail "Case 11 diagnostic missing dirB path: $(cat "$work/m11.err")"
pass "11. Shared DAWN_CACHE_DIR across directories hits cleanly ($cnt11_b .dmc) with zero dirA src_path leakage"

echo "ALL MOD-CACHE CONTRACT CHECKS PASSED"
