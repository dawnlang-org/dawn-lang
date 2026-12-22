"""Tile-golden mutation anchors for the f16gemm family."""

MUTATIONS = {
    'f16gemm-acc-f16': (
        ('scripts/tile-golden/kernels.dawn', 'fn gemm_mma(a: Tile[F16], b: Tile[F16], acc: Tile[F32]) -> Tile[F32] !Dev = mma(a, b, acc)', 'fn gemm_mma(a: Tile[F16], b: Tile[F16], acc: Tile[F32]) -> Tile[F32] !Dev = mma(a, b, acc.to(F16)).to(F32)'),
    ),
    'f16gemm-k-floor': (
        ('scripts/tile-golden/kernels.dawn', 'for k in d_range(0, k_blocks(shape.k, cfg.tk)) { acc = gemm_mma', 'for k in d_range(0, shape.k / cfg.tk) { acc = gemm_mma'),
    ),
    'f16gemm-bias-after-convert': (
        ('scripts/tile-golden/kernels.dawn', '  max(acc + load_at(bias, [idx_const(0)]), f_const(F32, f32(0.0))).to(BF16)', '  max(acc.to(BF16) + load_at(bias, [idx_const(0)]).to(BF16), f_const(F32, f32(0.0)).to(BF16))'),
    ),
    'f16gemm-relu-before-bias': (
        ('scripts/tile-golden/kernels.dawn', '  max(acc + load_at(bias, [idx_const(0)]), f_const(F32, f32(0.0))).to(BF16)', '  (max(acc, f_const(F32, f32(0.0))) + load_at(bias, [idx_const(0)])).to(BF16)'),
    ),
    'f16gemm-scale-dropped': (
        ('scripts/tile-golden/kernels.dawn', 'fn gemm_scale(acc: Tile[F32], alpha: Param[F32]) -> Tile[F32] !Dev = acc * scalar(alpha)', 'fn gemm_scale(acc: Tile[F32], alpha: Param[F32]) -> Tile[F32] !Dev = acc'),
    ),
    'f16gemm-no-pad': (
        ('scripts/tile-golden/kernels.dawn', '  let (p, _e) = with_arg(kernel_builder(name, hints = selected.hints), "a", In(dt, cells([shape.m, shape.k], [c.tm, c.tk], along = [Axis(0), Free])), (_kb1, a) => with_arg(_kb1, "b", In(dt, cells([shape.k, shape.n], [c.tk, c.tn], along = [Free, Axis(1)])), (_kb2, b) => with_arg(_kb2, "x", extra,', '  let (p, _e) = with_arg(kernel_builder(name, hints = selected.hints), "a", In(dt, cells([shape.m, shape.k], [c.tm, c.tk], pad = NoPadding, along = [Axis(0), Free])), (_kb1, a) => with_arg(_kb1, "b", In(dt, cells([shape.k, shape.n], [c.tk, c.tn], pad = NoPadding, along = [Free, Axis(1)])), (_kb2, b) => with_arg(_kb2, "x", extra,'),
    ),
    'f16gemm-out-roundup': (
        ('scripts/tile-golden/kernels.dawn', 'with_arg(_kb3, "o", Out(out, cells([shape.m, shape.n], [c.tm, c.tn])), (_kb4, o) => record_entry(_kb4, () => store_cell(o, epilogue(gemm_acc_loop(dt, a, b, c, shape), x))))', 'with_arg(_kb3, "o", Out(out, cells([(shape.m + c.tm - 1) / c.tm * c.tm, (shape.n + c.tn - 1) / c.tn * c.tn], [c.tm, c.tn])), (_kb4, o) => record_entry(_kb4, () => store_cell(o, epilogue(gemm_acc_loop(dt, a, b, c, shape), x))))'),
    ),
    'f16gemm-bias-short': (
        ('scripts/tile-golden/kernels.dawn', 'fn gemm_bias_arg(shape: MmShape, tn: Int) -> Arg[F32] = In(F32, cells([1, shape.n], [1, tn], along = [Free, Axis(1)]))', 'fn gemm_bias_arg(shape: MmShape, tn: Int) -> Arg[F32] = In(F32, cells([1, shape.n - 1], [1, tn], along = [Free, Axis(1)]))'),
    ),
}
