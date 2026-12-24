# `packages/rpc` 纯 Dawn JSON-RPC 2.0、Sans-I/O 帧编解码与路由分发设计

> 状态：current

## 1. 背景与定位

LSP 语言服务、MCP（Model Context Protocol）工具协议、进程间本地 RPC 与微服务批处理接口都共同依赖 JSON-RPC 2.0 与基于字节流的帧协议（LSP/MCP 的 `Content-Length` 头部帧与流式 NDJSON 帧）。本包 `packages/rpc`（公开模块 `rpc/rpc`，仅依赖同仓本地 `json = "../json"`）以纯函数式、Sans-I/O 架构一次性补齐协议编解码、增量拆帧、方法路由分发与客户端请求关联器，在 Native、ASan 与 JVM 后端输出逐字节一致。

## 2. 核心设计取舍

### 2.1 严格 JSON-RPC 2.0 规范语义与防走私校验
- 复用 `packages/json` 的 `JInt` / `JNum` 分离模型：`RpcId` 只接受 `JInt`、`JStr` 或 `JNull`，天然精确拒绝浮点型 `id`（如 `1.5`）、布尔值与复合类型。
- 严格区分 Request（`id = Some(...)`）与 Notification（`id = None`）；对纯通知与全通知批处理返回 `NoReply`（`encode_reply` 返回 `None`），绝不输出非法空数组 `[]`。
- `params` 字段如存在必须为 `JArr` 或 `JObj`，标量或 `null` 按 `-32600 Invalid Request` 拒绝；空批处理 `[]` 返回 `-32600`；混合批处理中坏元素以 `BatchInvalid` 独立返回 `-32600` 而不阻断同批有效请求。
- `decode_response_payload` 严格校验 `result` 与 `error` 互斥（不同时出现、不同时缺失），并使用 `json/parser.Reject` 拒绝重复键防止代理层请求走私。

### 2.2 Sans-I/O 双向帧协议与资源炸弹防护
- 所有帧解析函数均接受不可变字节切片 `Bytes` 与 `FrameLimits`（`max_message_bytes`、`max_header_bytes`、`max_batch_size`），返回 `FrameOk(frame, remaining)`、`FrameIncomplete` 或 `FrameErr(err)`，与具体网络/管道 I/O 完全解耦。
- `Content-Length` 帧解析支持单字节级增量分片、大小写无关头名、附带 `Content-Type` 头部、按 UTF-8 真实字节长度切分载荷，并严格拒绝缺失、负数、非纯数字、超限或重复的 `Content-Length` 头部。
- NDJSON 帧解析兼容 `\n` 与 `\r\n`、自动跳过空行、校验有效 UTF-8 并限制单行长度。

### 2.3 声明式路由与客户端乱序关联器
- `RpcRouter` 分别登记普通方法处理器（返回 `Result[Json, RpcErrorObj]`）与通知处理器（返回 `Unit`），由 `router_dispatch_text` 与 `router_dispatch_frame` 一站式完成解码、超限/解析错误兜底、单条与混合批处理分发以及未注册方法返回 `-32601`。
- `ClientCorrelator` 维护单调自增整数 ID 分配器与在途请求表，支持自定义 ID 注册、乱序响应精确匹配移除、重复/未知/已取消 ID 的 fail-closed 拒绝。

## 3. 验证与实测数据

- **JSON-RPC 2.0 §7 全量官方向量**：内嵌单测覆盖位置参数、命名参数、通知、不存在方法（`-32601`）、非法 JSON（`-32700`）、非法请求对象（`-32600`）、空批 `[]`、混合批处理（含有效请求、通知与非法元素）与全通知批无响应。
- **增量帧与边界测试**：验证 `Content-Length` 逐字节喂入、多字节 UTF-8 载荷字节计数、附带 `Content-Type`、重复/负数/超限 `Content-Length` 拒绝，以及 NDJSON 粘包、半包、空行与超限行拒绝。
- **路由与关联器测试**：验证端到端 `RpcRouter` 文本与帧分发，以及 `ClientCorrelator` 多在途请求乱序回包、重复 ID、未知 ID 与取消语义。
- **三端门禁**：Native、JVM、ASan+UBSan+LSan（0 泄漏、0 UB）及 26 包 `doc_metadata.py` 逐字节对拍全绿。

## 4. 不做的（理由）

- **不内置 TCP / Stdio / WebSocket 传输循环**：本包定位 Sans-I/O 协议核心，由调用方按需对接 `std/net`、`std/io` 或 `packages/web` WebSocket，避免绑定特定运行循环与效果集。
- **不绑定具体应用层 Schema（如完整 LSP 3.17 或 MCP 工具目录）**：只提供通用 JSON-RPC 2.0 语义与常用 LSP 错误码（`-32800`），保持零领域耦合。
