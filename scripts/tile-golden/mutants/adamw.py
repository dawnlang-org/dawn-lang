"""N15 Fused Mixed-Precision AdamW Optimizer Step kernel mutations."""

ADAMW_KERNELS = 'scripts/tile-golden/families/adamw/kernels.dawn'

MUTATIONS = {
    'adamw-drop-weight-decay': ((ADAMW_KERNELS,
        'fn adamw_decay_w(w: Tile[F32], lr: Tile[F32], wd: Tile[F32], zero: Tile[F32]) -> Tile[F32] !Dev =\n  fma(sub(zero, mul(lr, wd)), w, w)',
        'fn adamw_decay_w(w: Tile[F32], _lr: Tile[F32], _wd: Tile[F32], _zero: Tile[F32]) -> Tile[F32] !Dev =\n  w'),),

    'adamw-coupled-l2': (
        (ADAMW_KERNELS,
            'fn adamw_decay_w(w: Tile[F32], lr: Tile[F32], wd: Tile[F32], zero: Tile[F32]) -> Tile[F32] !Dev =\n  fma(sub(zero, mul(lr, wd)), w, w)',
            'fn adamw_decay_w(w: Tile[F32], _lr: Tile[F32], _wd: Tile[F32], _zero: Tile[F32]) -> Tile[F32] !Dev =\n  w'),
        (ADAMW_KERNELS,
            'fn adamw_eff_grad(g: Tile[F32], _w: Tile[F32], _wd: Tile[F32]) -> Tile[F32] !Dev =\n  g',
            'fn adamw_eff_grad(g: Tile[F32], w: Tile[F32], wd: Tile[F32]) -> Tile[F32] !Dev =\n  fma(wd, w, g)'),
    ),

    'adamw-drop-bc1': ((ADAMW_KERNELS,
        'fn adamw_step_size(lr: Tile[F32], inv_bc1: Tile[F32]) -> Tile[F32] !Dev =\n  mul(lr, inv_bc1)',
        'fn adamw_step_size(lr: Tile[F32], _inv_bc1: Tile[F32]) -> Tile[F32] !Dev =\n  lr'),),

    'adamw-drop-bc2': ((ADAMW_KERNELS,
        'fn adamw_v_hat(v_new: Tile[F32], inv_bc2: Tile[F32]) -> Tile[F32] !Dev =\n  mul(v_new, inv_bc2)',
        'fn adamw_v_hat(v_new: Tile[F32], _inv_bc2: Tile[F32]) -> Tile[F32] !Dev =\n  v_new'),),

    'adamw-drop-sqrt': ((ADAMW_KERNELS,
        'fn adamw_sqrt_v(v_hat: Tile[F32]) -> Tile[F32] !Dev =\n  sqrt(v_hat)',
        'fn adamw_sqrt_v(v_hat: Tile[F32]) -> Tile[F32] !Dev =\n  v_hat'),),

    'adamw-drop-eps': ((ADAMW_KERNELS,
        'fn adamw_add_eps(s: Tile[F32], eps: Tile[F32]) -> Tile[F32] !Dev =\n  add(s, eps)',
        'fn adamw_add_eps(s: Tile[F32], _eps: Tile[F32]) -> Tile[F32] !Dev =\n  s'),),

    'adamw-drop-grad-scale': ((ADAMW_KERNELS,
        'fn adamw_scale_grad(g0: Tile[F32], grad_scale: Tile[F32]) -> Tile[F32] !Dev =\n  mul(g0, grad_scale)',
        'fn adamw_scale_grad(g0: Tile[F32], _grad_scale: Tile[F32]) -> Tile[F32] !Dev =\n  g0'),),

    'adamw-swap-betas': ((ADAMW_KERNELS,
        'fn adamw_load_betas(hp: Tile[F32]) -> (Tile[F32], Tile[F32]) !Dev =\n  (extract(hp, [1], [idx_const(1)]), extract(hp, [1], [idx_const(2)]))',
        'fn adamw_load_betas(hp: Tile[F32]) -> (Tile[F32], Tile[F32]) !Dev =\n  (extract(hp, [1], [idx_const(2)]), extract(hp, [1], [idx_const(1)]))'),),

    'adamw-skip-m-store': ((ADAMW_KERNELS,
        'fn adamw_store_m(p: Param[F32], base: Idx, _m_old: Tile[F32], m_new: Tile[F32], valid: Tile[Bool]) -> Unit !Dev =\n  adamw_store_shared(p, base, m_new, valid)',
        'fn adamw_store_m(p: Param[F32], base: Idx, m_old: Tile[F32], _m_new: Tile[F32], valid: Tile[Bool]) -> Unit !Dev =\n  adamw_store_shared(p, base, m_old, valid)'),),

    'adamw-skip-v-store': ((ADAMW_KERNELS,
        'fn adamw_store_v(p: Param[F32], base: Idx, _v_old: Tile[F32], v_new: Tile[F32], valid: Tile[Bool]) -> Unit !Dev =\n  adamw_store_shared(p, base, v_new, valid)',
        'fn adamw_store_v(p: Param[F32], base: Idx, v_old: Tile[F32], _v_new: Tile[F32], valid: Tile[Bool]) -> Unit !Dev =\n  adamw_store_shared(p, base, v_old, valid)'),),

    'adamw-skip-model-sync': ((ADAMW_KERNELS,
        'fn adamw_model_out[M: FloatDtype](model_dt: Dtype[M], _w_old: Tile[F32], w_new: Tile[F32]) -> Tile[M] !Dev =\n  w_new.to(model_dt)',
        'fn adamw_model_out[M: FloatDtype](model_dt: Dtype[M], w_old: Tile[F32], _w_new: Tile[F32]) -> Tile[M] !Dev =\n  w_old.to(model_dt)'),),

    'adamw-drop-tail-mask': ((ADAMW_KERNELS,
        'fn adamw_store_shared(p: Param[F32], base: Idx, v: Tile[F32], valid: Tile[Bool]) -> Unit !Dev =\n  store(p, base, v, mask = Some(valid))',
        'fn adamw_store_shared(p: Param[F32], base: Idx, v: Tile[F32], _valid: Tile[Bool]) -> Unit !Dev =\n  store(p, base, v)'),),
}
