# packages/cache

Pure-Dawn deterministic O(1) weighted/TTL `LruCache[V]` and classical
probabilistic data structures (`BloomFilter`, `CountMinSketch`, and
`HyperLogLog`). Zero external dependencies, zero C FFI, and identical behavior
across Native, JVM, and WASI backends.

## Features

- **O(1) deterministic `LruCache[V]`**:
  - Backed by a slot-indexed doubly-linked list and persistent HAMT `Map` index (zero reference cycles, zero leaks, O(1) amortized get/put/promote/evict/remove).
  - Supports `max_entries`, optional `max_weight` byte/cost ceiling, and optional logical-clock `default_ttl_ms` / per-entry `ttl_ms` with explicit `now_ms: Int` (zero wall-clock jitter).
  - API: `CacheConfig`, `CacheStats`, `CacheError`, `new_lru`, `new_lru_with_config`, `lru_get`, `lru_peek`, `lru_put`, `lru_put_weighted`, `lru_remove`, `lru_purge_expired`, `lru_clear`, `lru_stats`, `lru_keys_mru`.
- **`BloomFilter`**:
  - Sparse 64-bit word storage with Kirsch-Mitzenmacher double hashing over explicit UB-free 64-bit XXH64 mixers (strictly 0 false negatives).
  - Automatic optimal parameter sizing via `bloom_for_rate(expected_items, fp_rate)`, plus `bloom_new`, `bloom_insert`, `bloom_might_contain`, `bloom_union`, `bloom_estimated_count`, `bloom_bit_count`, `bloom_hash_count`.
- **`CountMinSketch`**:
  - Point-frequency estimation with guaranteed upper bound (`cms_estimate >= true_count`), automatic error-bound sizing via `cms_for_error(epsilon, delta)`, `cms_new`, `cms_add` (rejecting negative deltas), `cms_estimate`, `cms_merge`, `cms_total_count`.
- **`HyperLogLog`**:
  - Configurable precision `p in 4..16` (default `p = 14`, 16,384 registers, standard error ~0.81%) with harmonic mean estimation and Linear Counting small-range correction.
  - API: `hll_new`, `hll_default`, `hll_add`, `hll_count`, `hll_merge` (bit-identical to single-stream insertion).

## Quick Example

```dawn
use cache.{
  bloom_for_rate, bloom_insert, bloom_might_contain,
  hll_add, hll_count, hll_default,
  lru_get, lru_put, new_lru,
}

pub fn demo() -> Result[(Option[String], Bool, Float), cache.CacheError] = {
  let c0 = new_lru(128)?
  let c1 = lru_put(c0, "user:1", "alice", 1000)
  let (hit, _) = lru_get(c1, "user:1", 1050)

  let bf0 = bloom_for_rate(1000, 0.01)?
  let bf1 = bloom_insert(bf0, "user:1")

  let h0 = hll_default()
  let h1 = hll_add(hll_add(h0, "a"), "b")
  Ok((hit, bloom_might_contain(bf1, "user:1"), hll_count(h1)))
}
```
