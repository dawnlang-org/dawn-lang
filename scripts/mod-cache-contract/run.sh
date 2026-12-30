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

dmi_count() {
  local dir=$1
  find "$dir/v2/mod-ir" -name '*.dmi' 2>/dev/null | wc -l | tr -d ' '
}

dme_count() {
  local dir=$1
  find "$dir/v2/mod-ir" -name '*.dme' 2>/dev/null | wc -l | tr -d ' '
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

# ---- 12. Stage 2B-2 v2/mod-ir: .dmi + .dme population, emitc & ELF B_cold == B_warm == B_revert ----
proj12="$work/proj12"
cache12="$work/cache12"
mkdir -p "$proj12/src" "$cache12"
cat > "$proj12/dawn.toml" <<'EOF'
schema = 1
name = "mod_ir_p12"
EOF
cat > "$proj12/src/lib.dawn" <<'EOF'
pub fn compute(s: String, n: Int) -> Int = len(s) + n * 3
EOF
cat > "$proj12/src/main.dawn" <<'EOF'
use lib
pub fn main() -> Unit !io = println(to_string(lib.compute("dawn", 5)))
EOF
DAWN_NO_CACHE=1 "$dawn_bin" emitc "$proj12" -o "$work/p12_cold.c" >/dev/null
DAWN_NO_CACHE=1 "$dawn_bin" build "$proj12" -o "$work/p12_cold" >/dev/null
DAWN_CACHE_DIR="$cache12" "$dawn_bin" build "$proj12" -o "$work/p12_warm1" >/dev/null
dmi12=$(dmi_count "$cache12")
dme12=$(dme_count "$cache12")
[ "$dmi12" -ge 2 ] || fail "Case 12 expected >= 2 .dmi files, got $dmi12"
[ "$dme12" -ge 2 ] || fail "Case 12 expected >= 2 .dme files, got $dme12"
rm -rf "$cache12/v1"
DAWN_CACHE_DIR="$cache12" "$dawn_bin" emitc "$proj12" -o "$work/p12_warm.c" >/dev/null
DAWN_CACHE_DIR="$cache12" "$dawn_bin" build "$proj12" -o "$work/p12_warm2" >/dev/null
cmp -s "$work/p12_cold.c" "$work/p12_warm.c" || fail "Case 12 emitc C_cold != C_warm"
cmp -s "$work/p12_cold" "$work/p12_warm2" || fail "Case 12 ELF B_cold != B_warm"
# Edit 1 line and revert: verify byte-identical revert.
cat > "$proj12/src/main.dawn" <<'EOF'
use lib
pub fn main() -> Unit !io = println(to_string(lib.compute("dawn", 6)))
EOF
rm -rf "$cache12/v1"
DAWN_CACHE_DIR="$cache12" "$dawn_bin" build "$proj12" -o "$work/p12_edit" >/dev/null
[ "$("$work/p12_edit")" = "22" ] || fail "Case 12 edited output expected 22, got $("$work/p12_edit")"
cat > "$proj12/src/main.dawn" <<'EOF'
use lib
pub fn main() -> Unit !io = println(to_string(lib.compute("dawn", 5)))
EOF
rm -rf "$cache12/v1"
DAWN_CACHE_DIR="$cache12" "$dawn_bin" emitc "$proj12" -o "$work/p12_revert.c" >/dev/null
DAWN_CACHE_DIR="$cache12" "$dawn_bin" build "$proj12" -o "$work/p12_revert" >/dev/null
cmp -s "$work/p12_cold.c" "$work/p12_revert.c" || fail "Case 12 C_cold != C_revert"
cmp -s "$work/p12_cold" "$work/p12_revert" || fail "Case 12 B_cold != B_revert"
pass "12. v2/mod-ir .dmi/.dme byte-identical B_cold == B_warm == B_revert ($dmi12 .dmi, $dme12 .dme)"

# ---- 13. Stage 2B-2 Mutation: cross-module borrow mode flip (CBorrowed -> COwned) ----
proj13="$work/proj13"
cache13="$work/cache13"
mkdir -p "$proj13/src" "$cache13"
cat > "$proj13/dawn.toml" <<'EOF'
schema = 1
name = "mod_ir_borrow"
EOF
cat > "$proj13/src/callee.dawn" <<'EOF'
pub fn inspect(s: String) -> Int = len(s)
EOF
cat > "$proj13/src/main.dawn" <<'EOF'
use callee
fn use_twice(a: String) -> Int = {
  let n = callee.inspect(a)
  n + len(a)
}
pub fn main() -> Unit !io = {
  let msg = "hello" ++ "_world"
  println(to_string(use_twice(msg)))
}
EOF
DAWN_CACHE_DIR="$cache13" "$dawn_bin" build "$proj13" -o "$work/p13_v1" >/dev/null
[ "$("$work/p13_v1")" = "22" ] || fail "Case 13 v1 expected 22, got $("$work/p13_v1")"
DAWN_CACHE_DIR="$cache13" "$dawn_bin" emitc "$proj13" -o "$work/p13_v1.c" >/dev/null
# Flip callee.inspect body to consume s (same pub fn signature -> same iface_hash & main dmi_key!).
cat > "$proj13/src/callee.dawn" <<'EOF'
type BoxStr = { v: String }
fn sink(b: BoxStr) -> Int = len(b.v)
pub fn inspect(s: String) -> Int = sink(BoxStr { v = s })
EOF
rm -rf "$cache13/v1"
DAWN_NO_CACHE=1 "$dawn_bin" emitc "$proj13" -o "$work/p13_v2_cold.c" >/dev/null
DAWN_NO_CACHE=1 "$dawn_bin" build "$proj13" -o "$work/p13_v2_cold" >/dev/null
DAWN_CACHE_DIR="$cache13" "$dawn_bin" emitc "$proj13" -o "$work/p13_v2_warm.c" >/dev/null
DAWN_CACHE_DIR="$cache13" "$dawn_bin" build "$proj13" -o "$work/p13_v2_warm" >/dev/null
cmp -s "$work/p13_v2_cold.c" "$work/p13_v2_warm.c" || fail "Case 13 borrow flip C_cold != C_warm"
cmp -s "$work/p13_v2_cold" "$work/p13_v2_warm" || fail "Case 13 borrow flip B_cold != B_warm"
if cmp -s "$work/p13_v1.c" "$work/p13_v2_warm.c"; then
  fail "Case 13 borrow flip produced unchanged C (expected dup at caller)"
fi
[ "$("$work/p13_v2_warm")" = "22" ] || fail "Case 13 v2 expected 22, got $("$work/p13_v2_warm")"
pass "13. v2/mod-ir cross-module borrow mode flip invalidates caller .dme cleanly (C_cold == C_warm)"

# ---- 14. Stage 2B-2 Mutation: cross-module quiet flag flip (quiet -> loud) ----
proj14="$work/proj14"
cache14="$work/cache14"
mkdir -p "$proj14/src" "$cache14"
cat > "$proj14/dawn.toml" <<'EOF'
schema = 1
name = "mod_ir_quiet"
EOF
cat > "$proj14/src/callee.dawn" <<'EOF'
pub fn step(x: Int) -> Int = x + 1
EOF
cat > "$proj14/src/main.dawn" <<'EOF'
use callee
type Pair = { a: String, b: Int }
fn caller(p: Pair) -> Int = callee.step(p.b)
pub fn main() -> Unit !io = {
  let p = Pair { a = "hi" ++ "!", b = 41 }
  println(to_string(caller(p)))
}
EOF
DAWN_CACHE_DIR="$cache14" "$dawn_bin" emitc "$proj14" -o "$work/p14_v1.c" >/dev/null
# Flip callee.step from quiet to loud (same signature -> same iface_hash & main dmi_key!).
cat > "$proj14/src/callee.dawn" <<'EOF'
pub fn step(x: Int) -> Int = if x < 0 { panic("neg") } else { x + 1 }
EOF
rm -rf "$cache14/v1"
DAWN_NO_CACHE=1 "$dawn_bin" emitc "$proj14" -o "$work/p14_v2_cold.c" >/dev/null
DAWN_NO_CACHE=1 "$dawn_bin" build "$proj14" -o "$work/p14_v2_cold" >/dev/null
DAWN_CACHE_DIR="$cache14" "$dawn_bin" emitc "$proj14" -o "$work/p14_v2_warm.c" >/dev/null
DAWN_CACHE_DIR="$cache14" "$dawn_bin" build "$proj14" -o "$work/p14_v2_warm" >/dev/null
cmp -s "$work/p14_v2_cold.c" "$work/p14_v2_warm.c" || fail "Case 14 quiet flip C_cold != C_warm"
cmp -s "$work/p14_v2_cold" "$work/p14_v2_warm" || fail "Case 14 quiet flip B_cold != B_warm"
if cmp -s "$work/p14_v1.c" "$work/p14_v2_warm.c"; then
  fail "Case 14 quiet flip produced unchanged C"
fi
[ "$("$work/p14_v2_warm")" = "42" ] || fail "Case 14 v2 expected 42, got $("$work/p14_v2_warm")"
pass "14. v2/mod-ir cross-module quiet flag flip invalidates caller .dme cleanly (C_cold == C_warm)"

# ---- 15. Stage 2B-2 Mutation: cross-module fn_shapes / musttail ABI flip ----
proj15="$work/proj15"
cache15="$work/cache15"
mkdir -p "$proj15/src" "$cache15"
cat > "$proj15/dawn.toml" <<'EOF'
schema = 1
name = "mod_ir_shape"
EOF
cat > "$proj15/src/callee.dawn" <<'EOF'
pub fn tail_op(x: Int) -> Int = x + 10
EOF
cat > "$proj15/src/main.dawn" <<'EOF'
use callee
fn wrap(x: Int) -> Int = callee.tail_op(x)
pub fn main() -> Unit !io = println(to_string(wrap(32)))
EOF
DAWN_CACHE_DIR="$cache15" "$dawn_bin" emitc "$proj15" -o "$work/p15_v1.c" >/dev/null
# Flip callee.tail_op return type to Never (removes it from fn_shapes -> drops musttail).
cat > "$proj15/src/callee.dawn" <<'EOF'
pub fn tail_op(x: Int) -> Never = panic("halt:" ++ to_string(x))
EOF
rm -rf "$cache15/v1"
DAWN_NO_CACHE=1 "$dawn_bin" emitc "$proj15" -o "$work/p15_v2_cold.c" >/dev/null
DAWN_CACHE_DIR="$cache15" "$dawn_bin" emitc "$proj15" -o "$work/p15_v2_warm.c" >/dev/null
cmp -s "$work/p15_v2_cold.c" "$work/p15_v2_warm.c" || fail "Case 15 fn_shapes flip C_cold != C_warm"
if cmp -s "$work/p15_v1.c" "$work/p15_v2_warm.c"; then
  fail "Case 15 fn_shapes flip produced unchanged C"
fi
pass "15. v2/mod-ir cross-module fn_shapes/musttail flip updates .dme cleanly (C_cold == C_warm)"

# ---- 16. Stage 2B-2 P1-1: cross-module $ct$ specialization isolated from base .dmi ----
proj16="$work/proj16"
cache16="$work/cache16"
mkdir -p "$proj16/src" "$cache16"
cat > "$proj16/dawn.toml" <<'EOF'
schema = 1
name = "mod_ir_ctspec"
EOF
cat > "$proj16/src/lib.dawn" <<'EOF'
pub fn base_add(x: Int) -> Int = x + 1
pub fn scale(comptime k: Int, x: Int) -> Int = {
  let f = (y: Int) => y * k
  f(x)
}
EOF
cat > "$proj16/src/main.dawn" <<'EOF'
use lib
pub fn main() -> Unit !io = println(to_string(lib.scale(3, 10) + lib.base_add(0)))
EOF
DAWN_CACHE_DIR="$cache16" "$dawn_bin" build "$proj16" -o "$work/p16_v1" >/dev/null
[ "$("$work/p16_v1")" = "31" ] || fail "Case 16 v1 expected 31, got $("$work/p16_v1")"
find "$cache16/v2/mod-ir" -name '*.dmi' | sort > "$work/p16_dmi_v1.txt"
# Add a second specialization lib.scale(7, 10) in main.dawn without touching lib.dawn.
cat > "$proj16/src/main.dawn" <<'EOF'
use lib
pub fn main() -> Unit !io = println(to_string(lib.scale(3, 10) + lib.scale(7, 10) + lib.base_add(0)))
EOF
rm -rf "$cache16/v1"
DAWN_NO_CACHE=1 "$dawn_bin" build "$proj16" -o "$work/p16_v2_cold" >/dev/null
DAWN_CACHE_DIR="$cache16" "$dawn_bin" build "$proj16" -o "$work/p16_v2_warm" >/dev/null
cmp -s "$work/p16_v2_cold" "$work/p16_v2_warm" || fail "Case 16 ct spec B_cold != B_warm"
[ "$("$work/p16_v2_warm")" = "101" ] || fail "Case 16 v2 expected 101, got $("$work/p16_v2_warm")"
find "$cache16/v2/mod-ir" -name '*.dmi' | sort > "$work/p16_dmi_v2.txt"
added_dmi=$(comm -13 "$work/p16_dmi_v1.txt" "$work/p16_dmi_v2.txt" | wc -l | tr -d ' ')
# Only main.dawn's .dmi + the 1 new scale$ct$<7> .dmi should be added (2 total); lib's base .dmi stays untouched!
[ "$added_dmi" -eq 2 ] || fail "Case 16 expected exactly 2 new .dmi entries (main + new spec), got $added_dmi"
pass "16. v2/mod-ir cross-module \$ct\$ specialization isolated from base .dmi (+$added_dmi .dmi, B_cold == B_warm)"

# ---- 17. Stage 2B-2 Fail-Closed: truncated/corrupted .dmi and .dme recover silently ----
proj17="$work/proj17"
cache17="$work/cache17"
mkdir -p "$proj17/src" "$cache17"
cat > "$proj17/dawn.toml" <<'EOF'
schema = 1
name = "mod_ir_corrupt"
EOF
cat > "$proj17/src/lib.dawn" <<'EOF'
pub fn triple(x: Int) -> Int = x * 3
EOF
cat > "$proj17/src/main.dawn" <<'EOF'
use lib
pub fn main() -> Unit !io = println(to_string(lib.triple(14)))
EOF
DAWN_NO_CACHE=1 "$dawn_bin" build "$proj17" -o "$work/p17_cold" >/dev/null
DAWN_CACHE_DIR="$cache17" "$dawn_bin" build "$proj17" -o "$work/p17_warm1" >/dev/null
# Truncate all .dmi files and corrupt all .dme files.
for f in $(find "$cache17/v2/mod-ir" -name '*.dmi'); do
  printf 'DMI2\x01\x00\x00\x00corrupt' > "$f"
done
for f in $(find "$cache17/v2/mod-ir" -name '*.dme'); do
  printf 'DME2\x01\x00\x00\x00corrupt' > "$f"
done
rm -rf "$cache17/v1"
DAWN_CACHE_DIR="$cache17" "$dawn_bin" build "$proj17" -o "$work/p17_recovered" >/dev/null
cmp -s "$work/p17_cold" "$work/p17_recovered" || fail "Case 17 corrupted .dmi/.dme recovery != B_cold"
[ "$("$work/p17_recovered")" = "42" ] || fail "Case 17 recovered output expected 42"
# Corrupt only .dmi Body bytes (keeping Header intact) while deleting .dme to force Body fail-closed re-lower.
for f in $(find "$cache17/v2/mod-ir" -name '*.dme'); do rm -f "$f"; done
python3 - "$cache17/v2/mod-ir" <<'PY'
import pathlib, sys
for p in pathlib.Path(sys.argv[1]).rglob("*.dmi"):
    b = bytearray(p.read_bytes())
    if len(b) > 8:
        b[-1] ^= 0xFF
        p.write_bytes(bytes(b))
PY
rm -rf "$cache17/v1"
DAWN_CACHE_DIR="$cache17" "$dawn_bin" build "$proj17" -o "$work/p17_body_recovered" >/dev/null
cmp -s "$work/p17_cold" "$work/p17_body_recovered" || fail "Case 17 corrupted .dmi body recovery != B_cold"
pass "17. v2/mod-ir truncated/corrupted .dmi (header & body) and .dme fail closed cleanly (B_cold == B_warm)"

# ---- 18. Stage 2B-2 Fail-Closed: corrupted .dmc Body + missing .dmi/.dme recovers cold on build & test ----
proj18="$work/proj18"
cache18="$work/cache18"
mkdir -p "$proj18/src" "$cache18"
cat > "$proj18/dawn.toml" <<'EOF'
schema = 1
name = "dmc_body_corrupt_2b2"
EOF
cat > "$proj18/src/lib.dawn" <<'EOF'
pub fn compute(x: Int) -> Int = x * 5 + 2
test "compute works" {
  assert compute(8) == 42
}
EOF
cat > "$proj18/src/main.dawn" <<'EOF'
use lib
pub fn main() -> Unit !io = println(to_string(lib.compute(8)))
EOF
DAWN_NO_CACHE=1 "$dawn_bin" build "$proj18" -o "$work/p18_cold" >/dev/null
DAWN_CACHE_DIR="$cache18" "$dawn_bin" build "$proj18" -o "$work/p18_warm_build" >/dev/null
DAWN_CACHE_DIR="$cache18" "$dawn_bin" test "$proj18" >/dev/null
# Flip 1 byte at the tail of every .dmc (Body section only, leaving Header intact)
# and remove .dmi/.dme + v1 so lazy hydration hits the corrupted .dmc body.
python3 - "$cache18/v2/mod-check" <<'PY'
import pathlib, sys
dmcs = list(pathlib.Path(sys.argv[1]).rglob("*.dmc"))
assert len(dmcs) >= 2, f"expected >=2 .dmc files, got {len(dmcs)}"
for p in dmcs:
    b = bytearray(p.read_bytes())
    assert len(b) > 64
    b[-1] ^= 0xFF
    p.write_bytes(bytes(b))
PY
rm -rf "$cache18/v2/mod-ir" "$cache18/v1"
DAWN_CACHE_DIR="$cache18" "$dawn_bin" build "$proj18" -o "$work/p18_recovered_build" >/dev/null
cmp -s "$work/p18_cold" "$work/p18_recovered_build" || fail "Case 18 corrupted .dmc body build recovery != B_cold"
[ "$("$work/p18_recovered_build")" = "42" ] || fail "Case 18 recovered build output expected 42"
# Exercise the same corrupted-.dmc-body fail-closed recovery on dawn test with its own fresh cache.
cache18t="$work/cache18_test"
mkdir -p "$cache18t"
DAWN_CACHE_DIR="$cache18t" "$dawn_bin" test "$proj18" >/dev/null
python3 - "$cache18t/v2/mod-check" <<'PY'
import pathlib, sys
dmcs = list(pathlib.Path(sys.argv[1]).rglob("*.dmc"))
assert len(dmcs) >= 2, f"expected >=2 .dmc files, got {len(dmcs)}"
for p in dmcs:
    b = bytearray(p.read_bytes())
    assert len(b) > 64
    b[-1] ^= 0xFF
    p.write_bytes(bytes(b))
PY
rm -rf "$cache18t/v2/mod-ir" "$cache18t/v1"
p18_test_out=$(DAWN_CACHE_DIR="$cache18t" "$dawn_bin" test "$proj18" 2>&1) || fail "Case 18 corrupted .dmc body test recovery failed: $p18_test_out"
printf '%s\n' "$p18_test_out" | grep -q "1 test(s) passed" || fail "Case 18 unexpected test output: $p18_test_out"
pass "18. Corrupted .dmc body with missing .dmi/.dme fails closed via cold re-analysis on build & test"

# ---- 19. Companion .test.dawn reading main module's cross-module comptime const invalidates cleanly ----
proj19="$work/proj19"
cache19="$work/cache19"
mkdir -p "$proj19/src" "$cache19"
cat > "$proj19/dawn.toml" <<'EOF'
schema = 1
name = "comp_ct_const_inval"
EOF
cat > "$proj19/src/other.dawn" <<'EOF'
pub fn secret() -> Int = 1
EOF
cat > "$proj19/src/foo.dawn" <<'EOF'
use other
pub const K: Int = comptime { other.secret() }
pub fn runtime_val() -> Int = other.secret()
EOF
cat > "$proj19/src/foo.test.dawn" <<'EOF'
test "companion observes refreshed cross-module comptime const" {
  assert K == runtime_val()
}
EOF
cat > "$proj19/src/main.dawn" <<'EOF'
use foo
pub fn main() -> Unit !io = println(to_string(foo.K))
EOF
p19_v1=$(DAWN_CACHE_DIR="$cache19" "$dawn_bin" test "$proj19" 2>&1) || fail "Case 19 v1 test failed: $p19_v1"
printf '%s\n' "$p19_v1" | grep -q "1 test(s) passed" || fail "Case 19 v1 unexpected output: $p19_v1"
# Mutate ONLY other.dawn's private function body (interface unchanged); foo.dawn and foo.test.dawn untouched.
cat > "$proj19/src/other.dawn" <<'EOF'
pub fn secret() -> Int = 2
EOF
p19_v2=$(DAWN_CACHE_DIR="$cache19" "$dawn_bin" test "$proj19" 2>&1) || fail "Case 19 v2 stale companion const regression: $p19_v2"
printf '%s\n' "$p19_v2" | grep -q "1 test(s) passed" || fail "Case 19 v2 unexpected output: $p19_v2"
pass "19. Companion .test.dawn refreshes .dmt/.dmi/.dme when main module cross-module comptime const changes"

echo "ALL MOD-CACHE CONTRACT CHECKS PASSED"
