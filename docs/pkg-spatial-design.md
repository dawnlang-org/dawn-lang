# packages/spatial 设计说明

> 状态：current。面向物理/碰撞宽相检测、地图/地理局部检索、图形学与可视化布局的纯 Dawn 零外部依赖 2D 计算几何与空间索引基础包设计。

## 定位与目标

`packages/spatial` 提供纯值、确定性、零外部依赖、严格 Fail-Closed 的 2D 计算几何与空间索引底座，覆盖四个核心部分：

1. **严格有限值 2D 几何图元**：`Point2`、`Rect2`、`Segment2` 与 `SpatialError`，所有构造器与算法入口均显式拒绝 `NaN`、`Infinity`、`min > max` 倒置矩形、负半径与负简化阈值，杜绝浮点非有限值静默污染空间树结构。
2. **2D 平衡 KD-Tree（`KdTree`）**：
   - 以 `opaque` 类型隐藏内部节点表示，采用交替 X/Y 轴中位数切分自顶向下构建平衡树（`O(N log N)`）。
   - 提供 `kdtree_range_rect`（按 `id` 升序确定性输出）、`kdtree_range_radius`（精确欧氏半径平方比较与包围盒剪枝）、`kdtree_nearest` 与 `kdtree_knn`（基于超平面距离下界精确剪枝，优先探索近侧子树，仅当 `split_diff^2 <= worst_dist_sq` 时回溯远侧子树，并按 `(dist_sq ASC, id ASC)` 确定性输出）。
3. **2D BVH / AABB 层次包围盒树（`BvhTree`）**：
   - 采用最长轴质心中位数切分构建二叉树，每个内部节点缓存子节点精确并集 AABB。
   - 提供 `bvh_query_rect`、`bvh_query_point` 与宽相碰撞检测 `bvh_all_overlapping_pairs`（自顶向下双树协同遍历并剪枝不相交包围盒对，返回严格 `id_a < id_b` 升序去重的碰撞对列表）。
4. **经典 2D 计算几何算法**：
   - **Andrew 单调链凸包（`convex_hull`）**：先按 `(x, y)` 升序去重排序，构造下凸壳与上凸壳并剔除非严格左转（`cross <= 0`）的共线中间点，输出严格逆时针（CCW）顶点序列，正确处理 0/1/2 点、全共线与重复点退化情形。
   - **多边形度量与点包含**：鞋带公式计算有向面积（`polygon_signed_area`）、绝对面积与质心（退化零面积多边形返回 `Err`）；`point_in_polygon` 先精确判定点是否落在任意边/顶点上，再对非退化水平射线计数奇偶性，天然支持任意凹多边形与星形多边形。
   - **线段相交与折线简化**：`segments_intersect` 基于方向叉积与包围盒重叠判定，完整处理共线重叠、端点接触与 T 形相交；`segment_intersection_point` 求解唯一交点（平行或共线重叠返回 `None`）；`distance_point_to_segment` 计算点到线段精确欧氏距离；`simplify_polyline` 实现 Ramer-Douglas-Peucker 折线抽稀并保证保留端点且最大垂直误差不超过 `epsilon`。

## 关键取舍与暴力预言机验证

- **确定性排序输出与零并列歧义**：KD-Tree 范围查询按 `id` 升序、k-NN 按 `(dist_sq ASC, id ASC)` 排序、BVH 碰撞对按 `(id_a ASC, id_b ASC)` 排序，使得相同输入在 Native 与 JVM 双端输出完全一致。
- **大规模暴力预言机对拍**：内嵌测试以确定性 LCG 生成 200 个 2D 点与 150 个随机尺寸 AABB 矩形，对 20 组查询点/框/半径与 `k = 1, 5, 15` 将 KD-Tree 与 BVH 全部查询接口和 `O(N)` / `O(N^2)` 暴力全扫描结果逐项比对，确保剪枝逻辑零漏报、零误报。
- **纯值不可变树**：`KdTree` 与 `BvhTree` 采用不可变 ADT 树结构，静态构建后可无锁并发查询，适合 Dawn Share-Nothing 编程模型。

## 不做的（理由）

- **不做动态在线插入/删除自平衡 R*-Tree**：动态节点分裂与重插会大幅增加实现复杂度且在多数批处理/每帧重建场景下不如静态中位切分 BVH 紧凑高效。
- **不做 3D 网格布尔运算（CSG）、Delaunay 三角剖分与精确任意精度几何谓词（Shewchuk adaptive expansion）**：这些属于重型 CAD / 图形学内核范畴，超出通用 2D 空间索引与计算几何基础包的轻量边界。
