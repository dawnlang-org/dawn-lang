# raft

Pure-Dawn, zero-dependency, sans-I/O Raft consensus engine (Ongaro & Ousterhout
2014 plus Dissertation Section 9.6 Pre-Vote) with a built-in deterministic
multi-node cluster simulator (`raft/raft`).

## Features

- **Pure sans-I/O state machine (`RaftNode`)**: driven exclusively by logical
  ticks (`node_tick`), inbound RPC delivery (`node_step`), client proposals
  (`node_propose`), and log compaction (`node_compact_log`). Emits explicit
  `RaftAction` values (`SendMsg`, `CommitEntries`, `PersistState`,
  `InstallSnapshotAction`) with zero hidden network, timer, or disk side
  effects.
- **Full Raft safety invariants**:
  - Election Safety with strict log up-to-date comparison.
  - Pre-Vote (Section 9.6): partitioned minorities probe reachability without
    bumping `current_term`, preventing disruption to a healthy leader on heal.
  - Figure 8 Commit Safety: leaders only advance `commit_index` by quorum
    replication of entries from `current_term`, indirectly committing older
    entries.
  - Log Matching, fast conflict rollback (`conflict_term` / `conflict_index`),
    and automatic `InstallSnapshot` fallback when `next_index` trails behind
    a compacted snapshot.
- **Deterministic cluster simulator (`ClusterSim`)**: supports asymmetric
  network partitions (`sim_partition`, `sim_heal`), message drops
  (`sim_drop_next`), step-by-step delivery, log compaction, and continuous
  checking of Election Safety, Log Matching, and State Machine Safety via
  `sim_check_invariants`.

## Quick Example

```dawn
use std/bytes
use std/io
use raft/raft

pub fn main() -> Unit !io = {
  let sim0 = match raft.sim_new([1, 2, 3, 4, 5], 10, 3, true) {
    Ok(s) -> s
    Err(_) -> panic("invalid raft config")
  }
  let sim1 = raft.sim_step_rounds(sim0, 20)
  let sim2 = match raft.sim_propose(sim1, bytes.utf8("set x=42")) {
    Ok(s) -> raft.sim_step_rounds(s, 6)
    Err(_) -> panic("propose failed")
  }
  match raft.sim_check_invariants(sim2) {
    Ok(_) -> {
      let lid = match raft.sim_leader_id(sim2) {
        Some(id) -> id
        None -> 0
      }
      io.println("leader=${lid} invariants=ok")
    }
    Err(msg) -> panic(msg)
  }
}
```
