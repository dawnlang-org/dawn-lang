"""GPU P0 N19 (fp8_fa) kernel mutations."""

FP8_FA_KERNELS = 'scripts/tile-golden/families/fp8_fa/kernels.dawn'

MUTATIONS = {
    'fp8-fa-drop-qk-scale': ((FP8_FA_KERNELS,
        'fn fp8_fa_qk_scale(s: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  s',
        'fn fp8_fa_qk_scale(_s: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  f_const(F32, f32(1.0))'),),

    'fp8-fa-drop-v-scale': ((FP8_FA_KERNELS,
        'fn fp8_fa_v_scale(s: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  s',
        'fn fp8_fa_v_scale(_s: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  f_const(F32, f32(1.0))'),),

    'fp8-fa-drop-log2e': ((FP8_FA_KERNELS,
        'fn fp8_fa_log2_scale(qk_scale: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  qk_scale * f_const(F32, f32(1.4426950408889634))',
        'fn fp8_fa_log2_scale(qk_scale: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  qk_scale'),),

    'fp8-fa-drop-p-quant-scale': (
        (FP8_FA_KERNELS,
            'fn fp8_fa_p_quant_mul(p: Tile[F32]) -> Tile[F32] !Dev =\n'
            '  p * f_const(F32, f32(256.0))',
            'fn fp8_fa_p_quant_mul(p: Tile[F32]) -> Tile[F32] !Dev =\n'
            '  p'),
        (FP8_FA_KERNELS,
            'fn fp8_fa_v_unscale(v_scale: Tile[F32]) -> Tile[F32] !Dev =\n'
            '  v_scale * f_const(F32, f32(0.00390625))',
            'fn fp8_fa_v_unscale(v_scale: Tile[F32]) -> Tile[F32] !Dev =\n'
            '  v_scale'),
    ),

    'fp8-fa-wrong-p-unscale': ((FP8_FA_KERNELS,
        'fn fp8_fa_v_unscale(v_scale: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  v_scale * f_const(F32, f32(0.00390625))',
        'fn fp8_fa_v_unscale(v_scale: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  v_scale'),),

    'fp8-fa-drop-causal-mask': ((FP8_FA_KERNELS,
        'fn fp8_fa_causal_apply(scores: Tile[F32], k_col: Tile[I32], limit: Tile[I32], _eff_kv: Tile[I32]) -> Tile[F32] !Dev =\n'
        '  select(le_i(k_col, limit), scores, full(tile_shape(scores), f32(-INFINITY)))',
        'fn fp8_fa_causal_apply(scores: Tile[F32], k_col: Tile[I32], _limit: Tile[I32], eff_kv: Tile[I32]) -> Tile[F32] !Dev =\n'
        '  select(lt_i(k_col, eff_kv), scores, full(tile_shape(scores), f32(-INFINITY)))'),),

    'fp8-fa-wrong-causal-align': ((FP8_FA_KERNELS,
        'fn fp8_fa_causal_offset(eff_kv: Tile[I32], seq_q: Int) -> Tile[I32] !Dev =\n'
        '  sub_i(eff_kv, i_const(seq_q))',
        'fn fp8_fa_causal_offset(_eff_kv: Tile[I32], _seq_q: Int) -> Tile[I32] !Dev =\n'
        '  i_const(0)'),),

    'fp8-fa-drop-kv-len-mask': ((FP8_FA_KERNELS,
        'fn fp8_fa_effective_len(kv_len: Param[I32], _cap_kv: Int) -> Tile[I32] !Dev =\n'
        '  scalar(kv_len)',
        'fn fp8_fa_effective_len(_kv_len: Param[I32], cap_kv: Int) -> Tile[I32] !Dev =\n'
        '  i_const(cap_kv)'),),

    'fp8-fa-drop-gqa-group': ((FP8_FA_KERNELS,
        'fn fp8_fa_kv_cells(bhkv: Int, cap_kv: Int, d: Int, bn: Int, group: Int) -> Cells =\n'
        '  cells([bhkv, cap_kv, d], [1, bn, d], along = [Grouped(2, group), Free, Axis(1)], squeeze = [0], pad = PadZero)',
        'fn fp8_fa_kv_cells(bhkv: Int, cap_kv: Int, d: Int, bn: Int, group: Int) -> Cells =\n'
        '  if group > 1 && bhkv % 2 == 0 {\n'
        '    cells([bhkv / 2, cap_kv, d], [1, bn, d], along = [Grouped(2, group * 2), Free, Axis(1)], squeeze = [0], pad = PadZero)\n'
        '  } else {\n'
        '    cells([bhkv, cap_kv, d], [1, bn, d], along = [Grouped(2, group), Free, Axis(1)], squeeze = [0], pad = PadZero)\n'
        '  }'),),

    'fp8-fa-drop-alpha-rescale': ((FP8_FA_KERNELS,
        'fn fp8_fa_acc_rescale(acc: Tile[F32], alpha: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  acc * alpha',
        'fn fp8_fa_acc_rescale(acc: Tile[F32], _alpha: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  acc'),),

    'fp8-fa-drop-l-norm': ((FP8_FA_KERNELS,
        'fn fp8_fa_epilogue_norm(acc: Tile[F32], l: Tile[F32], v_unscale: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  div(acc, l, approx = true, ftz = true) * v_unscale',
        'fn fp8_fa_epilogue_norm(acc: Tile[F32], _l: Tile[F32], v_unscale: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  acc * v_unscale'),),

    'fp8-fa-swap-head-descales': ((FP8_FA_KERNELS,
        'fn fp8_fa_descale_head(bh: Idx) -> Idx !Dev =\n'
        '  bh',
        'fn fp8_fa_descale_head(_bh: Idx) -> Idx !Dev =\n'
        '  idx_const(0)'),),

}
