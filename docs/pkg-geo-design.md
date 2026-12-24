# `packages/geo` 纯 Dawn WGS-84 球面测地、Geohash 空间索引与地理几何设计

> 状态：current（2026-12-24）

## 1. 背景与目标

位置服务、地理围栏、轨迹压缩、空间检索与分布式区域路由广泛需要经纬度校验、WGS-84 球面测地计算、Geohash 空间索引及多边形/折线几何原语。此前仓库内缺乏独立、零外部依赖的纯 Dawn 地理计算基础包。

`packages/geo`（模块 `geo/geo`）以 100% 纯 Dawn、零外部依赖、零 C FFI 实现上述核心能力，在 Native、JVM 与 WASI 三端语义一致。

## 2. 核心设计

### 2.1 坐标校验、包围盒与 WGS-84 球面测地

- **坐标与错误类型**：公开 `Coord(lat, lon)`、`BBox(min_lat, min_lon, max_lat, max_lon)`、`GeoErrorKind`、`GeoError` 与 `EARTH_MEAN_RADIUS_METERS`（`6,371,008.8 m`）。`make_coord(lat, lon)` 严格校验有限非 `NaN`/`Inf` 且 `lat in [-90, 90]`、`lon in [-180, 180]`，并规范化 `-0.0` 为 `0.0`。
- **测地原语**：
  - `haversine_meters(a, b)` 对半正矢中间项钳制至 `[0.0, 1.0]`，避免同点或对跖点浮点舍入触发 `sqrt` 产生 `NaN`；
  - `initial_bearing_deg(a, b)` 输出归一化至 `[0.0, 360.0)` 的初始方位角；
  - `destination_point(origin, bearing_deg, distance_meters)` 与 `haversine_meters` 构成互逆闭环（经度规范至 `[-180, 180]`），拒绝负数或非有限距离；
  - `midpoint(a, b)` 计算球面大圆中点；
  - `bbox_from_coords`、`bbox_contains`、`bbox_intersects` 与 `bbox_expand_meters(center, radius_meters)`（含极区自动扩至全经度区间 `[-180, 180]` 的精确球面包围盒公式）。

### 2.2 Niemeyer Base32 Geohash 与整数网格 8 邻域

- **编解码**：`geohash_encode(coord, precision)`（精度 `1..12`，越界 fail-closed）、`geohash_decode_bbox(hash)` 与 `geohash_decode_center(hash)` 严格遵循 Niemeyer Base32 字符表 `0123456789bcdefghjkmnpqrstuvwxyz`，拒收 `a`/`i`/`l`/`o`、大写、空串与超 12 位输入。
- **零舍入误差 8 邻域（`geohash_neighbors`）**：将 Geohash 偶/奇位拆解为精确整数网格坐标 `(lon_idx, lat_idx)`，在整数域直接执行 8 方向步进（按顺时针返回 `[N, NE, E, SE, S, SW, W, NW]`），经度天然按 `2^lon_bits` 取模跨越国际日期变更线、纬度钳制在合法网格范围内再重新交错编码。相比浮点偏移中心点方案，即使在 12 位亚厘米精度下也彻底消除边界浮点舍入漂移。

### 2.3 地理与平面几何算法

- **射线法点在多边形内（`point_in_polygon`）**：顶点数少于 3 返回 `false`；先以 `1e-12` 容差判定点是否落在任意顶点或边上（命中边界返回 `true`），再执行标准奇偶射线穿越统计，同时兼容凸多边形与凹多边形。
- **球面多边形面积（`polygon_area_sq_meters`）**：采用 Chamberlain-Duquette 球面积分公式 `R^2 / 2 * |sum dlon * (2 + sin(lat_i) + sin(lat_{i+1}))|`（含跨经线 `dlon` 归一化），对任意闭合或不闭合多边形环估算平方米面积。
- **Ramer-Douglas-Peucker 折线抽稀（`simplify_polyline`）**：以线段中点局部等距切平面估算点到有限线段的最短距离（米），保留起终点，对负阈值或非有限阈值 fail-closed 报错。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- 单元测试覆盖赤道 1 度（`111,195.08 m`）、北京至上海（`1,067.3 km`）、纽约至伦敦（`5,570.2 km`）测地距离与方位角、`destination_point` 往返误差 `< 1 m`、Geohash 标准向量（`(57.64911, 10.40744)` 11 位 -> `u4pruydqqvj`、`(39.9042, 116.4074)` 7 位 -> `wx4g0bm`）与 8 邻域几何邻接校验、凹凸多边形内外与边界判定、球面 1 度方格面积误差 `< 0.1%`、Douglas-Peucker 折线压缩率与保形精度，以及全套越界经纬度/`NaN`/非法 Geohash 字符/非法精度/负阈值负控；
- Native `./bin/dawn test packages/geo`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/geo`、ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/geo`，0 泄漏 0 UB）、`./bin/dawn test site`、`./bin/dawn fmt packages/geo --check`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、26 包文档元数据双端逐字节对拍与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不内置 Vincenty / Karney 椭球面迭代大地解算**：平均球面模型（`6,371,008.8 m`）相对 WGS-84 椭球误差 `< 0.3%` 且无迭代收敛退化问题，足以覆盖位置检索、地理围栏与轨迹分析，高精度测绘解算可作为独立包扩展。
- **不内置 GeoJSON / WKT 序列化解析器**：保持 `packages/geo` 零依赖（不耦合 `packages/json`），由上层应用按需组合 `packages/geo` 与 `packages/json`。
- **不内置 R-Tree / H3 / S2 分层网格索引**：Geohash 与包围盒已构成通用零依赖空间检索底座，复杂多边形树索引留给后续专用空间索引包。
