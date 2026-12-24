# packages/expr

Pure-Dawn sandboxed CEL-style expression and policy rule evaluation engine for
RBAC/ABAC authorization, feature flags, alert predicates, and request routing.
Zero external dependencies, zero C FFI, deterministic fuel-bounded execution,
and identical behavior across Native, JVM, and WASI backends.

## Features

- **Pratt operator-precedence parser (`parse_expr`, `parse_expr_with_depth`)**:
  - Literals: `null`, `true`/`false`, signed 64-bit integers with overflow checks, finite IEEE-754 floats, double- and single-quoted strings with full escape sequences (`\n`, `\r`, `\t`, `\\`, `\"`, `\'`, `\0`, `\uXXXX`, `\UXXXXXXXX`), lists `[a, b]`, and maps `{"k": v}` (rejecting duplicate keys).
  - Complete operator precedence: member access `a.b`, index `a[i]`, function/method calls `f(x)` / `s.contains("x")`, unary `-`/`!`, `*`/`/`/`%`, `+`/`-`, `<`/`<=`/`>`/`>=`/`in`, `==`/`!=`, short-circuit `&&` and `||`, right-associative ternary `cond ? a : b`, and read-only lexical bindings `let x = e1; e2`.
  - Exact 1-based `line:col` diagnostics (`ExprError`) and parse-time AST nesting depth guards.
- **Static dependency analysis (`free_variables`)**:
  - Extracts all distinct free context variable names referenced by a compiled `Expr`, respecting `let` and comprehension binder shadowing for policy pre-validation and index pruning.
- **Fuel-bounded sandboxed evaluator (`eval_expr`, `eval_expr_with`, `eval_source`, `eval_bool`)**:
  - Strictly enforces `EvalLimits` (`max_steps`, `max_depth`, `max_string_bytes`, `max_list_len`) with zero side effects and zero unbounded loops.
  - Built-in safe functions and receiver methods:
    - General: `len`, `has`, `type_of`, `coalesce`, `min`, `max`, `abs`, `clamp`, `int`, `float`, `string`.
    - String: `contains`, `starts_with`, `ends_with`, `lower`, `upper`, `trim`, `split`, `join`, `replace`.
    - CEL comprehensions (both `all(xs, x, pred)` and `xs.all(x, pred)` forms): `all`, `exists`, `filter`, `map`, charged against `max_steps`.
  - Fail-closed runtime safety: division/modulo by zero, integer overflow (`INT64_MIN / -1`, `+`, `-`, `*`, `abs`), `NaN`/`Inf`, out-of-bounds indices, missing variables/fields, type mismatches, and string/list expansion bombs all return structured `ExprError` values.

## Quick Example

```dawn
use expr.{Value, VBool, VInt, VString, VList, VMap, env_from, parse_expr, free_variables, eval_expr, eval_bool}

pub fn check_access() -> Result[Bool, expr.ExprError] = {
  let rule = "user.active && (user.role == 'admin' || ('billing:write' in user.scopes && req.amount <= 1000))"
  let env = env_from([
    ("user", VMap([
      ("active", VBool(true)),
      ("role", VString("operator")),
      ("scopes", VList([VString("billing:read"), VString("billing:write")])),
    ])),
    ("req", VMap([
      ("amount", VInt(450)),
    ])),
  ])
  eval_bool(rule, env)
}
```
