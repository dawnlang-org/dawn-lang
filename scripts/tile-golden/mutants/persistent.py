"""GPU P0 N20 (persistent) kernel mutations."""

PERSISTENT_KERNELS = 'scripts/tile-golden/families/persistent/kernels.dawn'

MUTATIONS = {
    # N20 guardrail and device mutants (Persistent Tile Scheduling + Group-M L2 Swizzle).
    'n20-mxfp8-force-cga2': ((PERSISTENT_KERNELS,
        '  if n20_hint_cga(arch, hints) > 1 {',
        '  if false {'),),

    'n20-sm90-force-occ2': ((PERSISTENT_KERNELS,
        '  if arch == Sm90 && tm >= 128 && tn >= 128 && n20_hint_occ(arch, hints) > 1 {',
        '  if false {'),),

    'n20-swizzle-drop-first-m': ((PERSISTENT_KERNELS,
        'fn n20_swizzle_add_first(first_m: Idx, local_m: Idx) -> Idx !Dev =\n'
        '  idx_add(first_m, local_m)',
        'fn n20_swizzle_add_first(_first_m: Idx, local_m: Idx) -> Idx !Dev =\n'
        '  idx_add(idx_const(0), local_m)'),),

    'n20-swizzle-ignore-tail-gm': ((PERSISTENT_KERNELS,
        '    idx_of(min_i(idx_as_tile(idx_sub(idx_const(m_tiles), first_m)), i_const(gm)))',
        '    idx_sub(idx_const(gm), idx_const(0))'),),

    'n20-swizzle-swap-div-rem': ((PERSISTENT_KERNELS,
        'fn n20_swizzle_in_group_m(in_group: Idx, cur_gm: Idx) -> Idx !Dev =\n'
        '  idx_rem(in_group, cur_gm)',
        'fn n20_swizzle_in_group_m(in_group: Idx, cur_gm: Idx) -> Idx !Dev =\n'
        '  idx_div(in_group, cur_gm)'),),

    'n20-pers-double-step': ((PERSISTENT_KERNELS,
        'fn n20_pers_step() -> Idx !Dev = num_blocks(0)',
        'fn n20_pers_step() -> Idx !Dev = idx_mul(num_blocks(0), idx_const(2))'),),

    'n20-pers-single-iter': ((PERSISTENT_KERNELS,
        'fn n20_pers_end(total_tiles: Int) -> Idx !Dev = idx_const(total_tiles)',
        'fn n20_pers_end(total_tiles: Int) -> Idx !Dev = idx_of(min_i(idx_as_tile(idx_const(total_tiles)), idx_as_tile(num_blocks(0))))'),),

    'n20-pers-drop-k-loop': ((PERSISTENT_KERNELS,
        'fn n20_bf16_k_iters(k: Int, tk: Int) -> Int = (k + tk - 1) / tk',
        'fn n20_bf16_k_iters(_k: Int, _tk: Int) -> Int = 1'),),

    'n20-fp8blk-drop-scale': ((PERSISTENT_KERNELS,
        'fn n20_fp8blk_apply_scale(tile_acc: Tile[F32], s_a: Tile[F32], s_b: Tile[F32], acc: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  fma(tile_acc, mul(s_a, s_b), acc)',
        'fn n20_fp8blk_apply_scale(tile_acc: Tile[F32], _s_a: Tile[F32], _s_b: Tile[F32], acc: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  add(tile_acc, acc)'),),

    'n20-mxfp8-drop-scale-kb': ((PERSISTENT_KERNELS,
        'fn n20_mxfp8_scale_kb(kb: Idx) -> Idx !Dev = kb',
        'fn n20_mxfp8_scale_kb(_kb: Idx) -> Idx !Dev = idx_const(0)'),),

    'n20-moe-wrong-expert-idx': ((PERSISTENT_KERNELS,
        'fn n20_moe_expert_tile_idx(pid_m: Idx, _m_tiles: Int) -> Idx !Dev = pid_m',
        'fn n20_moe_expert_tile_idx(_pid_m: Idx, _m_tiles: Int) -> Idx !Dev = idx_const(0)'),),

    'n20-moe-drop-swizzle-n': ((PERSISTENT_KERNELS,
        'fn n20_moe_col_tile(pid_n: Idx) -> Idx !Dev = pid_n',
        'fn n20_moe_col_tile(_pid_n: Idx) -> Idx !Dev = idx_const(0)'),),

}
