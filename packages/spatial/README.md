# spatial

Pure-Dawn, zero-dependency 2D computational geometry and spatial indexing
package (`KD-Tree`, `BVH` AABB tree, convex hull, polygon containment, segment
intersection, and Ramer-Douglas-Peucker simplification).

## Highlights

- **Validated 2D Primitives (`Point2`, `Rect2`, `Segment2`)**:
  - Rejects `NaN`, `Infinity`, and inverted rectangles (`min > max`) at
    construction boundaries.
  - AABB predicates (`rect_contains_point`, `rect_intersects`, `rect_union`,
    `rect_area`, `rect_distance_sq_to_point`) and Euclidean distance helpers.
- **Balanced 2D KD-Tree (`KdTree`)**:
  - Median-split alternating X/Y construction (`O(N log N)`), exact rectangular
    range query (`kdtree_range_rect`), exact Euclidean radius query
    (`kdtree_range_radius`), nearest neighbor (`kdtree_nearest`), and exact
    pruned k-NN (`kdtree_knn`) ordered deterministically by `(dist_sq, id)`.
- **2D BVH / AABB Hierarchy (`BvhTree`)**:
  - Top-down longest-axis centroid median split (`O(N log N)`), exact
    `bvh_query_rect`, `bvh_query_point`, and broad-phase collision detection
    `bvh_all_overlapping_pairs` returning deduplicated sorted `(id_a, id_b)`
    pairs matching `O(N^2)` brute force 100%.
- **2D Computational Geometry**:
  - Andrew's Monotone Chain `convex_hull` (CCW, handles collinear/duplicate/
    0-1-2 point degeneracies).
  - `polygon_signed_area`, `polygon_area`, `polygon_centroid`, and exact
    boundary-aware ray-casting `point_in_polygon` (supports concave polygons).
  - `segments_intersect`, `segment_intersection_point`,
    `distance_point_to_segment`, and Ramer-Douglas-Peucker `simplify_polyline`.

## Quick Example

```dawn
use spatial/spatial

fn nearest_point_id() -> Result[Int, spatial.SpatialError] = {
  let pts = [
    spatial.KdPoint { id = 10, x = 0.0, y = 0.0 },
    spatial.KdPoint { id = 20, x = 3.0, y = 4.0 },
    spatial.KdPoint { id = 30, x = 10.0, y = 10.0 },
  ]
  let tree = match spatial.kdtree_build(pts) {
    Err(e) -> { return Err(e) }
    Ok(t) -> t
  }
  match spatial.kdtree_nearest(tree, spatial.Point2 { x = 2.9, y = 4.1 }) {
    Some((pt, _)) -> Ok(pt.id)
    None -> Ok(-1)
  }
}
```
