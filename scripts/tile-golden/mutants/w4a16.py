"""GPU P0 N16 (w4a16) kernel mutations."""

W4A16_KERNELS = 'scripts/tile-golden/families/w4a16/kernels.dawn'

MUTATIONS = {
    'w4a16-bad-shift-stride': ((W4A16_KERNELS,
        'fn w4a16_nibble_shifts() -> Tile[I32] !Dev =\n  reshape(mul_i(arange(8), i_const(4)), [1, 1, 8])',
        'fn w4a16_nibble_shifts() -> Tile[I32] !Dev =\n  reshape(mul_i(arange(8), i_const(2)), [1, 1, 8])'),),

    'w4a16-drop-nibble-mask': ((W4A16_KERNELS,
        'fn w4a16_mask_nibble(shifted: Tile[I32]) -> Tile[I32] !Dev =\n  shifted & i_const(15)',
        'fn w4a16_mask_nibble(shifted: Tile[I32]) -> Tile[I32] !Dev =\n  shifted'),),

    'w4a16-reverse-nibbles': ((W4A16_KERNELS,
        'fn w4a16_nibble_shifts() -> Tile[I32] !Dev =\n  reshape(mul_i(arange(8), i_const(4)), [1, 1, 8])',
        'fn w4a16_nibble_shifts() -> Tile[I32] !Dev =\n  reshape(mul_i(sub_i(i_const(7), arange(8)), i_const(4)), [1, 1, 8])'),),

    'w4a16-bad-unpack-perm': ((W4A16_KERNELS,
        'fn w4a16_unpack_reshape(nibbles: Tile[I32], bk: Int, bn: Int) -> Tile[I32] !Dev =\n  reshape(nibbles, [bk, bn])',
        'fn w4a16_unpack_reshape(nibbles: Tile[I32], bk: Int, bn: Int) -> Tile[I32] !Dev =\n  reshape(permute_tile(nibbles, [0, 2, 1]), [bk, bn])'),),

    'w4a16-drop-zero-point': ((W4A16_KERNELS,
        'fn w4a16_sub_zero(w_f32: Tile[F32], z_f32: Tile[F32]) -> Tile[F32] !Dev =\n  sub(w_f32, z_f32)',
        'fn w4a16_sub_zero(w_f32: Tile[F32], _z_f32: Tile[F32]) -> Tile[F32] !Dev =\n  w_f32'),),

    'w4a16-drop-scale': ((W4A16_KERNELS,
        'fn w4a16_mul_scale(centered: Tile[F32], s_f32: Tile[F32]) -> Tile[F32] !Dev =\n  mul(centered, s_f32)',
        'fn w4a16_mul_scale(centered: Tile[F32], _s_f32: Tile[F32]) -> Tile[F32] !Dev =\n  centered'),),

    'w4a16-scale-before-sub': ((W4A16_KERNELS,
        'fn w4a16_dequant(w_f32: Tile[F32], z_f32: Tile[F32], s_f32: Tile[F32]) -> Tile[F32] !Dev =\n  w4a16_mul_scale(w4a16_sub_zero(w_f32, z_f32), s_f32)',
        'fn w4a16_dequant(w_f32: Tile[F32], z_f32: Tile[F32], s_f32: Tile[F32]) -> Tile[F32] !Dev =\n  sub(mul(w_f32, s_f32), z_f32)'),),

    'w4a16-bad-group-idx': ((W4A16_KERNELS,
        'fn w4a16_group_idx(kt: Idx, tiles_per_group: Int) -> Idx !Dev =\n  idx_div(kt, idx_const(tiles_per_group))',
        'fn w4a16_group_idx(_kt: Idx, _tiles_per_group: Int) -> Idx !Dev =\n  idx_const(0)'),),

    'w4a16-drop-k-tail': ((W4A16_KERNELS,
        'fn w4a16_std_k_iters(k_tiles: Int) -> Int =\n  k_tiles',
        'fn w4a16_std_k_iters(k_tiles: Int) -> Int =\n  if k_tiles > 1 { k_tiles - 1 } else { 1 }'),),

    'w4a16-splitk-ignore-split-id': ((W4A16_KERNELS,
        'fn w4a16_split_k_lo(sid: Tile[I32], t_per_split: Int, k_tiles: Int) -> Tile[I32] !Dev =\n  min_i(mul_i(sid, i_const(t_per_split)), i_const(k_tiles))',
        'fn w4a16_split_k_lo(_sid: Tile[I32], _t_per_split: Int, _k_tiles: Int) -> Tile[I32] !Dev =\n  i_const(0)'),),

    'w4a16-splitk-drop-last-split': ((W4A16_KERNELS,
        'fn w4a16_reduce_splits(num_splits: Int) -> Int =\n  num_splits',
        'fn w4a16_reduce_splits(num_splits: Int) -> Int =\n  if num_splits > 1 { num_splits - 1 } else { 1 }'),),

    'w4a16-splitk-overwrite-acc': ((W4A16_KERNELS,
        'fn w4a16_reduce_step(acc: Tile[F32], part: Tile[F32]) -> Tile[F32] !Dev =\n  acc + part',
        'fn w4a16_reduce_step(_acc: Tile[F32], part: Tile[F32]) -> Tile[F32] !Dev =\n  part'),),

}
