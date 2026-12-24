# crdt

Pure-Dawn, zero-dependency distributed logical clocks and state-based
Conflict-Free Replicated Data Types (CvRDTs) guaranteed to satisfy the
join-semilattice laws (commutativity, associativity, and idempotence).

## Features

- **Distributed logical clocks**:
  - `VClock` (Vector Clock): `vclock_new`, `vclock_increment`, `vclock_get`,
    `vclock_merge`, `vclock_compare` (`Equal` / `Before` / `After` /
    `Concurrent`).
  - `HlcTimestamp` (Hybrid Logical Clock, Kulkarni et al. 2014): `hlc_new`,
    `hlc_compare` (strict total order), `hlc_tick`, and `hlc_receive` with
    fail-closed maximum drift enforcement (`ClockDriftExceeded`).
- **State-based CvRDTs**:
  - `GCounter` (grow-only counter) and `PnCounter` (increment/decrement counter).
  - `LwwRegister[T]` (Last-Write-Wins register ordered by `HlcTimestamp`).
  - `MvRegister[T]` (Multi-Value Register retaining concurrent sibling values
    until causally resolved).
  - `OrSet` (Observed-Remove Set with add-wins semantics and re-add after remove).
  - `LwwMap` (LWW-Element-Set key-value map rejecting stale writes).
- **Collaborative text CRDT (`RgaText`)**:
  - Replicated Growable Array with deterministic `(clock DESC, replica DESC)`
    sibling ordering, tombstone deletion, and exact state-based merge
    convergence under arbitrary out-of-order and duplicate delivery.

## Quick Example

```dawn
use crdt/crdt

pub fn main() -> Unit !io = {
  let d0 = crdt.rga_new()
  match (
    crdt.rga_insert_at(d0, "r1", 0, "A"),
    crdt.rga_insert_at(d0, "r2", 0, "B"),
  ) {
    (Ok(da), Ok(db)) -> {
      let ab = crdt.rga_merge(da, db)
      let ba = crdt.rga_merge(db, da)
      println("converged=" ++ crdt.rga_to_string(ab) ++ " eq=${ab == ba}")
    }
    _ -> println("error")
  }
}
```
