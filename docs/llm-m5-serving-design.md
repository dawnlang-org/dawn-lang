# `packages/llm` Phase M5 服务底座：块对齐 Radix 前缀缓存与统一 Token 预算连续批处理调度器设计

> 状态：**current**。本文承接 [`packages/llm` 纯 Dawn 大语言模型前端与参考推理编排设计](llm-engine-design.md) 与 [GPU N11 PagedAttention](gpu-n11-paged-attn-design.md) / [GPU N17 融合 QK-Norm + RoPE + 分页 KV 追加](gpu-n17-qknorm-rope-kv-design.md)，定义面向高并发大模型推理服务的纯 Dawn、零 GPU 依赖、持久化核心调度底座：`llm/radix`（块对齐 Radix 前缀缓存树）与 `llm/scheduler`（vLLM v1 风格统一 `max_num_batched_tokens` 连续批处理与 Chunked Prefill 调度器），以及 `llm/kvcache` 的引用计数协作原语。

## 1. 背景与模块定位

`packages/llm` 现有的 `llm/kvcache` 已交付纯函数持久化物理块池 `KvPool`（支持固定页宽 `page_size`、按序列 `block_table`、`fork_prefix` 零拷贝前缀共享、`CowCopy` 与对齐 N11/N17 的平展槽位计算 `block_table[pos / page_size] * page_size + pos % page_size`）。但在进入多并发推理服务（Phase M5-a/M5-b）时，还缺少两层决定吞吐、显存利用率与尾延迟的纯逻辑编排组件：

1. **跨请求前缀缓存（`llm/radix`）**：多轮对话、系统提示与共享 Few-Shot 场景下，需要在不依赖运行中源序列存活的前提下保留已计算满块、按最长完整块前缀 O(块数) 精确命中、锁定在途请求活跃路径，并在显存吃紧时按确定性 LRU 仅驱逐未锁定叶节点。
2. **统一 Token 预算调度器（`llm/scheduler`）**：借鉴 vLLM v1 统一调度架构，消灭独立的 Prefill / Decode 双状态机，以单一 `max_num_batched_tokens` 与 `max_num_seqs` 预算在同一步内混合编排正在 Decode 的序列与长提示 Chunked Prefill 序列，并在物理块不足时依次执行「Radix LRU 驱逐 -> 确定性尾部抢占回退 -> 恢复重算」。

将上述两层驻留在无 GPU、无 C FFI、无 Java 的 `packages/llm`（版本 `0.2.0`）中，确保全部调度状态机、引用计数守恒、抢占恢复与前缀驱逐逻辑在 Native、JVM 与 ASan/UBSan/LSan 环境下 100% 确定性自测，再由 `packages/llm_gpu` 直接消费生成的 `BatchStepPlan`。

## 2. `llm/kvcache` 协作原语与全局物理块守恒不变式

为避免缓存层与块池各自维护两套引用计数导致状态漂移，`llm/kvcache` 仅做向后兼容的增量扩展，新增四项纯函数原语：

- `retain_blocks(pool, blocks) -> Result[KvPool, KvError]`：为缓存树持有的已分配物理块原子递增引用计数（`rc >= 1 -> rc + 1`），拒绝越界或未分配块。
- `release_cached_blocks(pool, blocks) -> Result[KvPool, KvError]`：缓存驱逐时原子递减引用计数，`rc` 归零时归还至 `free_blocks`，拒绝重复释放。
- `create_sequence_with_prefix(pool, blocks, num_tokens) -> Result[(KvPool, Int), KvError]`：为命中前缀缓存的新序列原子创建预填满块表的 `SequenceState` 并递增每块引用计数，校验 `len(blocks) * pool.page_size == num_tokens`。
- `block_table_padded(pool, seq_id, max_blocks, pad_val = 0) -> Result[List[Int], KvError]`：输出定宽行供 GPU 二维页表 `[B, max_blocks]` 直接上传。

### 全局物理块守恒定律

在任意时刻的任意操作序列后，系统严格维持以下四条不变式：

1. **总量守恒**：`free_block_count(pool) + used_block_count(pool) == pool.num_blocks`。
2. **精确引用计数**：对任意已分配块 `b`，`pool.refcounts[b]` 严格等于「持有 `b` 的活跃序列数 + （`b` 是否驻留 `RadixTree` ? 1 : 0）」。
3. **零活跃块误驱逐**：`RadixTree` 仅允许从 `evictable_leaves`（满足 `pin_count == 0` 且无子节点）中驱逐物理块；任意运行中序列锁定的路径节点及其全部祖先 `pin_count >= 1`，绝不会被驱逐。
4. **终态归零**：所有请求结束且调用 `evict_lru` 排空缓存后，`free_block_count(pool) == pool.num_blocks` 且 `cached_block_count(radix) == 0`。

## 3. `llm/radix`：块对齐持久化基数前缀树

### 3.1 数据结构与关键取舍

- **块对齐节点（一节点 = 一完整物理页）**：除根节点（`node_id = 0`）外，每个 `RadixNode` 精确对应一个长度为 `block_size` 的完整 token 块与唯一 `block_id`，不缓存半满尾块。这样与 `KvPool` 固定页宽及 N11/N17 槽位布局 1:1 对齐，彻底省去亚页边分裂与缓存内 CoW 复杂度。
- **确定性边键与索引**：子边表 `children: Map[String, Int]` 以精确逗号分隔整数串编码 `block_size` 个 token（如 `"10,20,30,40"`），保证零哈希冲突误判与跨平台完全确定。
- **独立可驱逐叶索引 `evictable_leaves: Map[Int, Int]`**：仅登记 `pin_count == 0` 且无子节点的叶节点 `node_id -> last_used`；驱逐时只扫描可驱逐叶集合（平分时取最小 `node_id` 确定性破平），被驱逐叶若令父节点变为无子且未锁定则自动级联晋升为可驱逐叶。

### 3.2 公开接口与复杂度

| 操作 | 签名摘要 | 时间复杂度 |
|---|---|---|
| `new_tree` | `(block_size: Int) -> Result[RadixTree, RadixError]` | `O(1)` |
| `match_prefix` | `(tree, tokens, pin_matched = true) -> (RadixTree, PrefixMatch)` | `O(L / B)`（`L` 为输入长，`B = block_size`） |
| `insert` | `(tree, pool, tokens, block_table, pin_path = false) -> Result[(RadixTree, KvPool, InsertResult), RadixError]` | `O(L / B)`；已存在相同 token 块时复用规范物理块，不产生重复引用 |
| `pin` / `unpin` | `(tree, node_id) -> Result[RadixTree, RadixError]` | `O(depth)`，下溢 fail-closed 返回 `PinUnderflow` |
| `evict_lru` | `(tree, pool, needed_blocks) -> Result[(RadixTree, KvPool, EvictResult), RadixError]` | `O(E * \|leaves\|)`（`E` 为驱逐块数），单调 LRU 级联剪枝 |

## 4. `llm/scheduler`：统一 Token 预算连续批处理与 Chunked Prefill 调度器

### 4.1 统一状态机与核心类型

- **`SchedulerConfig`**：`max_num_batched_tokens`（单步总 token 预算）、`max_num_seqs`（最大并发运行序列数）、`block_size`（与 `KvPool` / `RadixTree` 一致）、`enable_prefix_cache`。
- **`RequestStatus`**：`Waiting`、`Running`、`Finished(FinishReason)`（`StopEos` / `MaxTokens` / `Aborted`）。
- **`RequestState`**：每请求仅维护单一进度游标 `num_computed_tokens` 与完整序列 `all_tokens = prompt_tokens ++ generated_tokens`，天然统一首轮 Prefill、分块续跑、前缀命中跳过、抢占重算与 1-token Decode。
- **`ScheduledSeq` & `BatchStepPlan`**：每步输出 `scheduled: List[ScheduledSeq]`，精确包含 `req_id`、`seq_id`、`token_offset`、`num_tokens`、`token_ids`、`is_prefill_chunk`、`block_table`、`slot_mapping`、`cow_copy` 与 `needs_logits`，并标明 `total_tokens <= max_num_batched_tokens`、`preempted_req_ids`、`evicted_cache_blocks` 与 `is_decode_only`（供 GPU 执行层直接路由至纯 Decode 分桶 CUDA Graph）。

### 4.2 单步调度与回收闭环

1. **`admit(sched, prompt_tokens, max_new_tokens, eos_token_ids)`**：校验非空提示与合法生成上限，分配递增 `req_id` 并入队 `waiting_queue`。
2. **`schedule_step(sched)`**：
   - **第一阶段（优先推进 `running_queue`）**：按先入先出遍历在途请求，按剩余未算 token 与剩余 `token_budget` 取 `chunk`。若空闲块不足，先调 `radix.evict_lru` 回收未锁定缓存页；仍不足则确定性弹出 `running_queue` 末尾最晚进入的请求（解除其 Radix 锁定、释放 `KvPool` 序列、归零 `num_computed_tokens`、递增 `preempt_count` 并插回 `waiting_queue` 队首以优先恢复），再尝试回收释放出的新叶页；若单条在途请求仍不够整块则自动收缩 `chunk` 至当前空闲块可容纳的步长，彻底杜绝抢占活锁。
   - **第二阶段（无抢占时准入 `waiting_queue`）**：若第一阶段未发生抢占且 `len(running_queue) < max_num_seqs` 且 `token_budget > 0`，从 `waiting_queue` 队首依次准入。开启前缀缓存时，匹配上界严控为 `((len(all_tokens) - 1) / block_size) * block_size`，确保即使 100% 命中整块前缀也至少留 1 个尾 token 产出首轮 logits；匹配后先临时锁定命中节点再按需 `evict_lru`，空间不足则原子回滚锁定并中止本步准入。
3. **`complete_step(sched, outputs)`**：
   - 校验每条 `needs_logits == true` 的在途序列均收到了对应 `StepTokenOutput`；
   - 若开启前缀缓存，将所有新填满的整块提交至 `RadixTree` 并原子切换活跃请求锁定路径；
   - 对产出 token 的序列检测 EOS 或达到 `max_new_tokens`（或 `max_new_tokens == 0` 的纯 Prefill 请求），完成时解除 Radix 锁定并调用 `kvcache.free_sequence` 回收物理块，否则将新 token 追加进 `generated_tokens` 与 `all_tokens` 进入下一轮 Decode。
4. **`abort_request(sched, req_id)`**：支持 HTTP 客户端断连即时中止，无论请求处于 `Waiting` 或 `Running` 均原子回收其全部物理块与 Radix 锁定。

## 5. 验证标准

- **三端全绿**：`./bin/dawn test packages/llm`（Native）、`DAWN_SEED_CHAIN=jar ./bin/dawn test packages/llm`（JVM）与 `./scripts/native-asan-tests.sh packages/llm`（ASan + UBSan + LSan 零泄漏）全部通过。
- **核心不变式内联单测覆盖**：
  1. `kvcache`：新增 `retain_blocks`、`release_cached_blocks`、`create_sequence_with_prefix` 与 `block_table_padded` 的正反控制（含越界/未分配块/重复释放拒收）。
  2. `radix`：整块切分忽略半满尾块、最长前缀匹配与共享分叉、重复物理块规范去重、活跃 `pin` 路径免疫驱逐、严格 LRU 顺序及父节点级联剪枝、排空后 100% 物理块归还守恒、`PinUnderflow` 与非法 `block_size` 负控。
  3. `scheduler`：长提示跨多步 Chunked Prefill（仅末块 `needs_logits = true`）、单步混批 Prefill + Decode 严守 `max_num_batched_tokens`、多轮共享前缀命中跳过 Prefill 且全生命周期零块泄漏、显存高压触发确定性尾抢占与回队首恢复重算（保留已生成 token 接续生成至 EOS）、客户端中途 `abort_request` 零块泄漏与全流程 `free_block_count == num_blocks` 守恒断言。
- **仓级门禁**：`./bin/dawn fmt packages/llm --check`、`scripts/pub-doc-check.py`、`scripts/doc-check.py` 与零 GPU 摘要漂移全绿。

## 6. 不做的（理由）

1. **不在 `llm/radix` 中支持亚块（sub-block）分裂边**：GPU 侧 N11/N17 以固定 `page_size` 为最小物理寻址单元，亚块分裂会引入半页 CoW 拷贝与元数据碎片，收益极低而状态机复杂度倍增。
2. **不在 `llm/scheduler` 中做 CPU 侧 KV 张量换出（Swap-to-Host）抢占**：在现代大显存 GPU 与短中上下文自用研究负载下，重算（Recompute）配合 Radix 前缀缓存复用实现更简洁、无需额外 pinned host 缓冲与 PCIe 异步拷贝状态机，与 vLLM v1 默认重算优先策略一致。
3. **不在 `packages/llm` 中引入线程锁、异步纤程或 `!Gpu` 效果**：保持 `packages/llm` 100% 纯函数与纯计算边界，使调度器天然可序列化、可回放、可在无 GPU 环境及 JVM/Native/ASan 下毫秒级验证；网络纤程、设备上传与 CUDA Graph 捕获留在上层 `packages/llm_gpu`。
4. **不在本阶段改变现有 `llm/forward` 与 `llm/llm` 的单请求参考推理接口**：现有参考前向引擎承担逐层数值对拍职责，与面向生产服务编排的 `llm/radix` / `llm/scheduler` 正交共存。
