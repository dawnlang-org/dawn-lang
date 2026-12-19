# GPU layer-2 ssd family runner (sourced by scripts/tile-gpu-diff/run.sh).
# shellcheck shell=bash
# shellcheck disable=SC2016,SC2154

# ---- N18: Mamba-2 State Space Duality (SSD) Chunked Scan 3-Kernel Pipeline
ssd_record() { # output_dir
  local out="$1" count bc
  mkdir -p "$out"
  "$root/bin/dawn" run "$fam_proj" -- --ssd-record "$gpu_name" "$out" > "$out/record.out" 2> "$out/record.err" ||
    { cat "$out/record.err" >&2; fail "ssd recording failed"; }
  count="$(sed -n 's/^suites //p' "$out/record.out" | tail -n 1)"
  [ -n "$count" ] || fail "ssd recording reported no suite count"
  for bc in "$out"/*.tilebc; do
    assemble_golden "$(basename "$bc" .tilebc)" "$bc" "${bc%.tilebc}.cubin"
  done
}
build_native "$root/std" "$work/ssd.bin" "$here/ssd_diff.dawn"
for m in ssd-drop-scan-sum ssd-drop-state-decay ssd-flip-state-decay \
  ssd-pass-drop-scale ssd-pass-drop-init ssd-pass-post-store \
  ssd-scan-drop-causal-mask ssd-scan-drop-off-decay ssd-scan-drop-y-off \
  ssd-scan-drop-d-skip ssd-scan-swap-bc-plane ssd-bad-group-map; do
  mutate_family_proj ssd "$m" "$work/ssd-$m-tree"
  ssd_record "$work/ssd-$m-out"
  rc=0
  device "$work/ssd.bin" "$gpu_name" "$work/ssd-$m-out" "$work/ssd-$m-out/record.out" > "$work/ssd-$m-out/device.out" 2> "$work/ssd-$m-out/device.err" || rc=$?
  cat "$work/ssd-$m-out/device.out"
  [ "$rc" != 0 ] && [ "$(verdict_of "$work/ssd-$m-out/device.out")" = fail ] ||
    { cat "$work/ssd-$m-out/device.err" >&2; fail "$m stayed green on $gpu_name"; }
  case "$m" in
    ssd-drop-scan-sum)
      reds=("ssd s_multi_f32 multi-chunk-f32" "ssd s_single_bf16 single-chunk-bf16")
      greens=("ssd s_exact_da0 exact-da0") ;;
    ssd-drop-state-decay)
      reds=("ssd s_multi_f32 multi-chunk-f32" "ssd s_single_bf16 single-chunk-bf16")
      greens=("ssd s_exact_da0 exact-da0") ;;
    ssd-flip-state-decay)
      reds=("ssd s_multi_f32 multi-chunk-f32" "ssd s_single_bf16 single-chunk-bf16")
      greens=("ssd s_exact_da0 exact-da0") ;;
    ssd-pass-drop-scale)
      reds=("ssd s_multi_f32 multi-chunk-f32" "ssd s_init_f32 nonzero-init-f32")
      greens=("ssd s_exact_da0 exact-da0" "ssd s_single_bf16 single-chunk-bf16") ;;
    ssd-pass-drop-init)
      reds=("ssd s_exact_da0 exact-da0" "ssd s_init_f32 nonzero-init-f32" "ssd s_stream_full streaming-split")
      greens=("ssd s_single_bf16 single-chunk-bf16" "ssd s_multi_f32 multi-chunk-f32") ;;
    ssd-pass-post-store)
      reds=("ssd s_exact_da0 exact-da0" "ssd s_single_bf16 single-chunk-bf16" "ssd s_multi_f32 multi-chunk-f32")
      greens=() ;;
    ssd-scan-drop-causal-mask)
      reds=("ssd s_exact_da0 exact-da0" "ssd s_single_bf16 single-chunk-bf16" "ssd s_multi_f32 multi-chunk-f32")
      greens=() ;;
    ssd-scan-drop-off-decay)
      reds=("ssd s_multi_f32 multi-chunk-f32" "ssd s_init_f32 nonzero-init-f32")
      greens=("ssd s_exact_da0 exact-da0" "ssd s_single_bf16 single-chunk-bf16") ;;
    ssd-scan-drop-y-off)
      reds=("ssd s_exact_da0 exact-da0" "ssd s_multi_f32 multi-chunk-f32" "ssd s_init_f32 nonzero-init-f32")
      greens=("ssd s_single_bf16 single-chunk-bf16") ;;
    ssd-scan-drop-d-skip)
      reds=("ssd s_exact_da0 exact-da0" "ssd s_multi_f32 multi-chunk-f32")
      greens=("ssd s_single_bf16 single-chunk-bf16") ;;
    ssd-scan-swap-bc-plane)
      reds=("ssd s_exact_da0 exact-da0" "ssd s_single_bf16 single-chunk-bf16" "ssd s_multi_f32 multi-chunk-f32")
      greens=() ;;
    ssd-bad-group-map)
      reds=("ssd s_multi_f32 multi-chunk-f32" "ssd s_q32_g3 q32-g3")
      greens=("ssd s_exact_da0 exact-da0" "ssd s_single_bf16 single-chunk-bf16") ;;
  esac
  for want in "${reds[@]}"; do
    grep -q "^FAIL $want " "$work/ssd-$m-out/device.out" || fail "$m missed $want"
  done
  for want in "${greens[@]}"; do
    grep -q "^PASS $want " "$work/ssd-$m-out/device.out" || fail "$m broke $want"
  done
  echo "PASS  mutant: $m (legal SSD cubin rejected by ${reds[0]})"
done
prepare_family_proj ssd
ssd_record "$work/ssd"
rc=0
device "$work/ssd.bin" "$gpu_name" "$work/ssd" "$work/ssd/record.out" > "$work/ssd.out" 2> "$work/ssd.err" || rc=$?
cat "$work/ssd.out"
[ "$rc" = 0 ] && [ "$(verdict_of "$work/ssd.out")" = pass ] ||
  { cat "$work/ssd.err" >&2; fail "ssd dual-path FP64 reference disagreed"; }
grep -Eq "^PASS ssd s_exact_da0 exact-da0 different=0 sentinel=0 nonfinite=0 max-error=0\.0 " "$work/ssd.out" ||
  fail "ssd: exact-da0 must be 0-ULP and bit-exact deterministic"
echo "PASS  ssd: Mamba-2 SSD chunked scan 3-kernel dual-path oracle ($(sed -n 's/^tiers //p' "$work/ssd.out" | tail -n 1)) verified on $gpu_name"

family_verdict=pass
family_summary="ssd:$(sed -n 's/^tiers //p' "$work/ssd.out" | tail -n 1) asm=$asm_probe"
