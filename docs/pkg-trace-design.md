# `packages/trace` 纯 Dawn W3C Trace Context、分布式追踪与 OTLP JSON 导出包设计

> 状态：current（2026-12-24，对应实现：`packages/trace/src/trace.dawn`）

## 1. 背景与定位

可观测性由 Logs、Metrics 与 Traces 三大支柱构成。微服务调用链追踪、HTTP 网关透传与性能热点定位都需要一套不绑定特定运行时或外部 SDK 的 W3C Trace Context 与 OpenTelemetry 数据层。本包 `packages/trace`（模块 `trace/trace`）仅依赖 `packages/json`，在 Native 与 JVM 两端逐字节一致运行，提供协议解析、确定性追踪构建、关键路径分析、OTLP/JSON 序列化与纯 ASCII 瀑布图渲染。

## 2. 核心设计取舍

1. **严格遵循 W3C Trace Context Level 1**：
   - `parse_traceparent` 强制小写十六进制、拒绝全零 `trace_id`/`parent_id` 与版本 `ff`；版本 `00` 严格要求 55 字节，未知更高版本 `01..fe` 按 W3C 规范在校验前 55 字节与第 56 字节为 `-` 后向前兼容解析。
   - `parse_tracestate` 完整校验 `simple-key`（1..256）与 `tenant@system`（1..241 `@` 1..14）语法及值字符集（`0x20..0x7E` 禁止 `,`/`=` 且不得尾随空格），拒绝重复键与超 32 条目输入；`tracestate_set` 按规范将更新/新增条目置顶并在超 32 条时淘汰最旧尾项。
2. **无时钟/无真随机耦合的确定性 Tracer**：
   - `Tracer` 不隐式读取系统时钟或全局随机数，而是显式携带种子与 32 位分肢无符号状态（零 C 后端有符号 64 位溢出 UB），所有 `start_*`/`end_span` 接收调用方传入的纳秒时间戳，保证单测与回归基准 100% 确定性复现；`end_span` 在 `end_ns < start_ns` 时 fail-closed 报错。
   - HTTP 头传播（`extract_context`/`inject_context`）按 ASCII 大小写无关匹配 `traceparent` 与 `tracestate`，并自动合并多行 `tracestate` 头。
3. **关键路径分析、OTLP/JSON 与 ASCII 瀑布图**：
   - `trace_critical_path` 带环检测遍历父子 Span 树，返回总耗时最长的根到叶调用链。
   - `export_otlp_json` 直接经 `json/value` 与 `json/render` 构造 OpenTelemetry `ExportTraceServiceRequest` JSON（`resourceSpans -> scopeSpans -> spans`，64 位时间戳与 `intValue` 按 Protobuf JSON 规范字符串化，SpanKind 映射 `1..5`，StatusCode 映射 `0..2`）。
   - `render_waterfall` 以纯 ASCII 输出层级缩进、相对时间轴甘特条、耗时与 `[ERR]` 标记，零终端转义序列依赖。

## 3. 不做的（理由）

- 不内置 HTTP/gRPC 网络导出器、后台批量队列或自动采样调度线程，保持 Sans-I/O 纯函数核心，调用方可自由通过 `packages/web` 或 `packages/tls` 将 `export_otlp_json` 结果发送至任意 OTLP Collector。
- 不内置 Protobuf 二进制线编码，聚焦标准化且易调试的 OTLP/JSON 导出格式。
