#!/usr/bin/env python3
"""Cold-L2 effective HBM bandwidth benchmark for GPU P0 N15 Fused AdamW.

Benchmarks Dawn N15 fused AdamW kernels:
  - adamw_step_record (trace6, BF16 model + BF16 grad, FP32 master/m/v: 28 B/param)
    against:
      1. PyTorch torch.optim.AdamW(fused=True) + model_w.copy_(master_w)
      2. PyTorch eager unfused mixed-precision AdamW + model_w.copy_(master_w)
  - adamw_fp32_step_record (trace5, pure FP32 without model copy: 28 B/param)
    against:
      1. PyTorch torch.optim.AdamW(fused=True) (pure FP32)
      2. PyTorch eager unfused FP32 AdamW

Protocol:
  - Assembles every kernel with pinned tileiras -O3 and asserts LOCAL_SIZE_BYTES == 0.
  - Verifies numerical agreement against PyTorch on GPU before timing.
  - Flushes max(2 * L2_cache_size, 128 MiB) before every timed sample.
  - Interleaves Dawn and PyTorch across --rounds (default 15) and reports median
    latency (us), effective HBM bandwidth (GB/s), and speedup vs PyTorch.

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

# (id, kind, n, model_dt, grad_dt, bytes_per_param)
WORKLOADS = [
    ("bf16_1m", "fused6", 1_048_576, "bf16", "bf16", 28),
    ("bf16_16m", "fused6", 16_777_216, "bf16", "bf16", 28),
    ("bf16_64m", "fused6", 67_108_864, "bf16", "bf16", 28),
    ("bf16_128m", "fused6", 134_217_728, "bf16", "bf16", 28),
    ("fp32_5arg_16m", "fp32_5", 16_777_216, "f32", "f32", 28),
    ("fp32_5arg_64m", "fp32_5", 67_108_864, "f32", "f32", 28),
    ("fp32_5arg_128m", "fp32_5", 134_217_728, "f32", "f32", 28),
]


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


def build_recorder(work_dir, dawnc_bin, std_dir, use_jar=False):
    proj = work_dir / "rec_proj"
    (proj / "src").mkdir(parents=True, exist_ok=True)
    shutil.copy(ROOT / "scripts/tile-golden/families/adamw/kernels.dawn", proj / "src/main.dawn")
    (proj / "dawn.toml").write_text(
        'schema = 1\n'
        'name = "adamw_rec"\n\n'
        '[deps]\n'
        f'tileir = "{ROOT / "packages/tileir"}"\n'
        f'tileref = "{ROOT / "packages/tileref"}"\n'
    )
    if use_jar:
        out_path = work_dir / "adamw_rec.jar"
        subprocess.run(
            [str(dawnc_bin), "build", str(proj), "-o", str(out_path)],
            check=True,
        )
        return ["java", "-Xss64m", "-jar", str(out_path)]
    out_path = work_dir / "adamw_rec.bin"
    subprocess.run(
        [str(dawnc_bin), "build", "--std", str(std_dir), str(proj), "-o", str(out_path)],
        check=True,
    )
    return [str(out_path)]


def emit_and_assemble(rec_cmd, tileiras, gpu_name, work_dir, kind, wid, n, bn, model_dt, grad_dt):
    out_dir = work_dir / f"emit_{wid}_bn{bn}"
    out_dir.mkdir(parents=True, exist_ok=True)
    res = subprocess.run(
        rec_cmd + [
            "--adamw-bench-record", gpu_name, str(out_dir),
            kind, wid, str(n), str(bn), model_dt, grad_dt,
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    meta = {}
    for line in res.stdout.splitlines():
        parts = line.strip().split()
        if len(parts) == 7 and parts[0] == "case":
            meta = dict(
                id=parts[1],
                arity=int(parts[2]),
                n=int(parts[3]),
                bn=int(parts[4]),
                model_dt=parts[5],
                grad_dt=parts[6],
            )
    bc = out_dir / f"{wid}.tilebc"
    cubin = out_dir / f"{wid}.cubin"
    subprocess.run(
        [str(tileiras), "--gpu-name", gpu_name, "-O3", str(bc), "-o", str(cubin)],
        check=True,
    )
    return meta, cubin.read_bytes()


def eager_adamw_step(master_w, model_w, grad, exp_avg, exp_avg_sq, lr, beta1, beta2, wd, eps, inv_bc1, inv_bc2, grad_scale, copy_model):
    g = grad.float() if grad.dtype != master_w.dtype else grad
    if grad_scale != 1.0:
        g = g * grad_scale
    master_w.mul_(1.0 - lr * wd)
    exp_avg.mul_(beta1).add_(g, alpha=1.0 - beta1)
    exp_avg_sq.mul_(beta2).addcmul_(g, g, value=1.0 - beta2)
    denom = (exp_avg_sq * inv_bc2).sqrt_().add_(eps)
    master_w.addcdiv_(exp_avg, denom, value=-(lr * inv_bc1))
    if copy_model and model_w is not None:
        model_w.copy_(master_w)


def time_fn(fn, flush_buf, rounds, torch):
    samples_ms = []
    stream = torch.cuda.current_stream()
    for _ in range(rounds):
        flush_buf.zero_()
        ev0 = torch.cuda.Event(enable_timing=True)
        ev1 = torch.cuda.Event(enable_timing=True)
        ev0.record(stream)
        fn()
        ev1.record(stream)
        ev1.synchronize()
        samples_ms.append(ev0.elapsed_time(ev1))
    return samples_ms


def bench_workload(drv, rec_cmd, tileiras, gpu_name, work_dir, flush_buf,
                   wid, kind, n, bn_override, model_dt, grad_dt, bpp, rounds, torch):
    meta, cubin = emit_and_assemble(rec_cmd, tileiras, gpu_name, work_dir, kind, wid, n, bn_override, model_dt, grad_dt)
    mod = drv.load(cubin)
    fn = drv.function(mod, wid)
    local_bytes = drv.attr(fn, "local")
    regs = drv.attr(fn, "regs")
    shared_bytes = drv.attr(fn, "shared")
    if local_bytes != 0:
        drv.unload(mod)
        raise RuntimeError(f"{wid} spilled: LOCAL_SIZE_BYTES={local_bytes}")

    lr = 3.0e-4
    beta1 = 0.9
    beta2 = 0.95
    wd = 0.1
    eps = 1.0e-8
    step = 1
    inv_bc1 = 1.0 / (1.0 - beta1 ** step)
    inv_bc2 = 1.0 / (1.0 - beta2 ** step)
    grad_scale = 1.0

    dtype_map = {"bf16": torch.bfloat16, "f16": torch.float16, "f32": torch.float32}
    m_tdt = dtype_map[model_dt]
    g_tdt = dtype_map[grad_dt]

    torch.manual_seed(1501)
    w0 = torch.randn(n, device="cuda", dtype=torch.float32) * 0.5
    m0 = torch.randn(n, device="cuda", dtype=torch.float32) * 0.05
    v0 = torch.rand(n, device="cuda", dtype=torch.float32) * 0.1
    g0 = (torch.randn(n, device="cuda", dtype=torch.float32) * 0.5).to(g_tdt)
    hp = torch.tensor([lr, beta1, beta2, wd, eps, inv_bc1, inv_bc2, grad_scale], device="cuda", dtype=torch.float32)

    # 1. GPU numerical verification against PyTorch torch.optim.AdamW(fused=True)
    d_w = w0.clone()
    d_mod = torch.empty(n, device="cuda", dtype=m_tdt)
    d_m = m0.clone()
    d_v = v0.clone()
    gx = ceil_div(n, meta["bn"])
    stream = torch.cuda.current_stream().cuda_stream

    def launch_dawn(w_t, mod_t, g_t, m_t, v_t):
        if meta["arity"] == 6:
            args = [
                ctypes.c_uint64(w_t.data_ptr()),
                ctypes.c_uint64(mod_t.data_ptr()),
                ctypes.c_uint64(g_t.data_ptr()),
                ctypes.c_uint64(m_t.data_ptr()),
                ctypes.c_uint64(v_t.data_ptr()),
                ctypes.c_uint64(hp.data_ptr()),
            ]
        else:
            args = [
                ctypes.c_uint64(w_t.data_ptr()),
                ctypes.c_uint64(g_t.data_ptr()),
                ctypes.c_uint64(m_t.data_ptr()),
                ctypes.c_uint64(v_t.data_ptr()),
                ctypes.c_uint64(hp.data_ptr()),
            ]
        drv.launch(fn, (gx, 1, 1), stream, args)

    launch_dawn(d_w, d_mod, g0, d_m, d_v)
    torch.cuda.synchronize()

    # PyTorch fused AdamW reference
    p_ref = torch.nn.Parameter(w0.clone())
    opt_ref = torch.optim.AdamW([p_ref], lr=lr, betas=(beta1, beta2), eps=eps, weight_decay=wd, fused=True)
    opt_ref.state[p_ref]["step"] = torch.tensor(0.0, device="cuda", dtype=torch.float32)
    opt_ref.state[p_ref]["exp_avg"] = m0.clone()
    opt_ref.state[p_ref]["exp_avg_sq"] = v0.clone()
    p_ref.grad = g0.float()
    opt_ref.step()
    torch.cuda.synchronize()

    w_err = (d_w - p_ref.data).abs().max().item()
    m_err = (d_m - opt_ref.state[p_ref]["exp_avg"]).abs().max().item()
    v_err = (d_v - opt_ref.state[p_ref]["exp_avg_sq"]).abs().max().item()
    mod_ref = p_ref.data.to(m_tdt)
    mod_err = (d_mod.float() - mod_ref.float()).abs().max().item() if meta["arity"] == 6 else 0.0
    max_err = max(w_err, m_err, v_err)
    if max_err > 1.0e-5 or not math.isfinite(max_err):
        drv.unload(mod)
        raise RuntimeError(f"{wid} verify failed: w_err={w_err} m_err={m_err} v_err={v_err} mod_err={mod_err}")

    # 2. Setup persistent timing buffers for interleaved cold-L2 rounds
    t_dw, t_dmod, t_dm, t_dv = w0.clone(), torch.empty_like(d_mod), m0.clone(), v0.clone()
    t_pw = torch.nn.Parameter(w0.clone())
    t_pmod = torch.empty_like(d_mod)
    t_opt = torch.optim.AdamW([t_pw], lr=lr, betas=(beta1, beta2), eps=eps, weight_decay=wd, fused=True)
    t_opt.state[t_pw]["step"] = torch.tensor(1.0, device="cuda", dtype=torch.float32)
    t_opt.state[t_pw]["exp_avg"] = m0.clone()
    t_opt.state[t_pw]["exp_avg_sq"] = v0.clone()
    g0_f32 = g0.float()
    t_pw.grad = g0_f32

    t_ew, t_emod, t_em, t_ev = w0.clone(), torch.empty_like(d_mod), m0.clone(), v0.clone()

    def run_dawn():
        launch_dawn(t_dw, t_dmod, g0, t_dm, t_dv)

    def run_pt_fused():
        if meta["arity"] == 6:
            t_pw.grad = g0.float() if grad_dt != "f32" else g0_f32
            t_opt.step()
            t_pmod.copy_(t_pw.data)
        else:
            t_opt.step()

    def run_pt_fused_nocast():
        t_pw.grad = g0_f32
        t_opt.step()
        if meta["arity"] == 6:
            t_pmod.copy_(t_pw.data)

    def run_pt_eager():
        eager_adamw_step(t_ew, t_emod, g0, t_em, t_ev, lr, beta1, beta2, wd, eps, inv_bc1, inv_bc2, grad_scale, meta["arity"] == 6)

    # Warmup
    for _ in range(5):
        run_dawn()
        run_pt_fused()
        run_pt_fused_nocast()
        run_pt_eager()
    torch.cuda.synchronize()

    # Interleaved cold-L2 rounds
    dawn_ms, fused_ms, fused_nc_ms, eager_ms = [], [], [], []
    for _ in range(rounds):
        dawn_ms.extend(time_fn(run_dawn, flush_buf, 1, torch))
        fused_ms.extend(time_fn(run_pt_fused, flush_buf, 1, torch))
        fused_nc_ms.extend(time_fn(run_pt_fused_nocast, flush_buf, 1, torch))
        eager_ms.extend(time_fn(run_pt_eager, flush_buf, 1, torch))

    drv.unload(mod)

    d_us = statistics.median(dawn_ms) * 1000.0
    f_us = statistics.median(fused_ms) * 1000.0
    fnc_us = statistics.median(fused_nc_ms) * 1000.0
    e_us = statistics.median(eager_ms) * 1000.0
    total_bytes = bpp * n
    d_gbs = total_bytes / (d_us * 1e-6) / 1e9
    f_gbs = total_bytes / (f_us * 1e-6) / 1e9
    fnc_gbs = total_bytes / (fnc_us * 1e-6) / 1e9
    e_gbs = total_bytes / (e_us * 1e-6) / 1e9

    return dict(
        id=wid,
        kind=kind,
        n=n,
        bn=meta["bn"],
        model_dt=model_dt,
        grad_dt=grad_dt,
        bytes_per_param=bpp,
        local_bytes=local_bytes,
        regs=regs,
        shared_bytes=shared_bytes,
        verify_max_err_f32=max_err,
        verify_mod_err=mod_err,
        dawn_us=round(d_us, 2),
        dawn_gbs=round(d_gbs, 1),
        pt_fused_us=round(f_us, 2),
        pt_fused_gbs=round(f_gbs, 1),
        pt_fused_nocast_us=round(fnc_us, 2),
        pt_fused_nocast_gbs=round(fnc_gbs, 1),
        pt_eager_us=round(e_us, 2),
        pt_eager_gbs=round(e_gbs, 1),
        speedup_vs_pt_fused=round(f_us / d_us, 2),
        speedup_vs_pt_fused_nocast=round(fnc_us / d_us, 2),
        speedup_vs_pt_eager=round(e_us / d_us, 2),
    )


def main():
    ap = argparse.ArgumentParser(description="Cold-L2 HBM bandwidth benchmark for GPU P0 N15 Fused AdamW.")
    ap.add_argument("--dawnc", required=True, help="Path to dawnc binary (or bin/dawn with --use-jar)")
    ap.add_argument("--std", default=str(ROOT / "std"), help="Path to std directory")
    ap.add_argument("--use-jar", action="store_true", help="Build recorder jar via bin/dawn (DAWN_SEED_CHAIN=jar)")
    ap.add_argument("--tileiras", required=True, help="Path to pinned tileiras")
    ap.add_argument("--rounds", type=int, default=15, help="Interleaved cold-L2 rounds per workload")
    ap.add_argument("--bn", type=int, default=0, help="Override tile width bn (0 = arch default)")
    ap.add_argument("--max-n", type=int, default=0, help="Skip workloads with n > max_n (0 = run all)")
    ap.add_argument("--sweep-bn", action="store_true", help="Sweep bn in {256, 512, 1024} on bf16_64m")
    ap.add_argument("--out", default="", help="Write JSON report to path")
    args = ap.parse_args()

    import torch

    props = torch.cuda.get_device_properties(0)
    gpu_name = f"sm_{props.major}{props.minor}"
    flush_bytes = max(2 * props.L2_cache_size, 128 * 1024 * 1024)
    flush_buf = torch.empty(flush_bytes // 4, device="cuda", dtype=torch.int32)
    drv = Driver()

    with tempfile.TemporaryDirectory(prefix="dawn-adamw-bench-") as td:
        wdir = Path(td)
        rec_cmd = build_recorder(wdir, Path(args.dawnc), Path(args.std), use_jar=args.use_jar)
        results = []
        skipped = []
        if args.sweep_bn:
            for bn in (256, 512, 1024):
                r = bench_workload(
                    drv, rec_cmd, args.tileiras, gpu_name, wdir, flush_buf,
                    f"sweep_64m_bn{bn}", "fused6", 67_108_864, bn, "bf16", "bf16", 28, args.rounds, torch,
                )
                results.append(r)
                print(
                    f"SWEEP bn={bn:4d}: dawn={r['dawn_us']:8.1f} us ({r['dawn_gbs']:7.1f} GB/s, regs={r['regs']}, local={r['local_bytes']}) "
                    f"vs pt_fused={r['pt_fused_us']:8.1f} us ({r['speedup_vs_pt_fused']:.2f}x) "
                    f"pt_fused_nc={r['pt_fused_nocast_us']:8.1f} us ({r['speedup_vs_pt_fused_nocast']:.2f}x) "
                    f"pt_eager={r['pt_eager_us']:8.1f} us ({r['speedup_vs_pt_eager']:.2f}x)"
                )
        else:
            for wid, kind, n, mdt, gdt, bpp in WORKLOADS:
                if args.max_n > 0 and n > args.max_n:
                    skipped.append(dict(id=wid, n=n, reason=f"n={n} > max_n={args.max_n}"))
                    print(f"{wid:14s} SKIP (n={n} > max_n={args.max_n})")
                    continue
                r = bench_workload(
                    drv, rec_cmd, args.tileiras, gpu_name, wdir, flush_buf,
                    wid, kind, n, args.bn, mdt, gdt, bpp, args.rounds, torch,
                )
                results.append(r)
                print(
                    f"{wid:14s} bn={r['bn']:3d} local={r['local_bytes']} regs={r['regs']:2d} err={r['verify_max_err_f32']:.2e}: "
                    f"dawn={r['dawn_us']:8.1f} us ({r['dawn_gbs']:7.1f} GB/s) | "
                    f"pt_fused={r['pt_fused_us']:8.1f} us ({r['speedup_vs_pt_fused']:.2f}x) | "
                    f"pt_fused_nc={r['pt_fused_nocast_us']:8.1f} us ({r['speedup_vs_pt_fused_nocast']:.2f}x) | "
                    f"pt_eager={r['pt_eager_us']:8.1f} us ({r['speedup_vs_pt_eager']:.2f}x)"
                )

    report = dict(
        gpu=props.name,
        arch=gpu_name,
        torch_version=torch.__version__,
        flush_mib=round(flush_bytes / (1024 * 1024), 1),
        rounds=args.rounds,
        max_n=args.max_n,
        skipped=skipped,
        results=results,
    )
    if args.out:
        Path(args.out).write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        print(f"WROTE {args.out}")


if __name__ == "__main__":
    main()
