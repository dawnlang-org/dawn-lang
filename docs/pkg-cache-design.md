# `packages/cache` 纯 Dawn O(1) 缓存与概率数据结构包设计

> 状态：current（2026-12-24）

## 1. 背景与目标

Web 服务、数据库引擎与流式统计系统高频依赖四大基础数据结构：带容量/权重/TTL 驱逐的 O(1) LRU 缓存、Bloom Filter 成员预过滤、Count-Min Sketch 频次估计与 HyperLogLog 基数估计。此前仓内缺乏零外部依赖的统一实现。

`packages/cache`（模块 `cache/cache`）以 100% 纯 Dawn、零外部依赖、零 C FFI 提供 `LruCache[V]`、`BloomFilter`、`CountMinSketch` 与 `HyperLogLog`，全部实现均为持久值语义并在 Native、JVM 与 WASI 三端完全一致。

## 2. 核心设计

### 2.1 O(1) 确定性权重/TTL `LruCache[V]`

- **无循环引用槽下标结构**：内部采用持久 HAMT `Map[Int, LruNode[V]]` 存放双向链表节点、配合 `Map[String, Int]` 键索引与单调自增槽号 `next_id`。节点删改直接从 `slots` 移除并仅更新相邻至多 2 个节点的 `prev`/`next` 槽号，实现真 O(1)（HAMT `O(log32 n)`）查找、MRU 提升与 LRU 尾驱逐，彻底杜绝循环引用与内存泄漏。
- **纯逻辑时钟 TTL**：`lru_get`、`lru_peek`、`lru_put`、`lru_put_weighted` 与 `lru_purge_expired` 全部显式接收 `now_ms: Int`，无隐式系统时钟副作用；支持容量上限 `max_entries`、字节/权重上限 `max_weight`（单条超限 fail-closed 拒收）、默认 TTL 与单条 TTL 覆盖，并精确维护 `hits`/`misses`/`evictions`/`expirations`/`entries`/`total_weight` 统计。

### 2.2 显式无符号 64 位双哈希与三大概率数据结构

- **零 UBSan 溢出 64 位双哈希**：沿用显式 32 位/16 位分肢 `U64` 实现两路独立种子 XXH64 哈希与无符号取模 `u64_mod`（及 32 位 SWAR `popcount64`），在 Native ASan+UBSan 下严格零有符号溢出且为 HyperLogLog 提供全 64 位雪崩均匀性。
- **`BloomFilter`**：按稀疏 64 位字 `Map[Int, Int]` 存储位图，`bloom_for_rate` 按最优公式自动定参，Kirsch-Mitzenmacher 双哈希保证 0 假阴性，支持 `bloom_union` 与 `bloom_estimated_count`。
- **`CountMinSketch`**：按行哈希映射到稀疏计数器 `Map[Int, Int]`，`cms_for_error` 按 `ceil(e/eps)` 与 `ceil(ln(1/delta))` 自动定参，`cms_add` 拒绝负增量，`cms_estimate` 保证不低于真实频次，支持 `cms_merge`。
- **`HyperLogLog`**：支持可配精度 `p in 4..16`（默认 `p = 14`，16,384 寄存器，标准误约 `0.81%`），稀疏寄存器 `Map[Int, Int]` 结合 Flajolet 调和均值与小基数 Linear Counting 修正，`hll_merge` 逐寄存器取最大值与全量单流插入逐比特一致。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- Native `./bin/dawn test packages/cache`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/cache` 与 ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/cache`，0 泄漏 0 UB）全部通过；
- 实测覆盖 `LruCache` 10,000 次连续读写驱逐压测、`BloomFilter` 2,000 元素 0 假阴性与实测假阳性率低于理论 2x 上界、`CountMinSketch` 重尾分布上界精确性与 `HyperLogLog` 在 `100` / `2,000` / `20,000` 独立元素上误差 `< 3%`；
- `./bin/dawn fmt packages/cache --check`、`./bin/dawn test site`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、25 包清单锁（`site/java-metadata.lock.json` 与 `scripts/native-cli-contract/doc_metadata.py`）与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不在缓存内隐式调用系统单调时钟**：把 `now_ms: Int` 作为显式参数可使所有 TTL 与驱逐路径保持 100% 纯函数确定性可测，调用方按需注入系统或模拟时间。
- **不提供锁与多核共享可变容器**：持久不可变值语义可安全跨光纤/线程传递；需要并发共享可变缓存时由上层服务按具体并发模型加锁或分片封装。
