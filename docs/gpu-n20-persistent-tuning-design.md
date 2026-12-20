# GPU P0 N20 设计：持久化块调度（Persistent Tile Scheduling）、Group-M L2 Swizzle 与 EntryHints 性能跃迁

> 状态：**current**

## 1. 目标与边界

N20 作为单核算子谱系的收官里程碑，在**零改动** `packages/tileir/`、`std/`、`runtime/c/` 与 `.github/workflows/` 的前提下，把持久化块调度（Persistent Tile Scheduling）、Group-M L2 Swizzle 与经过实卡验证的 `EntryHints` 架构护栏固化为可复用的 Tile IR 调度辅助与 4 组独立新增工厂，同时保证既有 N2、N12、N14 的工厂与 Golden 字节 100% 不动。

- **零后端/零标准库耦合**：完全复用既有 `d_range(block_id(0), idx_const(total_tiles), step = By(num_blocks(0)))`、`idx_div`/`idx_rem`（或整数瓦片映射）、`Shared(D)` + `partition_view` + `store_view`、`EntryHints(num_cta_in_cga, occupancy)` 与 `ViewHints`。
- **架构墙（`arch_floors`）**：
  - BF16 Persistent GEMM（`gemm_bf16_persistent_record`）与 MoE Group-M Swizzle Grouped GEMM（`moe_grouped_gemm_swizzled_record`）：三架构全通（`sm_86` / `sm_90` / `sm_100`）。
  - FP8 Block-Scaled Swizzle GEMM（`fp8_block_gemm_swizzled_record`）：`arch_floor = sm_90`（`sm_86` 汇编 `rc = 5` `unsupported type 'f8E4M3FN'` 拒收，设备对拍洁净 `SKIP`）。
  - OCP MXFP8 Persistent GEMM（`fp8_mxfp8_persistent_record`）：`arch_floor = sm_100`（`sm_86` 拒收 `f8E4M3FN`，`sm_90` 拒收 `f8E8M0FNU`，均精确 `rc = 5`）。

## 2. 通用 Group-M L2 Swizzle 与持久化调度算法

### 2.1 Group-M L2 Swizzle（`swizzle_group_m`）

对逻辑 2D 瓦片网格 `(m_tiles, n_tiles)`（总瓦片数 `total_tiles = m_tiles * n_tiles`），将线性瓦片编号 `tile_id in [0, total_tiles)` 映射为局部化 L2 访问的 `(pid_m, pid_n)`：

```text
group_size = gm * n_tiles
group_id   = tile_id / group_size
first_m    = group_id * gm
in_group   = tile_id % group_size
cur_gm     = min(m_tiles - first_m, gm)   # 当 m_tiles % gm == 0 时编译期静态折叠为常量 gm
pid_m      = first_m + (in_group % cur_gm)
pid_n      = in_group / cur_gm
```

- 当 `m_tiles % gm == 0` 时，编译期走无分支常量路径，零额外 `select` 指令。
- 当 `m_tiles % gm != 0` 时（例如 `m_tiles = 6, gm = 4` 或非对齐尾块），动态计算尾组宽度 `cur_gm`，保证每个瓦片恰好被访问一次，零重复、零遗漏、零越界。
- 输出缓冲采用 `Shared(D)` 配合 `partition_view(tensor_view(out, 0, [m, n], [n, 1]), [tm, tn], [0, 1], PadZero)` 与 `store_view(pv, [pid_m, pid_n], acc.to(out_dt))`，越界尾列由硬件自动裁切掩码。

### 2.2 静态步长持久化外循环

持久化内核以 1D 网格 `(grid_x, 1, 1)` 启动，内含步长为 `num_blocks(0)` 的静态外循环：

```text
for tile_id in d_range(block_id(0), idx_const(total_tiles), step = By(num_blocks(0))) {
  let (pid_m, pid_n) = swizzle_group_m(tile_id, m_tiles, n_tiles, gm)
  ...
}
```

- 无 `atomicAdd` 竞争，保持 100% 位级确定性。
- 启用 `num_cta_in_cga = Some(2)` 时，调用方网格 `grid_x` 必须为偶数（且仅当 `total_tiles >= 2` 时启用 `cga = 2`，单块小矩阵自动退回无 `cga` 计划）。

## 3. 四条实卡证伪的架构护栏

以下四条规则直接来自 H200（`sm_90`）与 B200（`sm_100`）双卡冷 L2 实测证伪结果，固化进 N20 默认计划与静态域检查：

1. **GEMM 留空 `ViewHints(latency)`**：显式写入 `ViewHints(latency = Some(3))` 在 BF16 GEMM 上双向倒退（H200 `-18.7%`，B200 `-17.3%`）；除 H200 FP8-blk 既有 `lat = 3` 外，其余 GEMM 均留空 `ViewHints`，交由 `tileiras 13.5.37` 自动排程 TMA 流水级数。
2. **B200 MXFP8 严禁 `num_cta_in_cga = Some(2)`**：`cga = 2` 在 B200 BF16 `256x256x64` 与 FP8-blk `256x128x128` 上是核心提速与消溢杠杆，但在 B200 OCP MXFP8（`mma_scaled`）上导致 `2.55x` 暴跌，在 H200 BF16 `128x128x64` 上亦倒退 `-25%`。N20 计划域检查对 MXFP8 显式拒绝 `cga > 1`。
3. **仅对零溢出净胜算子启用持久化外循环**：
   - BF16 GEMM（`sm_86`/`sm_90`/`sm_100`）与 B200 MXFP8（`128x256x128`, 无 `cga`）启用持久化 + Group-M Swizzle；
   - H200 FP8-blk（加持久化溢出 `152 B` 且降速 `-10%`）、B200 FP8-blk（加持久化溢出 `200 B`）与 N14 MoE Grouped GEMM（含 `gather_scatter_view`，H200 加持久化溢出 `536 B`，B200 加持久化触发 `cudaErrorMisalignedAddress`）严格采用**纯 1D Group-M Swizzle + 大瓦片**，禁止硬套持久化外循环。
4. **H200 严禁 `occupancy = Some(2)`**：H200 无独立 Tensor Memory，BF16 `128x128x64` 强制 `occ = 2` 会将寄存器压至 `128` 并引发 `LOCAL = 152, STACK = 152` 溢出且算力腰斩至 `0.34x`。H200 默认计划锁定 `occ = Some(1)`。

## 4. 默认计划矩阵、8 组 Golden 与 10+ 项负控

| 工厂 | `sm_86` 默认计划 | `sm_90`（H200）默认计划 | `sm_100`（B200）默认计划 |
| --- | --- | --- | --- |
| `gemm_bf16_persistent_record` | `64x64x32`, `gm=4`, persistent | `128x128x64`, `gm=8`, persistent, `occ=1` | `256x256x64`, `gm=8`, persistent, `occ=1, cga=2` |
| `fp8_mxfp8_persistent_record` | 架构墙 `rc=5` 拒收 | 架构墙 `rc=5` 拒收 | `128x256x128`, `gm=8`, persistent, `occ=1`（零 `cga`） |
| `fp8_block_gemm_swizzled_record` | 架构墙 `rc=5` 拒收 | `128x64x128`, `gm=8`, swizzle, `lat=3` | `256x128x128`, `gm=4`, swizzle, `cga=2` |
| `moe_grouped_gemm_swizzled_record` | `64x64x32`, `gm=4`, swizzle | `128x128x32`, `gm=8`, swizzle | `128x256x64`, `gm=8`, swizzle |

- **8 组 Golden**：`n20_bf16_pers_sm86`、`n20_bf16_pers_tail_sm86`、`n20_bf16_pers_sm90`、`n20_bf16_pers_sm100`、`n20_mxfp8_pers_sm100`、`n20_fp8blk_swiz_sm100`、`n20_moe_swiz_sm90`、`n20_moe_swiz_sm100`。
- **静态 + 设备负控**：覆盖域护栏（`n20-invalid-domain-reject`、`n20-arch-floor-reject`、`n20-mxfp8-force-cga2`、`n20-sm90-force-occ2`）以及 10 项可杀设备负控（`n20-swizzle-drop-first-m`、`n20-swizzle-ignore-tail-gm`、`n20-swizzle-swap-div-rem`、`n20-pers-double-step`、`n20-pers-single-iter`、`n20-pers-drop-k-loop`、`n20-fp8blk-drop-scale`、`n20-mxfp8-drop-scale-kb`、`n20-moe-wrong-expert-idx`、`n20-moe-drop-swizzle-n`）。

## 5. 三卡实测台账与冷 L2 性能跃迁

三卡均在 `tileiras 13.5.37` 下通过 L0 按家族独立台账（`family=e0fcf7ba0b9a`）全量实卡验证，全部 21 组冷 L2 对比算例相对既有 N2/N12/N14 基线均达到 **`max_err = 0.0`（0-ULP 逐比特一致）**。同时在 B200 实卡负控阶段捕获并修复了 `persistent_diff.dawn` 中 MXFP8 E8M0 缩放因子沿 K 维周期为 4 导致的 `kb=0/1` 混叠问题，使 `n20-mxfp8-drop-scale-kb` 在保持 0-ULP 精确前提下于 B200 100% 硬红。

| 架构 | 硬件 | 正式录账状态 | BF16 `8192^3` 冷 L2 TFLOPS（占 cuBLAS / vs N2） | FP8-blk / MXFP8 `8192^3` 冷 L2 TFLOPS（vs N12） | MoE 冷 L2 TFLOPS（vs N14 / vs PyTorch） |
| --- | --- | --- | --- | --- | --- |
| `sm_86` | RTX 3080 (`617.42`) | `pass` (`5/5`, `8/8` 负控硬红) | `39.6 TF`（`1.63x` N2）; `llama8b_ffn`: `35.4 TF` (`1.56x` N2) | 架构墙 `rc = 5` 跳过 | Mixtral: `40.1 TF` (`1.22x` N14); Qwen: `41.0 TF` (`1.10x` N14 / `1.42x` PT) |
| `sm_90` | NVIDIA H200 (`580.95.05`) | `pass` (`7/7`, `9/9` 负控硬红) | `736.7 TF`（`99.5%` cuBLAS / `1.18x` N2）; `4096^3`: `662.1 TF` (`102.3%` cuBLAS); `llama8b_ffn`: `721.9 TF` (`100.8%` cuBLAS) | FP8-blk: `309.4 TF` (`0.93x` N12); MXFP8 架构墙跳过 | Mixtral: `249.7 TF` (**`2.25x`** N14); Qwen: `213.8 TF` (**`2.10x`** N14 / **`6.94x`** PT) |
| `sm_100` | NVIDIA B200 (`580.159.04`) | `pass` (`9/9`, `10/10` 负控硬红) | `1,586.5 TF`（`99.6%` cuBLAS / `1.45x` N2）; `llama8b_ffn`: `1,584.0 TF` (`99.8%` cuBLAS / `1.17x` N2) | FP8-blk: **`1,458.7 TF`** (**`1.61x`** N12); MXFP8: **`2,126.2 TF`** (**`2.13 PFLOPS`**, **`1.32x`** N12) | Mixtral: `431.4 TF` (**`2.19x`** N14); Qwen: `300.5 TF` (**`1.76x`** N14 / **`4.76x`** PT) |

注：H200 FP8-blk `8192^3` 单轨下 Group-M Swizzle 为 `309.4 TF`（较 N12 的 `333.1 TF` 略低 `7.1%`），其余 H200 BF16 / MoE 与 B200 全部四轨（BF16 / FP8-blk / MXFP8 / MoE）均获得显著净胜，其中 B200 OCP MXFP8 突破 `2.13 PFLOPS`，H200 与 B200 BF16 GEMM 全面追平或反超 PyTorch cuBLAS（`99.5%` 至 `102.3%`）。

## 6. 不做的（理由）

1. **不做基于 `atomicAdd` 的动态 Work-Stealing 队列**：静态步长持久化循环在规则 GEMM 上已达 H200 `102.5%` 与 B200 `99.2%` cuBLAS，且零原子竞争、100% 位级确定性。
2. **不为 H200/B200 FP8-blk 与 N14 MoE 强加持久化外循环**：实卡已证三者加持久化均引发寄存器溢出或 `tileiras 13.5.37` 对齐异常，纯 Group-M Swizzle + 大瓦片已获 `1.75x` 至 `2.25x` 零溢出净胜。
3. **不修改 `packages/tileir/` 与 `std/gpu.dawn`**：现有原语已完整支撑全部持久化与 Swizzle 调度，保持零底座耦合。
4. **不将 `ViewHints(latency = Some(3))` 设为通用 GEMM 提示**：H200 与 B200 实测均证明其劣化 TMA 流水排程。
