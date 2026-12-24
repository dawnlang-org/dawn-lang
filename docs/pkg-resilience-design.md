# `packages/resilience` 纯 Dawn 零外部依赖分布式韧性与限流原语设计

> 状态：current

## 1. 背景与定位

HTTP/RPC 客户端、服务端网关、任务队列与 Webhook 投递循环都依赖重试退避、三态熔断器、精确限流器、舱壁并发配额与幂等去重表。若依赖宿主系统时钟与浮点运算，不仅容易在不同后端产生微小舍入漂移，也会让状态机边界测试依赖真实 `sleep` 而变慢变脆。

`packages/resilience`（公开模块 `resilience/resilience`）以零外部依赖、全显式逻辑时钟（`now_ms: Int`）、纯不可变值语义提供一套可直接嵌入任意纯 Dawn 服务与客户端的分布式韧性原语，并在 Native、JVM 与 WASI 三端产生逐位一致的结果。

## 2. 核心设计取舍

### 2.1 退避策略与无 UB 确定性 SplitMix64 抖动
- 覆盖五种策略：`Fixed`、`Linear`、`Exponential`、`FullJitter` 与 `DecorrelatedJitter`。
- **防 64 位位移溢出**：指数退避不采用 `base << attempt`，而采用逐次加倍并在 `cap > max_delay_ms / 2` 时直接饱和截断至 `max_delay_ms`，即使 `attempt = 60` 甚至更大也绝不溢出。
- **UB-free 32 位肢 SplitMix64**：Native ASan/UBSan 门禁对有符号 64 位溢出敏感；通过 32 位高低肢（`hi`/`lo`）实现无符号 64 位回绕加乘，既在 C UBSan 下零未定义行为，又保证 Native 与 JVM 对相同 `(policy, seed)` 产出逐位相同的抖动序列。

### 2.2 三态熔断器（`CircuitBreaker`）
- 维护 `CbClosed`、`CbOpen`、`CbHalfOpen` 三态与可观测统计快照 `CbStats`。
- `cb_state` 与 `cb_allow` 根据显式 `now_ms` 判断冷却到期（`now_ms - opened_at_ms >= open_timeout_ms`），到期后自动进入 `CbHalfOpen` 并严格将半开并发探针数限制在 `half_open_max_probes` 内。
- `CbHalfOpen` 下任意一次失败立即重开为 `CbOpen` 并刷新 `opened_at_ms = now_ms`；连续成功达 `success_threshold` 才恢复 `CbClosed`。

### 2.3 零浮点漂移的精确整数限流器
- **`TokenBucket`**：使用精确有理数缩放整数表示令牌余额（`1 token = refill_period_ms` 缩放单位）。每经过 1 ms 恰好增加 `refill_tokens` 缩放单位，即使面对 `3 / 1000` 这类无限循环小数速率也零浮点漂移；拒绝时通过向上取整 `(deficit + refill_tokens - 1) / refill_tokens` 返回精确 `retry_after_ms`，对 `cost <= 0` 或 `cost > capacity` 的不可能请求返回 `-1` 显式拒绝。
- **`SlidingWindowLimiter`**：记录窗口内通过的时间戳序列，按 `now_ms - t < window_ms` 精确淘汰过期条目，满载时依据最旧活跃时间戳给出精确 `retry_after_ms`。

### 2.4 舱壁（`Bulkhead`）与有界幂等去重表（`IdempotencyStore`）
- `Bulkhead` 严格守卫 `0 <= in_flight <= max_concurrent`，对 `in_flight == 0` 的过度释放 fail-closed 返回错误。
- `IdempotencyStore` 区分 `IdemNew`、`IdemInFlight` 与 `IdemCompleted(response)`，支持失败中止重跑（`idem_abort`）、TTL 过期后重新执行以及 `max_keys` 上界保护（先清理过期条目，仍满时优先驱逐最早完成条目，再按时间戳与序号确定性驱逐）。

## 3. 验证与契约

包内单测覆盖全部 5 种退避曲线与 `attempt = 60` 零溢出、熔断器完整闭环、`TokenBucket` 非有限小数速率精确零漂移与 `retry_after_ms`、`SlidingWindowLimiter` 滑出边界、`Bulkhead` 过度释放负控、`IdempotencyStore` 进行中拦截/缓存命中/中止重跑/TTL 过期/`max_keys` 驱逐，以及全部非法参数 fail-closed 负控；Native、JVM 与 ASan+UBSan+LSan 三端全量通过，并与 `site/java-metadata.lock.json` 及 `scripts/native-cli-contract/doc_metadata.py` 完成 26 包逐字节文档元数据对拍。

## 4. 不做的（理由）

- **不内置墙钟调用或 `sleep` 重试循环**：将等待与并发原语留给调用方（例如纤程、事件循环或 HTTP 客户端），避免把 `!io` 副作用绑死在纯算法层，保持状态机 100% 确定性可测。
- **不做跨进程共享存储后端（如 Redis）**：分布式状态同步依赖具体网络与部署拓扑，应由上层业务在持久化或缓存客户端之上组合本包纯逻辑语义，不在零依赖基础包引入网络或存储依赖。
