#!/usr/bin/env python3
"""Cold-L2 TFLOPS, latency, and HBM bandwidth benchmark for GPU P0 N19
FP8 (F8E4M3FN) GQA / Causal FlashAttention (sm_90 Hopper + sm_100 Blackwell).

Benchmarks Dawn N19's single-kernel trace6 FP8 FlashAttention against:
  - PyTorch BF16 SDPA (F.scaled_dot_product_attention with enable_gqa=True)

Protocol:
  - Assembles every kernel with pinned tileiras -O3 and asserts LOCAL_SIZE_BYTES == 0.
  - Verifies numerical agreement against PyTorch FP32 reference before timing.
  - Flushes max(2 * L2_cache_size, 128 MiB) before every timed sample.
  - Interleaves Dawn N19 and PyTorch across --rounds (default 15) using CUDA events.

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

# (id, batch, hq, hkv, seq_q, cap_kv, kv_len, head_dim, causal)
WORKLOADS = [
    # Llama-3-8B (hq=32, hkv=8, g=4, D=128)
    ("llama3_8b_s1024_nc",   2, 32,  8, 1024, 1024, 1024, 128, 0),
    ("llama3_8b_s2048_nc",   2, 32,  8, 2048, 2048, 2048, 128, 0),
    ("llama3_8b_s4096_nc",   2, 32,  8, 4096, 4096, 4096, 128, 0),
    ("llama3_8b_s8192_nc",   1, 32,  8, 8192, 8192, 8192, 128, 0),
    ("llama3_8b_s2048_c",    2, 32,  8, 2048, 2048, 2048, 128, 1),
    ("llama3_8b_s4096_c",    2, 32,  8, 4096, 4096, 4096, 128, 1),
    ("llama3_8b_s8192_c",    1, 32,  8, 8192, 8192, 8192, 128, 1),
    # Qwen-2.5-7B (hq=28, hkv=4, g=7, D=128)
    ("qwen25_7b_s4096_nc",   2, 28,  4, 4096, 4096, 4096, 128, 0),
    ("qwen25_7b_s4096_c",    2, 28,  4, 4096, 4096, 4096, 128, 1),
    # Llama-3-70B (hq=64, hkv=8, g=8, D=128)
    ("llama3_70b_s4096_nc",  1, 64,  8, 4096, 4096, 4096, 128, 0),
    ("llama3_70b_s4096_c",   1, 64,  8, 4096, 4096, 4096, 128, 1),
    # MHA D=64 (hq=32, hkv=32, g=1, D=64)
    ("mha_d64_s4096_nc",     4, 32, 32, 4096, 4096, 4096,  64, 0),
    ("mha_d64_s4096_c",      4, 32, 32, 4096, 4096, 4096,  64, 1),
    # Decode seq_q=1 (Llama-3-8B)
    ("llama3_8b_dec_kv1024", 4, 32,  8,    1, 1024, 1024, 128, 0),
    ("llama3_8b_dec_kv4096", 4, 32,  8,    1, 4096, 4096, 128, 0),
    ("llama3_8b_dec_kv8192", 4, 32,  8,    1, 8192, 8192, 128, 0),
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


def build_recorder(work_dir, dawnc_bin):
    proj = work_dir / "rec_proj"
    (proj / "src").mkdir(parents=True, exist_ok=True)
    shutil.copy(ROOT / "scripts/tile-golden/families/fp8_fa/kernels.dawn", proj / "src/main.dawn")
    (proj / "dawn.toml").write_text(
        f'schema = 1\nname = "fp8_fa_bench"\n\n[deps]\n'
        f'tileir = "{ROOT / "packages/tileir"}"\n'
        f'tileref = "{ROOT / "packages/tileref"}"\n'
    )
    out_bin = work_dir / "kernels.bin"
    subprocess.run([dawnc_bin, "build", "-o", str(out_bin), str(proj)], check=True)
    return out_bin


def effective_flops(b, hq, sq, kv, d, causal):
    if causal and sq == kv:
        return 2.0 * b * hq * sq * kv * d
    return 4.0 * b * hq * sq * kv * d


def effective_bytes(b, hq, hkv, sq, kv, d, out_dt):
    out_b = 4 if out_dt == "f32" else 2
    q_b = b * hq * sq * d * 1
    kv_b = 2 * b * hkv * kv * d * 1
    o_b = b * hq * sq * d * out_b
    ds_b = b * hq * 2 * 4
    return q_b + kv_b + o_b + ds_b


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dawnc", required=True)
    ap.add_argument("--tileiras", required=True)
    ap.add_argument("--rounds", type=int, default=15)
    ap.add_argument("--out-dt", default="bf16", choices=["bf16", "f16", "f32"])
    ap.add_argument("--bm", type=int, default=0)
    ap.add_argument("--bn", type=int, default=0)
    ap.add_argument("--pv-promote", type=int, default=-1)
    ap.add_argument("--occ", type=int, default=-1)
    ap.add_argument("--cga", type=int, default=-1)
    ap.add_argument("--lat", type=int, default=0)
    ap.add_argument("--only", default="")
    ap.add_argument("--json-out", default="")
    args = ap.parse_args()

    import torch
    import torch.nn.functional as F

    assert torch.cuda.is_available(), "CUDA device required"
    props = torch.cuda.get_device_properties(0)
    arch = f"sm_{props.major}{props.minor}"
    assert props.major * 10 + props.minor >= 90, f"N19 requires sm_90+, got {arch}"
    l2_bytes = max(2 * props.L2_cache_size, 128 * 1024 * 1024)
    flush_buf = torch.empty(l2_bytes // 4, dtype=torch.int32, device="cuda")

    def flush_l2():
        flush_buf.zero_()

    drv = Driver()
    only_set = set(x for x in args.only.split(",") if x)
    workloads = [w for w in WORKLOADS if not only_set or w[0] in only_set]

    with tempfile.TemporaryDirectory() as td:
        work = Path(td)
        rec_bin = build_recorder(work, args.dawnc)
        results = []

        for (wid, b, hq, hkv, sq, cap_kv, kv_len, d, causal) in workloads:
            rec = subprocess.run(
                [str(rec_bin), "--fp8-fa-bench-record", arch, str(work), wid,
                 str(b), str(hq), str(hkv), str(sq), str(cap_kv), str(d),
                 str(causal), str(args.bm), str(args.bn), str(args.pv_promote),
                 str(args.occ), str(args.cga), str(args.lat), args.out_dt],
                capture_output=True, text=True, check=True,
            )
            plan_line = [ln for ln in rec.stdout.splitlines() if ln.startswith("case ")][-1].split()
            bm = int(plan_line[9])
            bn = int(plan_line[10])
            pv_promote = int(plan_line[11]) != 0

            tbc = work / f"{wid}.tilebc"
            cubin = work / f"{wid}.cubin"
            subprocess.run([args.tileiras, "--gpu-name", arch, "-O3", str(tbc), "-o", str(cubin)], check=True)
            mod = drv.load(cubin.read_bytes())
            fn = drv.function(mod, wid)
            regs = drv.attr(fn, "regs")
            shm = drv.attr(fn, "shared")
            loc = drv.attr(fn, "local")
            assert loc == 0, f"{wid} spilled {loc} B local memory"

            torch.manual_seed(42)
            q_bf16 = torch.randn((b, hq, sq, d), dtype=torch.bfloat16, device="cuda") * 0.5
            k_bf16 = torch.randn((b, hkv, cap_kv, d), dtype=torch.bfloat16, device="cuda") * 0.5
            v_bf16 = torch.randn((b, hkv, cap_kv, d), dtype=torch.bfloat16, device="cuda") * 0.5

            # Per-head FP8 quantization
            q_abs = q_bf16.float().abs().amax(dim=(-2, -1), keepdim=True).clamp(min=1e-6)
            k_abs = k_bf16.float().abs().amax(dim=(-2, -1), keepdim=True).clamp(min=1e-6)
            v_abs = v_bf16.float().abs().amax(dim=(-2, -1), keepdim=True).clamp(min=1e-6)
            sq_scale = q_abs / 224.0
            sk_scale = k_abs / 224.0
            sv_scale = v_abs / 224.0
            q_fp8 = (q_bf16.float() / sq_scale).to(torch.float8_e4m3fn).contiguous()
            k_fp8 = (k_bf16.float() / sk_scale).to(torch.float8_e4m3fn).contiguous()
            v_fp8 = (v_bf16.float() / sv_scale).to(torch.float8_e4m3fn).contiguous()

            group = hq // hkv
            sk_rep = sk_scale.repeat_interleave(group, dim=1)
            sv_rep = sv_scale.repeat_interleave(group, dim=1)
            sm_scale = 1.0 / math.sqrt(d)
            qk_ds = (sq_scale * sk_rep * sm_scale).reshape(b * hq)
            v_ds = sv_rep.reshape(b * hq)
            descales = torch.stack([qk_ds, v_ds], dim=-1).to(torch.float32).contiguous()

            out_torch_dt = {"bf16": torch.bfloat16, "f16": torch.float16, "f32": torch.float32}[args.out_dt]
            o_dawn = torch.empty((b, hq, sq, d), dtype=out_torch_dt, device="cuda")

            grid = ((sq + bm - 1) // bm, 1, b * hq)
            stream = torch.cuda.current_stream().cuda_stream
            kvl_arg = ctypes.c_int32(kv_len)
            arg_objs = [
                ctypes.c_uint64(q_fp8.data_ptr()),
                ctypes.c_uint64(k_fp8.data_ptr()),
                ctypes.c_uint64(v_fp8.data_ptr()),
                ctypes.c_uint64(o_dawn.data_ptr()),
                ctypes.c_uint64(descales.data_ptr()),
                kvl_arg,
            ]

            def run_dawn():
                drv.launch(fn, grid, stream, arg_objs)

            def run_torch():
                return F.scaled_dot_product_attention(
                    q_bf16, k_bf16[:, :, :kv_len, :], v_bf16[:, :, :kv_len, :],
                    is_causal=bool(causal), enable_gqa=(hq != hkv),
                )

            # Warmup + numerical check vs dequantized FP32 SDPA
            run_dawn()
            o_pt = run_torch()
            torch.cuda.synchronize()
            q_dq = (q_fp8.float() * sq_scale).to(torch.float32)
            k_dq = (k_fp8[:, :, :kv_len, :].float() * sk_scale).to(torch.float32)
            v_dq = (v_fp8[:, :, :kv_len, :].float() * sv_scale).to(torch.float32)
            o_ref = F.scaled_dot_product_attention(
                q_dq, k_dq, v_dq, is_causal=bool(causal), enable_gqa=(hq != hkv),
            )
            diff_abs = (o_dawn.float() - o_ref).abs().max().item()
            cos = F.cosine_similarity(o_dawn.float().flatten(), o_ref.flatten(), dim=0).item()
            assert math.isfinite(diff_abs) and cos > 0.995, f"{wid} numerical fail: max_err={diff_abs} cos={cos}"

            # Extra warmup
            for _ in range(3):
                run_dawn()
                run_torch()
            torch.cuda.synchronize()

            dawn_ms = []
            torch_ms = []
            for _ in range(args.rounds):
                s1, e1 = torch.cuda.Event(enable_timing=True), torch.cuda.Event(enable_timing=True)
                flush_l2()
                s1.record()
                run_dawn()
                e1.record()

                s2, e2 = torch.cuda.Event(enable_timing=True), torch.cuda.Event(enable_timing=True)
                flush_l2()
                s2.record()
                run_torch()
                e2.record()

                torch.cuda.synchronize()
                dawn_ms.append(s1.elapsed_time(e1))
                torch_ms.append(s2.elapsed_time(e2))

            drv.unload(mod)

            d_med_us = statistics.median(dawn_ms) * 1000.0
            t_med_us = statistics.median(torch_ms) * 1000.0
            flops = effective_flops(b, hq, sq, kv_len, d, causal)
            nbytes = effective_bytes(b, hq, hkv, sq, kv_len, d, args.out_dt)
            d_tflops = flops / (d_med_us * 1e-6) / 1e12
            t_tflops = flops / (t_med_us * 1e-6) / 1e12
            d_gbs = nbytes / (d_med_us * 1e-6) / 1e9
            speedup = t_med_us / d_med_us

            row = {
                "id": wid, "arch": arch, "gpu": props.name,
                "b": b, "hq": hq, "hkv": hkv, "seq_q": sq, "kv_len": kv_len, "d": d, "causal": bool(causal),
                "bm": bm, "bn": bn, "pv_promote": pv_promote, "out_dt": args.out_dt,
                "regs": regs, "shared": shm, "local": loc,
                "dawn_us": round(d_med_us, 2), "torch_bf16_us": round(t_med_us, 2),
                "dawn_tflops": round(d_tflops, 2), "torch_bf16_tflops": round(t_tflops, 2),
                "dawn_gbs": round(d_gbs, 2), "vs_torch_bf16": round(speedup, 2),
                "max_err_f32ref": round(diff_abs, 5), "cos_sim": round(cos, 6),
            }
            results.append(row)
            print(
                f"{wid:22s} bm={bm:3d} bn={bn:3d} pv={int(pv_promote)} reg={regs:3d} shm={shm:6d} "
                f"dawn={d_med_us:7.1f}us ({d_tflops:7.1f} TF, {d_gbs:6.1f} GB/s) "
                f"pt_bf16={t_med_us:7.1f}us ({t_tflops:7.1f} TF) x={speedup:4.2f}x "
                f"err={diff_abs:.4f} cos={cos:.5f}"
            )

        out_obj = {
            "gpu": props.name,
            "arch": arch,
            "l2_flush_mib": round(l2_bytes / (1024 * 1024), 1),
            "rounds": args.rounds,
            "out_dt": args.out_dt,
            "results": results,
        }
        if args.json_out:
            Path(args.json_out).write_text(json.dumps(out_obj, indent=2) + "\n")


if __name__ == "__main__":
    main()
