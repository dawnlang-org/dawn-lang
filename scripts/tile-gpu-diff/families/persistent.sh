# GPU layer-2 persistent family runner (sourced by scripts/tile-gpu-diff/run.sh).
# shellcheck shell=bash
# shellcheck disable=SC2016,SC2154

n20_verify_refuse() { # kernel_tilebc, expect_diag
  local tbc="$1" diag="$2" rc=0
  "$tileiras" --gpu-name "$gpu_name" -o "$work/n20-refuse.cubin" "$tbc" > "$work/n20-refuse.log" 2>&1 || rc=$?
  [ "$rc" = 5 ] && grep -Fq "$diag" "$work/n20-refuse.log" || {
    cat "$work/n20-refuse.log" >&2
    fail "persistent arch-floor: expected rc=5 ($diag) on $gpu_name for $tbc, got rc=$rc"
  }
}
# N20: Persistent Tile Scheduling + Group-M L2 Swizzle + EntryHints (BF16,
# MoE, FP8 Block-Scaled sm_90+, OCP MXFP8 sm_100).
n20_arch_num="${gpu_name#sm_}"
if [ "$n20_arch_num" -lt 90 ]; then
  n20_verify_refuse "$golden/n20_fp8blk_swiz_sm100.tilebc" "unsupported type 'f8E4M3FN'"
  n20_verify_refuse "$golden/n20_mxfp8_pers_sm100.tilebc" "unsupported type 'f8E4M3FN'"
elif [ "$n20_arch_num" -lt 100 ]; then
  n20_verify_refuse "$golden/n20_mxfp8_pers_sm100.tilebc" "unsupported type 'f8E8M0FNU'"
fi
n20_record() { # output_dir
  local out="$1" count bc
  mkdir -p "$out"
  "$root/bin/dawn" run "$fam_proj" -- --n20-record "$gpu_name" "$out" > "$out/record.out" 2> "$out/record.err" ||
    { cat "$out/record.err" >&2; fail "n20_persistent recording failed"; }
  count="$(sed -n 's/^cases //p' "$out/record.out" | tail -n 1)"
  [ -n "$count" ] || fail "n20_persistent recording reported no case count"
  for bc in "$out"/*.tilebc; do
    assemble_golden "$(basename "$bc" .tilebc)" "$bc" "${bc%.tilebc}.cubin"
  done
}
build_native "$root/std" "$work/n20_pers.bin" "$here/persistent_diff.dawn"
n20_mutants=(
  n20-swizzle-drop-first-m n20-swizzle-ignore-tail-gm n20-swizzle-swap-div-rem
  n20-pers-double-step n20-pers-single-iter n20-pers-drop-k-loop
  n20-moe-wrong-expert-idx n20-moe-drop-swizzle-n
)
if [ "$n20_arch_num" -ge 90 ]; then
  n20_mutants+=(n20-fp8blk-drop-scale)
fi
if [ "$n20_arch_num" -ge 100 ]; then
  n20_mutants+=(n20-mxfp8-drop-scale-kb)
fi
for m in "${n20_mutants[@]}"; do
  mutate_family_proj persistent "$m" "$work/n20-$m-tree"
  n20_record "$work/n20-$m-out"
  rc=0
  device "$work/n20_pers.bin" "$gpu_name" "$work/n20-$m-out" "$work/n20-$m-out/record.out" > "$work/n20-$m-out/device.out" 2> "$work/n20-$m-out/device.err" || rc=$?
  cat "$work/n20-$m-out/device.out"
  [ "$rc" != 0 ] && [ "$(verdict_of "$work/n20-$m-out/device.out")" = fail ] ||
    { cat "$work/n20-$m-out/device.err" >&2; fail "$m stayed green on $gpu_name"; }
  case "$m" in
    n20-swizzle-drop-first-m)
      reds=("n20 bf16_tail_gm FAIL " "n20 moe_tail_swiz FAIL ")
      greens=() ;;
    n20-swizzle-ignore-tail-gm)
      reds=("n20 bf16_tail_gm FAIL " "n20 moe_tail_swiz FAIL ")
      greens=() ;;
    n20-swizzle-swap-div-rem)
      reds=("n20 bf16_exact_pers FAIL " "n20 bf16_tail_gm FAIL ")
      greens=() ;;
    n20-pers-double-step)
      reds=("n20 bf16_exact_pers FAIL " "n20 bf16_tail_gm FAIL ")
      greens=("n20 bf16_small_lt_sm PASS ") ;;
    n20-pers-single-iter)
      reds=("n20 bf16_exact_pers FAIL " "n20 bf16_tail_gm FAIL ")
      greens=("n20 bf16_small_lt_sm PASS ") ;;
    n20-pers-drop-k-loop)
      reds=("n20 bf16_exact_pers FAIL " "n20 bf16_tail_gm FAIL ")
      greens=() ;;
    n20-fp8blk-drop-scale)
      reds=("n20 fp8blk_exact_swiz FAIL " "n20 fp8blk_tail_swiz FAIL ")
      greens=("n20 bf16_exact_pers PASS ") ;;
    n20-mxfp8-drop-scale-kb)
      reds=("n20 mxfp8_exact_pers FAIL " "n20 mxfp8_tail_pers FAIL ")
      greens=("n20 bf16_exact_pers PASS ") ;;
    n20-moe-wrong-expert-idx)
      reds=("n20 moe_exact_swiz FAIL " "n20 moe_tail_swiz FAIL ")
      greens=("n20 bf16_exact_pers PASS ") ;;
    n20-moe-drop-swizzle-n)
      reds=("n20 moe_exact_swiz FAIL " "n20 moe_tail_swiz FAIL ")
      greens=("n20 bf16_exact_pers PASS ") ;;
  esac
  for want in "${reds[@]}"; do
    grep -q "^$want" "$work/n20-$m-out/device.out" || fail "$m missed $want"
  done
  for want in "${greens[@]}"; do
    grep -q "^$want" "$work/n20-$m-out/device.out" || fail "$m broke $want"
  done
  echo "PASS  mutant: $m (legal N20 cubin rejected by ${reds[0]})"
done
prepare_family_proj persistent
n20_record "$work/n20_pers"
rc=0
device "$work/n20_pers.bin" "$gpu_name" "$work/n20_pers" "$work/n20_pers/record.out" > "$work/n20_pers.out" 2> "$work/n20_pers.err" || rc=$?
cat "$work/n20_pers.out"
[ "$rc" = 0 ] && [ "$(verdict_of "$work/n20_pers.out")" = pass ] ||
  { cat "$work/n20_pers.err" >&2; fail "n20_persistent FP64 reference disagreed"; }
grep -Eq "^n20 bf16_exact_pers PASS diff=0 sent_bad=0 nonfin=0 max_err=0\.0 " "$work/n20_pers.out" ||
  fail "n20_persistent: bf16_exact_pers must be 0-ULP and bit-exact vs non-persistent baseline"
n20_pers_summary="$(sed -n 's/^tiers //p' "$work/n20_pers.out" | tail -n 1)"
echo "PASS  n20_persistent: Persistent + Group-M Swizzle oracle ($n20_pers_summary) verified on $gpu_name"

family_verdict=pass
family_summary="persistent:$n20_pers_summary asm=$asm_probe"
