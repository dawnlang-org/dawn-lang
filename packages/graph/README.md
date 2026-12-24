# packages/graph

Pure-Dawn zero-dependency classical graph algorithm library with 100%
iterative traversal and explicit stacks (stack-safe on deep 5,000+ node
chains). Zero external dependencies, zero C FFI, and identical behavior across
Native, JVM, and WASI backends.

## Features

- **Graph model and Disjoint Set Union (`UnionFind`)**:
  - `DiGraph`, `Edge(from, to, weight)`, `GraphError`, `ShortestPaths`,
    `MstResult`, `UnionFind`.
  - `new_digraph`, `add_edge`, `add_undirected_edge`, `node_count`,
    `edge_count`, `neighbors` (fail-closed bounds checks on all node indices).
  - `uf_new`, `uf_find`, `uf_union`, `uf_connected`, `uf_component_count`
    with path compression and union by rank.
- **Traversal, deterministic topological sort, and SCC**:
  - Iterative `bfs`, `shortest_path_unweighted`, `dfs_preorder`,
    `dfs_postorder`.
  - `topo_sort`: Kahn algorithm with binary min-heap breaking ties by smallest
    node index; returns `Err(cycle)` containing a concrete directed cycle when
    the graph is cyclic.
  - Iterative explicit-stack `tarjan_scc` and `condensation_dag`.
- **Shortest paths, MST, and Maximum Flow**:
  - Binary-heap `dijkstra` and `dijkstra_path` (fail-closed on negative edges).
  - `bellman_ford` supporting negative edge weights and detecting reachable
    negative cycles (`Err(NegativeCycle)`).
  - Deterministic `kruskal_mst` over `UnionFind` (handles disconnected forests
    and reports `is_spanning`).
  - `max_flow_dinic` using BFS level graphs and iterative DFS augmenting paths
    with current-arc pointer optimization (rejecting negative capacities and
    out-of-bounds endpoints).

## Quick Example

```dawn
use graph.{new_digraph, add_edge, topo_sort, dijkstra_path}

pub fn plan() -> Result[List[Int], List[Int]] = {
  let g0 = match new_digraph(3) { Ok(g) -> g Err(e) -> panic(e.message) }
  let g1 = match add_edge(g0, 0, 1, 1) { Ok(g) -> g Err(e) -> panic(e.message) }
  let g2 = match add_edge(g1, 1, 2, 1) { Ok(g) -> g Err(e) -> panic(e.message) }
  topo_sort(g2)
}
```
