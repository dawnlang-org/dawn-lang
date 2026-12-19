"""N13a Fused LLM Backward Core Suite (SwiGLU, Cross-Entropy, RMSNorm) kernel mutations."""

LLM_BWD_KERNELS = 'scripts/tile-golden/families/llm_bwd/kernels.dawn'

MUTATIONS = {
    'swiglu-bwd-drop-deriv-term': ((LLM_BWD_KERNELS,
        'fn swiglu_bwd_silu_prime(gf: Tile[F32], sig: Tile[F32]) -> Tile[F32] !Dev =\n  sig * (f_const(F32, f32(1.0)) + gf * (f_const(F32, f32(1.0)) - sig))',
        'fn swiglu_bwd_silu_prime(_gf: Tile[F32], sig: Tile[F32]) -> Tile[F32] !Dev =\n  sig'),),

    'swiglu-bwd-swap-outputs': ((LLM_BWD_KERNELS,
        'fn swiglu_bwd_store[O](d_gate: Param[O], d_up: Param[O], dg: Tile[O], du: Tile[O]) -> Unit !Dev = {\n  store_cell(d_gate, dg)\n  store_cell(d_up, du)\n}',
        'fn swiglu_bwd_store[O](d_gate: Param[O], d_up: Param[O], dg: Tile[O], du: Tile[O]) -> Unit !Dev = {\n  store_cell(d_gate, du)\n  store_cell(d_up, dg)\n}'),),

    'swiglu-bwd-exp-pos-sign': ((LLM_BWD_KERNELS,
        'fn swiglu_bwd_exp_arg(gf: Tile[F32]) -> Tile[F32] !Dev =\n  -gf',
        'fn swiglu_bwd_exp_arg(gf: Tile[F32]) -> Tile[F32] !Dev =\n  gf'),),

    'swiglu-bwd-packed-bad-off': ((LLM_BWD_KERNELS,
        'fn swiglu_bwd_packed_up_off(dim: Int) -> Int =\n  dim',
        'fn swiglu_bwd_packed_up_off(_dim: Int) -> Int =\n  0'),),

    'ce-bwd-drop-target-one': ((LLM_BWD_KERNELS,
        'fn ce_bwd_sub_target(p: Tile[F32], w_tgt: Tile[F32], one_hot: Tile[F32]) -> Tile[F32] !Dev =\n  p - w_tgt * one_hot',
        'fn ce_bwd_sub_target(p: Tile[F32], _w_tgt: Tile[F32], _one_hot: Tile[F32]) -> Tile[F32] !Dev =\n  p'),),

    'ce-bwd-drop-ignore-zero': ((LLM_BWD_KERNELS,
        'fn ce_bwd_ignore_tile[O](out_dt: Dtype[O], bv: Int) -> Tile[O] !Dev =\n  full([1, bv], f32(0.0)).to(out_dt)',
        'fn ce_bwd_ignore_tile[O](out_dt: Dtype[O], bv: Int) -> Tile[O] !Dev =\n  full([1, bv], f32(1.0)).to(out_dt)'),),

    'ce-bwd-drop-dloss-mul': ((LLM_BWD_KERNELS,
        'fn ce_bwd_scale_dloss(grad: Tile[F32], g_r: Tile[F32]) -> Tile[F32] !Dev =\n  grad * g_r',
        'fn ce_bwd_scale_dloss(grad: Tile[F32], _g_r: Tile[F32]) -> Tile[F32] !Dev =\n  grad'),),

    'ce-bwd-smooth-drop-eps-v': ((LLM_BWD_KERNELS,
        'fn ce_bwd_sub_smooth(grad: Tile[F32], eps_over_v: Float) -> Tile[F32] !Dev =\n  grad - f_const(F32, f32(eps_over_v))',
        'fn ce_bwd_sub_smooth(grad: Tile[F32], _eps_over_v: Float) -> Tile[F32] !Dev =\n  grad'),),

    'rmsnorm-bwd-drop-proj': ((LLM_BWD_KERNELS,
        'fn rmsnorm_bwd_dx(wdy: Tile[F32], xv: Tile[F32], c: Tile[F32], rstd: Tile[F32]) -> Tile[F32] !Dev =\n  (wdy - xv * c) * rstd',
        'fn rmsnorm_bwd_dx(wdy: Tile[F32], _xv: Tile[F32], _c: Tile[F32], rstd: Tile[F32]) -> Tile[F32] !Dev =\n  wdy * rstd'),),

    'rmsnorm-bwd-div-padded-d': ((LLM_BWD_KERNELS,
        'fn rmsnorm_bwd_denom(dim: Int, _block: Int) -> Tile[F32] !Dev =\n  f_const(F32, f32(to_float(dim)))',
        'fn rmsnorm_bwd_denom(_dim: Int, block: Int) -> Tile[F32] !Dev =\n  f_const(F32, f32(to_float(block)))'),),

    'rmsnorm-bwd-bad-row-part': ((LLM_BWD_KERNELS,
        'fn rmsnorm_bwd_row_start(g_tile: Tile[I32], q: Int, rem: Int) -> Tile[I32] !Dev =\n  add_i(mul_i(g_tile, i_const(q)), min_i(g_tile, i_const(rem)))',
        'fn rmsnorm_bwd_row_start(g_tile: Tile[I32], q: Int, _rem: Int) -> Tile[I32] !Dev =\n  mul_i(g_tile, i_const(q))'),),

    'rmsnorm-bwd-dgamma-drop-g0': ((LLM_BWD_KERNELS,
        'fn rmsnorm_bwd_dgamma_start() -> Int = 0',
        'fn rmsnorm_bwd_dgamma_start() -> Int = 1'),),
}
