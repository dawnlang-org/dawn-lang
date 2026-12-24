# `packages/graph` 纯 Dawn 零依赖经典图论算法基础包设计

> 状态：current（2026-12-24）

## 1. 背景与目标

编译器模块依赖排序与环诊断、包管理器依赖解析、工作流 DAG 调度以及网络流/路径分析均依赖严谨的图论算法基础库。此前仓库内缺少独立、零 C 依赖、全部采用显式栈迭代实现以免疫深图递归爆栈的通用图算法基础包。

`packages/graph`（模块 `graph/graph`）以 100% 纯 Dawn、零外部依赖、零 C FFI 提供 `DiGraph`、并查集 `UnionFind`、BFS/DFS、最小字典序 Kahn 拓扑排序与环提取、迭代 Tarjan 强连通分量与缩点 DAG、二叉堆 Dijkstra、Bellman-Ford 负环检测、Kruskal 最小生成树/森林以及 Dinic 最大流，在 Native、JVM 与 WASI 三端语义完全一致。

## 2. 核心设计

### 2.1 图模型、并查集与 O(1) 不可变状态索引

- **图与错误模型**：`DiGraph` 维护 `0..n-1` 节点与邻接表，`add_edge` / `add_undirected_edge` / `neighbors` 及所有算法入口对越界节点与负节点数统一 fail-closed 返回 `GraphError`（含 `InvalidNodeCount`、`NodeOutOfBounds`、`NegativeEdgeWeight`、`NegativeCycle`、`NegativeCapacity`）。
- **无递归爆栈保证**：遍历、Tarjan SCC、环提取与 Dinic 增广全部采用显式栈迭代，并在 `Map[Int, Int]` 持久化 HAMT 上实现 O(1) 均摊随机读写（避免在大图上做 O(N^2) 切片拷贝），实测 5,000 节点链图在 Native、JVM 与 ASan 下毫秒级通过且零栈溢出。
- **并查集 `UnionFind`**：支持路径压缩与按秩合并（`uf_new`、`uf_find`、`uf_union`、`uf_connected`、`uf_component_count`），全部接口越界 fail-closed。

### 2.2 确定性拓扑排序、Tarjan SCC 与缩点 DAG

- **`topo_sort(g)`**：Kahn 算法配纯 Dawn 二叉最小堆，每次优先弹出最小入度零节点以保证确定性字典序；当剩余节点存在环时，沿未归零子图提取一条真实首尾相连的有向环 `Err(cycle)`。
- **`tarjan_scc(g)` 与 `condensation_dag(g)`**：显式栈迭代 Tarjan 维护 `index`/`lowlink`/`on_stack` 与分量栈，输出全部强连通分量，并可一键构造去重后的缩点 DAG（保证无环）。

### 2.3 最短路径、最小生成树与 Dinic 最大流

- **Dijkstra（`dijkstra` / `dijkstra_path`）**：基于纯 Dawn 二叉最小堆 `(dist, node)`（使用 `Map[Int, (Int, Int)]` 实现 O(log N) 堆上浮/下沉，避免 `List` 切片拷贝），运行前严格拦截负权边。
- **Bellman-Ford（`bellman_ford`）**：支持任意整数权边（含负权），执行 `n - 1` 轮松弛后在第 `n` 轮精确检测从起点可达的负权环并返回 `Err(NegativeCycle)`。
- **Kruskal MST（`kruskal_mst`）**：按 `(weight, from, to)` 确定性排序，借 `UnionFind` 构建最小生成树/森林，同时返回 `total_weight`、`edges` 与 `is_spanning`。
- **Dinic 最大流（`max_flow_dinic`）**：构造带反向残量边的邻接网络，拒绝负容量与越界端点，循环执行 BFS 分层图与带当前弧指针的显式栈迭代 DFS 增广，高效求解经典最大流与二分图最大匹配。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- Native `./bin/dawn test packages/graph`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/graph` 与 ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/graph`，0 泄漏）全部通过，覆盖 5,000 节点链图无栈溢出、Kahn 环提取逐边闭环校验、Tarjan + 缩点 DAG 无环、Dijkstra vs Bellman-Ford 稠密正权对拍、负环拦截、Kruskal 连通与非连通森林、CLRS Dinic 最大流与二分图匹配及全部负控；
- `./bin/dawn fmt packages/graph --check`、`./bin/dawn test site`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、25 包清单锁（`site/java-metadata.lock.json` 与 `scripts/native-cli-contract/doc_metadata.py`）与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不采用泛化哈希节点键作为底层存储**：节点以紧凑整数 `0..n-1` 编号让所有算法在确定性顺序、内存占用与实现清晰度上达到最优；调用方如需字符串或自定义键，可在外层维护 `Map[K, Int]` 映射。
- **不引入浮点边权**：最短路径与最大流在整型 `Int` 空间下完全消除舍入误差与负环松弛震荡；确需小数权重的业务可按固定精度缩放为整数。
- **不内置多线程并行图遍历**：保持所有算法 100% 纯函数确定性与零效应签名，便于直接用于编译器 pass、静态分析与确定性测试。
