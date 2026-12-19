#!/usr/bin/env python3
"""Cold-L2 effective TFLOPS and bandwidth benchmark for GPU P0 N14 MoE Pipeline.

Benchmarks Dawn N14 zero-atomic deterministic MoE pipeline
(moe_topk_route + moe_grouped_gemm + moe_weighted_combine) against a
PyTorch per-expert loop baseline across Mixtral 8x7B and Qwen-MoE style
configurations under both uniform and Zipf-skewed routing distributions.

Protocol:
  - Assembles every kernel with pinned tileiras -O3 and asserts LOCAL_SIZE_BYTES == 0.
  - Verifies end-to-end numerical accuracy against PyTorch on GPU before timing.
  - Flushes at least 2 * L2_cache_size (min 128 MiB) before every timed sample.
  - Interleaves Dawn and PyTorch across --rounds (default 15) and reports:
    * Grouped GEMM effective TFLOPS using true token FLOPs
      `2 * T * K * K_in * N / (median_s * 1e12)` (excluding sentinel padding work),
    * Route and Combine effective HBM bandwidth (GB/s),
    * End-to-end compute latency and speedup vs PyTorch per-expert loop.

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

# (id, T, E, K, K_in, N, distribution)
WORKLOADS = [
    ("mixtral_t16_unif", 16, 8, 2, 4096, 14336, "uniform"),
    ("mixtral_t128_unif", 128, 8, 2, 4096, 14336, "uniform"),
    ("mixtral_t1024_unif", 1024, 8, 2, 4096, 14336, "uniform"),
    ("mixtral_t1024_zipf", 1024, 8, 2, 4096, 14336, "zipf"),
    ("mixtral_t4096_unif", 4096, 8, 2, 4096, 14336, "uniform"),
    ("qwen_e64_t32_unif", 32, 64, 8, 2048, 1408, "uniform"),
    ("qwen_e64_t256_unif", 256, 64, 8, 2048, 1408, "uniform"),
    ("qwen_e64_t2048_unif", 2048, 64, 8, 2048, 1408, "uniform"),
    ("qwen_e64_t2048_zipf", 2048, 64, 8, 2048, 1408, "zipf"),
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
    shutil.copy(ROOT / "scripts/tile-golden/families/moe/kernels.dawn", proj / "src/main.dawn")
    (proj / "dawn.toml").write_text(
        'schema = 1\n'
        'name = "moe_rec"\n\n'
        '[deps]\n'
        f'tileir = "{ROOT / "packages/tileir"}"\n'
        f'tileref = "{ROOT / "packages/tileref"}"\n'
    )
    bin_out = work_dir / "moe_rec.bin"
    subprocess.run(
        [str(dawnc_bin), "build", "--std", str(std_dir), str(proj), "-o", str(bin_out)],
        check=True,
    )
    return bin_out


def build_schedule(topk_ids_cpu, tokens, experts, top_k, tm):
    flat = topk_ids_cpu.tolist()
    buckets = [[] for _ in range(experts)]
    for t in range(tokens):
        row = flat[t]
        for s in range(top_k):
            buckets[row[s]].append((t, s))
    sorted_tids = []
    tile_eids = []
    slot_ids = [[0] * top_k for _ in range(tokens)]
    for e in range(experts):
        entries = buckets[e]
        if not entries:
            continue
        nt = ceil_div(len(entries), tm)
        base = len(sorted_tids)
        for idx, (t, s) in enumerate(entries):
            slot_ids[t][s] = base + idx
            sorted_tids.append(t)
        pad_n = nt * tm - len(entries)
        sorted_tids.extend([tokens] * pad_n)
        tile_eids.extend([e] * nt)
    return len(tile_eids), sorted_tids, tile_eids, slot_ids


def emit_and_assemble(rec_bin, tileiras, gpu_name, work_dir, wid, t, e, k, ki, no, max_tiles):
    out_dir = work_dir / f"emit_{wid}"
    out_dir.mkdir(parents=True, exist_ok=True)
    proc = subprocess.run(
        [
            str(rec_bin), "--moe-bench-record", gpu_name, str(out_dir), wid,
            str(t), str(e), str(k), str(ki), str(no), "1", str(max_tiles), "bf16", "bf16",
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
                id=tok[1], tokens=int(tok[2]), experts=int(tok[3]), top_k=int(tok[4]),
                k_in=int(tok[5]), n_out=int(tok[6]), renorm=(int(tok[7]) != 0),
                max_tiles=int(tok[8]), tm=int(tok[9]), tn=int(tok[10]), tk=int(tok[11]),
                bn=int(tok[12]),
            )
    if meta is None:
        raise RuntimeError(f"recorder emitted no metadata for {wid}:\n{proc.stdout}\n{proc.stderr}")
    cubins = {}
    for suffix in ("route", "ggemm", "combine"):
        bc = out_dir / f"{wid}_{suffix}.tilebc"
        cb = out_dir / f"{wid}_{suffix}.cubin"
        subprocess.run(
            [str(tileiras), "-O3", "--gpu-name", gpu_name, "-o", str(cb), str(bc)],
            check=True,
        )
        cubins[suffix] = cb.read_bytes()
    return meta, cubins


def time_pair(torch, flush_buf, fn_a, fn_b, rounds, warmup=3):
    for _ in range(warmup):
        fn_a()
        fn_b()
    torch.cuda.synchronize()
    ta, tb = [], []
    for r in range(rounds):
        order = [("a", fn_a, ta), ("b", fn_b, tb)]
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
            dst.append(s.elapsed_time(e) * 1000.0)
    return statistics.median(ta), statistics.median(tb)


def time_single(torch, flush_buf, fn, rounds, warmup=3):
    for _ in range(warmup):
        fn()
    torch.cuda.synchronize()
    ts = []
    for _ in range(rounds):
        flush_buf.zero_()
        s = torch.cuda.Event(enable_timing=True)
        e = torch.cuda.Event(enable_timing=True)
        s.record()
        fn()
        e.record()
        torch.cuda.synchronize()
        ts.append(s.elapsed_time(e) * 1000.0)
    return statistics.median(ts)


def make_logits(torch, t, e, dist):
    torch.manual_seed(1401)
    if dist == "zipf":
        bias = torch.tensor(
            [3.0 / math.pow(i + 1, 0.85) for i in range(e)],
            device="cuda",
            dtype=torch.float32,
        )
        raw = torch.randn((t, e), device="cuda", dtype=torch.float32) * 0.6 + bias.unsqueeze(0)
        return raw.to(torch.bfloat16).contiguous()
    return (torch.randn((t, e), device="cuda", dtype=torch.bfloat16) * 1.5).contiguous()


def run_benchmark(args):
    import torch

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

    with tempfile.TemporaryDirectory(prefix="moe-bench-") as td:
        work_dir = Path(td)
        rec_bin = build_recorder(work_dir, args.dawnc, args.std)

        for wid, t, e, k, ki, no, dist in WORKLOADS:
            logits = make_logits(torch, t, e, dist)
            torch.manual_seed(1402)
            x = (torch.randn((t, ki), device="cuda", dtype=torch.bfloat16) * 0.25).contiguous()
            w = (torch.randn((e, ki, no), device="cuda", dtype=torch.bfloat16) * 0.25).contiguous()

            # Compute deterministic routing + schedule first so max_tiles is exact
            probs_ref = torch.softmax(logits.float(), dim=-1)
            top_w_ref, top_i_ref = torch.topk(probs_ref, k, dim=-1, sorted=True)
            top_w_ref = top_w_ref / top_w_ref.sum(dim=-1, keepdim=True)
            # Determine exact active tiles for tm=64
            active_tiles, sorted_tids, tile_eids, slot_ids = build_schedule(
                top_i_ref.cpu(), t, e, k, 64
            )

            meta, cubins = emit_and_assemble(
                rec_bin, args.tileiras, gpu_name, work_dir, wid, t, e, k, ki, no, active_tiles
            )
            assert meta["tm"] == 64
            mods = {s: drv.load(cubins[s]) for s in ("route", "ggemm", "combine")}
            fns = {s: drv.function(mods[s], f"{wid}_{s}") for s in ("route", "ggemm", "combine")}
            attrs = {}
            for s, fn in fns.items():
                loc = drv.attr(fn, "local")
                regs = drv.attr(fn, "regs")
                smem = drv.attr(fn, "shared")
                if loc != 0:
                    raise RuntimeError(f"{wid}_{s} spilled LOCAL={loc}")
                attrs[s] = dict(regs=regs, shared=smem, local=loc)

            m_padded = active_tiles * meta["tm"]
            ids_buf = torch.empty((t, k), device="cuda", dtype=torch.int32)
            ws_buf = torch.empty((t, k), device="cuda", dtype=torch.float32)
            sids_buf = torch.tensor(sorted_tids, device="cuda", dtype=torch.int32)
            eids_buf = torch.tensor(tile_eids, device="cuda", dtype=torch.int32)
            slots_buf = torch.tensor(slot_ids, device="cuda", dtype=torch.int32)
            os_buf = torch.empty((m_padded, no), device="cuda", dtype=torch.bfloat16)
            y_buf = torch.empty((t, no), device="cuda", dtype=torch.bfloat16)

            route_args = [
                ctypes.c_void_p(logits.data_ptr()),
                ctypes.c_void_p(ids_buf.data_ptr()),
                ctypes.c_void_p(ws_buf.data_ptr()),
            ]
            ggemm_args = [
                ctypes.c_void_p(x.data_ptr()),
                ctypes.c_void_p(w.data_ptr()),
                ctypes.c_void_p(sids_buf.data_ptr()),
                ctypes.c_void_p(eids_buf.data_ptr()),
                ctypes.c_void_p(os_buf.data_ptr()),
            ]
            combine_args = [
                ctypes.c_void_p(os_buf.data_ptr()),
                ctypes.c_void_p(slots_buf.data_ptr()),
                ctypes.c_void_p(ws_buf.data_ptr()),
                ctypes.c_void_p(y_buf.data_ptr()),
            ]
            g_route = (t, 1, 1)
            g_ggemm = (active_tiles, ceil_div(no, meta["tn"]), 1)
            g_combine = (t, ceil_div(no, meta["bn"]), 1)

            def dawn_route():
                drv.launch(fns["route"], g_route, stream, route_args)

            def dawn_ggemm():
                drv.launch(fns["ggemm"], g_ggemm, stream, ggemm_args)

            def dawn_combine():
                drv.launch(fns["combine"], g_combine, stream, combine_args)

            def dawn_e2e():
                drv.launch(fns["route"], g_route, stream, route_args)
                drv.launch(fns["ggemm"], g_ggemm, stream, ggemm_args)
                drv.launch(fns["combine"], g_combine, stream, combine_args)

            # Rebuild schedule from live Dawn route output to guarantee exact match
            dawn_route()
            torch.cuda.synchronize()
            active_tiles2, sorted_tids2, tile_eids2, slot_ids2 = build_schedule(
                ids_buf.cpu(), t, e, k, meta["tm"]
            )
            if active_tiles2 == active_tiles:
                sids_buf.copy_(torch.tensor(sorted_tids2, dtype=torch.int32, device="cuda"))
                eids_buf.copy_(torch.tensor(tile_eids2, dtype=torch.int32, device="cuda"))
                slots_buf.copy_(torch.tensor(slot_ids2, dtype=torch.int32, device="cuda"))

            # Precompute PyTorch per-expert index buckets (host dispatch matching Dawn's schedule)
            pt_buckets = []
            ids_cpu = ids_buf.cpu()
            for eid in range(e):
                tok_idx, slot_k = (ids_cpu == eid).nonzero(as_tuple=True)
                if tok_idx.numel() > 0:
                    pt_buckets.append((eid, tok_idx.cuda(), slot_k.cuda()))
            y_pt = torch.empty((t, no), device="cuda", dtype=torch.bfloat16)

            def pt_per_expert():
                probs = torch.softmax(logits.float(), dim=-1)
                tw, _ti = torch.topk(probs, k, dim=-1, sorted=True)
                tw = tw / tw.sum(dim=-1, keepdim=True)
                y_pt.zero_()
                for eid, tidx, sk in pt_buckets:
                    sub = torch.matmul(x.index_select(0, tidx), w[eid])
                    weighted = (sub.float() * tw[tidx, sk].unsqueeze(-1)).to(torch.bfloat16)
                    y_pt.index_add_(0, tidx, weighted)

            # Live GPU accuracy check
            dawn_e2e()
            pt_per_expert()
            torch.cuda.synchronize()
            max_err = (y_buf.float() - y_pt.float()).abs().max().item()
            if max_err > 0.35:
                raise RuntimeError(f"{wid} accuracy mismatch vs PyTorch: max_err={max_err:.4f}")

            dawn_e2e_us, pt_us = time_pair(torch, flush_buf, dawn_e2e, pt_per_expert, args.rounds)
            ggemm_us = time_single(torch, flush_buf, dawn_ggemm, args.rounds)
            route_us = time_single(torch, flush_buf, dawn_route, args.rounds)
            combine_us = time_single(torch, flush_buf, dawn_combine, args.rounds)

            true_flops = 2.0 * t * k * ki * no
            ggemm_tflops = true_flops / (ggemm_us * 1e6)
            route_bytes = t * e * 2 + t * k * (4 + 4)
            combine_bytes = t * k * no * 2 + t * k * (4 + 4) + t * no * 2
            route_gbps = route_bytes / (route_us * 1e3)
            combine_gbps = combine_bytes / (combine_us * 1e3)
            speedup = pt_us / dawn_e2e_us
            pad_ratio = m_padded / float(t * k)

            row = dict(
                id=wid, tokens=t, experts=e, top_k=k, k_in=ki, n_out=no, distribution=dist,
                active_tiles=active_tiles, m_padded=m_padded, pad_ratio=round(pad_ratio, 3),
                attrs=attrs,
                max_err=round(max_err, 5),
                dawn_route_us=round(route_us, 2),
                dawn_ggemm_us=round(ggemm_us, 2),
                dawn_combine_us=round(combine_us, 2),
                dawn_e2e_us=round(dawn_e2e_us, 2),
                pytorch_loop_us=round(pt_us, 2),
                ggemm_eff_tflops=round(ggemm_tflops, 2),
                route_eff_gbps=round(route_gbps, 2),
                combine_eff_gbps=round(combine_gbps, 2),
                speedup_vs_pt_loop=round(speedup, 3),
            )
            results.append(row)
            print(
                f"{wid:22s} T={t:4d} E={e:2d} K={k} ({dist:7s}) "
                f"ggemm={ggemm_us:7.1f}us ({ggemm_tflops:5.1f} TFLOPS) "
                f"comb={combine_gbps:6.1f}GB/s "
                f"e2e={dawn_e2e_us:7.1f}us vs pt={pt_us:7.1f}us ({speedup:5.2f}x) "
                f"pad={pad_ratio:.2f}x err={max_err:.4f}"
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
    ap = argparse.ArgumentParser(description="Cold-L2 MoE Top-K + Grouped GEMM + Combine benchmark")
    ap.add_argument("--dawnc", required=True, help="Path to native dawnc binary")
    ap.add_argument("--std", required=True, help="Path to Dawn std directory")
    ap.add_argument("--tileiras", required=True, help="Path to pinned tileiras binary")
    ap.add_argument("--rounds", type=int, default=15, help="Interleaved timing rounds per workload")
    ap.add_argument("--json-out", default="", help="Optional JSON output path")
    args = ap.parse_args()
    run_benchmark(args)


if __name__ == "__main__":
    main()
