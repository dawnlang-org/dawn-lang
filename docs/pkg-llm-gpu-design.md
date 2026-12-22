# `packages/llm_gpu` 纯 Dawn 零 Python GPU 大模型推理、SSE 服务与多卡 TP/FSDP2 训练包设计

> 状态：**current**（基于 `std/gpu`、`packages/tileir`、`packages/tileauto`、`packages/safetensors`、`packages/bpe`、`packages/llm`、`packages/nccl` 与 `packages/web` 构建的端到端纯 Dawn 零 Python GPU LLM 引擎，涵盖单卡 CUDA Graph 推理、OpenAI 兼容流式 SSE 服务、单卡微调、多卡张量并行与 4x H200 FSDP2/ZeRO-2 训练）

## 1. 动机与模块总览

在完成 22 个 Tile IR 核家族、两层内容寻址 `tileauto` 缓存、非阻塞 CUDA Stream / Graph 与零硬依赖 `packages/nccl` 之后，需要一个完全独立于编译器与标准库之外的上层源码包，将整条 GPU 工具链组装为可编译、可实测、零 Python 运行时依赖的单原生可执行程序。

`packages/llm_gpu`（`0.1.0`）划分为 11 个职责清晰的模块，不修改 `packages/tileir`、`std/gpu` 或编译器核心：

| 模块 | 职责与核心取舍 |
| --- | --- |
| `llm_gpu/kernels` | 全部前向 Tile IR 核（BF16 GEMV/GEMM、GQA FlashAttention / Decode、RMSNorm、RoPE、SwiGLU、LM Head、Argmax）；全部经 `tileauto` 层 1 磁盘缓存并验证 `local_size_bytes == 0` |
| `llm_gpu/engine` | 单卡 Prefill + CUDA Graph Decode 引擎；权重经 `gpu.copy_bytes_from_host` 从 `model.safetensors` 零装箱流式上传至 `DeviceBuffer[BF16]`（零转置），Decode 单步使用固定设备位置槽与整步 CUDA Graph 捕获消除发射墙 |
| `llm_gpu/serve` | 基于 `packages/web/reactor_server` 的 OpenAI 兼容 HTTP/1.1 流式服务（`/health`、`/v1/models`、`/v1/chat/completions`），按需支持 `stream=true` 逐 token SSE 与 `stream=false` 整包返回，零 `async/await` 染色、零整包缓冲、断连即释放文件描述符 |
| `llm_gpu/train_kernels`、`llm_gpu/train` | 单卡 BF16/F32 前向、反向（RMSNorm/SwiGLU/GQA/GEMM/在线 Cross-Entropy）与融合 AdamW 微调循环 |
| `llm_gpu/nccl_tp`、`llm_gpu/tp_scale` | 结合 `packages/safetensors/sharded`（多片 HuggingFace `model.safetensors.index.json` 按秩切片直读）与 `packages/nccl` 实现 `TP=1/2/4` 多卡推理，并支持 CUDA Graph 与 48 至 64 次 `ncclAllReduce` + 词表并行 `ncclAllGather` 联合捕获 |
| `llm_gpu/fsdp_train` | 多卡 FSDP2 / ZeRO-2 训练引擎：每层参数、梯度与 AdamW 持久化状态严格按 `world_size` 等分切分（4 卡精确 `4.00x` 显存缩减），并通过 `NcclEvent` 协调计算流与通信流实现参数 `AllGather` 与梯度 `ReduceScatter` 双流重叠 |
| `llm_gpu/autotune_host` | 面向真实 CUDA 设备的自动调优宿主辅助（含 256+ MiB L2 刷新核与确定性 BF16 初始化核），复用 `packages/tileauto/cuda_host` |
| `llm_gpu/cli`、`llm_gpu/main` | 零 Python 独立 CLI 入口，提供 `generate`、`parity`、`bench`、`bench-graph`、`serve`、`serve-client-test`、`train`、`autotune-live`、`nccl-bench`、`tp1-ref`、`tp2-infer`、`tp-scale-bench`、`fsdp-train` 与 `sharded-audit` 子命令 |

## 2. 关键架构取舍

1. **零装箱直传与无转置权重布局**：大模型权重（数亿至数百亿参数）若经宿主浮点列表装箱会造成严重内存与 CPU 开销。`engine` 与 `tp_scale` 直接将 Safetensors 文件切片或分片字节流经 `gpu.copy_bytes_from_host` 写入 `DeviceBuffer[BF16]`，并使 GEMM/GEMV 核直接消费行主序 `[N, K]` 权重布局，零宿主转置。
2. **固定地址间接位置槽 + 整步 CUDA Graph**：Decode 每步仅需更新设备端 `pos` 与当前 token ID，其余张量地址与网格维度完全不变，因此 `capture_graph` 捕获的 246 至 392 节点整步图可在任意多步回放中零重捕获复用，并通过 `graph_vs_async` 逐 token 核对确保零数值漂移。
3. **SPMD 一卡一进程多卡范式**：多卡 TP 与 FSDP2 均采用一卡一进程 SPMD 执行，配合 `std/gpu` 的 CUDA Primary Context 与 `packages/nccl` 通信域，完全避开多线程原子引用计数税，且无 GPU 构建主机与 JVM 后端下仍可完整执行纯逻辑、Tile IR 录制与协议单测。
4. **纯 Dawn 同步反应堆直连 GPU 推理**：`/v1/chat/completions` 直接运行在 `web/reactor_server` 之上，按请求串行消费共享的常驻 GPU 引擎与已捕获 CUDA Graph，每生成一个 token 即刻冲刷一块 SSE JSON 帧，无需引入外部代理、协程运行时或 Python 服务层。

## 3. 实卡实测出处

以下实测数据均由 `packages/llm_gpu` 编译出的单原生二进制（零 Python 依赖）在 NVIDIA B200（`sm_100`）与 NVIDIA H200 `NV18`（`sm_90`，NCCL 2.28.9）上实测获得，全部生成的 cubin 均核验 `local_size_bytes == 0`：

- **单卡推理与 CUDA Graph（Stage F1-3，`Qwen2.5-0.5B-Instruct` BF16）**：24 层整步捕获 246 节点 CUDA Graph，B200 达 `954` 至 `988 tok/s`（64/64 与异步流逐位一致），H200 达 `861 tok/s` 级；对真实模型权重与 PyTorch 参考对拍余弦相似度 `> 0.9999`。
- **OpenAI 流式 SSE 服务（Stage F1-4，`7.6 MB` 单原生可执行程序）**：B200 经 `curl -N` 实测首 token 延迟（TTFT）`21.76 ms`（纯 Dawn 客户端 `17.10 ms`）、HTTP SSE 持续解码 `961.01 tok/s`（英文）/ `960.40 tok/s`（中文）；H200 实测 `861.16 tok/s`，并发与断连测试 0 FD 泄漏。
- **单卡微调（Stage F2，`Qwen2.5-0.5B-Instruct` 10 步微调）**：纯 Dawn 前向 + 反向 + 融合 AdamW 10 步损失单调收敛，微调后 4/4 目标提示精确召回。
- **多片加载与 4x H200 `NV18` 张量并行（Stage M4-b，32 层 `Llama-3-8B` `16.06 GB` BF16）**：`TP=1 -> TP=4` Prefill（`seq=512`）加速 `3.59x`（`327.1 -> 91.1 ms`），联合捕获 64 次 `ncclAllReduce` + 词表并行 `ncclAllGather` 的 CUDA Graph Decode 加速 `1.78x`（`156.2 -> 277.7 tok/s`，`4.14 TB/s` 聚合有效带宽，65/65 逐位一致，`cos_sim = 0.999931`，280/280 cubin `LOCAL = 0`）；`sharded.dawn` 仅 `27.65 ms` 打开 `62.55 GB` / `1,188` 张量的 31B 多片权重索引。
- **4x H200 `NV18` FSDP2 / ZeRO-2 训练（Stage M4-c）**：真实 `Qwen2.5-0.5B-Instruct` 10 步微调 4 卡持久化状态精确缩至 `0.747 GB`（`4.00x` 分片），单步耗时压至 `32.22 ms`（`4.51x` 加速，`5,834.3 tok/s`，Loss 差 `<= 4.61e-4`，4/4 精确召回）；16 层 `Llama-3-8B`（`3.56B` 参数）双流重叠达 `2,755.2 tok/s`（`4.93x` 加速，`16.01 GB` 精确 `4.00x` 分片，80/80 cubin `LOCAL = 0`）。
- **独立拆分包单卡 H200 冒烟验证**：拆分后的独立 `packages/llm_gpu` 直接编译原生二进制并在单张 NVIDIA H200 上运行 `Qwen2.5-0.5B-Instruct` 真实 `bench-graph` 冒烟校验，CUDA Graph 捕获、回放与异步流逐 token 一致性全部通过。

## 4. 不做的（理由）

1. **不在本包内实现连续批处理（Continuous Batching）与 Paged KV 动态调度器**：当前单请求低延迟推理与多卡 TP/FSDP2 训练已验证整条全栈路径；高并发多租户分页调度器属于独立服务编排层，不应与基础核工厂和单步执行引擎混写。
2. **不在本阶段扩展跨机多节点 RoCEv2 / InfiniBand 编排与 1F1B 流水线调度**：单机 8x H200 `1.13 TB` HBM3e 已足以承载 7B 至 70B 级权重与训练状态；跨机 HSDP 与 1F1B 留待真实跨机 70B+ 训练需求触发时再按实测立项。
3. **不在 `packages/llm_gpu` 内硬编码任何特定机器路径或外部脚本依赖**：所有模型目录、cubin 缓存目录、`tileiras` 路径与协调目录均由 CLI 参数显式传入，确保包本身可移植且通过全仓静态策略与服务器身份门禁。
