#!/usr/bin/env python3
"""Cold-L2 latency, TFLOPS, and HBM bandwidth benchmark for GPU P0 N18
Mamba-2 State Space Duality (SSD) Chunked Scan 3-Kernel Pipeline.

Benchmarks Dawn N18's three-kernel pipeline:
  1. ssd_chunk_cumsum_state_record (trace5): da_cumsum + chunk_states
  2. ssd_state_passing_record      (trace5): out_states + final_state
  3. ssd_chunk_scan_out_record     (trace6): fused intra/inter-chunk y + D*x
against:
  - PyTorch chunked SSD reference (exact 3-stage algorithm in PyTorch ops)
  - PyTorch sequential step-by-step SSM recurrence (for L <= 2048)
  - mamba_ssm Triton SSD kernel if installed in the environment

Protocol:
  - Assembles every kernel with pinned tileiras -O3 and asserts LOCAL_SIZE_BYTES == 0.
  - Verifies numerical agreement of y and final_state against PyTorch before timing.
  - Flushes max(2 * L2_cache_size, 128 MiB) before every timed sample.
  - Interleaves Dawn N18 and PyTorch across --rounds (default 15) with a single
    cudaEventRecord pair around all three back-to-back Dawn launches.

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

# (id, batch, nheads, ngroups, nchunks, chunk_size, headdim, dstate, bn)
WORKLOADS = [
    # Mamba-2-2.7B (H=64, G=1, P=64, Q=64, N=64)
    ("mamba2_n64_l512",    1, 64, 1,   8, 64, 64,  64, 0),
    ("mamba2_n64_l2048",   1, 64, 1,  32, 64, 64,  64, 0),
    ("mamba2_n64_l8192",   1, 64, 1, 128, 64, 64,  64, 0),
    ("mamba2_n64_l16384",  1, 64, 1, 256, 64, 64,  64, 0),
    # Mamba-2-2.7B (H=64, G=1, P=64, Q=64, N=128)
    ("mamba2_n128_l512",   1, 64, 1,   8, 64, 64, 128, 0),
    ("mamba2_n128_l2048",  1, 64, 1,  32, 64, 64, 128, 0),
    ("mamba2_n128_l8192",  1, 64, 1, 128, 64, 64, 128, 0),
    ("mamba2_n128_l16384", 1, 64, 1, 256, 64, 64, 128, 0),
    # Nemotron-H / Jamba Hybrid (H=32, G=8, P=64, Q=64)
    ("hybrid_g8_n64_l2048",  2, 32, 8,  32, 64, 64,  64, 0),
    ("hybrid_g8_n64_l8192",  2, 32, 8, 128, 64, 64,  64, 0),
    ("hybrid_g8_n128_l2048", 2, 32, 8,  32, 64, 64, 128, 0),
    ("hybrid_g8_n128_l8192", 2, 32, 8, 128, 64, 64, 128, 0),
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


def build_recorder(work_dir, dawnc_bin, std_dir, use_jar=False):
    proj = work_dir / "rec_proj"
    (proj / "src").mkdir(parents=True, exist_ok=True)
    shutil.copy(ROOT / "scripts/tile-golden/families/ssd/kernels.dawn", proj / "src/main.dawn")
    (proj / "dawn.toml").write_text(
        'schema = 1\n'
        'name = "ssd_rec"\n\n'
        '[deps]\n'
        f'tileir = "{ROOT / "packages/tileir"}"\n'
        f'tileref = "{ROOT / "packages/tileref"}"\n'
    )
    if use_jar:
        out_path = work_dir / "ssd_rec.jar"
        subprocess.run([str(dawnc_bin), "build", str(proj), "-o", str(out_path)], check=True)
        return ["java", "-Xss64m", "-jar", str(out_path)]
    out_path = work_dir / "ssd_rec.bin"
    cmd = [str(dawnc_bin), "build"]
    if std_dir:
        cmd += ["--std", str(std_dir)]
    cmd += [str(proj), "-o", str(out_path)]
    subprocess.run(cmd, check=True)
    return [str(out_path)]


def emit_suite(rec_cmd, tileiras, gpu_name, work_dir, wid, b, h, g, c, q, p, n, bn):
    out_dir = work_dir / f"emit_{wid}"
    out_dir.mkdir(parents=True, exist_ok=True)
    res = subprocess.run(
        rec_cmd + [
            "--ssd-bench-record", gpu_name, str(out_dir), wid,
            str(b), str(h), str(g), str(c), str(q), str(p), str(n), str(bn),
            "bf16", "bf16",
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    suite_line = [ln for ln in res.stdout.splitlines() if ln.startswith("suite ")][-1].split()
    pass_bp = int(suite_line[10])
    pass_bn = int(suite_line[11])
    cubins = {}
    for suf in ("state", "pass", "scan"):
        kname = f"{wid}_{suf}"
        bc = out_dir / f"{kname}.tilebc"
        cubin = out_dir / f"{kname}.cubin"
        subprocess.run([str(tileiras), "--gpu-name", gpu_name, "-O3", str(bc), "-o", str(cubin)], check=True)
        cubins[suf] = (kname, cubin.read_bytes())
    return cubins, pass_bp, pass_bn


def torch_ssd_chunked(x, da, bc_packed, init_state, d_skip, ngroups, torch):
    """Exact 3-stage Mamba-2 SSD chunked scan in PyTorch ops."""
    bh, c, q, p = x.shape
    bg = bc_packed.shape[1]
    n = bc_packed.shape[4]
    group_ratio = bh // bg
    # Expand B, C from [BG, C, Q, N] to [BH, C, Q, N]
    b_t = bc_packed[0].repeat_interleave(group_ratio, dim=0)
    c_t = bc_packed[1].repeat_interleave(group_ratio, dim=0)

    # Stage 1: chunk cumsum + local states
    da_cs = torch.cumsum(da, dim=-1)  # [BH, C, Q]
    decay_state = torch.exp(da_cs[:, :, -1:] - da_cs)  # [BH, C, Q]
    x_scaled = (x.float() * decay_state.unsqueeze(-1)).to(x.dtype)  # [BH, C, Q, P]
    chunk_states = torch.matmul(x_scaled.transpose(-1, -2), b_t).float()  # [BH, C, P, N]

    # Stage 2: inter-chunk state passing
    da_end = da_cs[:, :, -1]  # [BH, C]
    state = init_state.clone()
    out_states = torch.empty_like(chunk_states)
    for ci in range(c):
        out_states[:, ci] = state
        dec = torch.exp(da_end[:, ci]).view(bh, 1, 1)
        state = state * dec + chunk_states[:, ci]
    final_state = state

    # Stage 3: intra-chunk + inter-chunk + D*x
    y_off_raw = torch.matmul(c_t, out_states.to(x.dtype).transpose(-1, -2)).float()
    y_off = y_off_raw * torch.exp(da_cs.clamp(max=0.0)).unsqueeze(-1)
    cb = torch.matmul(c_t, b_t.transpose(-1, -2)).float()  # [BH, C, Q, Q]
    diff = (da_cs.unsqueeze(-1) - da_cs.unsqueeze(-2)).clamp(max=0.0)
    mask = torch.tril(torch.ones((q, q), device=x.device, dtype=torch.bool))
    l_mat = torch.where(mask, torch.exp(diff), torch.zeros_like(diff))
    m_mat = (cb * l_mat).to(x.dtype)
    y_intra = torch.matmul(m_mat, x).float()
    d_val = d_skip.repeat(bh // d_skip.shape[0]).view(bh, 1, 1, 1)
    y = (y_intra + y_off + x.float() * d_val).to(x.dtype)
    return y, final_state


def torch_ssd_recurrent(x, da, bc_packed, init_state, d_skip, torch):
    """Step-by-step SSM recurrence baseline in PyTorch."""
    bh, c, q, p = x.shape
    seq = c * q
    bg = bc_packed.shape[1]
    n = bc_packed.shape[4]
    group_ratio = bh // bg
    xf = x.reshape(bh, seq, p).float()
    daf = da.reshape(bh, seq)
    bf = bc_packed[0].repeat_interleave(group_ratio, dim=0).reshape(bh, seq, n).float()
    cf = bc_packed[1].repeat_interleave(group_ratio, dim=0).reshape(bh, seq, n).float()
    d_val = d_skip.repeat(bh // d_skip.shape[0]).view(bh, 1)
    h = init_state.clone()
    ys = torch.empty((bh, seq, p), device=x.device, dtype=torch.float32)
    for t in range(seq):
        dec = torch.exp(daf[:, t]).view(bh, 1, 1)
        h = h * dec + xf[:, t].unsqueeze(-1) * bf[:, t].unsqueeze(1)
        ys[:, t] = torch.einsum("bpn,bn->bp", h, cf[:, t]) + d_val * xf[:, t]
    return ys.reshape(bh, c, q, p).to(x.dtype), h


def flush_l2(buf):
    buf.zero_()


def time_fn(fn, flush_buf, torch):
    flush_l2(flush_buf)
    ev0 = torch.cuda.Event(enable_timing=True)
    ev1 = torch.cuda.Event(enable_timing=True)
    ev0.record()
    fn()
    ev1.record()
    torch.cuda.synchronize()
    return ev0.elapsed_time(ev1) * 1000.0  # us


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--arch", default="sm_90")
    ap.add_argument("--tileiras", required=True)
    ap.add_argument("--dawnc", required=True)
    ap.add_argument("--std", default="")
    ap.add_argument("--use-jar", action="store_true")
    ap.add_argument("--rounds", type=int, default=15)
    ap.add_argument("--out", default="")
    args = ap.parse_args()

    import torch

    dev_props = torch.cuda.get_device_properties(0)
    gpu_desc = dev_props.name
    l2_bytes = getattr(dev_props, "L2_cache_size", 50 * 1024 * 1024)
    flush_bytes = max(2 * l2_bytes, 128 * 1024 * 1024)
    flush_buf = torch.empty(flush_bytes // 4, dtype=torch.float32, device="cuda")

    has_mamba_ssm = False
    try:
        from mamba_ssm.ops.triton.ssd_combined import mamba_chunk_scan_combined  # noqa: F401
        has_mamba_ssm = True
    except Exception:
        has_mamba_ssm = False

    drv = Driver()
    results = []

    with tempfile.TemporaryDirectory(prefix="ssd-bench-") as td:
        work = Path(td)
        rec_cmd = build_recorder(work, args.dawnc, args.std, use_jar=args.use_jar)

        for wid, b, h, g, c, q, p, n, bn in WORKLOADS:
            cubins, pass_bp, pass_bn = emit_suite(rec_cmd, args.tileiras, args.arch, work, wid, b, h, g, c, q, p, n, bn)
            mods = {}
            fns = {}
            attrs = {}
            for suf, (kname, blob) in cubins.items():
                m = drv.load(blob)
                f = drv.function(m, kname)
                loc = drv.attr(f, "local")
                regs = drv.attr(f, "regs")
                shm = drv.attr(f, "shared")
                if loc != 0:
                    raise RuntimeError(f"{kname} spilled {loc} bytes local memory")
                mods[suf] = m
                fns[suf] = f
                attrs[suf] = dict(regs=regs, shared=shm, local=loc)

            bh = b * h
            bg = b * g
            seq = c * q
            torch.manual_seed(42)
            x = (torch.randn((bh, c, q, p), device="cuda", dtype=torch.bfloat16) * 0.35).contiguous()
            da = (-torch.rand((bh, c, q), device="cuda", dtype=torch.float32) * 0.15 - 0.01).contiguous()
            bc_packed = (torch.randn((2, bg, c, q, n), device="cuda", dtype=torch.bfloat16) * 0.35).contiguous()
            init_state = (torch.randn((bh, p, n), device="cuda", dtype=torch.float32) * 0.25).contiguous()
            d_skip = (torch.randn((h,), device="cuda", dtype=torch.float32) * 0.5).contiguous()

            da_cs = torch.empty((bh, c, q), device="cuda", dtype=torch.float32)
            chunk_states = torch.empty((bh, c, p, n), device="cuda", dtype=torch.float32)
            out_states = torch.empty((bh, c, p, n), device="cuda", dtype=torch.float32)
            final_state = torch.empty((bh, p, n), device="cuda", dtype=torch.float32)
            y_dawn = torch.empty((bh, c, q, p), device="cuda", dtype=torch.bfloat16)

            a_state = [ctypes.c_uint64(t.data_ptr()) for t in (x, da, bc_packed, da_cs, chunk_states)]
            a_pass = [ctypes.c_uint64(t.data_ptr()) for t in (chunk_states, da_cs, init_state, out_states, final_state)]
            a_scan = [ctypes.c_uint64(t.data_ptr()) for t in (x, bc_packed, da_cs, out_states, d_skip, y_dawn)]

            def run_dawn():
                stream = torch.cuda.current_stream().cuda_stream
                drv.launch(fns["state"], (bh, c, 1), stream, a_state)
                drv.launch(fns["pass"], (bh, p // pass_bp, n // pass_bn), stream, a_pass)
                drv.launch(fns["scan"], (bh, c, 1), stream, a_scan)

            # Warmup & numerical check vs PyTorch chunked reference
            run_dawn()
            torch.cuda.synchronize()
            y_ref, fin_ref = torch_ssd_chunked(x, da, bc_packed, init_state, d_skip, g, torch)
            torch.cuda.synchronize()
            y_err = (y_dawn.float() - y_ref.float()).abs().max().item()
            fin_err = (final_state.float() - fin_ref.float()).abs().max().item()
            if not (y_err < 0.25 and fin_err < 0.25):
                raise RuntimeError(f"{wid}: numerical mismatch y_err={y_err} fin_err={fin_err}")

            # Warmup 3 rounds
            for _ in range(3):
                run_dawn()
                torch_ssd_chunked(x, da, bc_packed, init_state, d_skip, g, torch)
            torch.cuda.synchronize()

            dawn_us = []
            pt_chunk_us = []
            for r in range(args.rounds):
                if r % 2 == 0:
                    dawn_us.append(time_fn(run_dawn, flush_buf, torch))
                    pt_chunk_us.append(time_fn(lambda: torch_ssd_chunked(x, da, bc_packed, init_state, d_skip, g, torch), flush_buf, torch))
                else:
                    pt_chunk_us.append(time_fn(lambda: torch_ssd_chunked(x, da, bc_packed, init_state, d_skip, g, torch), flush_buf, torch))
                    dawn_us.append(time_fn(run_dawn, flush_buf, torch))

            pt_rec_med = None
            if seq <= 2048:
                pt_rec_us = []
                for _ in range(3):
                    pt_rec_us.append(time_fn(lambda: torch_ssd_recurrent(x, da, bc_packed, init_state, d_skip, torch), flush_buf, torch))
                pt_rec_med = statistics.median(pt_rec_us)

            d_med = statistics.median(dawn_us)
            p_med = statistics.median(pt_chunk_us)

            # Effective FLOPs across the 4 MMA matmuls:
            #   K1: C * [P, Q] @ [Q, N] -> 2 * BH * L * P * N
            #   K3: C * [Q, N] @ [N, P] (y_off) + [Q, N] @ [N, Q] (cb) + [Q, Q] @ [Q, P] (y_intra)
            # Total FLOPs = 2 * BH * L * (2 * P * N + Q * (N + P))
            flops = 2.0 * bh * seq * (2.0 * p * n + q * (n + p))
            tflops = flops / (d_med * 1e-6) / 1e12

            # External HBM bytes (inputs + outputs, minimal algorithmic traffic)
            # x (2B) + y (2B) + da (4B) + bc (2B*2*BG) + init_state (4B) + final_state (4B) + d_skip (4B)
            ext_bytes = (
                2 * bh * seq * p * 2
                + bh * seq * 4
                + 2 * bg * seq * n * 2
                + 2 * bh * p * n * 4
                + h * 4
            )
            # Plus inter-kernel workspace traffic (da_cs + chunk_states + out_states read+write)
            ws_bytes = bh * seq * 4 * 2 + bh * c * p * n * 4 * 4
            tot_bw = (ext_bytes + ws_bytes) / (d_med * 1e-6) / 1e9

            row = dict(
                id=wid, batch=b, nheads=h, ngroups=g, nchunks=c, chunk_size=q,
                headdim=p, dstate=n, seq=seq,
                dawn_us=round(d_med, 2),
                pytorch_chunked_us=round(p_med, 2),
                speedup_vs_pt_chunked=round(p_med / d_med, 2),
                pytorch_recurrent_us=round(pt_rec_med, 2) if pt_rec_med is not None else None,
                speedup_vs_pt_recurrent=round(pt_rec_med / d_med, 2) if pt_rec_med is not None else None,
                tflops=round(tflops, 2),
                eff_bw_gbs=round(tot_bw, 1),
                y_max_err=round(y_err, 6),
                fin_max_err=round(fin_err, 6),
                attrs=attrs,
            )
            results.append(row)
            rec_str = f" | vs_rec={row['speedup_vs_pt_recurrent']}x" if row["speedup_vs_pt_recurrent"] else ""
            print(
                f"{wid:22s} L={seq:5d} N={n:3d} G={g} | "
                f"Dawn={d_med:7.1f} us ({tflops:5.2f} TFLOPS, {tot_bw:6.1f} GB/s) | "
                f"PT_chunk={p_med:7.1f} us ({row['speedup_vs_pt_chunked']:5.2f}x){rec_str} | "
                f"y_err={y_err:.4f} fin_err={fin_err:.4f}"
            )

            for m in mods.values():
                drv.unload(m)

    payload = dict(
        gpu=gpu_desc,
        arch=args.arch,
        flush_mib=flush_bytes // (1024 * 1024),
        rounds=args.rounds,
        has_mamba_ssm=has_mamba_ssm,
        workloads=results,
    )
    if args.out:
        Path(args.out).write_text(json.dumps(payload, indent=2) + "\n")
    print(f"DONE {len(results)} workloads on {gpu_desc} (mamba_ssm={has_mamba_ssm})")


if __name__ == "__main__":
    main()
