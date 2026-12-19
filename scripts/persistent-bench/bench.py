#!/usr/bin/env python3
"""Cold-L2 (256 MiB flush) benchmark for GPU P0 N20 Persistent & Swizzled kernels.

Compares N20 factories against N2/N12/N14 baselines and PyTorch on target GPUs:
  - BF16 Persistent GEMM vs N2 GEMM vs PyTorch cuBLAS (4096^3, 8192^3, 4096x14336x4096)
  - FP8 Block-Scaled Swizzle GEMM vs N12 baseline (sm_90 / sm_100)
  - OCP MXFP8 Persistent GEMM vs N12 baseline (sm_100)
  - MoE Group-M Swizzle Grouped GEMM vs N14 baseline vs PyTorch (Mixtral T=4096, Qwen T=2048)
"""
from __future__ import annotations

import argparse
import ctypes
import json
import os
import statistics
import subprocess
import tempfile
from pathlib import Path

import torch


def load_cuda():
    lib = ctypes.CDLL("libcuda.so.1")
    lib.cuInit.argtypes = [ctypes.c_uint]
    lib.cuModuleLoad.argtypes = [ctypes.POINTER(ctypes.c_void_p), ctypes.c_char_p]
    lib.cuModuleUnload.argtypes = [ctypes.c_void_p]
    lib.cuModuleGetFunction.argtypes = [ctypes.POINTER(ctypes.c_void_p), ctypes.c_void_p, ctypes.c_char_p]
    lib.cuLaunchKernel.argtypes = [
        ctypes.c_void_p,
        ctypes.c_uint, ctypes.c_uint, ctypes.c_uint,
        ctypes.c_uint, ctypes.c_uint, ctypes.c_uint,
        ctypes.c_uint, ctypes.c_void_p,
        ctypes.POINTER(ctypes.c_void_p), ctypes.c_void_p,
    ]
    lib.cuCtxSynchronize.argtypes = []
    assert lib.cuInit(0) == 0
    return lib


def ceil_div(a: int, b: int) -> int:
    return (a + b - 1) // b


def build_kernels_bin(root: Path, dawnc: str, work: Path) -> Path:
    proj = work / "proj"
    (proj / "src").mkdir(parents=True, exist_ok=True)
    (proj / "dawn.toml").write_text(
        f'schema = 1\nname = "tile_golden"\n\n[deps]\ntileir = "{root}/packages/tileir"\ntileref = "{root}/packages/tileref"\n'
    )
    (proj / "src" / "main.dawn").write_text((root / "scripts/tile-golden/families/persistent/kernels.dawn").read_text())
    c_file = work / "kernels.c"
    bin_file = work / "kernels.bin"
    subprocess.run([dawnc, "emitc", str(proj), "-o", str(c_file)], check=True)
    subprocess.run(
        ["cc", "-O2", "-w", f"-I{root}/runtime/c", str(c_file), str(root / "runtime/c/dawn_rt.c"),
         "-o", str(bin_file), "-lm", "-lpthread", "-ldl"],
        check=True,
    )
    return bin_file


def assemble_cubin(tileiras: str, arch: str, bc: Path, cubin: Path) -> None:
    p = subprocess.run([tileiras, "--gpu-name", arch, "-O3", "-o", str(cubin), str(bc)], capture_output=True, text=True)
    if p.returncode != 0:
        raise RuntimeError(f"tileiras failed for {bc.name} on {arch}:\n{p.stdout}\n{p.stderr}")


def time_cold_l2(fn, flush_buf: torch.Tensor, warmup: int, rounds: int) -> float:
    for _ in range(warmup):
        flush_buf.zero_()
        fn()
    torch.cuda.synchronize()
    times_ms = []
    for _ in range(rounds):
        flush_buf.zero_()
        torch.cuda.synchronize()
        ev0 = torch.cuda.Event(enable_timing=True)
        ev1 = torch.cuda.Event(enable_timing=True)
        ev0.record()
        fn()
        ev1.record()
        torch.cuda.synchronize()
        times_ms.append(ev0.elapsed_time(ev1))
    return statistics.median(times_ms) * 1000.0


def launch_cubin(lib, func, gx: int, gy: int, ptrs: list[int]) -> None:
    c_ptrs = [ctypes.c_uint64(p) for p in ptrs]
    arr = (ctypes.c_void_p * len(c_ptrs))(*[ctypes.cast(ctypes.byref(v), ctypes.c_void_p) for v in c_ptrs])
    rc = lib.cuLaunchKernel(func, gx, gy, 1, 1, 1, 1, 0, None, arr, None)
    if rc != 0:
        raise RuntimeError(f"cuLaunchKernel failed rc={rc} grid=({gx},{gy},1)")


def load_func(lib, cubin: Path, name: str):
    mod = ctypes.c_void_p()
    fn = ctypes.c_void_p()
    rc = lib.cuModuleLoad(ctypes.byref(mod), str(cubin).encode())
    if rc != 0:
        raise RuntimeError(f"cuModuleLoad failed rc={rc} for {cubin}")
    rc = lib.cuModuleGetFunction(ctypes.byref(fn), mod, name.encode())
    if rc != 0:
        raise RuntimeError(f"cuModuleGetFunction failed rc={rc} for {name}")
    return mod, fn


def record_gemm(kbin: Path, track: str, arch: str, work: Path, cid: str, m: int, n: int, k: int,
                out_dt: str = "bf16") -> dict:
    cmd = [str(kbin), "--n20-bench-gemm", track, arch, str(work), cid,
           str(m), str(n), str(k), "0", "0", "0", "0", "0", "-1", "-1", "-1", out_dt]
    out = subprocess.check_output(cmd, text=True)
    for line in out.splitlines():
        if line.startswith(f"case {cid} "):
            fs = line.split()
            return {
                "id": cid, "track": fs[2], "m": int(fs[3]), "n": int(fs[4]), "k": int(fs[5]),
                "tm": int(fs[6]), "tn": int(fs[7]), "tk": int(fs[8]), "gm": int(fs[9]),
                "pers": int(fs[10]), "cga": int(fs[11]), "out_dt": fs[13],
            }
    raise RuntimeError(f"missing case line for {cid}:\n{out}")


def record_moe(kbin: Path, mode: str, arch: str, work: Path, cid: str, tokens: int, experts: int,
               k_in: int, n_out: int, num_tiles: int, out_dt: str = "bf16") -> dict:
    cmd = [str(kbin), "--n20-bench-moe", mode, arch, str(work), cid,
           str(tokens), str(experts), str(k_in), str(n_out), str(num_tiles),
           "0", "0", "0", "0", out_dt]
    out = subprocess.check_output(cmd, text=True)
    for line in out.splitlines():
        if line.startswith(f"case {cid} "):
            fs = line.split()
            return {
                "id": cid, "track": fs[2], "tokens": int(fs[3]), "n_out": int(fs[4]), "k_in": int(fs[5]),
                "tm": int(fs[6]), "tn": int(fs[7]), "tk": int(fs[8]), "gm": int(fs[9]),
                "out_dt": fs[13], "experts": int(fs[14]), "num_tiles": int(fs[15]),
            }
    raise RuntimeError(f"missing case line for {cid}:\n{out}")


def pers_grid(sm_count: int, total_tiles: int, cga: int) -> int:
    gx = min(sm_count, total_tiles)
    if cga > 1:
        gx = max(cga, (gx // cga) * cga)
    return gx


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--arch", required=True)
    ap.add_argument("--tileiras", required=True)
    ap.add_argument("--dawnc", required=True)
    ap.add_argument("--rounds", type=int, default=15)
    ap.add_argument("--warmup", type=int, default=3)
    ap.add_argument("--out", default="")
    args = ap.parse_args()

    root = Path(__file__).resolve().parents[2]
    arch_num = int(args.arch.removeprefix("sm_"))
    torch.manual_seed(0)
    props = torch.cuda.get_device_properties(0)
    sm_count = props.multi_processor_count
    dev_name = props.name
    flush_buf = torch.empty(64 * 1024 * 1024, dtype=torch.int32, device="cuda")  # 256 MiB
    lib = load_cuda()

    results = {
        "arch": args.arch,
        "device": dev_name,
        "sm_count": sm_count,
        "flush_mib": 256,
        "rounds": args.rounds,
        "workloads": [],
    }

    with tempfile.TemporaryDirectory(prefix="n20-bench-") as td:
        work = Path(td)
        kbin = build_kernels_bin(root, args.dawnc, work)

        # 1. BF16 GEMM: N20 Persistent vs N2 Baseline vs PyTorch cuBLAS
        bf16_shapes = [
            ("bf16_4096_cube", 4096, 4096, 4096),
            ("bf16_8192_cube", 8192, 8192, 8192),
            ("bf16_llama8b_ffn", 4096, 14336, 4096),
        ]
        for label, m, n, k in bf16_shapes:
            a = torch.randn((m, k), dtype=torch.bfloat16, device="cuda") * 0.25
            b = torch.randn((k, n), dtype=torch.bfloat16, device="cuda") * 0.25
            out_n20 = torch.empty((m, n), dtype=torch.bfloat16, device="cuda")
            out_n2 = torch.empty((m, n), dtype=torch.bfloat16, device="cuda")
            ref = torch.matmul(a, b)
            flops = 2.0 * m * n * k

            t_pt = time_cold_l2(lambda: torch.matmul(a, b), flush_buf, args.warmup, args.rounds)
            tf_pt = flops / (t_pt * 1e6)

            meta_n2 = record_gemm(kbin, "bf16_n2", args.arch, work, f"{label}_n2", m, n, k, "bf16")
            assemble_cubin(args.tileiras, args.arch, work / f"{label}_n2.tilebc", work / f"{label}_n2.cubin")
            m_n2, f_n2 = load_func(lib, work / f"{label}_n2.cubin", f"{label}_n2")
            gx2 = ceil_div(m, meta_n2["tm"])
            gy2 = ceil_div(n, meta_n2["tn"])
            t_n2 = time_cold_l2(
                lambda: launch_cubin(lib, f_n2, gx2, gy2, [a.data_ptr(), b.data_ptr(), out_n2.data_ptr()]),
                flush_buf, args.warmup, args.rounds,
            )
            tf_n2 = flops / (t_n2 * 1e6)
            lib.cuModuleUnload(m_n2)

            meta_n20 = record_gemm(kbin, "bf16", args.arch, work, f"{label}_n20", m, n, k, "bf16")
            assemble_cubin(args.tileiras, args.arch, work / f"{label}_n20.tilebc", work / f"{label}_n20.cubin")
            m_n20, f_n20 = load_func(lib, work / f"{label}_n20.cubin", f"{label}_n20")
            tot = ceil_div(m, meta_n20["tm"]) * ceil_div(n, meta_n20["tn"])
            gx20 = pers_grid(sm_count, tot, meta_n20["cga"])
            t_n20 = time_cold_l2(
                lambda: launch_cubin(lib, f_n20, gx20, 1, [a.data_ptr(), b.data_ptr(), out_n20.data_ptr()]),
                flush_buf, args.warmup, args.rounds,
            )
            tf_n20 = flops / (t_n20 * 1e6)
            max_err = (out_n20.float() - ref.float()).abs().max().item()
            lib.cuModuleUnload(m_n20)

            row = {
                "name": label, "track": "bf16", "shape": [m, n, k],
                "n20_tile": f"{meta_n20['tm']}x{meta_n20['tn']}x{meta_n20['tk']}_gm{meta_n20['gm']}_cga{meta_n20['cga']}",
                "n20_us": round(t_n20, 2), "n20_tflops": round(tf_n20, 2),
                "base_us": round(t_n2, 2), "base_tflops": round(tf_n2, 2),
                "pt_us": round(t_pt, 2), "pt_tflops": round(tf_pt, 2),
                "vs_base": round(tf_n20 / tf_n2, 3),
                "vs_pt": round(tf_n20 / tf_pt, 3),
                "max_err": round(max_err, 5),
            }
            results["workloads"].append(row)
            print(f"{label:20s} N20={tf_n20:7.1f} TF ({t_n20:7.1f} us)  N2={tf_n2:7.1f} TF  cuBLAS={tf_pt:7.1f} TF  vsN2={tf_n20/tf_n2:.2f}x  vsPT={tf_n20/tf_pt:.3f}x  err={max_err:.4f}")

        # 2. FP8 Block-Scaled Swizzle vs N12 (sm_90 / sm_100)
        if arch_num >= 90:
            for label, m, n, k in [("fp8blk_4096_cube", 4096, 4096, 4096), ("fp8blk_8192_cube", 8192, 8192, 8192)]:
                a = (torch.randn((m, k), device="cuda") * 0.5).to(torch.float8_e4m3fn)
                b = (torch.randn((k, n), device="cuda") * 0.5).to(torch.float8_e4m3fn)
                sa = torch.full((m, ceil_div(k, 128)), 0.5, dtype=torch.float32, device="cuda")
                sb = torch.full((ceil_div(k, 128), ceil_div(n, 128)), 2.0, dtype=torch.float32, device="cuda")
                o12 = torch.empty((m, n), dtype=torch.bfloat16, device="cuda")
                o20 = torch.empty((m, n), dtype=torch.bfloat16, device="cuda")
                flops = 2.0 * m * n * k

                m12_meta = record_gemm(kbin, "fp8blk_n12", args.arch, work, f"{label}_n12", m, n, k, "bf16")
                assemble_cubin(args.tileiras, args.arch, work / f"{label}_n12.tilebc", work / f"{label}_n12.cubin")
                mod12, fn12 = load_func(lib, work / f"{label}_n12.cubin", f"{label}_n12")
                gx12, gy12 = ceil_div(m, m12_meta["tm"]), ceil_div(n, m12_meta["tn"])
                t12 = time_cold_l2(
                    lambda: launch_cubin(lib, fn12, gx12, gy12, [a.data_ptr(), b.data_ptr(), sa.data_ptr(), sb.data_ptr(), o12.data_ptr()]),
                    flush_buf, args.warmup, args.rounds,
                )
                tf12 = flops / (t12 * 1e6)
                lib.cuModuleUnload(mod12)

                m20_meta = record_gemm(kbin, "fp8blk", args.arch, work, f"{label}_n20", m, n, k, "bf16")
                assemble_cubin(args.tileiras, args.arch, work / f"{label}_n20.tilebc", work / f"{label}_n20.cubin")
                mod20, fn20 = load_func(lib, work / f"{label}_n20.cubin", f"{label}_n20")
                tot20 = ceil_div(m, m20_meta["tm"]) * ceil_div(n, m20_meta["tn"])
                t20 = time_cold_l2(
                    lambda: launch_cubin(lib, fn20, tot20, 1, [a.data_ptr(), b.data_ptr(), sa.data_ptr(), sb.data_ptr(), o20.data_ptr()]),
                    flush_buf, args.warmup, args.rounds,
                )
                tf20 = flops / (t20 * 1e6)
                max_err = (o20.float() - o12.float()).abs().max().item()
                lib.cuModuleUnload(mod20)

                row = {
                    "name": label, "track": "fp8blk", "shape": [m, n, k],
                    "n20_tile": f"{m20_meta['tm']}x{m20_meta['tn']}x{m20_meta['tk']}_gm{m20_meta['gm']}_cga{m20_meta['cga']}",
                    "n20_us": round(t20, 2), "n20_tflops": round(tf20, 2),
                    "base_us": round(t12, 2), "base_tflops": round(tf12, 2),
                    "vs_base": round(tf20 / tf12, 3),
                    "max_err_vs_n12": round(max_err, 5),
                }
                results["workloads"].append(row)
                print(f"{label:20s} N20={tf20:7.1f} TF ({t20:7.1f} us)  N12={tf12:7.1f} TF  vsN12={tf20/tf12:.2f}x  err={max_err:.4f}")

        # 3. OCP MXFP8 Persistent vs N12 (sm_100)
        if arch_num >= 100:
            for label, m, n, k in [("mxfp8_4096_cube", 4096, 4096, 4096), ("mxfp8_8192_cube", 8192, 8192, 8192)]:
                a = (torch.randn((m, k), device="cuda") * 0.5).to(torch.float8_e4m3fn)
                b = (torch.randn((k, n), device="cuda") * 0.5).to(torch.float8_e4m3fn)
                sa = torch.full((m, ceil_div(k, 32)), 127, dtype=torch.uint8, device="cuda")
                sb = torch.full((ceil_div(k, 32), n), 127, dtype=torch.uint8, device="cuda")
                o12 = torch.empty((m, n), dtype=torch.bfloat16, device="cuda")
                o20 = torch.empty((m, n), dtype=torch.bfloat16, device="cuda")
                flops = 2.0 * m * n * k

                m12_meta = record_gemm(kbin, "mxfp8_n12", args.arch, work, f"{label}_n12", m, n, k, "bf16")
                assemble_cubin(args.tileiras, args.arch, work / f"{label}_n12.tilebc", work / f"{label}_n12.cubin")
                mod12, fn12 = load_func(lib, work / f"{label}_n12.cubin", f"{label}_n12")
                gx12, gy12 = ceil_div(m, m12_meta["tm"]), ceil_div(n, m12_meta["tn"])
                t12 = time_cold_l2(
                    lambda: launch_cubin(lib, fn12, gx12, gy12, [a.data_ptr(), b.data_ptr(), sa.data_ptr(), sb.data_ptr(), o12.data_ptr()]),
                    flush_buf, args.warmup, args.rounds,
                )
                tf12 = flops / (t12 * 1e6)
                lib.cuModuleUnload(mod12)

                m20_meta = record_gemm(kbin, "mxfp8", args.arch, work, f"{label}_n20", m, n, k, "bf16")
                assemble_cubin(args.tileiras, args.arch, work / f"{label}_n20.tilebc", work / f"{label}_n20.cubin")
                mod20, fn20 = load_func(lib, work / f"{label}_n20.cubin", f"{label}_n20")
                tot20 = ceil_div(m, m20_meta["tm"]) * ceil_div(n, m20_meta["tn"])
                gx20 = pers_grid(sm_count, tot20, m20_meta["cga"])
                t20 = time_cold_l2(
                    lambda: launch_cubin(lib, fn20, gx20, 1, [a.data_ptr(), b.data_ptr(), sa.data_ptr(), sb.data_ptr(), o20.data_ptr()]),
                    flush_buf, args.warmup, args.rounds,
                )
                tf20 = flops / (t20 * 1e6)
                max_err = (o20.float() - o12.float()).abs().max().item()
                lib.cuModuleUnload(mod20)

                row = {
                    "name": label, "track": "mxfp8", "shape": [m, n, k],
                    "n20_tile": f"{m20_meta['tm']}x{m20_meta['tn']}x{m20_meta['tk']}_gm{m20_meta['gm']}_cga{m20_meta['cga']}",
                    "n20_us": round(t20, 2), "n20_tflops": round(tf20, 2),
                    "base_us": round(t12, 2), "base_tflops": round(tf12, 2),
                    "vs_base": round(tf20 / tf12, 3),
                    "max_err_vs_n12": round(max_err, 5),
                }
                results["workloads"].append(row)
                print(f"{label:20s} N20={tf20:7.1f} TF ({t20:7.1f} us)  N12={tf12:7.1f} TF  vsN12={tf20/tf12:.2f}x  err={max_err:.4f}")

        # 4. MoE Group-M Swizzle vs N14 Baseline vs PyTorch Reference
        moe_cases = [
            ("moe_mixtral_t4096", 4096, 8, 2, 4096, 14336),
            ("moe_qwen_t2048", 2048, 64, 8, 2048, 1408),
        ]
        for label, tokens, experts, topk, k_in, n_out in moe_cases:
            x = torch.randn((tokens, k_in), dtype=torch.bfloat16, device="cuda") * 0.25
            w = torch.randn((experts, k_in, n_out), dtype=torch.bfloat16, device="cuda") * 0.25
            assign_tok = torch.arange(tokens, device="cuda", dtype=torch.int32).repeat_interleave(topk)
            assign_exp = (torch.arange(tokens * topk, device="cuda", dtype=torch.int32) * 7 + 3) % experts
            flops = 2.0 * tokens * topk * k_in * n_out

            # Build per-tm routing tables for N14 and N20
            def build_tables(tm: int):
                sids_list = []
                eids_list = []
                for e in range(experts):
                    toks = assign_tok[assign_exp == e]
                    cnt = toks.numel()
                    if cnt == 0:
                        continue
                    nt = ceil_div(cnt, tm)
                    padded = torch.full((nt * tm,), -1, dtype=torch.int32, device="cuda")
                    padded[:cnt] = toks
                    sids_list.append(padded)
                    eids_list.append(torch.full((nt,), e, dtype=torch.int32, device="cuda"))
                sids = torch.cat(sids_list)
                eids = torch.cat(eids_list)
                return sids, eids, eids.numel()

            # Probe default tm for N14 and N20
            tm_n14 = 64
            tm_n20 = 128 if arch_num >= 90 else 64
            sids14, eids14, nt14 = build_tables(tm_n14)
            sids20, eids20, nt20 = build_tables(tm_n20)
            out14 = torch.empty((nt14 * tm_n14, n_out), dtype=torch.bfloat16, device="cuda")
            out20 = torch.empty((nt20 * tm_n20, n_out), dtype=torch.bfloat16, device="cuda")

            m14 = record_moe(kbin, "n14", args.arch, work, f"{label}_n14", tokens, experts, k_in, n_out, nt14, "bf16")
            assemble_cubin(args.tileiras, args.arch, work / f"{label}_n14.tilebc", work / f"{label}_n14.cubin")
            mod14, fn14 = load_func(lib, work / f"{label}_n14.cubin", f"{label}_n14")
            gy14 = ceil_div(n_out, m14["tn"])
            t14 = time_cold_l2(
                lambda: launch_cubin(lib, fn14, nt14, gy14, [x.data_ptr(), w.data_ptr(), sids14.data_ptr(), eids14.data_ptr(), out14.data_ptr()]),
                flush_buf, args.warmup, args.rounds,
            )
            tf14 = flops / (t14 * 1e6)
            lib.cuModuleUnload(mod14)

            m20 = record_moe(kbin, "n20", args.arch, work, f"{label}_n20", tokens, experts, k_in, n_out, nt20, "bf16")
            assemble_cubin(args.tileiras, args.arch, work / f"{label}_n20.tilebc", work / f"{label}_n20.cubin")
            mod20, fn20 = load_func(lib, work / f"{label}_n20.cubin", f"{label}_n20")
            gx20 = nt20 * ceil_div(n_out, m20["tn"])
            t20 = time_cold_l2(
                lambda: launch_cubin(lib, fn20, gx20, 1, [x.data_ptr(), w.data_ptr(), sids20.data_ptr(), eids20.data_ptr(), out20.data_ptr()]),
                flush_buf, args.warmup, args.rounds,
            )
            tf20 = flops / (t20 * 1e6)
            lib.cuModuleUnload(mod20)

            # PyTorch per-expert matmul baseline
            exp_slices = [assign_tok[assign_exp == e] for e in range(experts)]
            def pt_moe():
                outs = []
                for e, idx in enumerate(exp_slices):
                    if idx.numel() > 0:
                        outs.append(torch.matmul(x[idx], w[e]))
                return outs
            t_pt = time_cold_l2(pt_moe, flush_buf, args.warmup, args.rounds)
            tf_pt = flops / (t_pt * 1e6)

            # Spot-check numerical accuracy on expert 0
            e0_idx = exp_slices[0]
            e0_ref = torch.matmul(x[e0_idx], w[0])
            e0_got = out20[: e0_idx.numel()]
            max_err = (e0_got.float() - e0_ref.float()).abs().max().item()

            row = {
                "name": label, "track": "moe", "shape": [tokens, experts, topk, k_in, n_out],
                "n20_tile": f"{m20['tm']}x{m20['tn']}x{m20['tk']}_gm{m20['gm']}",
                "n14_tile": f"{m14['tm']}x{m14['tn']}x{m14['tk']}",
                "n20_us": round(t20, 2), "n20_tflops": round(tf20, 2),
                "base_us": round(t14, 2), "base_tflops": round(tf14, 2),
                "pt_us": round(t_pt, 2), "pt_tflops": round(tf_pt, 2),
                "vs_base": round(tf20 / tf14, 3),
                "vs_pt": round(tf20 / tf_pt, 3),
                "max_err": round(max_err, 5),
            }
            results["workloads"].append(row)
            print(f"{label:20s} N20={tf20:7.1f} TF ({t20:7.1f} us)  N14={tf14:7.1f} TF  PT={tf_pt:7.1f} TF  vsN14={tf20/tf14:.2f}x  vsPT={tf20/tf_pt:.2f}x  err={max_err:.4f}")

    if args.out:
        Path(args.out).write_text(json.dumps(results, indent=2) + "\n")
        print(f"WROTE {args.out}")


if __name__ == "__main__":
    main()
