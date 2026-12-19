"""N13b FlashAttention-2 GQA/Causal Backward kernel mutations."""

FA2_BWD_KERNELS = 'scripts/tile-golden/families/fa2_bwd/kernels.dawn'

MUTATIONS = {
    'fabwd-drop-delta': ((FA2_BWD_KERNELS,
        'fn fabwd_ds_diff(dp: Tile[F32], delta_row: Tile[F32]) -> Tile[F32] !Dev =\n  dp - delta_row',
        'fn fabwd_ds_diff(dp: Tile[F32], _delta_row: Tile[F32]) -> Tile[F32] !Dev =\n  dp'),),

    'fabwd-wrong-ds-sign': ((FA2_BWD_KERNELS,
        'fn fabwd_ds_diff(dp: Tile[F32], delta_row: Tile[F32]) -> Tile[F32] !Dev =\n  dp - delta_row',
        'fn fabwd_ds_diff(dp: Tile[F32], delta_row: Tile[F32]) -> Tile[F32] !Dev =\n  delta_row - dp'),),

    'fabwd-drop-p-mul': ((FA2_BWD_KERNELS,
        'fn fabwd_ds(p: Tile[F32], dp: Tile[F32], delta_row: Tile[F32]) -> Tile[F32] !Dev =\n  p * fabwd_ds_diff(dp, delta_row)',
        'fn fabwd_ds(_p: Tile[F32], dp: Tile[F32], delta_row: Tile[F32]) -> Tile[F32] !Dev =\n  fabwd_ds_diff(dp, delta_row)'),),

    'fabwd-drop-causal-dkdv': ((FA2_BWD_KERNELS,
        'fn fabwd_dkdv_causal_pred(q_row: Tile[I32], k_col: Tile[I32], offset: Int) -> Tile[Bool] !Dev =\n  le_i(k_col, add_i(q_row, i_const(offset)))',
        'fn fabwd_dkdv_causal_pred(_q_row: Tile[I32], k_col: Tile[I32], _offset: Int) -> Tile[Bool] !Dev =\n  le_i(k_col, i_const(2147483647))'),),

    'fabwd-drop-causal-dq': ((FA2_BWD_KERNELS,
        'fn fabwd_dq_causal_pred(q_row: Tile[I32], k_col: Tile[I32], offset: Int) -> Tile[Bool] !Dev =\n  le_i(k_col, add_i(q_row, i_const(offset)))',
        'fn fabwd_dq_causal_pred(_q_row: Tile[I32], k_col: Tile[I32], _offset: Int) -> Tile[Bool] !Dev =\n  le_i(k_col, i_const(2147483647))'),),

    'fabwd-bad-causal-offset': ((FA2_BWD_KERNELS,
        'fn fabwd_causal_offset(seq_kv: Int, seq_q: Int) -> Int =\n  seq_kv - seq_q',
        'fn fabwd_causal_offset(_seq_kv: Int, _seq_q: Int) -> Int =\n  0'),),

    'fabwd-gqa-only-r0': ((FA2_BWD_KERNELS,
        'fn fabwd_gqa_group_iters(group: Int) -> Int =\n  group',
        'fn fabwd_gqa_group_iters(_group: Int) -> Int =\n  1'),),

    'fabwd-drop-dk-scale': ((FA2_BWD_KERNELS,
        'fn fabwd_scale_dk(dk_acc: Tile[F32], eff_scale: Float) -> Tile[F32] !Dev =\n  dk_acc * f_const(F32, f32(eff_scale))',
        'fn fabwd_scale_dk(dk_acc: Tile[F32], _eff_scale: Float) -> Tile[F32] !Dev =\n  dk_acc'),),

    'fabwd-drop-dq-scale': ((FA2_BWD_KERNELS,
        'fn fabwd_scale_dq(dq_acc: Tile[F32], eff_scale: Float) -> Tile[F32] !Dev =\n  dq_acc * f_const(F32, f32(eff_scale))',
        'fn fabwd_scale_dq(dq_acc: Tile[F32], _eff_scale: Float) -> Tile[F32] !Dev =\n  dq_acc'),),

    'fabwd-drop-q-tail-mask': ((FA2_BWD_KERNELS,
        'fn fabwd_q_tail_pred(q_row: Tile[I32], seq_q: Int) -> Tile[Bool] !Dev =\n  lt_i(q_row, i_const(seq_q))',
        'fn fabwd_q_tail_pred(q_row: Tile[I32], _seq_q: Int) -> Tile[Bool] !Dev =\n  lt_i(q_row, i_const(2147483647))'),),

    'fabwd-drop-k-tail-mask': ((FA2_BWD_KERNELS,
        'fn fabwd_k_tail_pred(k_col: Tile[I32], seq_kv: Int) -> Tile[Bool] !Dev =\n  lt_i(k_col, i_const(seq_kv))',
        'fn fabwd_k_tail_pred(k_col: Tile[I32], _seq_kv: Int) -> Tile[Bool] !Dev =\n  lt_i(k_col, i_const(2147483647))'),),

    'fabwd-lse-delta-swap': ((FA2_BWD_KERNELS,
        'fn fabwd_lse_plane() -> Idx !Dev = idx_const(0)\n\nfn fabwd_delta_plane() -> Idx !Dev = idx_const(1)',
        'fn fabwd_lse_plane() -> Idx !Dev = idx_const(1)\n\nfn fabwd_delta_plane() -> Idx !Dev = idx_const(0)'),),

    'fabwd-bad-preprocess-delta': ((FA2_BWD_KERNELS,
        'fn fabwd_pre_prod(to: Tile[F32], tdo: Tile[F32]) -> Tile[F32] !Dev =\n  to * tdo',
        'fn fabwd_pre_prod(to: Tile[F32], _tdo: Tile[F32]) -> Tile[F32] !Dev =\n  to'),),
}
