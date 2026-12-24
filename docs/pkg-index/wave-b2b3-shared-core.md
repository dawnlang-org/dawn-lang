# 共享核心服务基础包（Wave B2/B3）设计文档索引

> 状态：current（Wave B2/B3 共享核心基础设施包（log、trace、validate、jose、authz、resilience、kv）设计文档分片索引。）

| 文档 | 状态 | 说明 |
|---|---|---|
| [pkg-log-design.md](../pkg-log-design.md) | current | 纯 Dawn 零依赖结构化日志与 Prometheus/OpenMetrics v0.0.4 指标基础包 `packages/log`（`log/log`）：提供 `Logfmt` 与 RFC 8259 `JSON Lines` 日志引擎（分层过滤、`with_fields` 上下文继承覆盖、大小写无关敏感键自动脱敏、防 CRLF/控制字符日志注入、`LogBuffer` 与 `!io` `emit_stderr`）及 fail-closed `Counter`/`Gauge`/`Histogram` 注册表与确定性 `/metrics` 文本导出，Native/JVM/ASan 全绿。 |
| [pkg-trace-design.md](../pkg-trace-design.md) | current | 纯 Dawn W3C Trace Context、分布式追踪与 OTLP/JSON 导出包 `packages/trace`（`trace/trace`）：仅依赖 `packages/json`，严格遵循 W3C Trace Context Level 1 编解码 `traceparent`/`tracestate`（含向前兼容、32 条淘汰与全零/大写拒收），提供确定性零 UB Tracer、HTTP 头传播、关键路径分析、OpenTelemetry OTLP/JSON 导出与纯 ASCII 甘特瀑布图渲染，Native/JVM/ASan 全绿。 |
| [pkg-validate-design.md](../pkg-validate-design.md) | current | 纯 Dawn 零 C 组合式数据校验、规范化转换与全路径报错收集包 `packages/validate`（`validate/validate`，仅依赖 `json`）：提供 Zod/Pydantic 风格组合构建器、RFC 6901 JSON Pointer 单次全量报错汇总（`issues_to_json` 直连 HTTP 422）、`StrictKeys`/`StripKeys`/`PassthroughKeys` 未知键策略、6 种内置格式与无溢出安全类型转换、`v_discriminated_union`/`v_refine` 跨字段不变量以及 `ValidateLimits` 防炸弹护栏，Native/JVM/ASan 全绿。 |
| [pkg-jose-design.md](../pkg-jose-design.md) | current | 纯 Dawn 零 C JOSE 认证基础包 `packages/jose`（`jose/jose`）：完整实现 RFC 4648 严格无填充 Base64URL、RFC 7515 JWS（`HS256`/`HS512`/`EdDSA`）、RFC 7517 JWK/JWKS `kid` 轮换查找、RFC 7638 SHA-256 Thumbprint、RFC 7519 JWT 签发校验及 RFC 8037 Appendix A.1-A.5 逐字符官方向量对拍，构造级杜绝 `alg=none` 与算法混淆攻击，Native/JVM/ASan 全绿。 |
| [pkg-authz-design.md](../pkg-authz-design.md) | current | 纯 Dawn 零依赖 RBAC / ABAC / Google Zanzibar ReBAC 统一授权与审计解释包 `packages/authz`（`authz/authz`）：强制 Default-Deny 与 Explicit-Deny-Wins 裁决，支持配置期 DFS 检环的分层 RBAC、线性时间 `*`/`**` 路径通配、完整 ABAC 属性条件以及支持嵌套用户集、`ImpliedBy` 蕴含、`TupleToUserset` 父对象继承、防环深度限额与可读 `proof_trace` 的 Zanzibar 图引擎，Native/JVM/ASan 全绿。 |
| [pkg-resilience-design.md](../pkg-resilience-design.md) | current | `packages/resilience` 纯 Dawn 零外部依赖分布式韧性与限流原语设计。 |
| [pkg-kv-design.md](../pkg-kv-design.md) | current | 纯 Dawn 零 C 崩溃安全嵌入式键值存储包 `packages/kv`（`kv/kv`）：基于 `!Fs` 与 `inflate/crc32` 实现 `"DWNK"` v1 CRC-32 帧保护追加 WAL 日志、单帧原子 `WriteBatch`、断电尾帧自动截断恢复（记录 `recovered_truncated_bytes`）、中部损坏与超限记录 fail-closed 拒开、无符号字节序有序前缀扫描与回读校验原子 `kv_compact` 空间回收，Native/JVM/ASan 全绿。 |
