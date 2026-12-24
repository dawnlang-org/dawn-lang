# packages/fsm

Pure-Dawn deterministic finite state machine, static reachability/dead-end
analyzer, event-sourced runtime with time-travel replay, declarative DAG
workflow scheduler, and Mermaid/Graphviz DOT exporters. Zero external
dependencies, zero C FFI, and deterministic behavior across Native, JVM, and
WASI backends.

## Features

- **Validated Deterministic State Machine (`StateMachine`, `compile_machine`)**:
  - `Transition`, `MachineDef`, `MachineReport`, `FsmErrorKind`, `FsmError`, and opaque `StateMachine` constructible only via `compile_machine`.
  - Fail-closed validation rejecting empty state sets, duplicate state names, invalid initial/terminal states, undefined transition endpoints, empty events, and ambiguous duplicate `(from, event)` edges.
  - `analyze_machine(m)` BFS static analysis reporting all unreachable island states and all non-terminal dead-end states.
  - `allowed_events`, `can_fire`, and `next_state`.
- **Event-Sourced Runtime & Time-Travel Replay (`FsmInstance`)**:
  - `AuditEntry(seq, from, event, to, note)` and `FsmInstance(current, history)`.
  - `fsm_start`, `fsm_fire`, `fsm_fire_guarded` (rejecting false guards with `GuardRejected` while leaving state intact), `fsm_replay`, `fsm_state_at` (exact historical state reconstruction for any `0..len(history)`), and `fsm_is_terminal`.
- **Declarative DAG Workflow Scheduler (`Workflow`)**:
  - `TaskStatus` (`Pending`, `Running`, `Succeeded`, `Failed`, `Skipped`), `TaskDef`, `WorkflowSummary`, and opaque `Workflow`.
  - `workflow_new` validates duplicate tasks, unknown dependencies, and dependency cycles via Kahn's topological sort fail-closed.
  - `workflow_ready_tasks` (lexicographically sorted runnable tasks), `workflow_start`, `workflow_succeed`, `workflow_fail` (automatically cascading `Skipped` across all transitive downstream dependents), `workflow_status`, `workflow_is_done`, and `workflow_summary`.
- **Graph Exporters**:
  - `to_mermaid(m)` generating standard `stateDiagram-v2` diagrams and `to_dot(m)` generating safely escaped Graphviz `digraph` output.

## Quick Example

```dawn
use fsm.{
  MachineDef, Transition, compile_machine, fsm_fire, fsm_start, fsm_state_at,
  to_mermaid,
}

pub fn demo() -> Result[(String, String, String), fsm.FsmError] = {
  let m = compile_machine(MachineDef {
    initial = "created",
    states = ["created", "paid", "shipped"],
    terminal_states = ["shipped"],
    transitions = [
      Transition { from = "created", event = "pay", to = "paid", guard_label = None },
      Transition { from = "paid", event = "ship", to = "shipped", guard_label = None },
    ],
  })?
  let i1 = fsm_fire(m, fsm_start(m), "pay", "tx-1")?
  let i2 = fsm_fire(m, i1, "ship", "pkg-9")?
  let at1 = fsm_state_at(m, i2, 1)?
  Ok((i2.current, at1, to_mermaid(m)))
}
```
