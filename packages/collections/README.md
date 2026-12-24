# packages/collections

Pure-Dawn zero-dependency advanced collection library providing four
high-frequency general-purpose data structures beyond `std`'s `List` and `Map`:
ordered `BTreeMap[K, V]`, generic binary-heap `PriorityQueue[T]`,
circular-buffer `Deque[T]`, and Unicode prefix `Trie[V]`. Zero external
dependencies, zero C FFI, and identical behavior across Native, JVM, and WASI
backends.

## Features

- **Ordered `BTreeMap[K, V]` (minimum degree 4, comparator-parameterized)**:
  - `btree_new`, `btree_len`, `btree_is_empty`, `btree_get`, `btree_contains`,
    `btree_insert` (returns previous value), `btree_remove` (with full sibling
    borrow, merge, and root-shrink invariant preservation), `btree_min`,
    `btree_max`, `btree_floor` (greatest `<= key`), `btree_ceiling` (least
    `>= key`), `btree_range(m, lo, hi)` (pruned closed-interval scan), and
    `btree_entries`.
- **Generic Binary-Heap `PriorityQueue[T]`**:
  - `pq_new`, `pq_from_list` (O(n) Floyd bottom-up heapify), `pq_len`,
    `pq_is_empty`, `pq_peek`, `pq_push`, `pq_pop`, `pq_into_sorted_list`.
- **Circular-Buffer `Deque[T]` (power-of-two capacity, automatic 2x growth)**:
  - Amortized O(1) `deque_new`, `deque_len`, `deque_is_empty`,
    `deque_push_front`, `deque_push_back`, `deque_pop_front`, `deque_pop_back`,
    `deque_peek_front`, `deque_peek_back`, `deque_get`, `deque_to_list`.
- **Unicode Prefix `Trie[V]`**:
  - `trie_new`, `trie_len`, `trie_is_empty`, `trie_insert`, `trie_get`,
    `trie_contains`, `trie_remove` (prunes empty trailing branches),
    `trie_has_prefix`, `trie_keys_with_prefix` (deterministic sorted order),
    `trie_longest_prefix_match`, and `trie_node_count`.

## Quick Example

```dawn
use collections.{btree_new, btree_insert, btree_range, trie_new, trie_insert, trie_longest_prefix_match}

pub fn demo() -> List[(Int, String)] = {
  let m0 = btree_new((a: Int, b: Int) => cmp(a, b))
  let (_, m1) = btree_insert(m0, 20, "twenty")
  let (_, m2) = btree_insert(m1, 10, "ten")
  let (_, m3) = btree_insert(m2, 30, "thirty")
  btree_range(m3, 10, 25)
}
```
