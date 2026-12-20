# `packages/web` 原生流式 Chunked / SSE 与协作式 HTTP/1.1 Keep-Alive 客户端设计

> 状态：current（Phase 1C 已落地；服务端 Keep-Alive 反应堆基础见 [web-reactor-server-design.md](web-reactor-server-design.md)）

## 1. 背景与目标

`web/reactor_server`（Phase 1B-2）交付了基于 `std/net` `epoll` 与用户态 `ctl` 纤程的原生 HTTP/1.1 Keep-Alive 服务器，但两个现实生产场景仍缺直接支持：

1. **服务端实时推送流（Chunked / SSE）**：既有 `BodySource` 是面向 `!io` 的拉取接口，无法在写出间隙协作式调用 `Timer`（心跳）、`Net`（上游代理/转发）或 `Fiber`（调度让出）；实时聊天推送、WebDAV 流式应答与 OpenAI 兼容 `/v1/chat/completions` 逐 token SSE 流需要推式写出接口，每块立即刷新到套接字、零整包缓冲、客户端中途断连时立即终止并归还 `max_connections` 槽位与 fd。
2. **原生协作式 HTTP/1.1 Keep-Alive 客户端**：纯 Dawn 服务间调用、反代与端到端流式消费需要不依赖 `use java`、零 `async/await` 染色的 HTTP/1.1 客户端，支持 TCP 与 Unix 套接字、标准方法与自定义头、`Content-Length` 与 `Transfer-Encoding: chunked` 解码、SSE 逐事件流式回调、Keep-Alive 连接池复用，以及通过 `with_timeout` / `discard(k)` 实现的连接/读/总超时结构化取消。

## 2. 架构与零破坏约束

- **零破坏既有 API 与锚点**：不改动 `web/types.dawn` 的 `ResponseBody`、`web/exchange.dawn`（保留全部 `web-exchange-contract` 变异锚点）、`web/router.dawn` 或 `packages/web-jvm/`；原有 `serve_tcp` / `start_tcp` / `run_tcp` / `serve_unix` / `start_unix` / `run_unix` 签名与行为 100% 不变。
- **三个协作模块**：
  1. `web/sse`（`packages/web/src/sse.dawn`）：
     - `SseEvent`（`event`、`data`、`id`、`retry_ms`）与 WHATWG EventSource 线编码（`format_sse_event`、`format_sse_comment`），多行 `data` 自动逐行前缀 `data: `，拒绝 `event`/`id` 中的 `\r`/`\n` 注入。
     - 增量流式解析器 `SseParser`（`sse_parser_new`、`sse_parser_feed`、`sse_parser_finish`），正确处理 `\r\n` / `\n` / `\r`、任意分片边界、注释行与 `last_event_id`。
     - 不透明推式写出器 `ChunkedWriter`（`write_chunk`、`write_chunk_text`）与 `SseWriter`（`send_data`、`send_event`、`send_comment`），按 RFC 9112 §7.1 每块立即经 `write_all` / `unix_write_all` 刷新，空切片跳过不误发终止帧，正常结束由服务端发送唯一 `0\r\n\r\n`。
  2. `web/reactor_server` 扩展（`packages/web/src/reactor_server.dawn`）：
     - 新增 `StreamHandler`（`ChunkedStream` / `SseStream`）与 `StreamRoute`（`stream_route_get`、`stream_route_post`、`sse_route_get`、`sse_route_post`、`stream_tagged`、`stream_guarded`、`stream_body_limit`）。
     - 新增 `serve_tcp_with_streams`、`start_tcp_with_streams`、`run_tcp_with_streams`、`serve_unix_with_streams`、`start_unix_with_streams`、`run_unix_with_streams`、`serve_tcp_stream_with_streams`、`serve_unix_stream_with_streams`。
     - 复用 `router.validate_routes` 与 `router.dispatch_segs` 实现完全一致的 `{name}` / `{name*}` 路径匹配、404/405 判定、dot-segment 400 拒绝、前置 `Guard`、`body_limit` 与现有 `Middleware` 链（认证拦截、CORS 与附加响应头自动生效）。
     - 流式响应头默认带 `Transfer-Encoding: chunked`（SSE 额外自动设置 `Content-Type: text/event-stream; charset=utf-8`、`Cache-Control: no-cache` 与 `X-Accel-Buffering: no`）；`HEAD` 请求仅发响应头不执行流体；客户端中途断开（`EPIPE`/`ECONNRESET`）时写调用返回 `Err`，跳过终止帧并立刻退出连接纤程，经外层 `bracket` 归还 fd 与 `max_connections` 令牌。
  3. `web/reactor_client`（`packages/web/src/reactor_client.dawn`）：
     - 支持 `TcpEndpoint(host, port)` 与 `UnixEndpoint(path)`、`ClientRequest`、`ClientResponse`、`ClientConfig`（`connect_timeout_ms`、`read_timeout_ms`、`total_timeout_ms`、`max_head_bytes`、`max_body_bytes`、`keep_alive`）。
     - 提供一次性请求 `request`、分块回调消费 `request_stream_chunks`、SSE 逐事件回调消费 `request_sse`（回调返回 `false` 立即早停并关闭连接）。
     - 对称补齐拉式流式消费与 `FileSpan` 零整包缓冲分块上传：`ClientBody`（`ClientBodyBytes` / `ClientBodyFileSpan(path, offset, length)`，发请求头前经 `std/io.file_size` 校验范围并按 64 KiB `std/io.read_range` 增量写出）、`ClientResponseHead` 与不透明 `ClientBodyReader`（`client_body_next`、`client_body_done`、`client_body_close`），提供单次与 `bracket` 守护入口（`request_body`、`request_file`、`request_stream_open_body`、`request_stream_open`、`with_client_stream_body`、`with_client_stream`）以及连接池复用入口（`pool_request_body`、`pool_request_file`、`with_pool_stream_body`、`with_pool_stream`；消费完整 chunked trailer 后才归还 Keep-Alive 连接，早停或异常时由 `bracket` 关闭连接零 FD 泄漏）。
     - 基于代数效果 `ClientPool` 与 handler 局部状态 + `bracket` 排空守卫提供 `with_client_pool` / `pool_request` / `pool_stats`，支持按端点复用 Keep-Alive 空闲连接、陈旧连接 EOF 单次自动重试，并在正常返回、panic 或 `with_timeout` `discard(k)` 取消时自动关闭所有池内套接字。

## 3. 端到端压测与互通实测

在 Linux x86_64 单进程原生二进制（单 OS 线程 epoll 反应堆，`Threads: 2`，含运行时辅助线程）上执行 3 轮同进程压测与系统 `curl -N` 跨进程逐帧 SSE 互操作验证，取 3 轮中位数如下：

| 压测项 | 规模与配置 | 中位墙钟 | 吞吐 / 复用率 | 内存（VmRSS / VmHWM） | 文件描述符校验 |
| :--- | :--- | ---: | :--- | :--- | :--- |
| 128 并发 SSE 混合流（中途断连） | 64 路满 50 事件 + 64 路第 5 事件早停（3,520 事件） | 136.5 ms | 25,793 events/s | 8.8 MiB / 13.0 MiB | 进程终态 `4 -> 4`（零泄漏） |
| 128 并发 SSE 满流 | 128 路 x 50 具名事件（6,400 事件） | 62.9 ms | 101,781 events/s | 8.9 MiB / 13.1 MiB | `8 -> 8`（零泄漏） |
| 256 并发 Keep-Alive 连接池 | 256 纤程 x 20 请求（5,120 请求，`with_client_pool`） | 565.2 ms | 9,058 req/s，复用率 95.0%（4,864 hits / 256 misses） | 11.5 MiB / 21.9 MiB | `8 -> 8`（零泄漏） |
| 32 并发慢 SSE 超时取消 | `total_timeout_ms = 60`（服务端休眠 1,000 ms） | 68.1 ms | 32/32 返回 `client.timeout`（`with_timeout` `discard(k)`） | 12.3 MiB / 21.9 MiB | 进程终态 `4 -> 4`（零泄漏） |

- **系统 `curl -N -sS -i` 逐帧 SSE 互通验证**：服务端按每 120 ms 间隔发送 `: heartbeat` 与 5 条具名 SSE 事件（`tok-0` 至 `tok-4`），`curl -N` 实测返回头含 `Content-Type: text/event-stream; charset=utf-8`、`Cache-Control: no-cache`、`X-Accel-Buffering: no` 与 `Transfer-Encoding: chunked`，逐帧到达时间分别为 `4.5 ms`、`125.0 ms`、`245.3 ms`、`365.5 ms`、`485.5 ms`（首尾跨度 `481.0 ms`，证实逐帧即时刷新、零整包缓冲）。
- **客户端中途断连槽位回收验证**：在 `max_connections = 2` 的服务端上连续执行 4 次 `curl -N --max-time 0.22` 中途断连，随后立即访问 `/health` 返回 `200 ok`，服务端进程 `/proc/<pid>/fd` 精确保持 `7 -> 7`，证实断连后连接纤程立即终止并归还 `max_connections` 槽位与套接字。
- **全套测试与内存安全门禁**：`packages/web` 在原生后端（127/127）、JVM 后端（127/127）及原生 ASan+UBSan+LSan（127/127，零错误零内存泄漏）全部通过；`web-exchange-contract`（78/78 夹具 + 13/13 负控 + 256 MiB 流式内存上限）与 `pub-doc-check` 全绿。
- **4 MiB `ClientBodyFileSpan` 上传与 4 MiB chunked 拉式流式下载往返实测**（单进程原生 `-O2`，非零偏移 7,777 切片上传 4 MiB + 32/64 KiB 分块回显拉读，5 轮 `with_pool_stream_body`）：单轮往返墙钟 `39.4` 至 `44.2 ms`，中位数 **`41.2 ms`**（双向合计 **`194.2 MiB/s`**，单向 **`97.1 MiB/s`**），连接池 4 hits / 1 miss / 1 idle，稳态 `VmRSS` **`7.0 MiB`**，SHA-256 逐字节一致，早停自动关闭连接不回池。

## 4. 不做的（理由）

1. **不修改 `web/types.ResponseBody` 塞入推式闭包变体**：`ResponseBody` 是 `packages/web` 与 `packages/web-jvm` 共享的公开 ADT，塞入依赖 `!Fiber !Timer !Net` 的变体会破坏 JVM 后端与既有纯 `!io` 契约；以独立 `StreamRoute` 在 `reactor_server` 侧叠加，保持零破坏与清晰边界。
2. **不实现 TLS / HTTP/2 / HTTP/3 客户端与服务端**：原生运行时尚未引入密码学 TLS 栈；生产边界仍由反代（如 Cloudflare / nginx）终结 TLS，后端服务间经本机回环、Unix 套接字或内网直连 HTTP/1.1 Keep-Alive。
3. **不实现客户端自动 3xx 重定向跟随与 Cookie Jar**：自动重定向容易在跨服务代理中意外泄露敏感头（如 `Authorization`），由调用方按业务显式检查 `status` 与 `Location` 更安全可控。
4. **不在客户端引入独立后台清理线程或全局互斥锁连接池**：遵循 `std/net` 单线程协作式反应堆与 `with_client_pool` 局部状态模型，单域零锁零原子开销，多核扩展由上层 `std/domain` 每域各自持有连接池完成。
