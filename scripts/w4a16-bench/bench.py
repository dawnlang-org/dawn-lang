#!/usr/bin/env python3
"""Cold-L2 effective HBM bandwidth and TFLOPS benchmark for GPU P0 N16 W4A16 GEMM.

Benchmarks Dawn N16 W4A16 / INT4 group-quantized weight-only GEMM kernels:
  - w4a16_gemm_record (standard 1-stage, num_splits = 1)
  - w4a16_gemm_splitk_record + w4a16_splitk_reduce_record (2-stage deterministic Split-K)
against PyTorch BF16 dense cuBLAS (torch.mm) on Llama-3 8B/70B decode and prefill shapes.

Protocol:
  - Assembles every kernel with pinned tileiras -O3 and asserts LOCAL_SIZE_BYTES == 0.
  - Verifies numerical agreement against PyTorch dequantized FP32 reference before timing.
  - Flushes max(2 * L2_cache_size, 128 MiB) before every timed sample.
  - Interleaves Dawn W4A16 and PyTorch BF16 cuBLAS across --rounds (default 15) and
    reports median latency (us), effective HBM bandwidth (GB/s), TFLOPS, and speedup.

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

# (id, m, n, k, group_size, num_splits, bm, bn, bk)  (0,0,0 -> arch default plan)
WORKLOADS = [
    # Decode M=1 (Llama-3-8B / 70B): S=1 vs Split-K S=4/8/16 using 16x128x64
    ("l3_8b_qkv_m1_s1",    1,   4096,  4096, 128,  1, 16, 128, 64),
    ("l3_8b_qkv_m1_s8",    1,   4096,  4096, 128,  8, 16, 128, 64),
    ("l3_8b_up_m1_s1",     1,  14336,  4096, 128,  1, 16, 128, 64),
    ("l3_8b_up_m1_s4",     1,  14336,  4096, 128,  4, 16, 128, 64),
    ("l3_8b_down_m1_s1",   1,   4096, 14336, 128,  1, 16, 128, 64),
    ("l3_8b_down_m1_s16",  1,   4096, 14336, 128, 16, 16, 128, 64),
    ("l3_70b_qkv_m1_s1",   1,   8192,  8192, 128,  1, 16, 128, 64),
    ("l3_70b_qkv_m1_s8",   1,   8192,  8192, 128,  8, 16, 128, 64),
    ("l3_70b_up_m1_s4",    1,  28672,  8192, 128,  4, 16, 128, 64),
    ("l3_70b_down_m1_s1",  1,   8192, 28672, 128,  1, 16, 128, 64),
    ("l3_70b_down_m1_s8",  1,   8192, 28672, 128,  8, 16, 128, 64),
    # Tile ablation baseline (default 16x64x32 vs 16x128x64)
    ("l3_70b_down_m1_def", 1,   8192, 28672, 128,  8,  0,   0,  0),
    # Small-batch Decode M=16/32
    ("l3_8b_qkv_m16_s8",  16,   4096,  4096, 128,  8, 16, 128, 64),
    ("l3_8b_down_m16_s8", 16,   4096, 14336, 128,  8, 16, 128, 64),
    ("l3_70b_qkv_m16_s8", 16,   8192,  8192, 128,  8, 16, 128, 64),
    ("l3_70b_down_m32_s8", 32,  8192, 28672, 128,  8, 16, 128, 64),
    # Prefill M=128/512/2048 using 64x128x64
    ("l3_8b_qkv_m128",   128,   4096,  4096, 128,  1, 64, 128, 64),
    ("l3_8b_qkv_m512",   512,   4096,  4096, 128,  1, 64, 128, 64),
    ("l3_8b_up_m512",    512,  14336,  4096, 128,  1, 64, 128, 64),
    ("l3_8b_qkv_m2048", 2048,   4096,  4096, 128,  1, 64, 128, 64),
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
    shutil.copy(ROOT / "scripts/tile-golden/families/w4a16/kernels.dawn", proj / "src/main.dawn")
    (proj / "dawn.toml").write_text(
        'schema = 1\n'
        'name = "w4a16_rec"\n\n'
        '[deps]\n'
        f'tileir = "{ROOT / "packages/tileir"}"\n'
        f'tileref = "{ROOT / "packages/tileref"}"\n'
    )
    if use_jar:
        out_path = work_dir / "w4a16_rec.jar"
        subprocess.run(
            [str(dawnc_bin), "build", str(proj), "-o", str(out_path)],
            check=True,
        )
        return ["java", "-Xss64m", "-jar", str(out_path)]
    out_path = work_dir / "w4a16_rec.bin"
    subprocess.run(
        [str(dawnc_bin), "build", "--std", str(std_dir), str(proj), "-o", str(out_path)],
        check=True,
    )
    return [str(out_path)]


def emit_and_assemble(rec_cmd, tileiras, gpu_name, work_dir, wid, m, n, k, g, sp, bm, bn, bk):
    out_dir = work_dir / f"emit_{wid}"
    out_dir.mkdir(parents=True, exist_ok=True)
    res = subprocess.run(
        rec_cmd + [
            "--w4a16-bench-record", gpu_name, str(out_dir),
            wid, str(m), str(n), str(k), str(g), str(sp),
            str(bm), str(bn), str(bk), "bf16", "bf16",
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    meta = {}
    for line in res.stdout.splitlines():
        parts = line.strip().split()
        if len(parts) == 13 and parts[0] == "case":
            meta = dict(
                id=parts[1],
                kind=parts[2],
                m=int(parts[3]),
                n=int(parts[4]),
                k=int(parts[5]),
                group_size=int(parts[6]),
                num_splits=int(parts[7]),
                bm=int(parts[8]),
                bn=int(parts[9]),
                bk=int(parts[10]),
                in_dt=parts[11],
                out_dt=parts[12],
            )
    if not meta:
        raise RuntimeError(f"recorder emitted no case metadata for {wid}: {res.stdout}")
    cubins = {}
    names = [f"{wid}_part", f"{wid}_red"] if sp > 1 else [wid]
    for name in names:
        bc = out_dir / f"{name}.tilebc"
        cubin = out_dir / f"{name}.cubin"
        subprocess.run(
            [str(tileiras), "--gpu-name", gpu_name, "-O3", str(bc), "-o", str(cubin)],
            check=True,
        )
        cubins[name] = cubin.read_bytes()
    return meta, cubins


def pack_qweight_along_n(q_int32, torch):
    """Pack uint4 [K, N] along N into int32 [K, N//8] with lane j at bits 4*j..4*j+3."""
    k, n = q_int32.shape
    q_u = q_int32.view(k, n // 8, 8).to(torch.int64)
    shifts = (torch.arange(8, device=q_int32.device, dtype=torch.int64) * 4).view(1, 1, 8)
    packed_u32 = torch.sum((q_u & 15) << shifts, dim=2)
    packed_i32 = ((packed_u32 + (1 << 31)) % (1 << 32) - (1 << 31)).to(torch.int32)
    return packed_i32.contiguous()


def bench_workload(drv, rec_cmd, tileiras, gpu_name, work_dir, flush_buf,
                   wid, m, n, k, g, sp, bm_ov, bn_ov, bk_ov, rounds, torch):
    meta, cubins = emit_and_assemble(
        rec_cmd, tileiras, gpu_name, work_dir, wid, m, n, k, g, sp, bm_ov, bn_ov, bk_ov
    )
    mods = {}
    fns = {}
    regs = {}
    shared = {}
    for name, cbytes in cubins.items():
        mod = drv.load(cbytes)
        fn = drv.function(mod, name)
        loc = drv.attr(fn, "local")
        if loc != 0:
            for m0 in mods.values():
                drv.unload(m0)
            drv.unload(mod)
            raise RuntimeError(f"{name} spilled: LOCAL_SIZE_BYTES={loc}")
        mods[name] = mod
        fns[name] = fn
        regs[name] = drv.attr(fn, "regs")
        shared[name] = drv.attr(fn, "shared")

    try:
        torch.manual_seed(1601)
        a = (torch.randn((m, k), device="cuda", dtype=torch.float32) * 0.25).to(torch.bfloat16).contiguous()
        q = torch.randint(0, 16, (k, n), device="cuda", dtype=torch.int32)
        qw = pack_qweight_along_n(q, torch)
        ng = k // g
        scales = (torch.rand((ng, n), device="cuda", dtype=torch.float32) * 0.15 + 0.05).to(torch.bfloat16).contiguous()
        zeros = (torch.rand((ng, n), device="cuda", dtype=torch.float32) * 4.0 + 6.0).to(torch.bfloat16).contiguous()

        # Reference BF16 weight matrix (dequantized exactly as kernel does)
        sc_exp = scales.repeat_interleave(g, dim=0).float()
        zr_exp = zeros.repeat_interleave(g, dim=0).float()
        w_bf16 = ((q.float() - zr_exp) * sc_exp).to(torch.bfloat16).contiguous()
        ref = torch.mm(a.float(), w_bf16.float()).to(torch.bfloat16)

        out = torch.empty((m, n), device="cuda", dtype=torch.bfloat16)
        part = torch.empty((sp, m, n), device="cuda", dtype=torch.float32) if sp > 1 else None

        gm = ceil_div(m, meta["bm"])
        gn = ceil_div(n, meta["bn"])
        stream = torch.cuda.current_stream()
        stream_ptr = stream.cuda_stream

        if sp == 1:
            fn_main = fns[wid]
            args_main = [
                ctypes.c_uint64(a.data_ptr()),
                ctypes.c_uint64(qw.data_ptr()),
                ctypes.c_uint64(scales.data_ptr()),
                ctypes.c_uint64(zeros.data_ptr()),
                ctypes.c_uint64(out.data_ptr()),
            ]

            def launch_dawn():
                drv.launch(fn_main, (gm, gn, 1), stream_ptr, args_main)
        else:
            fn_part = fns[f"{wid}_part"]
            fn_red = fns[f"{wid}_red"]
            args_part = [
                ctypes.c_uint64(a.data_ptr()),
                ctypes.c_uint64(qw.data_ptr()),
                ctypes.c_uint64(scales.data_ptr()),
                ctypes.c_uint64(zeros.data_ptr()),
                ctypes.c_uint64(part.data_ptr()),
            ]
            args_red = [
                ctypes.c_uint64(part.data_ptr()),
                ctypes.c_uint64(out.data_ptr()),
            ]

            def launch_dawn():
                drv.launch(fn_part, (sp, gm, gn), stream_ptr, args_part)
                drv.launch(fn_red, (gm, gn, 1), stream_ptr, args_red)

        def launch_torch():
            torch.mm(a, w_bf16, out=out_torch)

        out_torch = torch.empty((m, n), device="cuda", dtype=torch.bfloat16)

        # Verify GPU numerical correctness before timing
        launch_dawn()
        torch.cuda.synchronize()
        if not torch.isfinite(out).all():
            raise RuntimeError(f"{wid} produced non-finite values")
        max_abs = float((out.float() - ref.float()).abs().max().item())
        max_ref = max(1.0, float(ref.float().abs().max().item()))
        rel_err = max_abs / max_ref
        if rel_err > 0.03 and max_abs > 0.1:
            raise RuntimeError(
                f"{wid} numerical mismatch: max_abs={max_abs:.6f} max_ref={max_ref:.6f} rel_err={rel_err:.6f}"
            )

        # Warmup
        for _ in range(3):
            launch_dawn()
            launch_torch()
        torch.cuda.synchronize()

        dawn_ms = []
        torch_ms = []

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
                torch_ms.append(measure_once(launch_torch))
            else:
                torch_ms.append(measure_once(launch_torch))
                dawn_ms.append(measure_once(launch_dawn))

        dawn_us = statistics.median(dawn_ms) * 1000.0
        torch_us = statistics.median(torch_ms) * 1000.0
        bytes_min = 2 * m * k + (k * n) // 2 + 4 * ng * n + 2 * m * n
        bytes_dense = 2 * m * k + 2 * k * n + 2 * m * n
        dawn_bw = bytes_min / (dawn_us * 1e3)
        torch_bw = bytes_dense / (torch_us * 1e3)
        flops = 2.0 * m * n * k
        dawn_tflops = flops / (dawn_us * 1e6)
        torch_tflops = flops / (torch_us * 1e6)
        speedup = torch_us / dawn_us

        return dict(
            id=wid,
            m=m,
            n=n,
            k=k,
            group_size=g,
            num_splits=sp,
            bm=meta["bm"],
            bn=meta["bn"],
            bk=meta["bk"],
            regs=regs,
            shared_bytes=shared,
            local_bytes=0,
            max_abs_err=round(max_abs, 6),
            rel_err=round(rel_err, 6),
            bytes_min=bytes_min,
            dawn_median_us=round(dawn_us, 3),
            dawn_min_us=round(min(dawn_ms) * 1000.0, 3),
            dawn_bw_gbs=round(dawn_bw, 2),
            dawn_tflops=round(dawn_tflops, 2),
            torch_bf16_median_us=round(torch_us, 3),
            torch_bf16_bw_gbs=round(torch_bw, 2),
            torch_bf16_tflops=round(torch_tflops, 2),
            speedup_vs_torch_bf16=round(speedup, 3),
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

    with tempfile.TemporaryDirectory(prefix="dawn-w4a16-bench-") as td:
        work_dir = Path(td)
        rec_cmd = build_recorder(work_dir, args.dawnc, args.std, use_jar=args.use_jar)
        rows = []
        print(f"device={props.name} arch={gpu_name} l2_mb={l2_bytes / (1024*1024):.1f} flush_mb={flush_bytes / (1024*1024):.1f} rounds={args.rounds}")
        print(f"{'id':<20} {'shape':<18} {'S':>2} {'tile':<11} {'dawn_us':>9} {'bw_GB/s':>9} {'TF':>7} {'pt_us':>9} {'vs_PT':>7} {'rel_err':>8}")
        for (wid, m, n, k, g, sp, bm, bn, bk) in WORKLOADS:
            if args.filter and args.filter not in wid:
                continue
            row = bench_workload(
                drv, rec_cmd, args.tileiras, gpu_name, work_dir, flush_buf,
                wid, m, n, k, g, sp, bm, bn, bk, args.rounds, torch
            )
            rows.append(row)
            tile_s = f"{row['bm']}x{row['bn']}x{row['bk']}"
            sh_s = f"{m}x{n}x{k}"
            print(
                f"{wid:<20} {sh_s:<18} {sp:>2} {tile_s:<11} "
                f"{row['dawn_median_us']:>9.2f} {row['dawn_bw_gbs']:>9.1f} {row['dawn_tflops']:>7.2f} "
                f"{row['torch_bf16_median_us']:>9.2f} {row['speedup_vs_torch_bf16']:>6.2f}x {row['rel_err']:>8.5f}"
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
