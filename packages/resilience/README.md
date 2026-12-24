# resilience

Pure-Dawn, zero-dependency distributed resilience and rate-limiting primitives driven by explicit logical clocks (`now_ms`) with zero floating-point drift.

## Overview

`resilience/resilience` provides deterministic, immutable state machines suitable for HTTP/RPC clients, API gateways, worker queues, and webhook delivery loops across Native, JVM, and WASI targets:

- **Retry and Backoff**: `BackoffKind` (`Fixed`, `Linear`, `Exponential`, `FullJitter`, `DecorrelatedJitter`), overflow-safe `retry_delay_ms` (with UB-free SplitMix64 jitter), `retry_schedule`, and fail-closed `validate_retry_policy`.
- **Three-State Circuit Breaker**: `CircuitBreaker` (`CbClosed`, `CbOpen`, `CbHalfOpen`) with configurable failure/success thresholds, open cooldown timeout, half-open probe concurrency limit, and counters (`CbStats`).
- **Exact Integer Rate Limiters**:
  - `TokenBucket`: rational scaled-integer refill with zero floating-point drift, burst support, and exact `retry_after_ms`.
  - `SlidingWindowLimiter`: exact timestamp-window eviction and `retry_after_ms`.
- **Bulkhead**: `Bulkhead` concurrency quota with fail-closed over-release protection.
- **Idempotency Store**: `IdempotencyStore` deduplication table (`IdemNew`, `IdemInFlight`, `IdemCompleted`) with TTL expiration, abort-for-retry, and bounded `max_keys` eviction.

## Example

```dawn
use resilience/resilience

let policy = RetryPolicy {
  max_attempts = 4,
  base_delay_ms = 100,
  max_delay_ms = 2000,
  backoff = FullJitter,
}
let schedule = resilience.retry_schedule(policy, seed = 42)
```
