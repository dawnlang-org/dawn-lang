# 纯 Dawn 真实前沿大模型 `gemma-4-31B-it` 四卡 `TP=4` 推理设计

> 状态：**current**（2026-12-20 落地，对应 `packages/llm_gpu/src/gemma4.dawn`、`packages/llm_gpu/src/cli.dawn`）。

## 1. 动机与选型

在 `packages/llm_gpu` 已完成 0.5B 真实权重与 8B 合成权重 `TP=1/2/4` 及 3D 并行验真的基础上，本模块进一步面向真实 60 层 31B 参数前沿开源大模型（`gemma-4-31B-it`，62.55 GB BF16 多分片 Safetensors 权重），实现 100% 纯 Dawn、零 Python 运行时的真实权重 `TP=1/2/4` 推理与 CUDA Graph 联合捕获。

对本地两款真实权重候选（`gemma-4-31B-it` Dense 31B 与 `gemma-4-26B-A4B-it` 128-Expert MoE）的对比裁决如下：

- `gemma-4-31B-it` 全部并行维度精确整除 `TP=4` 与 2 的幂 Tile 宽度：`hidden_size = 5376`（`42 * 128`）、`intermediate_size = 21504`（每卡 `5376`）、`num_attention_heads = 32`（每卡 `8`）、50 层滑窗注意力 `num_key_value_heads = 16`（每卡 `4`，`head_dim = 256`，`sliding_window = 1024`）、10 层全局注意力 `num_global_key_value_heads = 4`（每卡 `1`，`global_head_dim = 512`，`attention_k_eq_v = true`）、共享词表 `vocab_size = 262144`（每卡 `65536`）。
- 相比之下 `gemma-4-26B-A4B-it` 全局注意力仅 `num_global_key_value_heads = 2`（无法零冗余均分给 `TP=4`），且引入 128 专家 MoE 路由与双套 FFN 归一化；因此优先落地架构干净、零冗余切分的完整 60 层 31B Dense `gemma-4-31B-it` 文本解码器主干（忽略视觉塔）。

## 2. 核心架构与数值忠实度设计

### 2.1 Gemma 4 完整数学契约

- **缩放词嵌入与零冗余词表并行**：`embed_tokens` `[262144, 5376]`（2.82 GB BF16）按词表维度切分为每卡 `[65536, 5376]`（0.70 GB/GPU），同一份显存缓冲同时服务于带范围掩码的词表并行 Embedding Lookup（乘以 BF16 `sqrt(5376)` 后做一次 10 KB `ncclAllReduce`）以及共享权重 LM Head（融合 `final_logit_softcapping = 30.0`：`30.0 * tanh(x / 30.0)` 后做一次 1 MB `ncclAllGather`），彻底消除 2.11 GB/卡 的词表重复存储，使每卡权重精确为总量的 `1/4`（`15.35 GB/GPU`）。
- **四归一化与无参数 `v_norm`**：严格实现 `Gemma4RMSNorm`（`weight` 直接相乘无 `+1` 偏移，F32 归约求倒数平方根后转 BF16 再乘权重）；注意力后与 FFN 后的残差分支通过融合核 `g4_post_norm_res_scale` 在单趟中完成 `post_norm + residual_add + layer_scalar`，避免额外显存往返；注意力 V 向量执行无权重参数的 `v_norm`（`with_scale = False`）。
- **5:1 混合滑窗/全局注意力与比例 RoPE**：
  - 50 层滑窗层（`l % 6 != 5`）：`D = 256`、`window = 1024`、`theta = 10000.0`，`g4_qk_rope_v_sliding` 单核融合 Q-Norm、K-Norm、Half-Split RoPE、V-Norm 与 KV 追加，`g4_attn_*_d256` 在块循环起点即跳过窗口外块（`j_start = max(0, q_pos - 1023) / 16`）。
  - 10 层全局层（`l % 6 == 5`）：`D = 512`、`attention_k_eq_v = true`（无 `v_proj`），`g4_qk_rope_v_full` 从同一 `k_raw` 共享计算无缩放 `v_norm` 与带权 `k_norm + RoPE`；比例 RoPE（`partial_rotary_factor = 0.25`、`theta = 1000000.0`）按完整 `512` 为分母计算前 64 对频率并对后 192 对零填充（`cos = 1, sin = 0`），直接复用统一 Half-Split RoPE 核。
  - 注意力缩放因子严格为 `1.0`（与 Gemma 4 `self.scaling = 1.0` 一致）。
- **GeGLU（`gelu_pytorch_tanh`）**：Prefill 使用 `g4_geglu_prefill`，Decode 使用 2 行展开的融合 `g4_decode_gate_up_geglu`，在寄存器内完成 `0.5 * g * (1 + tanh(sqrt(2/pi) * (g + 0.044715 * g^3))) * u`。

### 2.2 20 份零溢出 Tile IR Cubin 与全图 CUDA Graph 捕获

- 整个 60 层 31B 模型（含 50 层滑窗 + 10 层全局 + 词表并行 Embedding/LM Head + 两阶段 262,144 词表 GPU Argmax）由 20 份参数化 Tile IR cubin 覆盖，全部通过 `gpu.kernel_attrs` 硬校验 `local_size_bytes == 0`。
- 4x H200 `NV18` 下，单个 `g4_decode_kernels_state` 解码步（60 层全部算子 + 121 次 `ncclAllReduce` + 1 次 `ncclAllGather`）被捕获为单张 850 节点 CUDA Graph（捕获耗时 `6.8 ms`），通过纯 Dawn `std/net` TCP Rendezvous 完成零共享文件多卡引导。
- RowParallel 权重（`o_proj`、`down_proj`）采用 64 行分批读取切片上载（`G4_ROW_BATCH = 64`），较逐行读取减少 64 倍系统调用与 PCIe 传输次数，4 卡并行加载全部 61.4 GB 仅需 `14.74 s`。

## 3. 实卡对账与 1x / 2x / 4x H200 实测数据

基于真实 62.55 GB `gemma-4-31B-it` 权重在 NVIDIA H200 `NV18` 上实测（独立 `7.8 MB` 纯 Dawn ELF，全部 20/20 cubin `LOCAL_SIZE_BYTES = 0`）：

| 配置 | 单卡权重 | 单卡总显存 | 加载耗时 | Prefill `seq=128` | Prefill `seq=512` | 64 步 Graph Decode | 聚合有效 HBM3e 带宽 | EN/ZH 对账（vs PyTorch） |
|---|---|---|---|---|---|---|---|---|
| `TP=1`（1x H200） | `61.39 GB` | `62.60 GB` | `34.72 s` | `522.25 ms`（`245.1 tok/s`） | `1,811.59 ms`（`282.6 tok/s`） | `32.70 tok/s`（`30.58 ms/tok`） | `2.01 TB/s` | EN 8/8 `cos=0.999998`, ZH 6/6 `cos=1.000000` |
| `TP=2`（2x H200 `NV18`） | `30.70 GB` | `31.33 GB` | `25.49 s` | `270.19 ms`（`473.7 tok/s`） | `932.18 ms`（`549.2 tok/s`） | `44.40 tok/s`（`22.52 ms/tok`） | `2.73 TB/s` | EN 8/8 `cos=0.999999`, ZH 6/6 `cos=1.000000` |
| `TP=4`（4x H200 `NV18`） | `15.35 GB` | `15.69 GB` | `14.74 s` | `142.36 ms`（`899.1 tok/s`, `3.67x`） | `397.18 ms`（`1,289.1 tok/s`, `4.56x`） | `63.63 tok/s`（`15.72 ms/tok`, `1.95x`） | `3.91 TB/s` | EN 8/8 `cos=0.999997`, ZH 6/6 `cos=1.000000` |

- `TP=4` 在英文与中文真实问答上与同机 PyTorch 参考实现逐层 `cos_sim >= 0.999948`、`logits[262144]` Top-5 完全一致、贪婪生成 100% 逐 token 一致（英文 `'The capital of France is Paris.<turn|>'`、中文 `'中国的首都是北京。<turn|>'`），Decode 速度较同机 PyTorch 1x H200 eager（`12.7` 至 `14.5 tok/s`）提升 `4.4x` 至 `5.0x`。

## 4. 不做的（理由）

1. **不在本阶段加载视觉塔（`vision_tower`）与音频模态**：本阶段聚焦纯文本 31B 大模型解码器的多卡 `TP=4` 推理与数值/性能对账；忽略视觉分片张量即可零冗余加载 61.4 GB 文本主干。
2. **不在 `packages/bpe` 仓促扩展 SentencePiece `▁` 规范化器**：`packages/bpe` 保持现有字节级 BPE 契约零改动；`gemma4-tp` 通过精确 token ID 列表接入真实推理，避免在本分支跨包修改 `packages/bpe` 公开面。
3. **不在本分支引入多请求 Continuous Batching 或 PagedAttention**：单序列低延迟 Decode（`M=1`）已完整验证 60 层 31B CUDA Graph + 122 次 NCCL 联合捕获与实卡对账；批处理服务留待后续服务化阶段。
