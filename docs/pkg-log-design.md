# `packages/log` 纯 Dawn 零依赖结构化日志与 Prometheus 指标基础包设计

> 状态：current（2026-12-24）

## 1. 背景与目标

服务端应用（Web API、推理服务、存储网关）与命令行工具均需要统一的结构化日志（`Logfmt` / `JSON Lines`）和标准 Prometheus `/metrics` 指标导出能力。此前生态缺少零外部依赖、天然防日志注入且可在 Native/JVM/WASI 纯函数确定性测试的可观测性基础包。

`packages/log`（模块 `log/log`）以 100% 纯 Dawn、零外部依赖、零 C FFI 提供结构化日志引擎与 Prometheus / OpenMetrics v0.0.4 指标注册表，三端行为完全一致。

## 2. 核心设计

### 2.1 结构化日志引擎

- **分级与上下文派生**：定义 `Level`（`Trace`/`Debug`/`Info`/`Warn`/`Error`）、`FieldVal`（`FStr`/`FInt`/`FFloat`/`FBool`/`FNull`）、`Field`、`LogFormat`（`FmtLogfmt`/`FmtJson`）、`LogEntry`、`LoggerConfig` 与 `Logger`。`with_fields` 派生不可变子 Logger，调用点字段按首次出现序覆盖上下文同名字段，低于 `min_level` 的日志直接返回 `None`。
- **自动脱敏与防注入**：`default_redacted_keys()` 内置 `password`、`token`、`secret`、`authorization`、`api_key`、`cookie` 等大小写无关脱敏键并支持 `with_redacted_keys` 扩展，命中后统一替换为 `"[REDACTED]"`。`format_logfmt` 清洗键名中的空白/控制字符并按需加引号转义 `\n`/`\r`/`\"`/`\\` 与其余控制码；`format_json_line` 输出严格 RFC 8259 单行 JSON，将 `NaN`/`+/-Inf` 安全落为 `null`，彻底杜绝 CRLF 日志注入。
- **纯函数收集与 `!io` 写出**：提供 `LogBuffer`（`new_log_buffer`、`log_to_buffer`）供纯函数单元测试收集日志，同时提供 `emit_stderr` 在 `!io` 边界按行写出至标准错误。

### 2.2 Prometheus / OpenMetrics v0.0.4 指标注册表

- **Fail-Closed 命名与语义校验**：
  - 指标名严格校验 `[a-zA-Z_:][a-zA-Z0-9_:]*`，标签名严格校验 `[a-zA-Z_][a-zA-Z0-9_]*` 并拒绝保留前缀 `__*`，直方图额外拒绝保留标签 `le`；
  - 拒绝同名重复注册、跨类型冲突（含直方图派生后缀 `_bucket`/`_sum`/`_count` 冲突）、调用时缺失/多余/重复标签；
  - Counter 严格拒绝负增量与非有限浮点；Gauge 拒绝 `NaN`；Histogram 拒绝空桶、非有限或非严格递增桶边界以及非有限观测值。
- **确定性 `/metrics` 导出（`render_prometheus`）**：按指标名与规范标签键升序排列，每个指标仅输出一次 `# HELP` 与 `# TYPE` 声明，标签值严格转义 `\\`、`\"`、`\n`，直方图精确累加各分桶与 `+Inf` 计数及 `_sum`/`_count`。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- Native `./bin/dawn test packages/log`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/log` 与 ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/log`，0 泄漏）全部通过；
- `./bin/dawn fmt packages/log --check`、`./bin/dawn test site`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、25 包清单锁（`site/java-metadata.lock.json` 与 `scripts/native-cli-contract/doc_metadata.py`）与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不内置全局可变单例 Logger / 全局指标注册表**：显式传递不可变 `Logger` 与 `MetricsRegistry` 契合 Dawn 显式效应与无隐式共享可变状态的设计原则，并发安全且单测零交叉污染。
- **不绑定特定时钟实现或 HTTP 服务器**：时间戳作为字符串参数传入，`/metrics` 输出为纯 `String`，可无缝接入任意 `packages/web` 路由或 CLI 诊断输出，同时保持零额外包依赖。
- **不引入异步后台刷盘线程或日志轮转**：日志轮转与采集由进程管理器或外围守护进程处理，语言基础包专注于零注入格式化与标准指标导出。
