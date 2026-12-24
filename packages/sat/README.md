# sat

Pure-Dawn, zero-dependency MiniSat-style CDCL (Conflict-Driven Clause Learning)
Boolean satisfiability solver, DIMACS CNF codec, independent model verifier,
and high-level constraint modeling encoders.

## Features

- **CDCL solver engine (`std/mem` flat arenas, pure public API)**:
  - 2-Watched Literals (2WL) unit propagation (BCP) with zero-allocation watch
    relinking.
  - 1-UIP (First Unique Implication Point) conflict analysis with
    non-chronological backjumping.
  - VSIDS variable activity heuristic with decay/rescaling, phase saving, and
    Luby restart schedules.
  - Incremental assumption solving (`solve_with_assumptions`) and bounded
    conflict/decision budgets (`SolveLimits`) returning `Unknown` cleanly on
    limit exhaustion.
  - Independent `verify_model(formula, model)` checking every original clause.
- **DIMACS CNF codec**: `parse_dimacs` and `format_dimacs` supporting `c`
  comment lines, `p cnf <nvars> <nclauses>`, multi-line clauses, and strict
  bounds/token validation.
- **Constraint encoders**: linear `O(n)` Sinz sequential counter
  `encode_at_most_one` and `encode_exactly_one`, plus `encode_implies`,
  `encode_iff`, `encode_xor`, `encode_and`, and `encode_or`.

## Quick Example

```dawn
use sat/sat

pub fn main() -> Unit !io = {
  let cnf = "c simple 3-var instance\np cnf 3 3\n1 2 0\n-1 3 0\n-2 -3 0\n"
  match sat.parse_dimacs(cnf) {
    Err(e) -> println(sat.format_error(e))
    Ok(f) ->
      match sat.solve(f) {
        Ok(sat.Sat(model, stats)) ->
          println("SAT valid=${sat.verify_model(f, model)} conflicts=${stats.conflicts}")
        Ok(sat.Unsat(stats)) -> println("UNSAT conflicts=${stats.conflicts}")
        Ok(sat.Unknown(stats)) -> println("UNKNOWN conflicts=${stats.conflicts}")
        Err(e) -> println(sat.format_error(e))
      }
  }
}
```
