# authz

Pure-Dawn, zero-dependency unified authorization and auditable decision engine
combining Hierarchical RBAC, ABAC attribute conditions, AWS/K8s-style wildcard
policies, and a Google Zanzibar-style ReBAC relationship graph evaluator.

Why this package exists. Backend services, multi-tenant APIs, and document
stores routinely need both policy-based access control (roles + attribute rules
with Default-Deny and Explicit-Deny-Wins) and fine-grained relationship-based
access control (nested groups, role implication hierarchies, and folder/parent
inheritance) with human-auditable proof traces. `packages/authz` implements all
three paradigms in 100% pure Dawn with zero external dependencies and identical
behavior across Native, JVM, and WASI targets.

## Core Security Invariants

- **Default Deny**: Requests with no matching `Allow` policy are always denied.
- **Explicit Deny Wins**: Any matching `Deny` policy overrides all `Allow`
  policies and records the exact denying rule IDs in `Decision`.
- **Fail-Closed Validation**: Role inheritance cycles (`add_role_inheritance`),
  empty identifiers, duplicate rule IDs, invalid `max_depth <= 0`, and
  malformed integer attributes never crash or erroneously allow access.
- **Cycle-Safe ReBAC Traversal**: Zanzibar `rebac_check` and
  `rebac_list_objects` guard every graph hop with a visited set and `max_depth`
  ceiling, terminating safely on cyclic groups while returning a readable
  `proof_trace`.

## Quick Example

```dawn
use std/map
use authz/authz.{
  Allow,
  AttrEq,
  AttrEqAttr,
  AuthzError,
  Deny,
  PolicyRule,
  add_role_inheritance,
  assign_subject_role,
  bind_role_policy,
  decision_is_allowed,
  make_request,
  rbac_evaluate,
  rbac_new,
}

pub fn rbac_demo() -> Result[Bool, AuthzError] = {
  let e0 = add_role_inheritance(rbac_new(), "maintainer", "viewer")?
  let e1 = bind_role_policy(
    e0,
    "viewer",
    PolicyRule {
      id = "allow-docs-read",
      rule_effect = Allow,
      actions = ["docs:read"],
      resources = ["projects/*/docs/**"],
      conditions = [
        AttrEq(key = "env.mfa", value = "true"),
        AttrEqAttr(left_key = "subject.tenant", right_key = "resource.tenant"),
      ],
    },
  )?
  let e2 = bind_role_policy(
    e1,
    "maintainer",
    PolicyRule {
      id = "deny-secret",
      rule_effect = Deny,
      actions = ["*"],
      resources = ["projects/*/docs/secret/**"],
      conditions = [],
    },
  )?
  let engine = assign_subject_role(e2, "alice", "maintainer")?
  let req = make_request(
    "alice",
    "docs:read",
    "projects/dawn/docs/guide/intro",
    map.from([("tenant", "acme")]),
    map.from([("tenant", "acme")]),
    map.from([("mfa", "true")]),
  )
  Ok(decision_is_allowed(rbac_evaluate(engine, req)))
}
```

## Non-Goals

External database/KV storage adapters (SQLite, Redis, Postgres) and distributed
Zookie consistency tokens are intentionally excluded so `packages/authz` stays
a pure, deterministic, zero-dependency policy and graph evaluation core.
