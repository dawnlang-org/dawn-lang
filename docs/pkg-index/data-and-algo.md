# 数据结构与算法基础包设计文档索引

> 状态：current（纯 Dawn 数据结构与算法基础包（bitvec、cache、collections、diff、fsm、graph、semver、text）设计文档分片索引。）

| 文档 | 状态 | 说明 |
|---|---|---|
| [pkg-bitvec-design.md](../pkg-bitvec-design.md) | current | `packages/bitvec` 纯 Dawn 零外部依赖位图、比特流、LEB128 与二进制游标设计。 |
| [pkg-cache-design.md](../pkg-cache-design.md) | current | 纯 Dawn 零外部依赖缓存与概率数据结构包 `packages/cache`（`cache/cache`）：提供基于槽下标双向链表与 HAMT 索引的 O(1) 权重/逻辑时钟 TTL `LruCache[V]`（零循环引用）、Kirsch-Mitzenmacher 最优定参 `BloomFilter`、`CountMinSketch` 频次估计与 `p in 4..16`（默认 16K 寄存器）`HyperLogLog` 基数估计，全部哈希采用显式无符号 64 位分肢实现，Native/JVM/ASan 全绿。 |
