"""GPU P0 N18 (ssd) kernel mutations."""

SSD_KERNELS = 'scripts/tile-golden/families/ssd/kernels.dawn'

MUTATIONS = {
    'ssd-drop-scan-sum': (
        (SSD_KERNELS,
            'extract, scan_sum,',
            'extract,'),
        (SSD_KERNELS,
            'fn ssd_chunk_cumsum(da_raw: Tile[F32]) -> Tile[F32] !Dev =\n'
            '  scan_sum(da_raw, dim = 0)',
            'fn ssd_chunk_cumsum(da_raw: Tile[F32]) -> Tile[F32] !Dev =\n'
            '  da_raw'),
    ),

    'ssd-drop-state-decay': ((SSD_KERNELS,
        'fn ssd_state_decay_arg(da_cs: Tile[F32], da_last: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  broadcast(da_last, tile_shape(da_cs)) - da_cs',
        'fn ssd_state_decay_arg(da_cs: Tile[F32], _da_last: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  full(tile_shape(da_cs), f32(0.0))'),),

    'ssd-flip-state-decay': ((SSD_KERNELS,
        'fn ssd_state_decay_arg(da_cs: Tile[F32], da_last: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  broadcast(da_last, tile_shape(da_cs)) - da_cs',
        'fn ssd_state_decay_arg(da_cs: Tile[F32], _da_last: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  da_cs'),),

    'ssd-pass-drop-scale': ((SSD_KERNELS,
        'fn ssd_pass_decay(da_end: Tile[F32], _bp: Int, _bn: Int) -> Tile[F32] !Dev =\n'
        '  exp(da_end)',
        'fn ssd_pass_decay(_da_end: Tile[F32], bp: Int, bn: Int) -> Tile[F32] !Dev =\n'
        '  full([bp, bn], f32(1.0))'),),

    'ssd-pass-drop-init': ((SSD_KERNELS,
        'fn ssd_pass_init(init_tile: Tile[F32], _bp: Int, _bn: Int) -> Tile[F32] !Dev =\n'
        '  init_tile',
        'fn ssd_pass_init(_init_tile: Tile[F32], bp: Int, bn: Int) -> Tile[F32] !Dev =\n'
        '  full([bp, bn], f32(0.0))'),),

    'ssd-pass-post-store': ((SSD_KERNELS,
        'fn ssd_pass_store_val(state: Tile[F32], _next_st: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  state',
        'fn ssd_pass_store_val(_state: Tile[F32], next_st: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  next_st'),),

    'ssd-scan-drop-causal-mask': ((SSD_KERNELS,
        'fn ssd_scan_causal_l(row_i: Tile[I32], col_j: Tile[I32], diff: Tile[F32], q: Int) -> Tile[F32] !Dev =\n'
        '  select(ge_i(row_i, col_j), exp(diff), full([q, q], f32(0.0)))',
        'fn ssd_scan_causal_l(_row_i: Tile[I32], _col_j: Tile[I32], diff: Tile[F32], _q: Int) -> Tile[F32] !Dev =\n'
        '  exp(diff)'),),

    'ssd-scan-drop-off-decay': ((SSD_KERNELS,
        'fn ssd_scan_off_decay(da_cs: Tile[F32], q: Int, p: Int) -> Tile[F32] !Dev =\n'
        '  broadcast(reshape(exp(min(da_cs, full([q], f32(0.0)))), [q, 1]), [q, p])',
        'fn ssd_scan_off_decay(_da_cs: Tile[F32], q: Int, p: Int) -> Tile[F32] !Dev =\n'
        '  full([q, p], f32(1.0))'),),

    'ssd-scan-drop-y-off': ((SSD_KERNELS,
        'fn ssd_scan_init_acc(y_off: Tile[F32], _q: Int, _p: Int) -> Tile[F32] !Dev =\n'
        '  y_off',
        'fn ssd_scan_init_acc(_y_off: Tile[F32], q: Int, p: Int) -> Tile[F32] !Dev =\n'
        '  full([q, p], f32(0.0))'),),

    'ssd-scan-drop-d-skip': ((SSD_KERNELS,
        'fn ssd_scan_add_d(y_ssm: Tile[F32], x_f32: Tile[F32], d_val: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  y_ssm + x_f32 * d_val',
        'fn ssd_scan_add_d(y_ssm: Tile[F32], _x_f32: Tile[F32], _d_val: Tile[F32]) -> Tile[F32] !Dev =\n'
        '  y_ssm'),),

    'ssd-scan-swap-bc-plane': ((SSD_KERNELS,
        'fn ssd_scan_c_plane(plane_chunks: Int) -> Int =\n'
        '  plane_chunks',
        'fn ssd_scan_c_plane(_plane_chunks: Int) -> Int =\n'
        '  0'),),

    'ssd-bad-group-map': ((SSD_KERNELS,
        'fn ssd_group_id(bh_id: Tile[I32], group_ratio: Int) -> Tile[I32] !Dev =\n'
        '  div_i(bh_id, i_const(group_ratio))',
        'fn ssd_group_id(_bh_id: Tile[I32], _group_ratio: Int) -> Tile[I32] !Dev =\n'
        '  i_const(0)'),),

}
