# `packages/nccl` 零硬依赖 NCCL 2.x 集合通信与点对点通信包设计

> 状态：**current**（以独立源码包 `packages/nccl` 经 `extern c` 与运行期懒加载 `dlopen("libnccl.so.2")` 提供 NCCL 2.x 集合通信、点对点收发、子通信域切分与轻量级跨流 CUDA 事件同步，对编译器、标准库、无 GPU 主机与 JVM 后端零编译期与链接期硬依赖）

## 1. 动机与边界切分

多卡张量并行（TP）、FSDP2 / ZeRO-2 分片数据并行与流水线并行（PP）依赖 NVIDIA NCCL 2.x，但 NCCL 本身是平台与部署环境相关的可选动态库：

1. **零硬依赖原则**：编译器主体、`std/gpu` 与无 GPU 构建主机不应要求安装 `libnccl-dev` 或在链接产物中写入 `DT_NEEDED: libnccl.so.2`。`packages/nccl` 仅编译单文件 C ABI 桩 `src/nccl_stub.c`，所有 17 个 NCCL 符号均在运行期首次调用时经 `dlopen("libnccl.so.2", RTLD_NOW | RTLD_LOCAL)` 解析；产物经 `readelf -d` 核验仅依赖系统基础库（`libc` / `libm` / `libgcc`），完全不含 `libnccl.so`。
2. **复用 `std/gpu` 校验桥接**：不向调用方暴露裸指针算术。所有集合与点对点操作都接收 `std/gpu.DeviceBuffer[D]` 与 `std/gpu.GpuStream`，在跨越 FFI 边界前经 `gpu.device_ptr_raw` 与 `gpu.stream_ptr_raw` 验证当前活跃设备归属并执行精确字节容量越界检查（`nccl.bad_range`）。
3. **无原子引用计数税的 SPMD 契合**：主场景采用一卡一进程 SPMD 模型（亦支持单进程多卡 `with_group` 批提交），与 Dawn 单线程零原子 RC 运行时完全契合。

## 2. 公开接口与安全契约

| 分组 | 公开 API | 核心契约与保护机制 |
| --- | --- | --- |
| 版本与建链 | `UNIQUE_ID_BYTES`、`version`、`get_unique_id`、`NcclComm`、`with_comm`、`comm_abort` | 建链前校验 `world_size >= 1`、`0 <= rank < world_size` 与 `len(uid) == 128`；`with_comm` 通过 `bracket` 包装 `ncclCommInitRank` / `ncclCommDestroy`，并由幂等 `c_comm_release` 保证异常退出零泄漏 |
| 批分组与子通信域 | `with_group`、`with_split_comm`、`comm_world_size`、`comm_rank` | `with_group` 维护组深度计数并用 `bracket` 确保 `ncclGroupEnd` 恰执行一次；`with_split_comm` 封装 `ncclCommSplit`（用于 2D TP/FSDP/PP 网格）并在退出时自动销毁子通信域 |
| 集合通信 | `NcclDtype`、`NcclOp`、`dtype_bytes`、`all_reduce`、`all_reduce_bf16`、`all_reduce_f32`、`all_gather`、`broadcast`、`reduce_scatter` | 全部检查非负计数、`dtype` / `op` 枚举合法性及收发缓冲字节数（`all_gather` 校验 `recv >= send_count * world_size * w`，`reduce_scatter` 校验 `send >= recv_count * world_size * w`），兼容原地与异地缓冲 |
| 点对点通信 | `send`、`recv`、`send_bf16`、`recv_bf16` | 封装 `ncclSend` / `ncclRecv`，配合 `with_group` 实现无死锁双向环交换与流水线激活/梯度传递 |
| 轻量跨流事件 | `NcclEvent`、`event_create`、`event_destroy`、`with_event`、`event_record`、`stream_wait_event` | 懒加载 `libcuda.so.1` 的 `cuEventCreate(CU_EVENT_DISABLE_TIMING)` / `cuEventRecord` / `cuStreamWaitEvent`，支持计算流与通信流在 GPU 侧零宿主阻塞重叠；非法事件令牌在触碰 `dlopen` 前即返回 `nccl.invalid_event` |

### 句柄表与内存安全

- 通信域句柄表与事件句柄表均仅持有 C 侧资源指针，绝不借用 Dawn 堆对象；令牌采用 64 位单调递增非复用编号，销毁时立即从链表摘除并释放节点，确保原生 ASan + UBSan + LSan 下 0 泄漏。
- 无 `libnccl.so.2` 主机返回 `nccl.no_library`，JVM 与 WASM 后端经 `extern c ... else Err(unsupported())` 返回 `nccl.unsupported_backend`，均可在单测中确定性验证。

## 3. 实测验证依据

以下实测数据来自多卡 NVIDIA H200 `NV18`（NCCL 2.28.9）环境下的纯 Dawn 基准与端到端多卡引擎验证：

- **四卡原语微基准（4x NVIDIA H200 `NV18`）**：`AllGather` 达到 `285 GB/s` 算法带宽，`ReduceScatter` 达到 `290 GB/s`，`with_group` 内双向环 `Send` / `Recv` 达到 `246 GB/s`，`with_split_comm` 切分 `2x2` 通信网格与 `NcclEvent` 跨流同步全部零误差通过。
- **多卡推理与 FSDP2 训练验证（4x NVIDIA H200 `NV18`）**：32 层 `Llama-3-8B`（`16.06 GB` BF16）4 卡张量并行 Decode 结合 `std/gpu` CUDA Graph 联合捕获 64 次 `all_reduce_bf16` 与词表并行 `all_gather`，达到 `277.7 tok/s`（`4.14 TB/s` 聚合有效带宽）；FSDP2 / ZeRO-2 4 卡训练利用 `all_gather` + `reduce_scatter` + `NcclEvent` 双流重叠，16 层 `Llama-3-8B`（`3.56B` 参数）实测 `2,755.2 tok/s`（相对单卡 `4.93x` 加速，持久化状态精确 `4.00x` 分片）。
- **双卡独立包冒烟验证（2x NVIDIA H200 `NV18`）**：直接面向 `packages/nccl` 独立包执行 2 秩冒烟测试，覆盖 `all_reduce_bf16` / `all_reduce_f32`、`all_gather`、`reduce_scatter`、`broadcast`、`with_group` 双向 `send` / `recv`、`with_split_comm` 与 `with_event` / `event_record` / `stream_wait_event`，全部逐元素核验通过。

## 4. 不做的（理由）

1. **不在 `packages/nccl` 内置进程拉起器、MPI 绑定或 TCP Bootstrap 守护进程**：UniqueId 分发方式因部署环境而异（共享文件系统、HTTP 协调器、Slurm/Kubernetes 环境变量），由上层应用或编排脚本分发 128 字节 `Bytes` 即可保持包边界极简。
2. **不直接链接 `-lnccl` 或随仓库分发 `nccl.h`**：NCCL 2.x C ABI 枚举与符号稳定，仅声明包内最小函数指针表并懒加载 `libnccl.so.2` 即可保证全仓静态 CI 与无 GPU 开发者环境零外部依赖。
3. **不在本阶段封装 NCCL User Buffer Registration（`ncclCommRegister`）与 `ncclAlltoAll`**：现有 TP、FSDP2 与 PP 路径通过 `all_reduce` / `all_gather` / `reduce_scatter` / `send` / `recv` 已覆盖全部核心通信模式；待专家并行（EP）大规模 All-to-All 成为实测瓶颈时再按实测证据增补。
