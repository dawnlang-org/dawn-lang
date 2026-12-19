#!/usr/bin/env python3
"""Cold-L2 backward TFLOPS benchmark for GPU P0 N13b FlashAttention-2 GQA/Causal Backward.

Benchmarks Dawn N13b zero-atomic deterministic backward pipeline
(attn_bwd_preprocess -> attn_bwd_dkdv -> attn_bwd_dq, wrapped in a single
cudaEvent pair) against PyTorch F.scaled_dot_product_attention(..., enable_gqa=True)
backward() across Llama-3 GQA shapes (D = 64 and D = 128, non-causal and causal,
seq = 1024 / 2048 / 4096, BF16).

Protocol:
  - Assembles every kernel with pinned tileiras -O3 and asserts LOCAL_SIZE_BYTES == 0.
  - Verifies numerical accuracy of dQ, dK, dV against PyTorch autograd on GPU before timing.
  - Flushes at least 2 * L2_cache_size (min 128 MiB) before every timed sample.
  - Interleaves Dawn and PyTorch across --rounds (default 15) and reports median latency
    (us), effective backward TFLOPS (10 * B * H_q * seq_q * seq_kv * D * causal_factor),
    and speedup vs PyTorch.

This harness lives outside TILE_PATHS (scripts/tile-gpu-diff/inputs.py).
"""
import argparse
import ctypes
import json
import shutil
import statistics
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FUNC_ATTR = dict(max_threads=0, shared=1, const=2, local=3, regs=4)

WORKLOADS = [
    ("gqa_d64_s2048_nc", 4, 32, 8, 2048, 2048, 64, False),
    ("gqa_d64_s2048_c", 4, 32, 8, 2048, 2048, 64, True),
    ("gqa_d64_s4096_c", 2, 32, 8, 4096, 4096, 64, True),
    ("llama3_8b_s1024_nc", 4, 32, 8, 1024, 1024, 128, False),
    ("llama3_8b_s1024_c", 4, 32, 8, 1024, 1024, 128, True),
    ("llama3_8b_s2048_c", 2, 32, 8, 2048, 2048, 128, True),
    ("llama3_8b_s4096_c", 2, 32, 8, 4096, 4096, 128, True),
    ("llama3_70b_s2048_c", 2, 64, 8, 2048, 2048, 128, True),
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


def build_recorder(work_dir, dawnc_bin, std_dir):
    proj = work_dir / "rec_proj"
    (proj / "src").mkdir(parents=True, exist_ok=True)
    shutil.copy(ROOT / "scripts/tile-golden/families/fa2_bwd/kernels.dawn", proj / "src/main.dawn")
    (proj / "dawn.toml").write_text(
        'schema = 1\n'
        'name = "fa2_bwd_rec"\n\n'
        '[deps]\n'
        f'tileir = "{ROOT / "packages/tileir"}"\n'
        f'tileref = "{ROOT / "packages/tileref"}"\n'
    )
    bin_out = work_dir / "fa2_bwd_rec.bin"
    subprocess.run(
        [str(dawnc_bin), "build", "--std", str(std_dir), str(proj), "-o", str(bin_out)],
        check=True,
    )
    return bin_out


def emit_and_assemble(rec_bin, tileiras, gpu_name, work_dir, wid, b, hq, hkv, sq, skv, d, causal):
    out_dir = work_dir / f"emit_{wid}"
    out_dir.mkdir(parents=True, exist_ok=True)
    proc = subprocess.run(
        [
            str(rec_bin), "--fa2-bwd-bench-record", gpu_name, str(out_dir), wid,
            str(b), str(hq), str(hkv), str(sq), str(skv), str(d),
            "1" if causal else "0", "bf16", "bf16",
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    meta = None
    for line in proc.stdout.splitlines():
        if line.startswith("suite "):
            tok = line.split()
            meta = dict(
                id=tok[1], batch=int(tok[2]), hq=int(tok[3]), hkv=int(tok[4]),
                seq_q=int(tok[5]), seq_kv=int(tok[6]), d=int(tok[7]),
                causal=(int(tok[8]) != 0),
                fwd_bq=int(tok[9]), bq_pre=int(tok[10]),
                bm_dkdv=int(tok[11]), bn_dkdv=int(tok[12]),
                bm_dq=int(tok[13]), bn_dq=int(tok[14]),
            )
    if meta is None:
        raise RuntimeError(f"recorder emitted no metadata for {wid}:\n{proc.stdout}\n{proc.stderr}")
    cubins = {}
    for suffix in ("fwd", "pre", "dkdv", "dq"):
        bc = out_dir / f"{wid}_{suffix}.tilebc"
        cb = out_dir / f"{wid}_{suffix}.cubin"
        subprocess.run(
            [str(tileiras), "-O3", "--gpu-name", gpu_name, "-o", str(cb), str(bc)],
            check=True,
        )
        cubins[suffix] = cb.read_bytes()
    return meta, cubins


def run_benchmark(args):
    import torch
    import torch.nn.functional as F

    if not torch.cuda.is_available():
        raise RuntimeError("CUDA device is required")

    props = torch.cuda.get_device_properties(0)
    gpu_name = f"sm_{props.major}{props.minor}"
    l2_bytes = props.L2_cache_size
    flush_bytes = max(2 * l2_bytes, 128 * 1024 * 1024)
    flush_buf = torch.empty(flush_bytes // 4, dtype=torch.int32, device="cuda")

    drv = Driver()
    stream = torch.cuda.current_stream().cuda_stream
    results = []

    with tempfile.TemporaryDirectory(prefix="fa2-bwd-bench-") as td:
        work_dir = Path(td)
        rec_bin = build_recorder(work_dir, args.dawnc, args.std)

        for wid, b, hq, hkv, sq, skv, d, causal in WORKLOADS:
            meta, cubins = emit_and_assemble(
                rec_bin, args.tileiras, gpu_name, work_dir, wid, b, hq, hkv, sq, skv, d, causal
            )
            mods = {s: drv.load(cubins[s]) for s in ("fwd", "pre", "dkdv", "dq")}
            fns = {s: drv.function(mods[s], f"{wid}_{s}") for s in ("fwd", "pre", "dkdv", "dq")}
            attrs = {}
            for s, fn in fns.items():
                loc = drv.attr(fn, "local")
                regs = drv.attr(fn, "regs")
                smem = drv.attr(fn, "shared")
                if loc != 0:
                    raise RuntimeError(f"{wid}_{s} spilled LOCAL={loc}")
                attrs[s] = dict(regs=regs, shared=smem, local=loc)

            bhq = b * hq
            bhkv = b * hkv
            torch.manual_seed(1320)
            q = torch.randn((b, hq, sq, d), device="cuda", dtype=torch.bfloat16) * 0.5
            k = torch.randn((b, hkv, skv, d), device="cuda", dtype=torch.bfloat16) * 0.5
            v = torch.randn((b, hkv, skv, d), device="cuda", dtype=torch.bfloat16) * 0.5
            do = torch.randn((b, hq, sq, d), device="cuda", dtype=torch.bfloat16) * 0.5

            # PyTorch autograd reference
            q_ref = q.detach().clone().requires_grad_(True)
            k_ref = k.detach().clone().requires_grad_(True)
            v_ref = v.detach().clone().requires_grad_(True)
            o_ref = F.scaled_dot_product_attention(
                q_ref, k_ref, v_ref, is_causal=causal, enable_gqa=(hq != hkv)
            )
            o_ref.backward(do)
            ref_dq = q_ref.grad.detach().clone()
            ref_dk = k_ref.grad.detach().clone()
            ref_dv = v_ref.grad.detach().clone()

            # Dawn buffers
            o_buf = torch.empty((bhq, sq, d), device="cuda", dtype=torch.bfloat16)
            lse_buf = torch.empty((bhq, sq), device="cuda", dtype=torch.float32)
            ld_buf = torch.empty((bhq, 2, sq), device="cuda", dtype=torch.float32)
            dkdv_buf = torch.empty((2, bhkv, skv, d), device="cuda", dtype=torch.bfloat16)
            dq_buf = torch.empty((bhq, sq, d), device="cuda", dtype=torch.bfloat16)

            skv_c = ctypes.c_int32(skv)
            fwd_args = [
                ctypes.c_void_p(q.data_ptr()),
                ctypes.c_void_p(k.data_ptr()),
                ctypes.c_void_p(v.data_ptr()),
                ctypes.c_void_p(o_buf.data_ptr()),
                ctypes.c_void_p(lse_buf.data_ptr()),
                skv_c,
            ]
            pre_args = [
                ctypes.c_void_p(o_buf.data_ptr()),
                ctypes.c_void_p(do.data_ptr()),
                ctypes.c_void_p(lse_buf.data_ptr()),
                ctypes.c_void_p(ld_buf.data_ptr()),
            ]
            dkdv_args = [
                ctypes.c_void_p(q.data_ptr()),
                ctypes.c_void_p(k.data_ptr()),
                ctypes.c_void_p(v.data_ptr()),
                ctypes.c_void_p(do.data_ptr()),
                ctypes.c_void_p(ld_buf.data_ptr()),
                ctypes.c_void_p(dkdv_buf.data_ptr()),
            ]
            dq_args = [
                ctypes.c_void_p(q.data_ptr()),
                ctypes.c_void_p(k.data_ptr()),
                ctypes.c_void_p(v.data_ptr()),
                ctypes.c_void_p(do.data_ptr()),
                ctypes.c_void_p(ld_buf.data_ptr()),
                ctypes.c_void_p(dq_buf.data_ptr()),
            ]

            g_fwd = (ceil_div(sq, meta["fwd_bq"]), 1, bhq)
            g_pre = (ceil_div(sq, meta["bq_pre"]), 1, bhq)
            g_dkdv = (ceil_div(skv, meta["bn_dkdv"]), 1, bhkv)
            g_dq = (ceil_div(sq, meta["bm_dq"]), 1, bhq)

            # Run Dawn forward once to materialize O and LSE
            drv.launch(fns["fwd"], g_fwd, stream, fwd_args)

            def dawn_bwd():
                drv.launch(fns["pre"], g_pre, stream, pre_args)
                drv.launch(fns["dkdv"], g_dkdv, stream, dkdv_args)
                drv.launch(fns["dq"], g_dq, stream, dq_args)

            dawn_bwd()
            torch.cuda.synchronize()

            dq_err = (dq_buf.view_as(ref_dq).float() - ref_dq.float()).abs().max().item()
            dk_err = (dkdv_buf[0].view_as(ref_dk).float() - ref_dk.float()).abs().max().item()
            dv_err = (dkdv_buf[1].view_as(ref_dv).float() - ref_dv.float()).abs().max().item()
            max_err = max(dq_err, dk_err, dv_err)
            if max_err > 0.25:
                raise RuntimeError(
                    f"{wid} accuracy mismatch vs PyTorch: dq={dq_err:.4f} dk={dk_err:.4f} dv={dv_err:.4f}"
                )

            # Warmup
            for _ in range(3):
                dawn_bwd()
                qt = q.detach().requires_grad_(True)
                kt = k.detach().requires_grad_(True)
                vt = v.detach().requires_grad_(True)
                ot = F.scaled_dot_product_attention(qt, kt, vt, is_causal=causal, enable_gqa=(hq != hkv))
                ot.backward(do)
            torch.cuda.synchronize()

            # Interleaved cold-L2 backward timing
            td, tp = [], []
            for r in range(args.rounds):
                for who in (("d", "p") if r % 2 == 0 else ("p", "d")):
                    if who == "d":
                        flush_buf.zero_()
                        s = torch.cuda.Event(enable_timing=True)
                        e = torch.cuda.Event(enable_timing=True)
                        s.record()
                        dawn_bwd()
                        e.record()
                        torch.cuda.synchronize()
                        td.append(s.elapsed_time(e) * 1000.0)
                    else:
                        qt = q.detach().requires_grad_(True)
                        kt = k.detach().requires_grad_(True)
                        vt = v.detach().requires_grad_(True)
                        ot = F.scaled_dot_product_attention(qt, kt, vt, is_causal=causal, enable_gqa=(hq != hkv))
                        flush_buf.zero_()
                        s = torch.cuda.Event(enable_timing=True)
                        e = torch.cuda.Event(enable_timing=True)
                        s.record()
                        ot.backward(do)
                        e.record()
                        torch.cuda.synchronize()
                        tp.append(s.elapsed_time(e) * 1000.0)

            dawn_us = statistics.median(td)
            pt_us = statistics.median(tp)
            c_fac = 0.5 if causal else 1.0
            flops = 10.0 * b * hq * sq * skv * d * c_fac
            dawn_tflops = flops / (dawn_us * 1e6)
            pt_tflops = flops / (pt_us * 1e6)
            speedup = pt_us / dawn_us

            row = dict(
                id=wid,
                batch=b, hq=hq, hkv=hkv, seq_q=sq, seq_kv=skv, d=d, causal=causal,
                plan=dict(
                    bm_dkdv=meta["bm_dkdv"], bn_dkdv=meta["bn_dkdv"],
                    bm_dq=meta["bm_dq"], bn_dq=meta["bn_dq"],
                ),
                attrs=attrs,
                max_err=dict(dq=dq_err, dk=dk_err, dv=dv_err),
                dawn_us=round(dawn_us, 2),
                pytorch_us=round(pt_us, 2),
                dawn_tflops=round(dawn_tflops, 2),
                pytorch_tflops=round(pt_tflops, 2),
                speedup=round(speedup, 3),
            )
            results.append(row)
            print(
                f"{wid:20s} B={b} H={hq}/{hkv} S={sq:4d} D={d:3d} causal={int(causal)} "
                f"dawn={dawn_us:8.1f} us ({dawn_tflops:6.1f} TFLOPS) "
                f"pt={pt_us:8.1f} us ({pt_tflops:6.1f} TFLOPS) "
                f"ratio={speedup:5.2f}x max_err={max_err:.4f}"
            )
            for mod in mods.values():
                drv.unload(mod)

    payload = dict(
        device=props.name,
        arch=gpu_name,
        l2_bytes=l2_bytes,
        flush_bytes=flush_bytes,
        rounds=args.rounds,
        torch_version=torch.__version__,
        results=results,
    )
    if args.json_out:
        Path(args.json_out).write_text(json.dumps(payload, indent=2) + "\n")
    return payload


def main():
    ap = argparse.ArgumentParser(description="Cold-L2 FlashAttention-2 GQA/Causal backward benchmark")
    ap.add_argument("--dawnc", required=True, help="Path to native dawnc binary")
    ap.add_argument("--std", required=True, help="Path to Dawn std directory")
    ap.add_argument("--tileiras", required=True, help="Path to pinned tileiras binary")
    ap.add_argument("--rounds", type=int, default=15, help="Interleaved timing rounds per shape")
    ap.add_argument("--json-out", default="", help="Optional JSON output path")
    args = ap.parse_args()
    run_benchmark(args)


if __name__ == "__main__":
    main()
