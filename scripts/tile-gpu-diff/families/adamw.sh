# GPU layer-2 adamw family runner (sourced by scripts/tile-gpu-diff/run.sh).
# shellcheck shell=bash
# shellcheck disable=SC2016,SC2154

# N15: Fused Mixed-Precision AdamW Optimizer Step (trace6 + trace5 FP32).
# Uses standalone L0-b scripts/tile-golden/families/adamw/kernels.dawn via
# prepare_family_proj / mutate_family_proj.
adamw_record() { # output_dir
  local out="$1" count bc
  mkdir -p "$out"
  "$root/bin/dawn" run "$fam_proj" -- --adamw-record "$gpu_name" "$out" > "$out/record.out" 2> "$out/record.err" ||
    { cat "$out/record.err" >&2; fail "adamw recording failed"; }
  count="$(sed -n 's/^cases //p' "$out/record.out" | tail -n 1)"
  [ -n "$count" ] || fail "adamw recording reported no case count"
  for bc in "$out"/*.tilebc; do
    assemble_golden "$(basename "$bc" .tilebc)" "$bc" "${bc%.tilebc}.cubin"
  done
}
build_native "$root/std" "$work/adamw.bin" "$here/adamw_diff.dawn"
for m in adamw-drop-weight-decay adamw-coupled-l2 adamw-drop-bc1 adamw-drop-bc2 \
  adamw-drop-sqrt adamw-drop-eps adamw-drop-grad-scale adamw-swap-betas \
  adamw-skip-m-store adamw-skip-v-store adamw-skip-model-sync adamw-drop-tail-mask; do
  mutate_family_proj adamw "$m" "$work/adamw-$m-tree"
  adamw_record "$work/adamw-$m-out"
  rc=0
  device "$work/adamw.bin" "$gpu_name" "$work/adamw-$m-out" "$work/adamw-$m-out/record.out" > "$work/adamw-$m-out/device.out" 2> "$work/adamw-$m-out/device.err" || rc=$?
  cat "$work/adamw-$m-out/device.out"
  [ "$rc" != 0 ] && [ "$(verdict_of "$work/adamw-$m-out/device.out")" = fail ] ||
    { cat "$work/adamw-$m-out/device.err" >&2; fail "$m stayed green on $gpu_name"; }
  case "$m" in
    adamw-drop-weight-decay)
      reds=("adamw a_f32_n256 step1-f32" "adamw a_f32_n256 zero-grad-decay")
      greens=("adamw a_f32_n256 zero-wd-adam") ;;
    adamw-coupled-l2)
      reds=("adamw a_f32_n256 step1-f32" "adamw a_f32_n256 zero-grad-decay")
      greens=("adamw a_f32_n256 zero-wd-adam") ;;
    adamw-drop-bc1)
      reds=("adamw a_f32_n256 step1-f32" "adamw a_bf16_n1024 multistep-5")
      greens=("adamw a_f32_n256 zero-grad-decay") ;;
    adamw-drop-bc2)
      reds=("adamw a_f32_n256 step1-f32" "adamw a_bf16_n1024 multistep-5")
      greens=("adamw a_f32_n256 zero-grad-decay") ;;
    adamw-drop-sqrt)
      reds=("adamw a_f32_n256 step1-f32" "adamw a_bf16_n1024 multistep-5")
      greens=("adamw a_f32_n256 zero-grad-decay") ;;
    adamw-drop-eps)
      reds=("adamw a_f32_n256 zero-grad-decay")
      greens=() ;;
    adamw-drop-grad-scale)
      reds=("adamw a_bf16_tail_n777 tail-gs025" "adamw a_f16_n512 f16-multistep-3")
      greens=("adamw a_f32_n256 step1-f32" "adamw a_bf16_n1024 multistep-5") ;;
    adamw-swap-betas)
      reds=("adamw a_f32_n256 step1-f32" "adamw a_bf16_n1024 multistep-5")
      greens=("adamw a_f32_n256 zero-grad-decay") ;;
    adamw-skip-m-store)
      reds=("adamw a_f32_n256 step1-f32" "adamw a_bf16_n1024 multistep-5")
      greens=("adamw a_f32_n256 zero-grad-decay") ;;
    adamw-skip-v-store)
      reds=("adamw a_f32_n256 step1-f32" "adamw a_bf16_n1024 multistep-5")
      greens=("adamw a_f32_n256 zero-grad-decay") ;;
    adamw-skip-model-sync)
      reds=("adamw a_f32_n256 step1-f32" "adamw a_bf16_n1024 multistep-5")
      greens=("adamw a_fp32_5arg_n777 fp32-5arg-tail") ;;
    adamw-drop-tail-mask)
      reds=("adamw a_bf16_tail_n777 tail-gs025" "adamw a_bf16_f32g_n513 tail-plus1")
      greens=("adamw a_bf16_n1024 multistep-5") ;;
  esac
  for want in "${reds[@]}"; do
    grep -q "^FAIL $want " "$work/adamw-$m-out/device.out" || fail "$m missed $want"
  done
  for want in "${greens[@]}"; do
    grep -q "^PASS $want " "$work/adamw-$m-out/device.out" || fail "$m broke $want"
  done
  echo "PASS  mutant: $m (legal AdamW cubin rejected by ${reds[0]})"
done
prepare_family_proj adamw
adamw_record "$work/adamw"
rc=0
device "$work/adamw.bin" "$gpu_name" "$work/adamw" "$work/adamw/record.out" > "$work/adamw.out" 2> "$work/adamw.err" || rc=$?
cat "$work/adamw.out"
[ "$rc" = 0 ] && [ "$(verdict_of "$work/adamw.out")" = pass ] ||
  { cat "$work/adamw.err" >&2; fail "adamw independent reference disagreed"; }
echo "PASS  adamw: Fused Mixed-Precision AdamW oracle ($(sed -n 's/^tiers //p' "$work/adamw.out" | tail -n 1)) verified on $gpu_name"
family_verdict=pass
family_summary="adamw:$(sed -n 's/^tiers //p' "$work/adamw.out" | tail -n 1) asm=$asm_probe o0=-"
