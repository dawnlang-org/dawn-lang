# GPU layer-2 w4a16 family runner (sourced by scripts/tile-gpu-diff/run.sh).
# shellcheck shell=bash
# shellcheck disable=SC2016,SC2154

# ---- N16: W4A16 / INT4 Group-Quantized Weight-Only GEMM + Zero-Atomic Split-K
w4a16_record() { # output_dir
  local out="$1" count bc
  mkdir -p "$out"
  "$root/bin/dawn" run "$fam_proj" -- --w4a16-record "$gpu_name" "$out" > "$out/record.out" 2> "$out/record.err" ||
    { cat "$out/record.err" >&2; fail "w4a16 recording failed"; }
  count="$(sed -n 's/^cases //p' "$out/record.out" | tail -n 1)"
  [ -n "$count" ] || fail "w4a16 recording reported no case count"
  for bc in "$out"/*.tilebc; do
    assemble_golden "$(basename "$bc" .tilebc)" "$bc" "${bc%.tilebc}.cubin"
  done
}
build_native "$root/std" "$work/w4a16.bin" "$here/w4a16_diff.dawn"
for m in w4a16-bad-shift-stride w4a16-drop-nibble-mask w4a16-reverse-nibbles w4a16-bad-unpack-perm \
  w4a16-drop-zero-point w4a16-drop-scale w4a16-scale-before-sub w4a16-bad-group-idx \
  w4a16-drop-k-tail w4a16-splitk-ignore-split-id w4a16-splitk-drop-last-split w4a16-splitk-overwrite-acc; do
  mutate_family_proj w4a16 "$m" "$work/w4a16-$m-tree"
  w4a16_record "$work/w4a16-$m-out"
  rc=0
  device "$work/w4a16.bin" "$gpu_name" "$work/w4a16-$m-out" "$work/w4a16-$m-out/record.out" > "$work/w4a16-$m-out/device.out" 2> "$work/w4a16-$m-out/device.err" || rc=$?
  cat "$work/w4a16-$m-out/device.out"
  [ "$rc" != 0 ] && [ "$(verdict_of "$work/w4a16-$m-out/device.out")" = fail ] ||
    { cat "$work/w4a16-$m-out/device.err" >&2; fail "$m stayed green on $gpu_name"; }
  case "$m" in
    w4a16-bad-shift-stride)
      reds=("w4a16 w_dec_m1_g128 decode-m1-exact" "w4a16 w_dec_m16_f32 decode-m16-asym")
      greens=() ;;
    w4a16-drop-nibble-mask)
      reds=("w4a16 w_dec_m1_g128 decode-m1-exact" "w4a16 w_dec_m16_f32 decode-m16-asym")
      greens=() ;;
    w4a16-reverse-nibbles)
      reds=("w4a16 w_dec_m1_g128 decode-m1-exact" "w4a16 w_dec_m16_f32 decode-m16-asym")
      greens=() ;;
    w4a16-bad-unpack-perm)
      reds=("w4a16 w_dec_m1_g128 decode-m1-exact" "w4a16 w_dec_m16_f32 decode-m16-asym")
      greens=() ;;
    w4a16-drop-zero-point)
      reds=("w4a16 w_dec_m1_g128 decode-m1-exact" "w4a16 w_dec_m16_f32 decode-m16-asym")
      greens=("w4a16 w_dec_m1_g128 decode-m1-z0") ;;
    w4a16-drop-scale)
      reds=("w4a16 w_dec_m1_g128 decode-m1-exact" "w4a16 w_dec_m16_f32 decode-m16-asym")
      greens=("w4a16 w_dec_m1_g128 decode-m1-s1") ;;
    w4a16-scale-before-sub)
      reds=("w4a16 w_dec_m1_g128 decode-m1-exact" "w4a16 w_dec_m16_f32 decode-m16-asym")
      greens=("w4a16 w_dec_m1_g128 decode-m1-z0" "w4a16 w_dec_m1_g128 decode-m1-s1") ;;
    w4a16-bad-group-idx)
      reds=("w4a16 w_dec_m1_g128 decode-m1-exact" "w4a16 w_dec_m16_f32 decode-m16-asym" "w4a16 w_nonpow2_g64 nonpow2-mn-g64")
      greens=("w4a16 w_single_grp single-group") ;;
    w4a16-drop-k-tail)
      reds=("w4a16 w_dec_m1_g128 decode-m1-exact" "w4a16 w_dec_m16_f32 decode-m16-asym")
      greens=("w4a16 w_splitk_s4 splitk-s4-only" "w4a16 w_splitk_empty splitk-empty-s8") ;;
    w4a16-splitk-ignore-split-id)
      reds=("w4a16 w_splitk_s4 splitk-s4-only" "w4a16 w_splitk_s4 splitk-s4-cross" "w4a16 w_splitk_empty splitk-empty-s8")
      greens=("w4a16 w_dec_m1_g128 decode-m1-exact" "w4a16 w_dec_m16_f32 decode-m16-asym") ;;
    w4a16-splitk-drop-last-split)
      reds=("w4a16 w_splitk_s4 splitk-s4-only" "w4a16 w_splitk_s4 splitk-s4-cross")
      greens=("w4a16 w_dec_m1_g128 decode-m1-exact" "w4a16 w_splitk_empty splitk-empty-s8") ;;
    w4a16-splitk-overwrite-acc)
      reds=("w4a16 w_splitk_s4 splitk-s4-only" "w4a16 w_splitk_s4 splitk-s4-cross" "w4a16 w_splitk_empty splitk-empty-s8")
      greens=("w4a16 w_dec_m1_g128 decode-m1-exact" "w4a16 w_dec_m16_f32 decode-m16-asym") ;;
  esac
  for want in "${reds[@]}"; do
    grep -q "^FAIL $want " "$work/w4a16-$m-out/device.out" || fail "$m missed $want"
  done
  for want in "${greens[@]}"; do
    grep -q "^PASS $want " "$work/w4a16-$m-out/device.out" || fail "$m broke $want"
  done
  echo "PASS  mutant: $m (legal W4A16 cubin rejected by ${reds[0]})"
done
prepare_family_proj w4a16
w4a16_record "$work/w4a16"
rc=0
device "$work/w4a16.bin" "$gpu_name" "$work/w4a16" "$work/w4a16/record.out" > "$work/w4a16.out" 2> "$work/w4a16.err" || rc=$?
cat "$work/w4a16.out"
[ "$rc" = 0 ] && [ "$(verdict_of "$work/w4a16.out")" = pass ] ||
  { cat "$work/w4a16.err" >&2; fail "w4a16 independent reference disagreed"; }
grep -Eq "^PASS w4a16 w_dec_m1_g128 decode-m1-exact different=0 sentinel=0 nonfinite=0 max-error=0\.0 " "$work/w4a16.out" ||
  fail "w4a16: decode-m1-exact must be 0-ULP and bit-exact deterministic"
echo "PASS  w4a16: W4A16 INT4 Grouped GEMM + Split-K oracle ($(sed -n 's/^tiers //p' "$work/w4a16.out" | tail -n 1)) verified on $gpu_name"

family_verdict=pass
family_summary="w4a16:$(sed -n 's/^tiers //p' "$work/w4a16.out" | tail -n 1) asm=$asm_probe"
