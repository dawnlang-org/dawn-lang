# GPU layer-2 fp8_fa family runner (sourced by scripts/tile-gpu-diff/run.sh).
# shellcheck shell=bash
# shellcheck disable=SC2016,SC2154

# N19: FP8 (F8E4M3FN) GQA / Causal FlashAttention (arch_floor = sm_90).
fp8_fa_record() { # output_dir
  local out="$1" count bc
  mkdir -p "$out"
  "$root/bin/dawn" run "$fam_proj" -- --fp8-fa-record "$gpu_name" "$out" > "$out/record.out" 2> "$out/record.err" ||
    { cat "$out/record.err" >&2; fail "fp8_fa recording failed"; }
  count="$(sed -n 's/^cases //p' "$out/record.out" | tail -n 1)"
  [ -n "$count" ] || fail "fp8_fa recording reported no case count"
  for bc in "$out"/*.tilebc; do
    assemble_golden "$(basename "$bc" .tilebc)" "$bc" "${bc%.tilebc}.cubin"
  done
}
build_native "$root/std" "$work/fp8_fa.bin" "$here/fp8_fa_diff.dawn"
for m in fp8-fa-drop-qk-scale fp8-fa-drop-v-scale fp8-fa-drop-log2e \
  fp8-fa-drop-p-quant-scale fp8-fa-wrong-p-unscale fp8-fa-drop-causal-mask \
  fp8-fa-wrong-causal-align fp8-fa-drop-kv-len-mask fp8-fa-drop-gqa-group \
  fp8-fa-drop-alpha-rescale fp8-fa-drop-l-norm fp8-fa-swap-head-descales; do
  mutate_family_proj fp8_fa "$m" "$work/fp8-fa-$m-tree"
  fp8_fa_record "$work/fp8-fa-$m-out"
  rc=0
  device "$work/fp8_fa.bin" "$gpu_name" "$work/fp8-fa-$m-out" "$work/fp8-fa-$m-out/record.out" > "$work/fp8-fa-$m-out/device.out" 2> "$work/fp8-fa-$m-out/device.err" || rc=$?
  cat "$work/fp8-fa-$m-out/device.out"
  [ "$rc" != 0 ] && [ "$(verdict_of "$work/fp8-fa-$m-out/device.out")" = fail ] ||
    { cat "$work/fp8-fa-$m-out/device.err" >&2; fail "$m stayed green on $gpu_name"; }
  case "$m" in
    fp8-fa-drop-qk-scale)
      reds=("fp8_fa f_mha_d64_f32 e2-per-head-scales" "fp8_fa f_gqa_d128_bf16 gqa-d128-bf16")
      greens=("fp8_fa f_mha_d64_f32 e1-unit-scale") ;;
    fp8-fa-drop-v-scale)
      reds=("fp8_fa f_mha_d64_f32 e2-per-head-scales" "fp8_fa f_gqa_d128_bf16 gqa-d128-bf16")
      greens=("fp8_fa f_mha_d64_f32 e1-unit-scale") ;;
    fp8-fa-drop-log2e)
      reds=("fp8_fa f_mha_d64_f32 e2-per-head-scales" "fp8_fa f_longk_hopper14 e4-hopper14-longk" "fp8_fa f_small_prob_p256 e5-small-prob-p256")
      greens=("fp8_fa f_mha_d64_f32 e1-unit-scale") ;;
    fp8-fa-drop-p-quant-scale)
      reds=("fp8_fa f_small_prob_p256 e5-small-prob-p256")
      greens=("fp8_fa f_mha_d64_f32 e1-unit-scale" "fp8_fa f_gqa_d128_bf16 gqa-d128-bf16") ;;
    fp8-fa-wrong-p-unscale)
      reds=("fp8_fa f_mha_d64_f32 e1-unit-scale" "fp8_fa f_gqa_d128_bf16 gqa-d128-bf16")
      greens=() ;;
    fp8-fa-drop-causal-mask)
      reds=("fp8_fa f_causal_d128_bf16 causal-gqa-d128" "fp8_fa f_causal_sq_eq_kv causal-sq-eq-kv" "fp8_fa f_mqa_d64_f16 mqa-causal-f16")
      greens=("fp8_fa f_mha_d64_f32 e1-unit-scale" "fp8_fa f_gqa_d128_bf16 gqa-d128-bf16") ;;
    fp8-fa-wrong-causal-align)
      reds=("fp8_fa f_causal_d128_bf16 causal-gqa-d128" "fp8_fa f_mqa_d64_f16 mqa-causal-f16")
      greens=("fp8_fa f_causal_sq_eq_kv causal-sq-eq-kv" "fp8_fa f_mha_d64_f32 e1-unit-scale") ;;
    fp8-fa-drop-kv-len-mask)
      reds=("fp8_fa f_causal_d128_bf16 causal-gqa-d128" "fp8_fa f_tail_g3_f32 tail-g3-poison" "fp8_fa f_decode_sq1_bf16 decode-sq1-kv193")
      greens=("fp8_fa f_mha_d64_f32 e1-unit-scale" "fp8_fa f_causal_sq_eq_kv causal-sq-eq-kv") ;;
    fp8-fa-drop-gqa-group)
      reds=("fp8_fa f_gqa_d128_bf16 gqa-d128-bf16" "fp8_fa f_causal_d128_bf16 causal-gqa-d128" "fp8_fa f_tail_g3_f32 tail-g3-poison")
      greens=("fp8_fa f_mha_d64_f32 e1-unit-scale" "fp8_fa f_mqa_d64_f16 mqa-causal-f16") ;;
    fp8-fa-drop-alpha-rescale)
      reds=("fp8_fa f_causal_d128_bf16 causal-gqa-d128" "fp8_fa f_longk_hopper14 e4-hopper14-longk" "fp8_fa f_decode_sq1_bf16 decode-sq1-kv193")
      greens=("fp8_fa f_mha_d64_f32 e1-unit-scale" "fp8_fa f_mha_d64_f32 e2-per-head-scales") ;;
    fp8-fa-drop-l-norm)
      reds=("fp8_fa f_mha_d64_f32 e1-unit-scale" "fp8_fa f_gqa_d128_bf16 gqa-d128-bf16")
      greens=() ;;
    fp8-fa-swap-head-descales)
      reds=("fp8_fa f_mha_d64_f32 e2-per-head-scales" "fp8_fa f_gqa_d128_bf16 gqa-d128-bf16")
      greens=("fp8_fa f_mha_d64_f32 e1-unit-scale") ;;
  esac
  for want in "${reds[@]}"; do
    grep -q "^FAIL $want " "$work/fp8-fa-$m-out/device.out" || fail "$m missed $want"
  done
  for want in "${greens[@]}"; do
    grep -q "^PASS $want " "$work/fp8-fa-$m-out/device.out" || fail "$m broke $want"
  done
  echo "PASS  mutant: $m (legal FP8 FA cubin rejected by ${reds[0]})"
done
prepare_family_proj fp8_fa
fp8_fa_record "$work/fp8_fa"
rc=0
device "$work/fp8_fa.bin" "$gpu_name" "$work/fp8_fa" "$work/fp8_fa/record.out" > "$work/fp8_fa.out" 2> "$work/fp8_fa.err" || rc=$?
cat "$work/fp8_fa.out"
[ "$rc" = 0 ] && [ "$(verdict_of "$work/fp8_fa.out")" = pass ] ||
  { cat "$work/fp8_fa.err" >&2; fail "fp8_fa dual-path FP64 reference disagreed"; }
grep -Eq "^PASS fp8_fa f_mha_d64_f32 e1-unit-scale different=0 sentinel=0 nonfinite=0 max-error=0\.0 " "$work/fp8_fa.out" ||
  fail "fp8_fa: e1-unit-scale must be 0-ULP and bit-exact deterministic"
fp8_fa_summary="$(sed -n 's/^tiers //p' "$work/fp8_fa.out" | tail -n 1)"
echo "PASS  fp8_fa: FP8 GQA/Causal FlashAttention dual-path oracle ($fp8_fa_summary) verified on $gpu_name"
family_verdict=pass
family_summary="fp8_fa:$fp8_fa_summary asm=$asm_probe"
