# GPU layer-2 qknorm family runner (sourced by scripts/tile-gpu-diff/run.sh).
# shellcheck shell=bash
# shellcheck disable=SC2016,SC2154

# ---- N17: Fused QK-Norm + RoPE + Paged KV-Cache Append + N17->N11 Closed Loop
qknorm_record() { # output_dir
  local out="$1" count bc
  mkdir -p "$out"
  "$root/bin/dawn" run "$fam_proj" -- --qknorm-record "$gpu_name" "$out" > "$out/record.out" 2> "$out/record.err" ||
    { cat "$out/record.err" >&2; fail "qknorm recording failed"; }
  count="$(sed -n 's/^cases //p' "$out/record.out" | tail -n 1)"
  [ -n "$count" ] || fail "qknorm recording reported no case count"
  for bc in "$out"/*.tilebc; do
    assemble_golden "$(basename "$bc" .tilebc)" "$bc" "${bc%.tilebc}.cubin"
  done
}
build_native "$root/std" "$work/qknorm.bin" "$here/qknorm_diff.dawn"
for m in qknorm-drop-rmsnorm qknorm-drop-gamma qknorm-drop-gamma-offset qknorm-drop-eps \
  qknorm-rope-bad-sign qknorm-rope-swap-cos-sin qknorm-rope-wrong-layout qknorm-rope-ignore-pos \
  qknorm-drop-slot-guard qknorm-drop-v-plane-offset qknorm-swap-hkv-page-stride qknorm-norm-v-mistake; do
  mutate_family_proj qknorm "$m" "$work/qknorm-$m-tree"
  qknorm_record "$work/qknorm-$m-out"
  rc=0
  device "$work/qknorm.bin" "$gpu_name" "$work/qknorm-$m-out" "$work/qknorm-$m-out/record.out" > "$work/qknorm-$m-out/device.out" 2> "$work/qknorm-$m-out/device.err" || rc=$?
  cat "$work/qknorm-$m-out/device.out"
  [ "$rc" != 0 ] && [ "$(verdict_of "$work/qknorm-$m-out/device.out")" = fail ] ||
    { cat "$work/qknorm-$m-out/device.err" >&2; fail "$m stayed green on $gpu_name"; }
  case "$m" in
    qknorm-drop-rmsnorm)
      reds=("qknorm qn_exact_eps7 exact-eps7" "qknorm qn_q_qwen3 q-qwen3-d128" "qknorm qn_kv_qwen3 kv-qwen3-p16")
      greens=() ;;
    qknorm-drop-gamma)
      reds=("qknorm qn_exact_eps7 exact-eps7" "qknorm qn_q_qwen3 q-qwen3-d128" "qknorm qn_kv_qwen3 kv-qwen3-p16")
      greens=() ;;
    qknorm-drop-gamma-offset)
      reds=("qknorm qn_q_gemma_bh4 q-gemma-bh4" "qknorm qn_kv_gemma3 kv-gemma3-d256")
      greens=("qknorm qn_exact_eps7 exact-eps7" "qknorm qn_q_qwen3 q-qwen3-d128" "qknorm qn_kv_qwen3 kv-qwen3-p16") ;;
    qknorm-drop-eps)
      reds=("qknorm qn_exact_eps7 exact-eps7")
      greens=("qknorm qn_q_qwen3 q-qwen3-d128") ;;
    qknorm-rope-bad-sign)
      reds=("qknorm qn_q_qwen3 q-qwen3-d128" "qknorm qn_kv_qwen3 kv-qwen3-p16")
      greens=("qknorm qn_exact_eps7 exact-eps7") ;;
    qknorm-rope-swap-cos-sin)
      reds=("qknorm qn_exact_eps7 exact-eps7" "qknorm qn_q_qwen3 q-qwen3-d128" "qknorm qn_kv_qwen3 kv-qwen3-p16")
      greens=() ;;
    qknorm-rope-wrong-layout)
      reds=("qknorm qn_q_inter_f32 q-interleaved-f32" "qknorm qn_kv_inter_p64 kv-interleaved-p64")
      greens=("qknorm qn_exact_eps7 exact-eps7" "qknorm qn_q_qwen3 q-qwen3-d128" "qknorm qn_kv_qwen3 kv-qwen3-p16") ;;
    qknorm-rope-ignore-pos)
      reds=("qknorm qn_q_qwen3 q-qwen3-d128" "qknorm qn_kv_qwen3 kv-qwen3-p16")
      greens=("qknorm qn_exact_eps7 exact-eps7") ;;
    qknorm-drop-slot-guard)
      reds=("qknorm qn_kv_pad_slots kv-pad-slots")
      greens=("qknorm qn_kv_qwen3 kv-qwen3-p16" "qknorm qn_kv_gemma3 kv-gemma3-d256") ;;
    qknorm-drop-v-plane-offset)
      reds=("qknorm qn_kv_qwen3 kv-qwen3-p16" "qknorm qn_e2e_pa n17-to-n11-e2e")
      greens=("qknorm qn_exact_eps7 exact-eps7" "qknorm qn_q_qwen3 q-qwen3-d128") ;;
    qknorm-swap-hkv-page-stride)
      reds=("qknorm qn_kv_qwen3 kv-qwen3-p16" "qknorm qn_e2e_pa n17-to-n11-e2e")
      greens=("qknorm qn_exact_eps7 exact-eps7" "qknorm qn_q_qwen3 q-qwen3-d128") ;;
    qknorm-norm-v-mistake)
      reds=("qknorm qn_kv_qwen3 kv-qwen3-p16" "qknorm qn_e2e_pa n17-to-n11-e2e")
      greens=("qknorm qn_exact_eps7 exact-eps7" "qknorm qn_q_qwen3 q-qwen3-d128") ;;
  esac
  for want in "${reds[@]}"; do
    grep -q "^FAIL $want " "$work/qknorm-$m-out/device.out" || fail "$m missed $want"
  done
  for want in "${greens[@]}"; do
    grep -q "^PASS $want " "$work/qknorm-$m-out/device.out" || fail "$m broke $want"
  done
  echo "PASS  mutant: $m (legal QK-Norm/RoPE/KV cubin rejected by ${reds[0]})"
done
prepare_family_proj qknorm
qknorm_record "$work/qknorm"
rc=0
device "$work/qknorm.bin" "$gpu_name" "$work/qknorm" "$work/qknorm/record.out" > "$work/qknorm.out" 2> "$work/qknorm.err" || rc=$?
cat "$work/qknorm.out"
[ "$rc" = 0 ] && [ "$(verdict_of "$work/qknorm.out")" = pass ] ||
  { cat "$work/qknorm.err" >&2; fail "qknorm independent reference disagreed"; }
grep -Eq "^PASS qknorm qn_exact_eps7 exact-eps7 different=0 sentinel=0 nonfinite=0 max-error=0\.0 " "$work/qknorm.out" ||
  fail "qknorm: exact-eps7 must be 0-ULP and bit-exact deterministic"
echo "PASS  qknorm: Fused QK-Norm + RoPE + Paged KV-Cache Append + N17->N11 oracle ($(sed -n 's/^tiers //p' "$work/qknorm.out" | tail -n 1)) verified on $gpu_name"

family_verdict=pass
family_summary="qknorm:$(sed -n 's/^tiers //p' "$work/qknorm.out" | tail -n 1) asm=$asm_probe"
