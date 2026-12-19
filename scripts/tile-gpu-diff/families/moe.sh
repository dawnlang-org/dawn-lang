# GPU layer-2 moe family runner (sourced by scripts/tile-gpu-diff/run.sh).
# shellcheck shell=bash
# shellcheck disable=SC2016,SC2154

# N14: MoE Top-K Softmax Routing + Grouped GEMM + Weighted Combine (zero-atomic 3-kernel pipeline).
# Uses standalone L0-b scripts/tile-golden/families/moe/kernels.dawn via
# prepare_family_proj / mutate_family_proj.
moe_record() { # output_dir
  local out="$1" count bc
  mkdir -p "$out"
  "$root/bin/dawn" run "$fam_proj" -- --moe-record "$gpu_name" "$out" > "$out/record.out" 2> "$out/record.err" ||
    { cat "$out/record.err" >&2; fail "moe recording failed"; }
  count="$(sed -n 's/^suites //p' "$out/record.out" | tail -n 1)"
  [ -n "$count" ] || fail "moe recording reported no suite count"
  for bc in "$out"/*.tilebc; do
    assemble_golden "$(basename "$bc" .tilebc)" "$bc" "${bc%.tilebc}.cubin"
  done
}
build_native "$root/std" "$work/moe.bin" "$here/moe_diff.dawn"
for m in moe-route-drop-mask-out moe-route-bad-tie-break moe-route-drop-renorm \
  moe-route-pad-zero moe-route-drop-max-shift \
  moe-ggemm-ignore-expert moe-ggemm-ignore-sorted moe-ggemm-no-pad-sentinel moe-ggemm-bad-k-loop \
  moe-combine-drop-weight moe-combine-only-s0 moe-combine-wrong-slot; do
  mutate_family_proj moe "$m" "$work/moe-$m-tree"
  moe_record "$work/moe-$m-out"
  rc=0
  device "$work/moe.bin" "$gpu_name" "$work/moe-$m-out" "$work/moe-$m-out/record.out" > "$work/moe-$m-out/device.out" 2> "$work/moe-$m-out/device.err" || rc=$?
  cat "$work/moe-$m-out/device.out"
  [ "$rc" != 0 ] && [ "$(verdict_of "$work/moe-$m-out/device.out")" = fail ] ||
    { cat "$work/moe-$m-out/device.err" >&2; fail "$m stayed green on $gpu_name"; }
  case "$m" in
    moe-route-drop-mask-out)
      reds=("moe m_mixtral_f32 tie-break-exact" "moe m_mixtral_f32 general-mixtral")
      greens=("moe m_k1_f16 general-k1-f16") ;;
    moe-route-bad-tie-break)
      reds=("moe m_mixtral_f32 tie-break-exact" "moe m_tail_e12_f32 neg-logits-e12")
      greens=("moe m_mixtral_f32 skewed-unbalanced" "moe m_k1_f16 general-k1-f16") ;;
    moe-route-drop-renorm)
      reds=("moe m_mixtral_f32 tie-break-exact" "moe m_mixtral_f32 general-mixtral")
      greens=("moe m_tail_e12_f32 neg-logits-e12" "moe m_tail_e12_f32 tail-nonaligned") ;;
    moe-route-pad-zero)
      reds=("moe m_tail_e12_f32 neg-logits-e12")
      greens=("moe m_qwen_e64_bf16 general-qwen-e64-k8" "moe m_mixtral_f32 extreme-shift") ;;
    moe-route-drop-max-shift)
      reds=("moe m_mixtral_f32 extreme-shift")
      greens=("moe m_mixtral_f32 tie-break-exact") ;;
    moe-ggemm-ignore-expert)
      reds=("moe m_mixtral_f32 tie-break-exact" "moe m_mixtral_f32 skewed-unbalanced")
      greens=("moe m_mixtral_f32 extreme-shift") ;;
    moe-ggemm-ignore-sorted)
      reds=("moe m_mixtral_f32 skewed-unbalanced" "moe m_mixtral_f32 general-mixtral")
      greens=("moe m_mixtral_f32 extreme-shift") ;;
    moe-ggemm-no-pad-sentinel)
      reds=("moe m_mixtral_f32 skewed-unbalanced")
      greens=() ;;
    moe-ggemm-bad-k-loop)
      reds=("moe m_tail_e12_f32 tail-nonaligned" "moe m_mixtral_f32 general-mixtral")
      greens=("moe m_k1_f16 general-k1-f16") ;;
    moe-combine-drop-weight)
      reds=("moe m_mixtral_f32 tie-break-exact" "moe m_mixtral_f32 general-mixtral")
      greens=("moe m_k1_f16 general-k1-f16") ;;
    moe-combine-only-s0)
      reds=("moe m_mixtral_f32 tie-break-exact" "moe m_mixtral_f32 general-mixtral")
      greens=("moe m_k1_f16 general-k1-f16" "moe m_mixtral_f32 extreme-shift") ;;
    moe-combine-wrong-slot)
      reds=("moe m_mixtral_f32 tie-break-exact" "moe m_mixtral_f32 general-mixtral")
      greens=("moe m_mixtral_f32 extreme-shift") ;;
  esac
  for want in "${reds[@]}"; do
    grep -q "^FAIL $want " "$work/moe-$m-out/device.out" || fail "$m missed $want"
  done
  for want in "${greens[@]}"; do
    grep -q "^PASS $want " "$work/moe-$m-out/device.out" || fail "$m broke $want"
  done
  echo "PASS  mutant: $m (legal MoE cubin rejected by ${reds[0]})"
done
prepare_family_proj moe
moe_record "$work/moe"
rc=0
device "$work/moe.bin" "$gpu_name" "$work/moe" "$work/moe/record.out" > "$work/moe.out" 2> "$work/moe.err" || rc=$?
cat "$work/moe.out"
[ "$rc" = 0 ] && [ "$(verdict_of "$work/moe.out")" = pass ] ||
  { cat "$work/moe.err" >&2; fail "moe independent reference disagreed"; }
grep -Eq "^PASS moe m_mixtral_f32 tie-break-exact different=0 sentinel=0 nonfinite=0 max-error=0\.0 " "$work/moe.out" ||
  fail "moe: tie-break-exact must be 0-ULP and bit-exact deterministic"
echo "PASS  moe: MoE Top-K + Grouped GEMM + Combine oracle ($(sed -n 's/^tiers //p' "$work/moe.out" | tail -n 1)) verified on $gpu_name"
family_verdict=pass
family_summary="moe:$(sed -n 's/^tiers //p' "$work/moe.out" | tail -n 1) asm=$asm_probe o0=-"
