# packages/geo

Pure-Dawn WGS-84 spherical geodesy, Geohash spatial indexing, and 2D/geographic
geometry toolkit. Zero external dependencies, zero C FFI, and deterministic
results across Native, JVM, and WASI backends.

## Features

- **Validated Coordinates, Bounding Boxes & WGS-84 Spherical Geodesy**:
  - `Coord`, `BBox`, `GeoError`, and `make_coord(lat, lon)` enforcing finite bounds `lat in [-90, 90]` and `lon in [-180, 180]`.
  - `haversine_meters(a, b)` using the IUGG/WGS-84 mean Earth radius (`6,371,008.8 m`), `initial_bearing_deg(a, b)` normalized to `[0, 360)`, `destination_point(origin, bearing_deg, distance_meters)`, and `midpoint(a, b)`.
  - `bbox_from_coords`, `bbox_contains`, `bbox_intersects`, and `bbox_expand_meters(center, radius_meters)`.
- **Geohash (Niemeyer Base32) & Exact 8-Neighbor Queries**:
  - `geohash_encode(coord, precision)` (precisions `1..12`), `geohash_decode_bbox(hash)`, and `geohash_decode_center(hash)` strictly rejecting invalid Base32 characters (`a`, `i`, `l`, `o`), empty strings, and out-of-range precisions.
  - `geohash_neighbors(hash)` returning all 8 adjacent same-precision Geohash cells (`[N, NE, E, SE, S, SW, W, NW]`) via exact integer grid arithmetic with antimeridian wraparound.
- **Geographic & Planar Geometry**:
  - `point_in_polygon(pt, ring)` ray-casting test supporting convex and concave polygons as well as boundary vertices and edges.
  - `polygon_area_sq_meters(ring)` spherical polygon area estimation via Chamberlain-Duquette integration.
  - `simplify_polyline(points, tolerance_meters)` Ramer-Douglas-Peucker trajectory simplification preserving endpoints and rejecting negative tolerances fail-closed.

## Quick Example

```dawn
use geo.{
  destination_point, geohash_encode, geohash_neighbors, haversine_meters,
  make_coord,
}

pub fn demo() -> Result[(Float, String, List[String]), geo.GeoError] = {
  let beijing = make_coord(39.9042, 116.4074)?
  let shanghai = make_coord(31.2304, 121.4737)?
  let dist = haversine_meters(beijing, shanghai)
  let hash = geohash_encode(beijing, 7)?
  let nbrs = geohash_neighbors(hash)?
  let _ = destination_point(beijing, 90.0, 1000.0)?
  Ok((dist, hash, nbrs))
}
```
