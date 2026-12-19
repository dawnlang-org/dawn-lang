#!/usr/bin/env python3
"""Cold-L2 latency and effective HBM bandwidth benchmark for GPU P0 N17
Fused QK-Norm + RoPE + Paged KV-Cache Append.

Benchmarks Dawn N17's two-kernel fused attention frontend:
  1. q_norm_rope_record (trace5)
  2. kv_norm_rope_paged_append_record (trace6)
against the standard PyTorch unfused multi-kernel sequence:
  Q-RMSNorm -> K-RMSNorm -> Q-RoPE -> K-RoPE -> Paged KV scatter.

Protocol:
  - Assembles every kernel with pinned tileiras -O3 and asserts LOCAL_SIZE_BYTES == 0.
  - Verifies numerical agreement of q_out and kv_pool against PyTorch before timing.
  - Flushes max(2 * L2_cache_size, 128 MiB) before every timed sample.
  - Interleaves Dawn N17 and PyTorch across --rounds (default 15) and reports median
    latency (us), effective HBM bandwidth (GB/s), and speedup vs PyTorch unfused.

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

# (id, tokens, hq, hkv, head_dim, max_seq, page_size, gamma_offset, bh)
WORKLOADS = [
    # Qwen-3-8B (Hq=32, Hkv=8, D=128, page_size=16, standard RMSNorm)
    ("qwen3_8b_t1",       1, 32,  8, 128, 8192, 16, 0, 1),
    ("qwen3_8b_t16",     16, 32,  8, 128, 8192, 16, 0, 1),
    ("qwen3_8b_t64",     64, 32,  8, 128, 8192, 16, 0, 1),
    ("qwen3_8b_t512",   512, 32,  8, 128, 8192, 16, 0, 1),
    ("qwen3_8b_t2048", 2048, 32,  8, 128, 8192, 16, 0, 1),
    ("qwen3_8b_t4096", 4096, 32,  8, 128, 8192, 16, 0, 1),
    # Qwen-3-32B / Llama-4 wide (Hq=64, Hkv=8, D=128, page_size=16)
    ("llama4_w_t1",       1, 64,  8, 128, 8192, 16, 0, 1),
    ("llama4_w_t16",     16, 64,  8, 128, 8192, 16, 0, 1),
    ("llama4_w_t64",     64, 64,  8, 128, 8192, 16, 0, 1),
    ("llama4_w_t512",   512, 64,  8, 128, 8192, 16, 0, 1),
    ("llama4_w_t2048", 2048, 64,  8, 128, 8192, 16, 0, 1),
    # Gemma-3-27B (Hq=32, Hkv=16, D=256, page_size=32, 1+gamma RMSNorm)
    ("gemma3_27b_t1",     1, 32, 16, 256, 8192, 32, 1, 1),
    ("gemma3_27b_t16",   16, 32, 16, 256, 8192, 32, 1, 1),
    ("gemma3_27b_t64",   64, 32, 16, 256, 8192, 32, 1, 1),
    ("gemma3_27b_t512", 512, 32, 16, 256, 8192, 32, 1, 1),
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
    shutil.copy(ROOT / "scripts/tile-golden/families/qknorm/kernels.dawn", proj / "src/main.dawn")
    (proj / "dawn.toml").write_text(
        'schema = 1\n'
        'name = "qknorm_rec"\n\n'
        '[deps]\n'
        f'tileir = "{ROOT / "packages/tileir"}"\n'
        f'tileref = "{ROOT / "packages/tileref"}"\n'
    )
    if use_jar:
        out_path = work_dir / "qknorm_rec.jar"
        subprocess.run([str(dawnc_bin), "build", str(proj), "-o", str(out_path)], check=True)
        return ["java", "-Xss64m", "-jar", str(out_path)]
    out_path = work_dir / "qknorm_rec.bin"
    subprocess.run([str(dawnc_bin), "build", "--std", str(std_dir), str(proj), "-o", str(out_path)], check=True)
    return [str(out_path)]


def emit_pair(rec_cmd, tileiras, gpu_name, work_dir, wid, tokens, hq, hkv, d, max_seq, num_pages, page_size, bh, goff):
    out_dir = work_dir / f"emit_{wid}"
    out_dir.mkdir(parents=True, exist_ok=True)
    cubins = {}
    for kind, kname in (("q", f"{wid}_q"), ("kv", f"{wid}_kv")):
        subprocess.run(
            rec_cmd + [
                "--qknorm-bench-record", gpu_name, str(out_dir), kind, kname,
                str(tokens), str(hq), str(hkv), str(d), str(max_seq),
                str(num_pages), str(page_size), str(bh), str(goff), "0", "bf16", "bf16",
            ],
            check=True,
            capture_output=True,
            text=True,
        )
        bc = out_dir / f"{kname}.tilebc"
        cubin = out_dir / f"{kname}.cubin"
        subprocess.run([str(tileiras), "--gpu-name", gpu_name, "-O3", str(bc), "-o", str(cubin)], check=True)
        cubins[kind] = (kname, cubin.read_bytes())
    return cubins


def torch_unfused(q_in, kv_in, gamma_q, gamma_k, cos_sin, pos_ids, slot_mapping, kv_pool, page_size, gamma_offset, eps, torch):
    """Standard unfused PyTorch multi-kernel baseline:
    Q-RMSNorm -> K-RMSNorm -> Q-RoPE -> K-RoPE -> Paged KV scatter.
    """
    d = q_in.shape[-1]
    half = d // 2
    qf = q_in.float()
    q_inv = torch.rsqrt(qf.pow(2).mean(dim=-1, keepdim=True) + eps)
    q_norm = qf * q_inv * (gamma_q + gamma_offset)

    kf = kv_in[0].float()
    k_inv = torch.rsqrt(kf.pow(2).mean(dim=-1, keepdim=True) + eps)
    k_norm = kf * k_inv * (gamma_k + gamma_offset)

    cs = cos_sin.index_select(0, pos_ids)  # [T, D]
    c = cs[:, :half].unsqueeze(1)          # [T, 1, D/2]
    s = cs[:, half:].unsqueeze(1)

    q0, q1 = q_norm[..., :half], q_norm[..., half:]
    q_out = torch.cat((q0 * c - q1 * s, q1 * c + q0 * s), dim=-1).to(torch.bfloat16)

    k0, k1 = k_norm[..., :half], k_norm[..., half:]
    k_rot = torch.cat((k0 * c - k1 * s, k1 * c + k0 * s), dim=-1).to(torch.bfloat16)

    phys_page = torch.div(slot_mapping, page_size, rounding_mode="trunc")
    page_off = slot_mapping - phys_page * page_size
    # kv_pool layout: [2, num_pages, H_kv, page_size, D]
    # k_rot / v_in: [T, H_kv, D] -> [T, H_kv, D] written at [0/1, phys_page, :, page_off, :]
    kv_pool[0, phys_page, :, page_off, :] = k_rot
    kv_pool[1, phys_page, :, page_off, :] = kv_in[1]
    return q_out


def bench_workload(drv, rec_cmd, tileiras, gpu_name, work_dir, flush_buf,
                   wid, tokens, hq, hkv, d, max_seq, page_size, goff, bh, rounds, torch):
    num_pages = max(256, ceil_div(tokens, page_size) + 64)
    cubins = emit_pair(rec_cmd, tileiras, gpu_name, work_dir, wid, tokens, hq, hkv, d, max_seq, num_pages, page_size, bh, goff)

    mods = {}
    fns = {}
    regs = {}
    shared = {}
    for kind, (kname, cbytes) in cubins.items():
        mod = drv.load(cbytes)
        fn = drv.function(mod, kname)
        loc = drv.attr(fn, "local")
        if loc != 0:
            for m0 in mods.values():
                drv.unload(m0)
            drv.unload(mod)
            raise RuntimeError(f"{kname} spilled: LOCAL_SIZE_BYTES={loc}")
        mods[kind] = mod
        fns[kind] = fn
        regs[kind] = drv.attr(fn, "regs")
        shared[kind] = drv.attr(fn, "shared")

    try:
        torch.manual_seed(1701)
        q_in = (torch.randn((tokens, hq, d), device="cuda", dtype=torch.float32) * 0.8).to(torch.bfloat16).contiguous()
        kv_in = (torch.randn((2, tokens, hkv, d), device="cuda", dtype=torch.float32) * 0.8).to(torch.bfloat16).contiguous()
        gamma_q = (torch.rand((d,), device="cuda", dtype=torch.float32) * 0.8 + 0.6).contiguous()
        gamma_k = (torch.rand((d,), device="cuda", dtype=torch.float32) * 0.8 + 0.6).contiguous()
        freqs = 10000.0 ** (-2.0 * torch.arange(0, d // 2, device="cuda", dtype=torch.float32) / d)
        pos_grid = torch.arange(0, max_seq, device="cuda", dtype=torch.float32).unsqueeze(1) * freqs.unsqueeze(0)
        cos_sin = torch.cat((torch.cos(pos_grid), torch.sin(pos_grid)), dim=1).contiguous()

        pos_ids = torch.randint(0, max_seq, (tokens,), device="cuda", dtype=torch.int32).contiguous()
        # Unique non-contiguous physical slots across the page pool
        perm_slots = torch.randperm(num_pages * page_size, device="cuda", dtype=torch.int32)[:tokens].contiguous()

        q_out_dawn = torch.empty_like(q_in)
        kv_pool_dawn = torch.zeros((2, num_pages, hkv, page_size, d), device="cuda", dtype=torch.bfloat16).contiguous()
        kv_pool_pt = torch.zeros_like(kv_pool_dawn)

        stream = torch.cuda.current_stream()
        stream_ptr = stream.cuda_stream
        fn_q = fns["q"]
        fn_kv = fns["kv"]
        args_q = [
            ctypes.c_uint64(q_in.data_ptr()),
            ctypes.c_uint64(gamma_q.data_ptr()),
            ctypes.c_uint64(cos_sin.data_ptr()),
            ctypes.c_uint64(pos_ids.data_ptr()),
            ctypes.c_uint64(q_out_dawn.data_ptr()),
        ]
        args_kv = [
            ctypes.c_uint64(kv_in.data_ptr()),
            ctypes.c_uint64(gamma_k.data_ptr()),
            ctypes.c_uint64(cos_sin.data_ptr()),
            ctypes.c_uint64(pos_ids.data_ptr()),
            ctypes.c_uint64(perm_slots.data_ptr()),
            ctypes.c_uint64(kv_pool_dawn.data_ptr()),
        ]
        grid_q = (tokens, ceil_div(hq, bh), 1)
        grid_kv = (tokens, hkv, 1)

        def launch_dawn():
            drv.launch(fn_q, grid_q, stream_ptr, args_q)
            drv.launch(fn_kv, grid_kv, stream_ptr, args_kv)

        def launch_pt():
            torch_unfused(q_in, kv_in, gamma_q, gamma_k, cos_sin, pos_ids, perm_slots, kv_pool_pt, page_size, float(goff), 1e-6, torch)

        # Verify GPU numerical agreement before timing
        launch_dawn()
        q_out_pt = torch_unfused(q_in, kv_in, gamma_q, gamma_k, cos_sin, pos_ids, perm_slots, kv_pool_pt, page_size, float(goff), 1e-6, torch)
        torch.cuda.synchronize()
        q_err = float((q_out_dawn.float() - q_out_pt.float()).abs().max().item())
        kv_err = float((kv_pool_dawn.float() - kv_pool_pt.float()).abs().max().item())
        max_err = max(q_err, kv_err)
        if max_err > 0.05:
            raise RuntimeError(f"{wid} numerical mismatch: q_err={q_err:.5f} kv_err={kv_err:.5f}")

        # Warmup
        for _ in range(3):
            launch_dawn()
            launch_pt()
        torch.cuda.synchronize()

        dawn_ms = []
        pt_ms = []

        def measure_once(fn):
            flush_buf.zero_()
            ev0 = torch.cuda.Event(enable_timing=True)
            ev1 = torch.cuda.Event(enable_timing=True)
            ev0.record(stream)
            fn()
            ev1.record(stream)
            ev1.synchronize()
            return ev0.elapsed_time(ev1)

        for r in range(rounds):
            if r % 2 == 0:
                dawn_ms.append(measure_once(launch_dawn))
                pt_ms.append(measure_once(launch_pt))
            else:
                pt_ms.append(measure_once(launch_pt))
                dawn_ms.append(measure_once(launch_dawn))

        dawn_us = statistics.median(dawn_ms) * 1000.0
        pt_us = statistics.median(pt_ms) * 1000.0
        # Algorithmic minimum traffic: read Q/K/V (BF16) + write Q_out/K_pool/V_pool (BF16) +
        # read gamma_q/gamma_k (F32) + read pos_ids/slot_mapping (I32) + read T*D cos_sin (F32)
        bytes_min = 2 * (tokens * hq * d + 2 * tokens * hkv * d) * 2 + 4 * (2 * d + 2 * tokens + tokens * d)
        dawn_bw = bytes_min / (dawn_us * 1e3)
        pt_bw = bytes_min / (pt_us * 1e3)
        speedup = pt_us / dawn_us

        return dict(
            id=wid,
            tokens=tokens,
            hq=hq,
            hkv=hkv,
            head_dim=d,
            page_size=page_size,
            gamma_offset=float(goff),
            bh=bh,
            regs=regs,
            shared_bytes=shared,
            local_bytes=0,
            max_abs_err=round(max_err, 6),
            bytes_min=bytes_min,
            dawn_median_us=round(dawn_us, 3),
            dawn_min_us=round(min(dawn_ms) * 1000.0, 3),
            dawn_bw_gbs=round(dawn_bw, 2),
            torch_unfused_median_us=round(pt_us, 3),
            torch_unfused_bw_gbs=round(pt_bw, 2),
            speedup_vs_torch_unfused=round(speedup, 3),
        )
    finally:
        for mod in mods.values():
            drv.unload(mod)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dawnc", required=True)
    ap.add_argument("--std", default=str(ROOT / "std"))
    ap.add_argument("--tileiras", required=True)
    ap.add_argument("--rounds", type=int, default=15)
    ap.add_argument("--use-jar", action="store_true")
    ap.add_argument("--filter", default="")
    ap.add_argument("--json-out", default="")
    args = ap.parse_args()

    import torch
    props = torch.cuda.get_device_properties(0)
    gpu_name = f"sm_{props.major}{props.minor}"
    l2_bytes = props.L2_cache_size
    flush_bytes = max(2 * l2_bytes, 128 * 1024 * 1024)
    flush_buf = torch.empty(flush_bytes // 4, device="cuda", dtype=torch.int32)
    drv = Driver()

    with tempfile.TemporaryDirectory(prefix="dawn-qknorm-bench-") as td:
        work_dir = Path(td)
        rec_cmd = build_recorder(work_dir, args.dawnc, args.std, use_jar=args.use_jar)
        rows = []
        print(f"device={props.name} arch={gpu_name} l2_mb={l2_bytes / (1024*1024):.1f} flush_mb={flush_bytes / (1024*1024):.1f} rounds={args.rounds}")
        print(f"{'id':<18} {'shape (T,Hq,Hkv,D)':<22} {'dawn_us':>9} {'bw_GB/s':>9} {'pt_us':>9} {'vs_PT':>7} {'max_err':>8}")
        for (wid, t, hq, hkv, d, ms, ps, goff, bh) in WORKLOADS:
            if args.filter and args.filter not in wid:
                continue
            row = bench_workload(
                drv, rec_cmd, args.tileiras, gpu_name, work_dir, flush_buf,
                wid, t, hq, hkv, d, ms, ps, goff, bh, args.rounds, torch
            )
            rows.append(row)
            sh_s = f"{t}x{hq}/{hkv}x{d}"
            print(
                f"{wid:<18} {sh_s:<22} "
                f"{row['dawn_median_us']:>9.2f} {row['dawn_bw_gbs']:>9.1f} "
                f"{row['torch_unfused_median_us']:>9.2f} {row['speedup_vs_torch_unfused']:>6.2f}x {row['max_abs_err']:>8.5f}"
            )

        payload = dict(
            device=props.name,
            arch=gpu_name,
            torch_version=torch.__version__,
            l2_cache_bytes=l2_bytes,
            flush_bytes=flush_bytes,
            rounds=args.rounds,
            workloads=rows,
        )
        if args.json_out:
            Path(args.json_out).write_text(json.dumps(payload, indent=2) + "\n")


if __name__ == "__main__":
    main()
