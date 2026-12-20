# `std/gpu` 非阻塞 CUDA Stream、CUDA Graph 捕获与多卡 Primary Context 原语设计

> 状态：**current**（向 `std/gpu` 与原生 C 运行时 `runtime/c/dawn_rt.{h,c}` 引入非阻塞 CUDA Stream、CUDA Graph 捕获与回放、CUDA Primary Context 多卡切换及只读原生句柄桥接原语，零破坏既有 `effect Gpu` 七操作与 `gpu.launch` 签名）

## 1. 动机与问题界定

在单步解码（如 24 层至 32 层 Transformer Decode）与多卡张量并行（TP）场景中，早期仅支持默认同步流与单卡 `cuCtxCreate` 的 `std/gpu` 运行时存在两处结构性天花板：

1. **默认流逐核发射墙**：每步 Decode 需发射 150 至 250 次小核，单次宿主提交延迟在 B200 / H200 级别硬件上占单步总耗时超过 35%，需要非阻塞 `CUstream` 与 `cuStreamBeginCapture` / `cuGraphInstantiate` / `cuGraphLaunch` 将整步多核图收敛为单次发射。
2. **多卡与外部库上下文割裂**：私有 `cuCtxCreate` 与外部 CUDA 库（如 NCCL 2.x）默认绑定的 CUDA Primary Context 不共享上下文，且缺少多卡序号枚举、设备切换与只读原始设备指针/流指针桥接，导致无法在外部零硬依赖包中组合多卡集合通信与 CUDA Graph 联合捕获。

## 2. 公开原语面与生命周期契约

全部新增能力均落在 `std/gpu` 的 `!io` 宿主边界与 `runtime/c/dawn_rt.c` 的 `DAWN_RT_GPU_BEGIN..END` 区域，既有 `effect Gpu`（`alloc`/`copy_from_host`/`copy_to_host`/`launch`/`module_global`/`free`/`sync`）签名保持 100% 兼容：

| 分组 | `std/gpu` 公开 API | 运行时 C 原语与核心语义 |
| --- | --- | --- |
| 非阻塞流 | `GpuStream`、`stream_create`、`stream_sync`、`stream_destroy`、`with_stream`、`with_active_stream` | `cuStreamCreate(CU_STREAM_NON_BLOCKING)`、`cuStreamSynchronize`、`cuStreamDestroy_v2`；`with_active_stream` 将当前线程活跃发射流切换为指定流并在作用域退出时无条件恢复原流 |
| CUDA Graph | `GpuGraph`、`graph_capture_begin`、`graph_capture_end`、`capture_graph`、`graph_launch`、`graph_destroy`、`graph_node_count`、`with_graph` | `cuStreamBeginCapture_v2(RELAXED)`、`cuStreamEndCapture`、`cuGraphGetNodes`、`cuGraphInstantiate`、`cuGraphLaunch`、`cuGraphExecDestroy`；`capture_graph` 经 `bracket` 保证异常退出时通过 `gpu_graph_capture_abort_host` 中止捕获，杜绝流滞留捕获态 |
| 流上事件计时 | `event_record_on`、`time_gpu_ms_on` | 在指定非阻塞流上记录一对 `CUevent` 并以 `bracket` 防止事件句柄泄漏 |
| 多卡 Primary Context | `device_count`、`device_info_at`、`set_device`、`with_gpu_device` | 切换至 `cuDevicePrimaryCtxRetain` / `cuDevicePrimaryCtxRelease` 管理每卡主上下文，支持多卡序号查询与无泄漏切换 |
| 只读原生句柄桥接 | `device_ptr_raw`、`stream_ptr_raw` | 校验活跃设备归属后返回只读 `(CUdeviceptr, byte_len)` 与 `CUstream` 整数地址，供外部零硬依赖 FFI 包（如 NCCL）在核验容量后调用，不暴露可伪造的内部句柄表 |

### 失败闭环与内存安全

- 所有句柄均通过单调递增 64 位非复用意图令牌（token）表管理，重复销毁、越界序号或非法句柄均返回确定性的 `ForeignError`（`gpu.bad_device`、`gpu.no_such_stream`、`gpu.no_such_graph`、`gpu.no_driver`、`gpu.unsupported_backend`）。
- 无 CUDA 驱动的 CPU 主机及 JVM 后端下全部原语优雅返回 `Err(ForeignError)`，不触发空指针解引用、崩溃或 ASan/UBSan/LSan 泄漏。
- 编译器 `selfhost/src/check/types.dawn` 将新增 17 条内部原语签名拆入独立 `gpu_stream_sigs()` 辅助函数（与 `domain_sigs()` 对齐），守住 JVM 字节码 `method-size-gate`（8,000 B）上限；`selfhost/src/ir/interp.dawn` 将全部新增 `gpu_*_host` 登记进 `comptime_rejects()`。

## 3. 既有实卡验证依据

以下实测数据来自基于本组原语构建的纯 Dawn GPU 推理与多卡引擎（NVIDIA H200 `sm_90` 与 NVIDIA B200 `sm_100`）：

- **单卡 CUDA Graph 消除发射墙**：`Qwen2.5-0.5B-Instruct` 64 步 Decode 经 `capture_graph` 捕获 246 节点整步图，B200 吞吐提升至 `954` 至 `988 tok/s`（64/64 与异步流逐位一致），H200 提升至 `861 tok/s` 级。
- **CUDA Primary Context + 多卡联合捕获**：在 2x 与 4x NVIDIA H200 `NV18` 上，经 `with_gpu_device` + `device_ptr_raw` + `stream_ptr_raw` 驱动多卡集合通信并与 `capture_graph` 联合捕获 294 至 392 节点（含 48 至 64 次 `AllReduce` 与 `AllGather`），`Llama-3-8B` 32 层（`15.01 GB` 活跃权重）Decode 从 `155.4 tok/s` 扩展至 `275.8 tok/s`（批处理 `277.7 tok/s`），所有秩 `graph_vs_async` 达成 65/65 逐位一致。

## 4. 不做的（理由）

1. **不在 `std/gpu` 内直接绑定 NCCL 或集合通信原语**：集合通信依赖可选的 `libnccl.so.2`，应以独立可选包（`packages/nccl`）经 `device_ptr_raw` / `stream_ptr_raw` 零硬依赖接入，避免把多卡通信 ABI 耦入标准库与编译器核心运行时。
2. **不把 `GpuStream` / `GpuGraph` 塞进 `effect Gpu` 代数效果签名**：保持既有 `effect Gpu` 七操作与 `with_gpu_fake` 模拟器零破坏，所有流、图与设备上下文管理保留为显式 `!io` 宿主边界并由 `with_active_stream` 透明路由 `gpu.launch`。
3. **不在本阶段暴露 `cuGraphExecKernelNodeSetParams` 动态改参原语**：当前通过固定设备地址间接参数（例如设备端位置槽与固定步进缓冲）即可完成全步无重捕获回放，避免为图节点指针生命周期引入额外不安全抽象。
