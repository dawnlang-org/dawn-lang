# 数据结构与算法基础包设计文档索引

> 状态：current（纯 Dawn 数据结构与算法基础包（bitvec、cache、collections、diff、fsm、graph、semver、text）设计文档分片索引。）

| 文档 | 状态 | 说明 |
|---|---|---|
| [pkg-bitvec-design.md](../pkg-bitvec-design.md) | current | `packages/bitvec` 纯 Dawn 零外部依赖位图、比特流、LEB128 与二进制游标设计。 |
| [pkg-cache-design.md](../pkg-cache-design.md) | current | 纯 Dawn 零外部依赖缓存与概率数据结构包 `packages/cache`（`cache/cache`）：提供基于槽下标双向链表与 HAMT 索引的 O(1) 权重/逻辑时钟 TTL `LruCache[V]`（零循环引用）、Kirsch-Mitzenmacher 最优定参 `BloomFilter`、`CountMinSketch` 频次估计与 `p in 4..16`（默认 16K 寄存器）`HyperLogLog` 基数估计，全部哈希采用显式无符号 64 位分肢实现，Native/JVM/ASan 全绿。 |
| [pkg-collections-design.md](../pkg-collections-design.md) | current | 纯 Dawn 零依赖通用高级集合包 `packages/collections`（`collections/collections`）：提供最小度 4 有序 `BTreeMap[K, V]`（含完整删除借位合并、`floor`/`ceiling`/`range` 查询）、泛型二叉堆 `PriorityQueue[T]`（含 O(n) Floyd 建堆）、2 的幂次自动扩容环形 `Deque[T]` 与带空尾节点回收的 Unicode 前缀树 `Trie[V]`，Native/JVM/ASan 全绿。 |
| [pkg-diff-design.md](../pkg-diff-design.md) | current | `packages/diff` 纯 Dawn 零外部依赖行级 Diff、Unified Patch 与三路合并设计。 |
| [pkg-fsm-design.md](../pkg-fsm-design.md) | current | 纯 Dawn 零外部依赖确定性有限状态机与 DAG 工作流编排包 `packages/fsm`（`fsm/fsm`）：提供构造期强校验 `StateMachine`、BFS 不可达/死胡同静态检验、带守卫的事件溯源审计日志与时间旅行回放、Kahn 环检测与失败自动级联 `Skipped` 的 `Workflow` DAG 调度器及 Mermaid/Graphviz DOT 图谱导出，Native/JVM/ASan 全绿。 |
| [pkg-graph-design.md](../pkg-graph-design.md) | current | 纯 Dawn 零依赖经典图论算法基础包 `packages/graph`（`graph/graph`）：提供 `DiGraph`、路径压缩并查集 `UnionFind`、显式栈迭代 BFS/DFS、最小字典序 Kahn 拓扑排序与真实环路提取、迭代 Tarjan 强连通分量与缩点 DAG、二叉堆 Dijkstra、Bellman-Ford 负环检测、Kruskal 最小生成树/森林与当前弧迭代 Dinic 最大流，5,000 节点链图无爆栈，Native/JVM/ASan 全绿。 |
| [pkg-semver-design.md](../pkg-semver-design.md) | current | 纯 Dawn 零依赖语义化版本与约束求解基础包 `packages/semver`（`semver/semver`）：严格遵循 SemVer 2.0.0 §1-§11 BNF 与优先级排序（含构建元数据忽略与 `v`/`V` 宽松入口）、完整支持 Cargo/npm 复合版本约束（`^`/`~`/`>=`/`<=`/`>`/`<`/`=`/通配符/逗号 AND/`||` OR 与预发布隔离规则）以及最高匹配与 MVS 最小公共兼容版本选择器，Native/JVM/ASan 全绿。 |
| [pkg-text-design.md](../pkg-text-design.md) | current | 纯 Dawn 零依赖通用文本算法基础包 `packages/text`（`text/text`）：提供 Unicode 码点 Levenshtein / OSA Damerau-Levenshtein / Jaro-Winkler / 最优 DP IDE 模糊匹配与 `did_you_mean` 建议、KMP 与 BFS 字典后缀链 Aho-Corasick 线性多模式自动机（含最左最长多词替换），以及缩略词感知命名风格转换、`slugify`、`word_wrap`、`dedent` 与 `indent`，Native/JVM/ASan 全绿。 |
