"""N14 MoE Top-K Routing, Grouped GEMM, and Weighted Combine kernel mutations."""

MOE_KERNELS = 'scripts/tile-golden/families/moe/kernels.dawn'

MUTATIONS = {
    'moe-route-drop-mask-out': ((MOE_KERNELS,
        'fn moe_route_mask_chosen(cols: Tile[I32], best_i: Tile[I32], cur: Tile[F32]) -> Tile[F32] !Dev =\n  select(eq_i(cols, best_i), f_const(F32, f32(-INFINITY)), cur)',
        'fn moe_route_mask_chosen(_cols: Tile[I32], _best_i: Tile[I32], cur: Tile[F32]) -> Tile[F32] !Dev =\n  cur'),),

    'moe-route-bad-tie-break': ((MOE_KERNELS,
        'fn moe_route_tie_idx(is_max: Tile[Bool], cols: Tile[I32], experts: Int) -> Tile[I32] !Dev =\n  reduce_min(select(is_max, cols, i_const(experts)))',
        'fn moe_route_tie_idx(is_max: Tile[Bool], cols: Tile[I32], _experts: Int) -> Tile[I32] !Dev =\n  neg_i(reduce_min(select(is_max, neg_i(cols), i_const(1))))'),),

    'moe-route-drop-renorm': ((MOE_KERNELS,
        'fn moe_route_renorm_ws(out_ws: Tile[F32], renormalize: Bool) -> Tile[F32] !Dev =\n  if renormalize { div(out_ws, reduce_sum(out_ws)) } else { out_ws }',
        'fn moe_route_renorm_ws(out_ws: Tile[F32], _renormalize: Bool) -> Tile[F32] !Dev =\n  out_ws'),),

    'moe-route-pad-zero': ((MOE_KERNELS,
        'fn moe_route_pad() -> Padding = PadNegInf',
        'fn moe_route_pad() -> Padding = PadZero'),),

    'moe-route-drop-max-shift': ((MOE_KERNELS,
        'fn moe_route_shift_logits(z: Tile[F32]) -> Tile[F32] !Dev =\n  sub(z, reduce_max(z))',
        'fn moe_route_shift_logits(z: Tile[F32]) -> Tile[F32] !Dev =\n  z'),),

    'moe-ggemm-ignore-expert': ((MOE_KERNELS,
        'fn moe_ggemm_expert_idx(expert_id: Tile[I32]) -> Idx !Dev =\n  idx_of(expert_id)',
        'fn moe_ggemm_expert_idx(_expert_id: Tile[I32]) -> Idx !Dev =\n  idx_const(0)'),),

    'moe-ggemm-ignore-sorted': ((MOE_KERNELS,
        'fn moe_ggemm_tok_rows(sorted_token_ids: Param[I32], _tm: Int) -> Tile[I32] !Dev =\n  load_cell(sorted_token_ids)',
        'fn moe_ggemm_tok_rows(_sorted_token_ids: Param[I32], tm: Int) -> Tile[I32] !Dev =\n  coord(block_id(0) * idx_const(tm), [tm], 0, 1)'),),

    'moe-ggemm-no-pad-sentinel': ((MOE_KERNELS,
        'fn moe_ggemm_x_pad() -> Padding = PadZero',
        'fn moe_ggemm_x_pad() -> Padding = PadPosInf'),),

    'moe-ggemm-bad-k-loop': ((MOE_KERNELS,
        'fn moe_ggemm_k_iters(k_in: Int, tk: Int) -> Int =\n  k_blocks(k_in, tk)',
        'fn moe_ggemm_k_iters(k_in: Int, tk: Int) -> Int =\n  if k_blocks(k_in, tk) > 1 { k_blocks(k_in, tk) - 1 } else { 1 }'),),

    'moe-combine-drop-weight': ((MOE_KERNELS,
        'fn moe_combine_accum(v: Tile[F32], wt: Tile[F32], acc: Tile[F32]) -> Tile[F32] !Dev =\n  fma(v, wt, acc)',
        'fn moe_combine_accum(v: Tile[F32], _wt: Tile[F32], acc: Tile[F32]) -> Tile[F32] !Dev =\n  v + acc'),),

    'moe-combine-only-s0': ((MOE_KERNELS,
        'fn moe_combine_k_iters(top_k: Int) -> Int =\n  top_k',
        'fn moe_combine_k_iters(_top_k: Int) -> Int =\n  1'),),

    'moe-combine-wrong-slot': ((MOE_KERNELS,
        'fn moe_combine_slot_idx(slot: Tile[I32]) -> Idx !Dev =\n  idx_of(slot)',
        'fn moe_combine_slot_idx(_slot: Tile[I32]) -> Idx !Dev =\n  block_id(0)'),),
}
