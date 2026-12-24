# opt

Pure-Dawn, zero-dependency numerical optimization and operations research library
implementing Two-Phase Simplex linear programming with Bland's anti-cycling
rule, Brent's 1D root-finder, Golden-Section 1D minimization, Nelder-Mead
derivative-free simplex optimization, and BFGS quasi-Newton minimization with
Armijo backtracking line search.

Why this package exists. Resource allocation, curve fitting, calibration,
equation solving, and black-box parameter tuning are recurring workloads across
scientific computing, scheduling, and ML infrastructure. `packages/opt`
provides numerically robust, fail-closed solvers in 100% pure Dawn with
identical behavior across Native, JVM, and WASI targets and zero external C or
LAPACK dependencies.

## Features

- **Linear Programming (`solve_lp`)**: Two-Phase Simplex over `x_i >= 0` with
  `Minimize`/`Maximize`, mixed `Le`/`Ge`/`Eq` constraints, automatic handling
  of negative right-hand sides, Phase I feasibility detection (`LpInfeasible`),
  exact Bland's Rule (smallest entering index + smallest leaving basic index)
  to prevent degeneracy cycling, and unboundedness detection (`LpUnbounded`).
- **1D Solvers**:
  - `brent_root`: Brent's (1973) safeguarded inverse quadratic / secant /
    bisection root-finder with strict opposite-sign bracket enforcement.
  - `golden_minimize`: Golden-Section unimodal 1D minimizer reusing one
    evaluation per iteration.
- **Unconstrained Multidimensional Optimization**:
  - `nelder_mead`: Full derivative-free simplex method (reflection, expansion,
    outside/inside contraction, and shrink) for non-smooth or black-box
    objectives.
  - `bfgs` / `numerical_gradient` / `bfgs_finite_diff`: Symmetric rank-2
    inverse-Hessian BFGS with Armijo backtracking line search, strict curvature
    guard (`s^T y > 1e-12`) with automatic identity reset, and central-difference
    gradients.
- **Fail-Closed Validation**: Rejects empty dimensions, mismatched constraint
  lengths, non-finite (`NaN`/`Infinity`) inputs or objective values, same-sign
  root brackets, and non-positive tolerances or iteration limits.

## Quick Example

```dawn
use opt/opt.{
  Le,
  LpConstraint,
  LpOptimal,
  LpProblem,
  Maximize,
  OptError,
  bfgs_finite_diff,
  solve_lp,
}

pub fn opt_demo() -> Result[String, OptError] = {
  let lp = LpProblem {
    sense = Maximize,
    objective = [3.0, 2.0],
    constraints = [
      LpConstraint { coeffs = [1.0, 1.0], op = Le, rhs = 4.0 },
      LpConstraint { coeffs = [2.0, 1.0], op = Le, rhs = 5.0 },
    ],
  }
  let lp_obj = match solve_lp(lp, 100)? {
    LpOptimal(x = _, objective = v, iterations = _) -> v
    _ -> 0.0
  }
  let res = bfgs_finite_diff(
    p => (1.0 - p[0]) * (1.0 - p[0]) + 100.0 * (p[1] - p[0] * p[0]) * (p[1] - p[0] * p[0]),
    [-1.2, 1.0],
    1e-7,
    200,
  )?
  Ok("${lp_obj} ${res.converged}")
}
```

## Non-Goals

Mixed-integer linear programming (MIP / branch-and-bound), interior-point
barrier solvers, and constrained nonlinear SQP are intentionally excluded so
`packages/opt` stays compact, deterministic, and zero-dependency.
