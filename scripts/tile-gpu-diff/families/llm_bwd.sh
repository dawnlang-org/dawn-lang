# GPU layer-2 llm_bwd family runner (sourced by scripts/tile-gpu-diff/run.sh).
# shellcheck shell=bash
# shellcheck disable=SC2016,SC2154

# N13a: Fused LLM Backward Core Suite (SwiGLU, Cross-Entropy, deterministic RMSNorm).
# Uses standalone L0-b scripts/tile-golden/families/llm_bwd/kernels.dawn via
# prepare_family_proj / mutate_family_proj.
llm_bwd_record() { # output_dir
  local out="$1" count bc
  mkdir -p "$out"
  "$root/bin/dawn" run "$fam_proj" -- --llm-bwd-record "$gpu_name" "$out" > "$out/record.out" 2> "$out/record.err" ||
    { cat "$out/record.err" >&2; fail "llm_bwd recording failed"; }
  count="$(sed -n 's/^kernels //p' "$out/record.out" | tail -n 1)"
  [ -n "$count" ] || fail "llm_bwd recording reported no kernel count"
  for bc in "$out"/*.tilebc; do
    assemble_golden "$(basename "$bc" .tilebc)" "$bc" "${bc%.tilebc}.cubin"
  done
}
build_native "$root/std" "$work/llm_bwd.bin" "$here/llm_bwd_diff.dawn"
for m in swiglu-bwd-drop-deriv-term swiglu-bwd-swap-outputs swiglu-bwd-exp-pos-sign swiglu-bwd-packed-bad-off \
  ce-bwd-drop-target-one ce-bwd-drop-ignore-zero ce-bwd-drop-dloss-mul ce-bwd-smooth-drop-eps-v \
  rmsnorm-bwd-drop-proj rmsnorm-bwd-div-padded-d rmsnorm-bwd-bad-row-part rmsnorm-bwd-dgamma-drop-g0; do
  mutate_family_proj llm_bwd "$m" "$work/lb-$m-tree"
  llm_bwd_record "$work/lb-$m-out"
  rc=0
  device "$work/llm_bwd.bin" "$gpu_name" "$work/lb-$m-out" "$work/lb-$m-out/record.out" > "$work/lb-$m-out/device.out" 2> "$work/lb-$m-out/device.err" || rc=$?
  cat "$work/lb-$m-out/device.out"
  [ "$rc" != 0 ] && [ "$(verdict_of "$work/lb-$m-out/device.out")" = fail ] ||
    { cat "$work/lb-$m-out/device.err" >&2; fail "$m stayed green on $gpu_name"; }
  case "$m" in
    swiglu-bwd-drop-deriv-term)
      reds=("llm_bwd swiglu_bwd sb_exact_f32 exact-extrema" "llm_bwd swiglu_bwd sb_fd_f32 finite-diff")
      greens=("llm_bwd swiglu_bwd sb_exact_f32 zero-gate" "llm_bwd rmsnorm_bwd rn_exact_f32 exact-0ulp-det") ;;
    swiglu-bwd-swap-outputs)
      reds=("llm_bwd swiglu_bwd sb_exact_f32 zero-gate" "llm_bwd swiglu_bwd sb_exact_f32 exact-extrema")
      greens=("llm_bwd swiglu_packed sb_packed_bf16 packed-match") ;;
    swiglu-bwd-exp-pos-sign)
      reds=("llm_bwd swiglu_bwd sb_exact_f32 exact-extrema" "llm_bwd swiglu_bwd sb_fd_f32 finite-diff")
      greens=("llm_bwd swiglu_bwd sb_exact_f32 zero-gate") ;;
    swiglu-bwd-packed-bad-off)
      reds=("llm_bwd swiglu_packed sb_packed_bf16 packed-match" "llm_bwd swiglu_packed sb_packed_f32 packed-exact")
      greens=("llm_bwd swiglu_bwd sb_tail_bf16 general-tail") ;;
    ce-bwd-drop-target-one)
      reds=("llm_bwd ce_bwd ce_bwd_e2e_f32 onehot-exact" "llm_bwd ce_bwd ce_bwd_fd_f32 finite-diff")
      greens=("llm_bwd swiglu_bwd sb_exact_f32 zero-gate") ;;
    ce-bwd-drop-ignore-zero)
      reds=("llm_bwd ce_bwd ce_bwd_e2e_f32 ignore-poison")
      greens=("llm_bwd ce_bwd ce_bwd_e2e_f32 unit-dloss-no-ignore") ;;
    ce-bwd-drop-dloss-mul)
      reds=("llm_bwd ce_bwd ce_bwd_e2e_f32 ignore-poison" "llm_bwd ce_bwd ce_bwd_fd_f32 finite-diff")
      greens=("llm_bwd ce_bwd ce_bwd_e2e_f32 unit-dloss-no-ignore") ;;
    ce-bwd-smooth-drop-eps-v)
      reds=("llm_bwd ce_smooth_bwd ce_smooth_bwd_f32 smooth-e2e" "llm_bwd ce_smooth_bwd ce_smooth_bwd_fd_f32 finite-diff-smooth")
      greens=("llm_bwd ce_bwd ce_bwd_e2e_f32 unit-dloss-no-ignore") ;;
    rmsnorm-bwd-drop-proj)
      reds=("llm_bwd rmsnorm_bwd rn_exact_f32 exact-0ulp-det" "llm_bwd rmsnorm_bwd rn_fd_f32 finite-diff")
      greens=("llm_bwd rmsnorm_bwd rn_exact_f32 zero-dot-orth") ;;
    rmsnorm-bwd-div-padded-d)
      reds=("llm_bwd rmsnorm_bwd rn_exact_f32 exact-0ulp-det" "llm_bwd rmsnorm_bwd rn_fd_f32 finite-diff")
      greens=("llm_bwd swiglu_bwd sb_exact_f32 zero-gate") ;;
    rmsnorm-bwd-bad-row-part)
      reds=("llm_bwd rmsnorm_bwd rn_exact_f32 exact-0ulp-det" "llm_bwd rmsnorm_bwd rn_fd_f32 finite-diff")
      greens=("llm_bwd rmsnorm_bwd rn_d4096_bf16 multi-chunk-d4096") ;;
    rmsnorm-bwd-dgamma-drop-g0)
      reds=("llm_bwd rmsnorm_bwd rn_exact_f32 exact-0ulp-det" "llm_bwd rmsnorm_bwd rn_fd_f32 finite-diff")
      greens=("llm_bwd swiglu_bwd sb_exact_f32 zero-gate") ;;
  esac
  for want in "${reds[@]}"; do
    grep -q "^FAIL $want " "$work/lb-$m-out/device.out" || fail "$m missed $want"
  done
  for want in "${greens[@]}"; do
    grep -q "^PASS $want " "$work/lb-$m-out/device.out" || fail "$m broke $want"
  done
  echo "PASS  mutant: $m (legal LLM backward cubin rejected by ${reds[0]})"
done
prepare_family_proj llm_bwd
llm_bwd_record "$work/llm_bwd"
rc=0
device "$work/llm_bwd.bin" "$gpu_name" "$work/llm_bwd" "$work/llm_bwd/record.out" > "$work/llm_bwd.out" 2> "$work/llm_bwd.err" || rc=$?
cat "$work/llm_bwd.out"
[ "$rc" = 0 ] && [ "$(verdict_of "$work/llm_bwd.out")" = pass ] ||
  { cat "$work/llm_bwd.err" >&2; fail "llm_bwd independent reference disagreed"; }
grep -Eq "^PASS llm_bwd rmsnorm_bwd rn_exact_f32 exact-0ulp-det different=0 sentinel=0 nonfinite=0 max-error=0\.0 " "$work/llm_bwd.out" ||
  fail "llm_bwd: RMSNorm backward exact-0ulp-det must be 0-ULP and bit-exact deterministic"
echo "PASS  llm_bwd: Fused LLM backward oracle ($(sed -n 's/^tiers //p' "$work/llm_bwd.out" | tail -n 1)) verified on $gpu_name"
family_verdict=pass
family_summary="llm_bwd:$(sed -n 's/^tiers //p' "$work/llm_bwd.out" | tail -n 1) asm=$asm_probe o0=-"
