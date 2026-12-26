# `packages/cudax` 零硬依赖扩展 CUDA 驱动、PDL 与 PTX Cubin 逃生舱包设计

> 状态：**current**（以独立源码包 `packages/cudax` 经 `extern c` 与运行期懒加载 `dlopen("libcuda.so.1")` 提供 `cuLaunchKernelEx`、硬件 Programmatic Dependent Launch (PDL)、线程块集群属性、128 字节 `CUtensorMap` TMA 描述符与内容寻址 `ptxas` 装配管线，对编译器、标准库、`tile-gpu-diff` 三卡台账、无 GPU 主机与 JVM/WASM 后端零硬依赖）

## 1. 动机与架构分层

`std/gpu` 面向 Tile IR 核保持最小化发射表面 (`cuLaunchKernel`、`block = (1, 1, 1)`、8 字节指针或标量参数), 并与 `runtime/c/dawn_rt_gpu_cuda.c` 共同纳入 `scripts/tile-gpu-diff/inputs.py` 的三卡共享基线哈希 (`TILE_PATHS`)。

在 Hopper (`sm_90a`) 与 Blackwell (`sm_100a`) 双旗舰大模型推理 (`Qwen4-35B-A3B`、`DeepSeek-V4.1`) 场景下, 有两类高杠杆能力需要扩展驱动原语支持:

1. **为现役 Tile IR 核激活硬件 PDL**: `packages/tileir/src/dev.dawn` 已完整实现 `gdc_launch_dependents()` (`0x77`) 与 `gdc_wait()` (`0x78`), 但驱动侧必须通过 `cuLaunchKernelEx` 为后继核设置 `CU_LAUNCH_ATTRIBUTE_PROGRAMMATIC_STREAM_SERIALIZATION = 1` (属性 ID `6`), 硬件调度器才会真正重叠前驱尾波与后继序言/权重预取。
2. **极少数结构天花板核的 PTX/CUDA Cubin 逃生舱**: 80%+ 算子继续保留在纯 Dawn Tile IR, 仅针对 Blackwell 硬件 `cvt.rn.bf16x2.e2m1x2` / `tcgen05.mma.kind::mxf8f6f4` (W4A8)、Hopper `prmt.b32` / `wgmma`、Warp 级 Top-K 与 FA3/FA4 等微架构极限核, 通过独立 PTX/CUDA `.cubin` 接入, 需要任意 `block = (bx, by, bz)`、超过 48 KiB 的动态共享内存 (`cuFuncSetAttribute`)、集群属性 (`CU_LAUNCH_ATTRIBUTE_CLUSTER_DIMENSION`, ID `4`) 以及 128 字节对齐按值传递的 `CUtensorMap` TMA 描述符 (`cuTensorMapEncodeTiled`)。

遵循与 `packages/nccl` 一致的架构边界: **不新增语言级 `extern ptx` 语法, 也不在第一阶段修改 `std/gpu.dawn` 或 `runtime/c/dawn_rt_gpu_cuda.c`**。`packages/cudax` 经 `std/gpu.device_ptr_raw` 与 `std/gpu.stream_ptr_raw` 共享同一个 CUDA Primary Context 与 `CUstream`, 因此 Tile IR 核 (含 PDL) 与 PTX/CUDA 核可以直接无缝捕获进同一张 `std/gpu.capture_graph` `CUgraph`, 同时保持三卡台账摘要逐字节零漂移。

## 2. 模块划分与双表面类型隔离

`cuTile` (Tile IR) 与 `CUDA/PTX` (SIMT) 的执行模型存在本质差异: Tile IR 是瓦片级抽象, 线程块大小、共享内存与 TMA 描述符完全由 `tileiras` 管理; 而手写 PTX/CUDA 核是线程/Warp 级抽象, 需要显式指定 `block`、动态共享内存 (`> 48 KiB`)、集群维度与 128 字节 `CUtensorMap`。因此 `packages/cudax` **只共享底层执行基座 (`std/gpu` 的 `DeviceBuffer[D]`、`GpuStream`、`GpuGraph`、`GpuEvent` 与私有 C 桩 `cudax_launch_ex`), 在公开类型层彻底拆分为互不兼容的两套名义类型**, 在编译期杜绝跨范式误用 (如将 `TileKernel` 交给 `launch_cuda`、给 Tile IR 核传 `block`/`smem_bytes`/`TensorMap`, 或对 `TileKernel` 调用 `set_max_dynamic_smem`):

| 表面 / 模块 | 公开类型与 API | 核心职责与编译期安全不变量 |
| --- | --- | --- |
| 共享只读查询 (`cudax/cudax`) | `available`、`driver_version`、`KernelAttrs` | 懒加载 `libcuda.so.1`, 返回驱动可用性、版本与核资源报告; 零 `-lcuda` 链接依赖 |
| Tile IR (`cuTile`) 表面 (`cudax/cudax`) | `TileModule`、`TileKernel`、`load_tile_cubin`、`with_tile_cubin`、`unload_tile_module`、`get_tile_kernel`、`tile_kernel_attrs`、`TileLaunch` (`{ grid, pdl }`)、`tile_launch`、`validate_tile_launch`、`TileArg` (`tile_buf`..`tile_f64`)、`encode_tile_args`、`launch_tile`、`launch_tile_default` | 仅暴露瓦片网格 `grid` 与硬件 `pdl`, 内部固定 `block = (1, 1, 1)` 与 `smem = 0`; 不含 `block`/`smem_bytes`/`cluster`/`TensorMap`; `get_tile_kernel` 默认强校验 `local_size_bytes == 0` |
| CUDA/PTX (SIMT) 表面 (`cudax/cudax`) | `CudaModule`、`CudaKernel`、`load_cuda_cubin`、`with_cuda_cubin`、`unload_cuda_module`、`get_cuda_kernel`、`cuda_kernel_attrs`、`set_max_dynamic_smem`、`CudaLaunch` (`{ grid, block, smem_bytes, cluster, pdl }`)、`cuda_launch`、`validate_cuda_launch`、`CudaArg` (`arg_buf`..`arg_tma`)、`encode_cuda_args`、`launch_cuda`、`launch_cuda_default`、`TensorMap`、`TENSOR_MAP_BYTES`、`TmaDtype`..`TmaOobFill`、`encode_tma_tiled_2d`、`tensor_map_bytes` | 完整控制 `block`、`smem_bytes` (`> 48 KiB` 自动调用 `cuFuncSetAttribute(MAX_DYNAMIC_SHARED_SIZE_BYTES)`)、2 的幂次 `cluster`、`pdl` 与 128 字节 `CUtensorMap`; C 桩以 `_Static_assert` 严格锁定 `CUlaunchAttribute (72 B)`、`CUlaunchConfig (56 B)` 与 `CUtensorMap (128 B, align 128)` 布局; `get_cuda_kernel` 默认强校验 `local_size_bytes == 0` |
| PTX 装配 (`cudax/ptx`) | `accel_arch`、`parse_ptxas_version`、`ptx_cache_key`、`PtxCompileResult`、`compile_ptx` | 将 `sm_90`/`sm_100` 自动规范为 `sm_90a`/`sm_100a`, 按 `(ptx_src, ptxas_version, target_arch, extra_flags)` 落盘内容寻址 `.cubin` 缓存, 通过 `with_cuda_cubin` + `get_cuda_kernel` 强制核验 `local_size_bytes == 0` |

两套表面共用同一个 `std/gpu.GpuStream`, 因此 `launch_tile` 与 `launch_cuda` 可以在单次 `std/gpu.capture_graph(stream, ...)` 中任意混排并以 `pdl = true` 串接跨源依赖边。

## 3. 无 GPU 环境与跨后端行为

- **静态 CI 与无 CUDA 主机**: `src/cudax_stub.c` 仅依赖系统 `dlfcn.h` (glibc 2.34+ 内置于 `libc`, 零 `-lcuda` 链接项); 无 `libcuda.so.1` 时 `available()` 返回 `Ok(false)`, 其余驱动调用确定性返回 `cudax.no_driver` 或 `cudax.driver_too_old`。
- **JVM 与 WASM 后端**: 所有 `extern c` 私有函数携带 `else Err(unsupported())` (或 `available` 的 `else Ok(false)`), `#ifdef __wasi__` 返回 `cudax.unsupported_backend`, 离线参数校验、编码布局、枚举对齐与缓存键单测在 Native 与 JVM 两端全绿。

## 4. 双卡实测验收记录

实测环境 (2026-12-26): 1x NVIDIA H200 SXM (`sm_90a`, 132 SM, HBM3e 理论峰值 `4,800.0 GB/s`, 同卡 `copy_` 实测屋顶 `4,171.0 GB/s`) 与 1x NVIDIA B200 SXM (`sm_100a`, 148 SM, HBM3e 理论峰值 `8,000.0 GB/s`, 同卡 `copy_` 实测屋顶 `6,055.0 GB/s`), 装配工具链 `tileiras 13.5.37` + `ptxas 13.3.33`。全部核 `LOCAL == 0` 字节溢出, 全部数值对拍 `max_abs == 0.0` (严格逐比特一致), 计时采用 A/B/B/A 交替配对 (每轮 15 次预热 + 60 次 `std/gpu.time_gpu_ms_on` 采样)。

### 4.1 硬件 PDL (`CU_LAUNCH_ATTRIBUTE_PROGRAMMATIC_STREAM_SERIALIZATION = 6`) 在 `std/gpu.capture_graph` 中的实测收益

| 实测场景 | 平台 | `plain` (基线) | `gdc_pdl_off` (对照) | `gdc_pdl_on` (PDL 激活) | 节省耗时 (每边) | 加速比 | 数值误差 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 40 层微核链 (240 图节点) | H200 (`sm_90`) | `257.46 us` | `259.30 us` | **`198.56 us`** | `-58.90 us` (`0.246 us/边`) | **`1.297x`** | `0.0` |
| 40 层微核链 (240 图节点) | B200 (`sm_100`) | `268.37 us` | `270.49 us` | **`219.07 us`** | `-49.30 us` (`0.206 us/边`) | **`1.225x`** | `0.0` |
| 40 层 Decode 链 (160 节点, 640 MiB 权重预取) | H200 (`sm_90`) | `762.81 us` | `764.23 us` | **`732.64 us`** | `-30.16 us` (`0.190 us/边`) | **`1.041x`** | `0.0` |
| 40 层 Decode 链 (160 节点, 640 MiB 权重预取) | B200 (`sm_100`) | `588.83 us` | `584.02 us` | **`539.69 us`** | `-49.14 us` (`0.309 us/边`) | **`1.091x`** | `0.0` |

> 关键发现 (Tile IR + PDL 参数角色定序规则): `packages/tileir/src/prog.dawn` 对声明为 `In(...)` 的只读缓冲采用 `unordered_read` (`token = 0`), 因此 `tileiras 13.5.37` 会将其 `LDG` 调度至 `ACQBULK` (`gdc_wait`) 之前。该特性适合只读权重 (`W`/`gamma`) 在 `gdc_wait()` 前重叠预取; 但任何由前驱核写入、后继核必须等待的激活输入缓冲, 在消费侧 Tile IR 核中必须声明为 `Shared(...)`, 使 `load_view_tko` 串接在 `gdc_wait()` 返回的令牌之后, 严格保证 `ACQBULK` 先于激活读取执行。本轮 H200 实卡验证在跨源混合图中直接捕获该竞态 (`In(BF16, Whole)` 读到前驱未写回零值致误差 `12.0`, 改为 `Shared(BF16)` 后双卡全链路回落至 `0.0`)。

### 4.2 混合 PTX + Tile IR 同图捕获与 136 MiB MXFP4 解包归约 Roofline

- **同图跨源 PDL 验证**: 在单次 `std/gpu.capture_graph` 中串接节点 1 (手写 PTX `ptx_mxfp4_unpack_bf16`, 含 `PREEXIT` / `griddepcontrol.launch_dependents`) 与节点 2 (Tile IR `tileir_post_bf16`, 含 `ACQBULK` / `gdc_wait()` + `Shared(BF16)`), `graph_node_count == 2`, 双卡上 `ptx_max_abs == 0.0` 且 `tileir_downstream_max_abs == 0.0`, 磁盘缓存命中 (`hit1 = false`, `hit2 = true`) 验收通过。
- **136 MiB (`142.606 MB`, 268.4M E2M1 权重 + 8 MiB E8M0 尺度) MXFP4 解包归约 Roofline**:

| 平台 (HBM3e 峰值 / `copy_` 屋顶) | Tile IR `LOP3.LUT` 软解包 | 手写 PTX 硬件解包 | 物理带宽利用率 (vs HBM3e / `copy_`) | 等效 BF16 带宽 | 加速比 | SASS 验证 |
| --- | --- | --- | --- | --- | --- | --- |
| B200 `sm_100a` (`8,000 / 6,055 GB/s`) | `141.36 us` (`1,008.80 GB/s`) | **`28.87 us` (`4,940.36 GB/s`)** | **`61.8%` / `81.6%`** | `18,598.96 GB/s` | **`4.897x`** | `F2FP.BF16.E2M1.UNPACK_B` + `HADD2.BF16_V2`, `LOCAL=0` |
| H200 `sm_90a` (`4,800 / 4,171 GB/s`) | `174.53 us` (`817.08 GB/s`) | **`62.94 us` (`2,265.64 GB/s`)** | **`47.2%` / `54.3%`** | `8,529.44 GB/s` | **`2.773x`** | `PRMT` 字节查表 + `HADD2.BF16_V2`, `LOCAL=0` |

## 5. 不做的（理由）

1. **不新增 Dawn 语言级 `extern ptx` 或内联 PTX 语法**: GPU 核通过驱动动态装载 `.cubin`, 不参与宿主机链接器; 保持在独立包层与 `packages/tileir`、`packages/nccl` 完全同构, 避免编译器反向耦合库类型。
2. **不直接链接 `-lcuda` 或打包 `cuda.h`**: CUDA 12/13 驱动 ABI 结构体与属性枚举稳定, 独立声明并通过 `_Static_assert` 核验可保证全仓无 GPU 环境零外部 SDK 依赖。
3. **不在本包内置 PTX/SASS 编译器或重写 A 类 Tile IR 算子**: 80%+ 算子继续由 `packages/tileir` 跨代维护, `packages/cudax` 只承接 PDL 扩展发射与极少数经 Roofline 实证的微架构天花板核。
