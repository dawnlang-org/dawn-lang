# 共享核心服务基础包（Wave B2/B3）设计文档索引

> 状态：current（Wave B2/B3 共享核心基础设施包（log、trace、validate、jose、authz、resilience、kv）设计文档分片索引。）

| 文档 | 状态 | 说明 |
|---|---|---|
| [pkg-log-design.md](../pkg-log-design.md) | current | 纯 Dawn 零依赖结构化日志与 Prometheus/OpenMetrics v0.0.4 指标基础包 `packages/log`（`log/log`）：提供 `Logfmt` 与 RFC 8259 `JSON Lines` 日志引擎（分层过滤、`with_fields` 上下文继承覆盖、大小写无关敏感键自动脱敏、防 CRLF/控制字符日志注入、`LogBuffer` 与 `!io` `emit_stderr`）及 fail-closed `Counter`/`Gauge`/`Histogram` 注册表与确定性 `/metrics` 文本导出，Native/JVM/ASan 全绿。 |
