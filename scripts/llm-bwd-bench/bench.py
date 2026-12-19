#!/usr/bin/env python3
"""Cold-L2 backward bandwidth and peak-memory benchmark for GPU P0 N13a.

Benchmarks Dawn N13a fused LLM backward kernels against PyTorch backward():
  1. SwiGLU backward (BF16 -> BF16, separate & packed): M = 4096, D in {8192, 11008, 14336}
  2. Cross-Entropy backward (BF16 -> BF16): N = 4096, V in {32000, 50257, 128256, 152064}
     plus torch.cuda.max_memory_allocated() peak-memory savings (Dawn N9+N13a vs PyTorch)
  3. Deterministic two-stage RMSNorm backward (BF16 -> BF16 and BF16 -> F32):
     M = 4096, D in {1024, 3072, 4096, 8192, 12288}, single cudaEvent wrapping Stage 1 + Stage 2.

Protocol:
  - Assembles every kernel with pinned tileiras -O3 and asserts LOCAL_SIZE_BYTES == 0.
  - Verifies numerical accuracy against PyTorch on the live GPU before timing.
  - Flushes at least 2 * L2_cache_size (min 128 MiB) before every timed sample.
  - Interleaves Dawn and PyTorch across --rounds (default 15) and reports median latency
    (us), effective HBM bandwidth (GB/s), speedup vs PyTorch, and CE peak memory ratio.

This harness lives outside TILE_PATHS (scripts/tile-gpu-diff/inputs.py).
"""
import argparse
import ctypes
import json
import math
import shutil
import statistics
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FUNC_ATTR = dict(max_threads=0, shared=1, const=2, local=3, regs=4)


class Driver:
    def __init__(self):
        self.lib = ctypes.CDLL("libcuda.so.1")

    def call(self, name, *args):
        status = getattr(self.lib, name)(*args)
        if status != 0:
            raise RuntimeError(f"{name} returned CUDA error {status}")

    def load(self, cubin_bytes):
        mod = ctypes.c_void_p()
        self.call("cuModuleLoadData", ctypes.byref(mod), ctypes.c_char_p(cubin_bytes))
        return mod

    def function(self, mod, name):
        fn = ctypes.c_void_p()
        self.call("cuModuleGetFunction", ctypes.byref(fn), mod, name.encode())
        return fn

    def unload(self, mod):
        self.call("cuModuleUnload", mod)

    def attr(self, fn, key):
        val = ctypes.c_int()
        self.call("cuFuncGetAttribute", ctypes.byref(val), FUNC_ATTR[key], fn)
        return val.value

    def launch(self, fn, grid, stream, arg_objs):
        params = (ctypes.c_void_p * len(arg_objs))(*(ctypes.addressof(a) for a in arg_objs))
        gx, gy, gz = grid
        self.call(
            "cuLaunchKernel",
            fn,
            ctypes.c_uint(gx), ctypes.c_uint(gy), ctypes.c_uint(gz),
            ctypes.c_uint(1), ctypes.c_uint(1), ctypes.c_uint(1),
            ctypes.c_uint(0),
            ctypes.c_void_p(stream),
            params,
            ctypes.c_void_p(0),
        )


def ceil_div(a, b):
    return (a + b - 1) // b


def build_recorder(work_dir, dawnc_bin, std_dir):
    proj = work_dir / "rec_proj"
    (proj / "src").mkdir(parents=True, exist_ok=True)
    shutil.copy(ROOT / "scripts/tile-golden/families/llm_bwd/kernels.dawn", proj / "src/main.dawn")
    (proj / "dawn.toml").write_text(
        'schema = 1\n'
        'name = "llm_bwd_rec"\n\n'
        '[deps]\n'
        f'tileir = "{ROOT / "packages/tileir"}"\n'
        f'tileref = "{ROOT / "packages/tileref"}"\n'
    )
    bin_out = work_dir / "llm_bwd_rec.bin"
    subprocess.run(
        [str(dawnc_bin), "build", "--std", str(std_dir), str(proj), "-o", str(bin_out)],
        check=True,
    )
    return bin_out


def emit_and_assemble(rec_bin, tileiras, gpu_name, work_dir, kind, kid, rows, dim, g_blocks, in_dt, out_dt):
    out_dir = work_dir / f"emit_{kid}"
    out_dir.mkdir(parents=True, exist_ok=True)
    proc = subprocess.run(
        [
            str(rec_bin), "--llm-bwd-bench-record", gpu_name, str(out_dir),
            kind, kid, str(rows), str(dim), str(g_blocks), in_dt, out_dt,
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    meta = None
    for line in proc.stdout.splitlines():
        if line.startswith("kernel "):
            tok = line.split()
            meta = dict(
                kind=tok[1], id=tok[2], rows=int(tok[3]), dim=int(tok[4]),
                p1=int(tok[5]), p2=int(tok[6]), in_dt=tok[7], out_dt=tok[8],
            )
    if meta is None:
        raise RuntimeError(f"recorder emitted no metadata for {kid}:\n{proc.stdout}\n{proc.stderr}")
    cubins = {}
    for bc in sorted(out_dir.glob("*.tilebc")):
        cb = bc.with_suffix(".cubin")
        subprocess.run(
            [str(tileiras), "-O3", "--gpu-name", gpu_name, "-o", str(cb), str(bc)],
            check=True,
        )
        cubins[bc.stem] = cb.read_bytes()
    return meta, cubins


def time_interleaved(torch, flush_buf, fn_a, fn_b, rounds, warmup=3):
    for _ in range(warmup):
        fn_a()
        fn_b()
    torch.cuda.synchronize()
    times_a, times_b = [], []
    for r in range(rounds):
        order = [("a", fn_a, times_a), ("b", fn_b, times_b)]
        if r % 2 == 1:
            order.reverse()
        for _, fn, dst in order:
            flush_buf.zero_()
            s = torch.cuda.Event(enable_timing=True)
            e = torch.cuda.Event(enable_timing=True)
            s.record()
            fn()
            e.record()
            torch.cuda.synchronize()
            dst.append(s.elapsed_time(e) * 1000.0)  # microseconds
    return statistics.median(times_a), statistics.median(times_b)


def bench_swiglu(torch, drv, rec_bin, tileiras, gpu_name, work_dir, flush_buf, rounds):
    stream = torch.cuda.current_stream().cuda_stream
    results = []
    for rows, dim in [(4096, 8192), (4096, 11008), (4096, 14336)]:
        for mode in ("swiglu_bwd", "swiglu_packed"):
            kid = f"{mode}_{rows}x{dim}"
            meta, cubins = emit_and_assemble(
                rec_bin, tileiras, gpu_name, work_dir, mode, kid, rows, dim, 0, "bf16", "bf16"
            )
            mod = drv.load(cubins[kid])
            fn = drv.function(mod, kid)
            loc = drv.attr(fn, "local")
            regs = drv.attr(fn, "regs")
            if loc != 0:
                raise RuntimeError(f"{kid} spilled LOCAL={loc}")

            torch.manual_seed(1301)
            dy = torch.randn((rows, dim), device="cuda", dtype=torch.bfloat16)
            g = torch.randn((rows, dim), device="cuda", dtype=torch.bfloat16)
            u = torch.randn((rows, dim), device="cuda", dtype=torch.bfloat16)

            # Reference via PyTorch autograd
            g_pt = g.detach().clone().requires_grad_(True)
            u_pt = u.detach().clone().requires_grad_(True)
            y_pt = torch.nn.functional.silu(g_pt) * u_pt
            y_pt.backward(dy)
            ref_dg = g_pt.grad.detach().clone()
            ref_du = u_pt.grad.detach().clone()

            grid = (ceil_div(rows, meta["p1"]), ceil_div(dim, meta["p2"]), 1)
            if mode == "swiglu_bwd":
                dg_out = torch.empty_like(g)
                du_out = torch.empty_like(u)
                args = [
                    ctypes.c_void_p(dy.data_ptr()),
                    ctypes.c_void_p(g.data_ptr()),
                    ctypes.c_void_p(u.data_ptr()),
                    ctypes.c_void_p(dg_out.data_ptr()),
                    ctypes.c_void_p(du_out.data_ptr()),
                ]
                dawn_fn = lambda: drv.launch(fn, grid, stream, args)
                dawn_fn()
                torch.cuda.synchronize()
                max_err = max(
                    (dg_out.float() - ref_dg.float()).abs().max().item(),
                    (du_out.float() - ref_du.float()).abs().max().item(),
                )
            else:
                gu = torch.cat([g, u], dim=1).contiguous()
                dgu = torch.empty_like(gu)
                args = [
                    ctypes.c_void_p(dy.data_ptr()),
                    ctypes.c_void_p(gu.data_ptr()),
                    ctypes.c_void_p(dgu.data_ptr()),
                ]
                dawn_fn = lambda: drv.launch(fn, grid, stream, args)
                dawn_fn()
                torch.cuda.synchronize()
                max_err = max(
                    (dgu[:, :dim].float() - ref_dg.float()).abs().max().item(),
                    (dgu[:, dim:].float() - ref_du.float()).abs().max().item(),
                )
            if max_err > 0.15:
                raise RuntimeError(f"{kid} accuracy check failed: max_err={max_err}")

            def pt_bwd():
                g_t = g.detach().requires_grad_(True)
                u_t = u.detach().requires_grad_(True)
                with torch.enable_grad():
                    y_t = torch.nn.functional.silu(g_t) * u_t
                # Time backward only using pre-built graph via retain_graph on fresh tensors?
                # Build graph outside timing instead!
                return y_t

            # Pre-allocate graph per sample outside the timed region for pure backward timing
            def time_swiglu_pair():
                for _ in range(3):
                    dawn_fn()
                    g_t = g.detach().requires_grad_(True)
                    u_t = u.detach().requires_grad_(True)
                    (torch.nn.functional.silu(g_t) * u_t).backward(dy)
                torch.cuda.synchronize()
                td, tp = [], []
                for r in range(rounds):
                    for who in (("d", "p") if r % 2 == 0 else ("p", "d")):
                        if who == "d":
                            flush_buf.zero_()
                            s = torch.cuda.Event(enable_timing=True)
                            e = torch.cuda.Event(enable_timing=True)
                            s.record()
                            dawn_fn()
                            e.record()
                            torch.cuda.synchronize()
                            td.append(s.elapsed_time(e) * 1000.0)
                        else:
                            g_t = g.detach().requires_grad_(True)
                            u_t = u.detach().requires_grad_(True)
                            y_t = torch.nn.functional.silu(g_t) * u_t
                            torch.cuda.synchronize()
                            flush_buf.zero_()
                            s = torch.cuda.Event(enable_timing=True)
                            e = torch.cuda.Event(enable_timing=True)
                            s.record()
                            y_t.backward(dy)
                            e.record()
                            torch.cuda.synchronize()
                            tp.append(s.elapsed_time(e) * 1000.0)
                return statistics.median(td), statistics.median(tp)

            dawn_us, pt_us = time_swiglu_pair()
            eff_bytes = 5 * rows * dim * 2
            dawn_gbs = eff_bytes / (dawn_us * 1e-6) / 1e9
            pt_gbs = eff_bytes / (pt_us * 1e-6) / 1e9
            drv.unload(mod)
            row = dict(
                family="swiglu", mode=mode, rows=rows, dim=dim, dtype="bf16",
                regs=regs, local=loc, max_err=round(max_err, 6),
                dawn_us=round(dawn_us, 2), pt_us=round(pt_us, 2),
                dawn_gbs=round(dawn_gbs, 1), pt_gbs=round(pt_gbs, 1),
                speedup=round(pt_us / dawn_us, 3),
            )
            results.append(row)
            print(
                f"SWIGLU {mode:13s} {rows}x{dim:<5d} dawn={dawn_us:7.1f}us ({dawn_gbs:6.1f} GB/s) "
                f"pt={pt_us:7.1f}us ({pt_gbs:6.1f} GB/s) speedup={row['speedup']:.2f}x err={max_err:.4f}"
            )
    return results


def bench_cross_entropy(torch, drv, rec_bin, tileiras, gpu_name, work_dir, flush_buf, rounds):
    stream = torch.cuda.current_stream().cuda_stream
    results = []
    ign = -100
    for rows, vocab in [(4096, 32000), (4096, 50257), (4096, 128256), (4096, 152064)]:
        fid = f"ce_fwd_{rows}x{vocab}"
        bid = f"ce_bwd_{rows}x{vocab}"
        _, fc = emit_and_assemble(rec_bin, tileiras, gpu_name, work_dir, "ce_fwd", fid, rows, vocab, 0, "bf16", "f32")
        bmeta, bc = emit_and_assemble(rec_bin, tileiras, gpu_name, work_dir, "ce_bwd", bid, rows, vocab, 0, "bf16", "bf16")
        fmod = drv.load(fc[fid])
        ffn = drv.function(fmod, fid)
        bmod = drv.load(bc[bid])
        bfn = drv.function(bmod, bid)
        loc = drv.attr(bfn, "local")
        regs = drv.attr(bfn, "regs")
        if loc != 0 or drv.attr(ffn, "local") != 0:
            raise RuntimeError(f"{bid} spilled LOCAL")

        torch.manual_seed(1302)
        logits = torch.randn((rows, vocab), device="cuda", dtype=torch.bfloat16)
        targets = torch.randint(0, vocab, (rows,), device="cuda", dtype=torch.int32)
        targets_i64 = targets.to(torch.int64)
        d_loss = torch.full((rows,), 1.0 / rows, device="cuda", dtype=torch.float32)

        # Peak memory comparison (extra working memory beyond input logits + targets)
        torch.cuda.synchronize()
        base_mem = torch.cuda.memory_allocated()
        torch.cuda.reset_peak_memory_stats()
        loss_buf = torch.empty((rows,), device="cuda", dtype=torch.float32)
        lse_buf = torch.empty((rows,), device="cuda", dtype=torch.float32)
        d_logits = torch.empty_like(logits)
        ign_c = ctypes.c_int32(ign)
        fargs = [
            ctypes.c_void_p(logits.data_ptr()),
            ctypes.c_void_p(targets.data_ptr()),
            ctypes.c_void_p(loss_buf.data_ptr()),
            ctypes.c_void_p(lse_buf.data_ptr()),
            ign_c,
        ]
        bargs = [
            ctypes.c_void_p(logits.data_ptr()),
            ctypes.c_void_p(targets.data_ptr()),
            ctypes.c_void_p(lse_buf.data_ptr()),
            ctypes.c_void_p(d_loss.data_ptr()),
            ign_c,
            ctypes.c_void_p(d_logits.data_ptr()),
        ]
        bgrid = (rows, ceil_div(vocab, bmeta["p1"]), 1)
        drv.launch(ffn, (rows, 1, 1), stream, fargs)
        drv.launch(bfn, bgrid, stream, bargs)
        torch.cuda.synchronize()
        dawn_extra_bytes = torch.cuda.max_memory_allocated() - base_mem
        dawn_aux_bytes = loss_buf.numel() * 4 + lse_buf.numel() * 4 + d_loss.numel() * 4

        # Reference + PyTorch peak memory
        z_pt = logits.detach().clone().requires_grad_(True)
        torch.cuda.synchronize()
        pt_base = torch.cuda.memory_allocated()
        torch.cuda.reset_peak_memory_stats()
        loss_pt = torch.nn.functional.cross_entropy(z_pt, targets_i64, reduction="mean")
        loss_pt.backward()
        torch.cuda.synchronize()
        pt_extra_bytes = torch.cuda.max_memory_allocated() - pt_base
        ref_dz = z_pt.grad.detach().clone()
        max_err = (d_logits.float() - ref_dz.float()).abs().max().item()
        del z_pt, loss_pt, ref_dz
        if max_err > 1e-2:
            raise RuntimeError(f"{bid} accuracy failed: max_err={max_err}")

        # Timed pure backward (interleaved, cold-L2)
        dawn_fn = lambda: drv.launch(bfn, bgrid, stream, bargs)
        for _ in range(3):
            dawn_fn()
            zt = logits.detach().requires_grad_(True)
            torch.nn.functional.cross_entropy(zt, targets_i64, reduction="mean").backward()
        torch.cuda.synchronize()
        td, tp = [], []
        for r in range(rounds):
            for who in (("d", "p") if r % 2 == 0 else ("p", "d")):
                if who == "d":
                    flush_buf.zero_()
                    s = torch.cuda.Event(enable_timing=True)
                    e = torch.cuda.Event(enable_timing=True)
                    s.record()
                    dawn_fn()
                    e.record()
                    torch.cuda.synchronize()
                    td.append(s.elapsed_time(e) * 1000.0)
                else:
                    zt = logits.detach().requires_grad_(True)
                    lt = torch.nn.functional.cross_entropy(zt, targets_i64, reduction="mean")
                    torch.cuda.synchronize()
                    flush_buf.zero_()
                    s = torch.cuda.Event(enable_timing=True)
                    e = torch.cuda.Event(enable_timing=True)
                    s.record()
                    lt.backward()
                    e.record()
                    torch.cuda.synchronize()
                    tp.append(s.elapsed_time(e) * 1000.0)
                    del zt, lt
        dawn_us = statistics.median(td)
        pt_us = statistics.median(tp)
        eff_bytes = 2 * rows * vocab * 2 + rows * 12
        dawn_gbs = eff_bytes / (dawn_us * 1e-6) / 1e9
        pt_gbs = eff_bytes / (pt_us * 1e-6) / 1e9
        drv.unload(fmod)
        drv.unload(bmod)
        del logits, targets, targets_i64, d_loss, loss_buf, lse_buf, d_logits
        torch.cuda.empty_cache()

        row = dict(
            family="cross_entropy", rows=rows, vocab=vocab, dtype="bf16",
            regs=regs, local=loc, max_err=round(max_err, 6),
            dawn_us=round(dawn_us, 2), pt_us=round(pt_us, 2),
            dawn_gbs=round(dawn_gbs, 1), pt_gbs=round(pt_gbs, 1),
            speedup=round(pt_us / dawn_us, 3),
            dawn_extra_mib=round(dawn_extra_bytes / (1024 * 1024), 2),
            pt_extra_mib=round(pt_extra_bytes / (1024 * 1024), 2),
            dawn_aux_kib=round(dawn_aux_bytes / 1024, 2),
            mem_ratio=round(pt_extra_bytes / max(1, dawn_extra_bytes), 3),
        )
        results.append(row)
        print(
            f"CE_BWD {rows}x{vocab:<6d} dawn={dawn_us:7.1f}us ({dawn_gbs:6.1f} GB/s) "
            f"pt={pt_us:7.1f}us ({pt_gbs:6.1f} GB/s) speedup={row['speedup']:.2f}x "
            f"extra_mem dawn={row['dawn_extra_mib']:.1f}MiB vs pt={row['pt_extra_mib']:.1f}MiB ({row['mem_ratio']:.2f}x)"
        )
    return results


def bench_rmsnorm(torch, drv, rec_bin, tileiras, gpu_name, work_dir, flush_buf, rounds):
    stream = torch.cuda.current_stream().cuda_stream
    results = []
    eps = 1e-5
    eps_c = ctypes.c_float(eps)
    for out_dt in ("bf16", "f32"):
        out_torch = torch.bfloat16 if out_dt == "bf16" else torch.float32
        out_b = 2 if out_dt == "bf16" else 4
        for rows, dim in [(4096, 1024), (4096, 3072), (4096, 4096), (4096, 8192), (4096, 12288)]:
            kid = f"rn_bwd_{out_dt}_{rows}x{dim}"
            meta, cubins = emit_and_assemble(
                rec_bin, tileiras, gpu_name, work_dir, "rmsnorm_bwd", kid, rows, dim, 0, "bf16", out_dt
            )
            g_blocks = meta["p1"]
            dg_bd = meta["p2"]
            m1 = drv.load(cubins[f"{kid}_part"])
            f1 = drv.function(m1, f"{kid}_part")
            m2 = drv.load(cubins[f"{kid}_dgamma"])
            f2 = drv.function(m2, f"{kid}_dgamma")
            loc1, loc2 = drv.attr(f1, "local"), drv.attr(f2, "local")
            regs1, regs2 = drv.attr(f1, "regs"), drv.attr(f2, "regs")
            if loc1 != 0 or loc2 != 0:
                raise RuntimeError(f"{kid} spilled LOCAL=({loc1},{loc2})")

            torch.manual_seed(1303)
            dy = torch.randn((rows, dim), device="cuda", dtype=torch.bfloat16)
            x = torch.randn((rows, dim), device="cuda", dtype=torch.bfloat16)
            gamma = torch.rand((dim,), device="cuda", dtype=torch.float32) + 0.5
            dx = torch.empty((rows, dim), device="cuda", dtype=out_torch)
            dgp = torch.empty((g_blocks, dim), device="cuda", dtype=torch.float32)
            dg = torch.empty((dim,), device="cuda", dtype=torch.float32)

            # Reference PyTorch RMSNorm backward
            x_pt = x.detach().clone().float().requires_grad_(True)
            g_pt = gamma.detach().clone().requires_grad_(True)
            y_pt = x_pt * torch.rsqrt(x_pt.pow(2).mean(dim=-1, keepdim=True) + eps) * g_pt
            y_pt.backward(dy.float())
            ref_dx = x_pt.grad.detach().clone()
            ref_dg = g_pt.grad.detach().clone()

            a1 = [
                ctypes.c_void_p(dy.data_ptr()),
                ctypes.c_void_p(x.data_ptr()),
                ctypes.c_void_p(gamma.data_ptr()),
                eps_c,
                ctypes.c_void_p(dx.data_ptr()),
                ctypes.c_void_p(dgp.data_ptr()),
            ]
            a2 = [
                ctypes.c_void_p(dgp.data_ptr()),
                ctypes.c_void_p(dg.data_ptr()),
            ]
            g1 = (g_blocks, 1, 1)
            g2 = (ceil_div(dim, dg_bd), 1, 1)

            def dawn_two_stage():
                drv.launch(f1, g1, stream, a1)
                drv.launch(f2, g2, stream, a2)

            dawn_two_stage()
            torch.cuda.synchronize()
            err_dx = (dx.float() - ref_dx).abs().max().item()
            err_dg = (dg.float() - ref_dg).abs().max().item()
            if err_dx > 0.25 or err_dg > 2.5:
                raise RuntimeError(f"{kid} accuracy failed: err_dx={err_dx}, err_dg={err_dg}")

            # Interleaved pure backward timing (single cudaEvent pair wrapping Stage 1 + Stage 2)
            has_f_rms = hasattr(torch.nn.functional, "rms_norm")
            pt_g_dt = torch.bfloat16 if out_dt == "bf16" else torch.float32

            def make_pt_fwd():
                if has_f_rms:
                    xt = (x if out_dt == "bf16" else x.float()).detach().requires_grad_(True)
                    gt = gamma.to(pt_g_dt).detach().requires_grad_(True)
                    yt = torch.nn.functional.rms_norm(xt, (dim,), gt, eps)
                else:
                    xt = x.detach().requires_grad_(True)
                    gt = gamma.detach().requires_grad_(True)
                    yt = (xt.float() * torch.rsqrt(xt.float().pow(2).mean(dim=-1, keepdim=True) + eps) * gt).to(out_torch)
                return yt

            dy_pt = dy.to(out_torch)
            for _ in range(3):
                dawn_two_stage()
                make_pt_fwd().backward(dy_pt)
            torch.cuda.synchronize()
            td, tp = [], []
            for r in range(rounds):
                for who in (("d", "p") if r % 2 == 0 else ("p", "d")):
                    if who == "d":
                        flush_buf.zero_()
                        s = torch.cuda.Event(enable_timing=True)
                        e = torch.cuda.Event(enable_timing=True)
                        s.record()
                        dawn_two_stage()
                        e.record()
                        torch.cuda.synchronize()
                        td.append(s.elapsed_time(e) * 1000.0)
                    else:
                        yt = make_pt_fwd()
                        torch.cuda.synchronize()
                        flush_buf.zero_()
                        s = torch.cuda.Event(enable_timing=True)
                        e = torch.cuda.Event(enable_timing=True)
                        s.record()
                        yt.backward(dy_pt)
                        e.record()
                        torch.cuda.synchronize()
                        tp.append(s.elapsed_time(e) * 1000.0)
            dawn_us = statistics.median(td)
            pt_us = statistics.median(tp)
            eff_bytes = rows * dim * (2 + 2 + out_b) + 8 * dim
            dawn_gbs = eff_bytes / (dawn_us * 1e-6) / 1e9
            pt_gbs = eff_bytes / (pt_us * 1e-6) / 1e9
            drv.unload(m1)
            drv.unload(m2)
            row = dict(
                family="rmsnorm", rows=rows, dim=dim, in_dt="bf16", out_dt=out_dt,
                pt_baseline="F.rms_norm" if has_f_rms else "eager",
                g_blocks=g_blocks, regs_part=regs1, regs_dgamma=regs2,
                local_part=loc1, local_dgamma=loc2,
                err_dx=round(err_dx, 6), err_dg=round(err_dg, 6),
                dawn_us=round(dawn_us, 2), pt_us=round(pt_us, 2),
                dawn_gbs=round(dawn_gbs, 1), pt_gbs=round(pt_gbs, 1),
                speedup=round(pt_us / dawn_us, 3),
            )
            results.append(row)
            print(
                f"RMS_BWD bf16->{out_dt:<4s} {rows}x{dim:<5d} (G={g_blocks}) "
                f"dawn={dawn_us:7.1f}us ({dawn_gbs:6.1f} GB/s) "
                f"pt={pt_us:7.1f}us ({pt_gbs:6.1f} GB/s) speedup={row['speedup']:.2f}x"
            )
    return results


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--tileiras", required=True)
    ap.add_argument("--dawnc", required=True)
    ap.add_argument("--std", required=True)
    ap.add_argument("--rounds", type=int, default=15)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()

    import torch

    props = torch.cuda.get_device_properties(0)
    gpu_name = f"sm_{props.major}{props.minor}"
    l2_bytes = getattr(props, "L2_cache_size", 50 * 1024 * 1024)
    flush_bytes = max(2 * l2_bytes, 128 * 1024 * 1024)
    flush_buf = torch.empty(flush_bytes // 4, device="cuda", dtype=torch.int32)
    print(f"GPU: {props.name} ({gpu_name}), L2={l2_bytes // (1024*1024)} MiB, flush={flush_bytes // (1024*1024)} MiB, rounds={args.rounds}")

    drv = Driver()
    with tempfile.TemporaryDirectory(prefix="n13a-bench-") as td:
        work = Path(td)
        rec_bin = build_recorder(work, args.dawnc, args.std)
        swiglu_res = bench_swiglu(torch, drv, rec_bin, args.tileiras, gpu_name, work, flush_buf, args.rounds)
        ce_res = bench_cross_entropy(torch, drv, rec_bin, args.tileiras, gpu_name, work, flush_buf, args.rounds)
        rms_res = bench_rmsnorm(torch, drv, rec_bin, args.tileiras, gpu_name, work, flush_buf, args.rounds)

    payload = dict(
        gpu=props.name,
        arch=gpu_name,
        torch=torch.__version__,
        l2_mib=l2_bytes // (1024 * 1024),
        flush_mib=flush_bytes // (1024 * 1024),
        rounds=args.rounds,
        swiglu=swiglu_res,
        cross_entropy=ce_res,
        rmsnorm=rms_res,
    )
    Path(args.out).write_text(json.dumps(payload, indent=2) + "\n")
    print(f"Wrote {args.out}")


if __name__ == "__main__":
    main()
