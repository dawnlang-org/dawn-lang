# `packages/collections` 纯 Dawn 零依赖通用高级集合包设计

> 状态：current（2026-12-24）

## 1. 背景与目标

标准库 `List` 与哈希 `Map` 覆盖常规顺序与键值访问，但索引范围查询、定时调度队列、滑动窗口双端队列以及路由/词典前缀匹配在编译器、网络服务与存储引擎中高频出现。此前仓库缺少独立、零 C 依赖且面向任意泛型的四大高级集合基础包。

`packages/collections`（模块 `collections/collections`）以 100% 纯 Dawn、零外部依赖、零 C FFI 提供有序 `BTreeMap[K, V]`、泛型二叉优先队列 `PriorityQueue[T]`、环形缓冲区双端队列 `Deque[T]` 与前缀树 `Trie[V]`，在 Native、JVM 与 WASI 三端语义完全一致。

## 2. 核心设计

### 2.1 有序映射 `BTreeMap[K, V]`

- 采用最小度 `t = 4`（非根节点键数 `3..7`、子树数 `4..8`）的经典 B-Tree，构造时传入纯比较器 `cmp: fn(K, K) -> Int` 以支持任意自定义键类型与正逆序排序。
- 插入采用回溯分裂（仅在节点键数超过 `7` 时沿中位分裂，更新已有键零冗余分裂并返回旧值 `Option[V]`）；删除完整实现内部节点前驱替换、左/右兄弟借位、兄弟合并与根节点收缩，严格维持所有叶节点等高及全部 B-Tree 平衡不变量。
- 提供 `btree_min`、`btree_max`、`btree_floor`、`btree_ceiling`、`btree_range`（按 `[lo, hi]` 剪枝中序遍历）与 `btree_entries`。

### 2.2 泛型优先队列 `PriorityQueue[T]` 与环形 `Deque[T]`

- **`PriorityQueue[T]`**：基于 `Map[Int, T]` 索引的二叉堆与比较器 `cmp`，提供 O(n) Floyd 自底向上建堆 `pq_from_list` 以及 O(log n) `pq_push` / `pq_pop`、`pq_peek` 与 `pq_into_sorted_list`。
- **`Deque[T]`**：采用 2 的幂次容量循环索引（`& (cap - 1)`）与满容自动 2x 扩容，前后端压入弹出均摊 O(1)；弹出时主动 `map.remove` 释放槽位引用以防内存滞留，支持 O(1) `deque_get` 与 `deque_to_list`。

### 2.3 Unicode 前缀树 `Trie[V]`

- 按 Unicode 码点构建嵌套分支节点 `TrieNode[V]`，支持 `trie_insert`、`trie_get`、`trie_contains`、`trie_has_prefix`、`trie_keys_with_prefix`（按键值码点升序确定性输出）与 `trie_longest_prefix_match`。
- `trie_remove` 在回溯路径上自动裁剪 `value == None` 且无子节点的空尾节点，并通过 `trie_node_count` 验证无空节点内存滞留。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- Native `./bin/dawn test packages/collections`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/collections` 与 ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/collections`，0 泄漏）全部通过，覆盖 `BTreeMap` 2,000 键乱序插删与全量平衡不变量断言、`PriorityQueue` 1,000 元素堆排序、`Deque` 跨回绕多次扩容以及 `Trie` UTF-8 前缀匹配与空节点回收；
- `./bin/dawn fmt packages/collections --check`、`./bin/dawn test site`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、25 包清单锁（`site/java-metadata.lock.json` 与 `scripts/native-cli-contract/doc_metadata.py`）与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不绑定 `Ord` trait 作为 `BTreeMap` 与 `PriorityQueue` 的唯一构造入口**：显式传入纯比较函数 `cmp: fn(T, T) -> Int` 既可一行接入 `Ord`（`(a, b) => cmp(a, b)`），又能直接支持最大堆、多字段复合键与自定义序，无需新类型包装样板。
- **不引入可变引用原地修改 API**：与 `std/map` / `std/list` 一致采用持久化不可变返回风格，天然支持快照回滚与无锁跨任务共享。
- **不内置并发跳表或持久化磁盘 B+Tree**：本包聚焦内存通用算法容器，磁盘存储与事务留给 `packages/sqlite`。
