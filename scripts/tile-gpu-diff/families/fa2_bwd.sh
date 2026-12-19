# GPU layer-2 fa2_bwd family runner (sourced by scripts/tile-gpu-diff/run.sh).
# shellcheck shell=bash
# shellcheck disable=SC2016,SC2154

# N13b: FlashAttention-2 GQA / Causal Backward (zero-atomic deterministic 4-kernel pipeline).
# Uses standalone L0-b scripts/tile-golden/families/fa2_bwd/kernels.dawn via
# prepare_family_proj / mutate_family_proj.
fa2_bwd_record() { # output_dir
  local out="$1" count bc
  mkdir -p "$out"
  "$root/bin/dawn" run "$fam_proj" -- --fa2-bwd-record "$gpu_name" "$out" > "$out/record.out" 2> "$out/record.err" ||
    { cat "$out/record.err" >&2; fail "fa2_bwd recording failed"; }
  count="$(sed -n 's/^suites //p' "$out/record.out" | tail -n 1)"
  [ -n "$count" ] || fail "fa2_bwd recording reported no suite count"
  for bc in "$out"/*.tilebc; do
    assemble_golden "$(basename "$bc" .tilebc)" "$bc" "${bc%.tilebc}.cubin"
  done
}
build_native "$root/std" "$work/fa2_bwd.bin" "$here/fa2_bwd_diff.dawn"
for m in fabwd-drop-delta fabwd-wrong-ds-sign fabwd-drop-p-mul \
  fabwd-drop-causal-dkdv fabwd-drop-causal-dq fabwd-bad-causal-offset \
  fabwd-gqa-only-r0 fabwd-drop-dk-scale fabwd-drop-dq-scale \
  fabwd-drop-k-tail-mask fabwd-lse-delta-swap fabwd-bad-preprocess-delta; do
  mutate_family_proj fa2_bwd "$m" "$work/fb-$m-tree"
  fa2_bwd_record "$work/fb-$m-out"
  rc=0
  device "$work/fa2_bwd.bin" "$gpu_name" "$work/fb-$m-out" "$work/fb-$m-out/record.out" > "$work/fb-$m-out/device.out" 2> "$work/fb-$m-out/device.err" || rc=$?
  cat "$work/fb-$m-out/device.out"
  [ "$rc" != 0 ] && [ "$(verdict_of "$work/fb-$m-out/device.out")" = fail ] ||
    { cat "$work/fb-$m-out/device.err" >&2; fail "$m stayed green on $gpu_name"; }
  case "$m" in
    fabwd-drop-delta)
      reds=("fa2_bwd s_mha_nc_f32 general-mha" "fa2_bwd s_fd_nc_f32 finite-diff")
      greens=("fa2_bwd s_mha_nc_f32 exact-0ulp-det") ;;
    fabwd-wrong-ds-sign)
      reds=("fa2_bwd s_mha_nc_f32 general-mha" "fa2_bwd s_fd_nc_f32 finite-diff")
      greens=("fa2_bwd s_mha_nc_f32 exact-0ulp-det") ;;
    fabwd-drop-p-mul)
      reds=("fa2_bwd s_mha_nc_f32 general-mha" "fa2_bwd s_fd_nc_f32 finite-diff")
      greens=("fa2_bwd s_mha_nc_f32 exact-0ulp-det") ;;
    fabwd-drop-causal-dkdv)
      reds=("fa2_bwd s_gqa7_c_f32 causal-tail-gqa7" "fa2_bwd s_fd_c_f32 finite-diff-causal")
      greens=("fa2_bwd s_mha_nc_f32 general-mha" "fa2_bwd s_fd_nc_f32 finite-diff") ;;
    fabwd-drop-causal-dq)
      reds=("fa2_bwd s_gqa7_c_f32 causal-tail-gqa7" "fa2_bwd s_fd_c_f32 finite-diff-causal")
      greens=("fa2_bwd s_mha_nc_f32 general-mha" "fa2_bwd s_fd_nc_f32 finite-diff") ;;
    fabwd-bad-causal-offset)
      reds=("fa2_bwd s_gqa7_c_f32 causal-tail-gqa7" "fa2_bwd s_fd_c_f32 finite-diff-causal")
      greens=("fa2_bwd s_mha_nc_f32 general-mha" "fa2_bwd s_gqa8_c_d128_bf16 causal-mqa-d128") ;;
    fabwd-gqa-only-r0)
      reds=("fa2_bwd s_gqa4_nc_bf16 general-gqa4" "fa2_bwd s_gqa7_c_f32 causal-tail-gqa7" "fa2_bwd s_fd_nc_f32 finite-diff")
      greens=("fa2_bwd s_mha_nc_f32 general-mha") ;;
    fabwd-drop-dk-scale)
      reds=("fa2_bwd s_mha_nc_f32 general-mha" "fa2_bwd s_fd_nc_f32 finite-diff")
      greens=("fa2_bwd s_mha_nc_f32 exact-0ulp-det") ;;
    fabwd-drop-dq-scale)
      reds=("fa2_bwd s_mha_nc_f32 general-mha" "fa2_bwd s_fd_nc_f32 finite-diff")
      greens=("fa2_bwd s_mha_nc_f32 exact-0ulp-det") ;;
    fabwd-drop-k-tail-mask)
      reds=("fa2_bwd s_fd_nc_f32 neg-score-ktail")
      greens=("fa2_bwd s_mha_nc_f32 general-mha" "fa2_bwd s_gqa4_nc_bf16 general-gqa4") ;;
    fabwd-lse-delta-swap)
      reds=("fa2_bwd s_mha_nc_f32 general-mha" "fa2_bwd s_fd_nc_f32 finite-diff")
      greens=() ;;
    fabwd-bad-preprocess-delta)
      reds=("fa2_bwd s_mha_nc_f32 general-mha" "fa2_bwd s_fd_nc_f32 finite-diff")
      greens=("fa2_bwd s_mha_nc_f32 exact-0ulp-det") ;;
  esac
  for want in "${reds[@]}"; do
    grep -q "^FAIL $want " "$work/fb-$m-out/device.out" || fail "$m missed $want"
  done
  for want in "${greens[@]}"; do
    grep -q "^PASS $want " "$work/fb-$m-out/device.out" || fail "$m broke $want"
  done
  echo "PASS  mutant: $m (legal FA2 backward cubin rejected by ${reds[0]})"
done
prepare_family_proj fa2_bwd
fa2_bwd_record "$work/fa2_bwd"
rc=0
device "$work/fa2_bwd.bin" "$gpu_name" "$work/fa2_bwd" "$work/fa2_bwd/record.out" > "$work/fa2_bwd.out" 2> "$work/fa2_bwd.err" || rc=$?
cat "$work/fa2_bwd.out"
[ "$rc" = 0 ] && [ "$(verdict_of "$work/fa2_bwd.out")" = pass ] ||
  { cat "$work/fa2_bwd.err" >&2; fail "fa2_bwd independent reference disagreed"; }
grep -Eq "^PASS fa2_bwd s_mha_nc_f32 exact-0ulp-det different=0 sentinel=0 nonfinite=0 max-error=0\.0 " "$work/fa2_bwd.out" ||
  fail "fa2_bwd: exact-0ulp-det must be 0-ULP and bit-exact deterministic"
echo "PASS  fa2_bwd: FlashAttention-2 GQA backward oracle ($(sed -n 's/^tiers //p' "$work/fa2_bwd.out" | tail -n 1)) verified on $gpu_name"
family_verdict=pass
family_summary="fa2_bwd:$(sed -n 's/^tiers //p' "$work/fa2_bwd.out" | tail -n 1) asm=$asm_probe o0=-"
