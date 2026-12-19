"""GPU P0 N17 (qknorm) kernel mutations."""

QKNORM_KERNELS = 'scripts/tile-golden/families/qknorm/kernels.dawn'

MUTATIONS = {
    'qknorm-drop-rmsnorm': ((QKNORM_KERNELS,
        'fn qknorm_scale_x(x_f32: Tile[F32], inv_rms: Tile[F32], w: Tile[F32], bh: Int, head_dim: Int) -> Tile[F32] !Dev = {\n'
        '  let w_bh = if bh == 1 { w } else { broadcast(w, [bh, head_dim]) }\n'
        '  x_f32 * broadcast(inv_rms, [bh, head_dim]) * w_bh\n'
        '}',
        'fn qknorm_scale_x(x_f32: Tile[F32], _inv_rms: Tile[F32], _w: Tile[F32], _bh: Int, _head_dim: Int) -> Tile[F32] !Dev =\n'
        '  x_f32'),),

    'qknorm-drop-gamma': ((QKNORM_KERNELS,
        'fn qknorm_gamma_weight(gamma: Tile[F32], gamma_offset: Float) -> Tile[F32] !Dev =\n'
        '  gamma + f_const(F32, f32(qknorm_gamma_offset_val(gamma_offset)))',
        'fn qknorm_gamma_weight(gamma: Tile[F32], gamma_offset: Float) -> Tile[F32] !Dev =\n'
        '  full(tile_shape(gamma), f32(1.0 + qknorm_gamma_offset_val(gamma_offset)))'),),

    'qknorm-drop-gamma-offset': ((QKNORM_KERNELS,
        'fn qknorm_gamma_offset_val(gamma_offset: Float) -> Float =\n  gamma_offset',
        'fn qknorm_gamma_offset_val(_gamma_offset: Float) -> Float =\n  0.0'),),

    'qknorm-drop-eps': ((QKNORM_KERNELS,
        'fn qknorm_rms_inv(mean_sq: Tile[F32], eps: Float) -> Tile[F32] !Dev =\n'
        '  rsqrt(mean_sq + f_const(F32, f32(eps)))',
        'fn qknorm_rms_inv(mean_sq: Tile[F32], _eps: Float) -> Tile[F32] !Dev =\n'
        '  rsqrt(mean_sq)'),),

    'qknorm-rope-bad-sign': ((QKNORM_KERNELS,
        'fn qknorm_rot_y0(x0: Tile[F32], x1: Tile[F32], c: Tile[F32], s: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  x0 * c - x1 * s',
        'fn qknorm_rot_y0(x0: Tile[F32], x1: Tile[F32], c: Tile[F32], s: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  x0 * c + x1 * s'),),

    'qknorm-rope-swap-cos-sin': ((QKNORM_KERNELS,
        '  (load_view(cs_v, [row, z]), load_view(cs_v, [row, idx_const(1)]))',
        '  (load_view(cs_v, [row, idx_const(1)]), load_view(cs_v, [row, z]))'),),

    'qknorm-rope-wrong-layout': ((QKNORM_KERNELS,
        'fn qknorm_is_interleaved(interleaved: Bool) -> Bool =\n  interleaved',
        'fn qknorm_is_interleaved(_interleaved: Bool) -> Bool =\n  false'),),

    'qknorm-rope-ignore-pos': ((QKNORM_KERNELS,
        'fn qknorm_pos_row(pos_ids: Param[I32], max_seq: Int) -> Tile[I32] !Dev =\n'
        '  max_i(i_const(0), min_i(load_cell(pos_ids), i_const(max_seq - 1)))',
        'fn qknorm_pos_row(_pos_ids: Param[I32], _max_seq: Int) -> Tile[I32] !Dev =\n'
        '  i_const(0)'),),

    'qknorm-drop-slot-guard': ((QKNORM_KERNELS,
        'fn qknorm_slot_guard(slot: Tile[I32], total_slots: Int) -> Unit !Dev =\n'
        '  d_return_if(lt_i(slot, i_const(0)) | ge_i(slot, i_const(total_slots)))',
        'fn qknorm_slot_guard(_slot: Tile[I32], _total_slots: Int) -> Unit !Dev =\n'
        '  ()'),),

    'qknorm-drop-v-plane-offset': ((QKNORM_KERNELS,
        'fn qknorm_v_row(k_row: Tile[I32], plane_rows: Int) -> Tile[I32] !Dev =\n'
        '  add_i(k_row, i_const(plane_rows))',
        'fn qknorm_v_row(k_row: Tile[I32], _plane_rows: Int) -> Tile[I32] !Dev =\n'
        '  k_row'),),

    'qknorm-swap-hkv-page-stride': ((QKNORM_KERNELS,
        'fn qknorm_k_row(phys_page: Tile[I32], h_kv: Tile[I32], page_off: Tile[I32], hkv: Int, page_size: Int) -> Tile[I32] !Dev =\n'
        '  add_i(mul_i(add_i(mul_i(phys_page, i_const(hkv)), h_kv), i_const(page_size)), page_off)',
        'fn qknorm_k_row(phys_page: Tile[I32], h_kv: Tile[I32], page_off: Tile[I32], hkv: Int, page_size: Int) -> Tile[I32] !Dev =\n'
        '  add_i(mul_i(add_i(mul_i(phys_page, i_const(page_size)), page_off), i_const(hkv)), h_kv)'),),

    'qknorm-norm-v-mistake': ((QKNORM_KERNELS,
        'fn qknorm_v_passthrough(v_f32: Tile[F32], _gamma_k: Tile[F32], _s: QkNormRopeShape) -> Tile[F32] !Dev =\n'
        '  v_f32',
        'fn qknorm_v_passthrough(v_f32: Tile[F32], gamma_k: Tile[F32], s: QkNormRopeShape) -> Tile[F32] !Dev =\n'
        '  qknorm_apply_rmsnorm(v_f32, gamma_k, 1, s.head_dim, s.eps, s.gamma_offset)'),),

}
