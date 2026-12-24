# `packages/pgwire` 纯 Dawn 零 C Sans-I/O PostgreSQL v3.0 线协议与 SCRAM-SHA-256 设计

> 状态：current

## 1. 背景与定位

在纯 Dawn 原生服务端连接 PostgreSQL 数据库（或实现 pg 协议代理/连接池）时，若绑定 `libpq` C 库会破坏单二进制零 C 依赖契约并限制协程化 I/O 调度。本包 `packages/pgwire`（公开模块 `pgwire/pgwire`，仅依赖同仓本地 `sha2 = "../sha2"`）采用严格 Sans-I/O 架构完整实现 PostgreSQL Frontend/Backend Protocol v3.0 编码、增量流式解码与 RFC 5802 / RFC 7677 SCRAM-SHA-256 双向认证状态机，不绑定具体网络套接字，在 Native、ASan 与 JVM 后端行为逐字节一致。

## 2. 核心设计取舍

### 2.1 Sans-I/O 协议核心与无 UB 大端编解码
- 所有大端 16/32 位有符号整数解码通过无符号位拼接后在 64 位 `Int` 空间折返（如 `u >= 2^31` 时减 `2^32`），避免任何 C UBSan 有符号左移溢出；编码端通过无符号位掩码 `(v >> k) & 255` 精确处理 `-1`（`0xFFFFFFFF`，如 `Bind`/`DataRow` 中的 SQL `NULL`）。
- 启动帧（`Startup` `196608`、`SSLRequest` `80877103`、`CancelRequest` `80877102`）与带单字节标签的 Simple/Extended Query 全套帧均以纯函数返回不可变 `Bytes`。

### 2.2 增量流式后端解码与资源炸弹防线
- `decode_backend_msg(buf, offset, limits)` 在不复制前缀的前提下从给定偏移增量拆帧：头部不足 5 字节或完整帧未收齐返回 `DecodeIncomplete`；长度 `< 4`、超出 `max_message_bytes`、列数超出 `max_columns`、缺 NUL 终止符或列长越界均 fail-closed 返回 `DecodeInvalid`。
- 完整覆盖认证（`R`）、参数状态（`S`）、取消密钥（`K`）、事务就绪状态（`Z`）、行描述（`T`）、数据行（`D`）、Extended Query 确认（`1`/`2`/`3`/`n`/`I`/`C`）、错误/通知诊断字段（`E`/`N` 覆盖 `S`/`V`/`C`/`M`/`D`/`H`/`P`/`W`）与异步 `LISTEN/NOTIFY`（`A`）。

### 2.3 RFC 5802 / RFC 7677 SCRAM-SHA-256 双向认证状态机
- 直接复用 `packages/sha2` 的 `pbkdf2_hmac_sha256`、`hmac_sha256`、`sha256.digest` 与常数时间 `hmac.equal`。
- `scram_handle_server_first` 强制校验 `server_nonce` 必须以 `client_nonce` 为真前缀（防反射重放），校验迭代次数下限（默认 `>= 4096`）与上限（`<= 1,000,000` 防服务端 CPU 炸弹）。
- `scram_verify_server_final` 以常数时间核验服务端 `v=` 签名，拦截服务端伪造、篡改或降级攻击。

## 3. 验证与实测数据

- **RFC 7677 §3 官方向量**：使用规范中的口令 `"pencil"`、客户端 nonce `"rOprNGfwEbeRWgbNEkqO"`、盐 `W22ZaJ0SNY7soEsUEjb6gQ==` 与 `i=4096`，逐字节精确匹配 `client-first-message`、`client-final-message`（`p=dHzbZapWIk4jUhN+Ute9ytag9zjfMHgsqmmiz7AndVQ=`）与 `server-final-message`（`v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=`），1 字符篡改必拒。
- **全套协议与逐字节流式拆包测试**：验证 `Startup`/`SSLRequest`/`CancelRequest` 与 Extended Query（含 `NULL` 与二进制参数）精确字节布局；构造包含 8 类后端帧（含 `NULL` 列与 SQLSTATE `23505` 错误）的粘包流，逐字节喂入验证每个半包返回 `DecodeIncomplete`、帧边界精确产出全部消息；覆盖长度 `< 4`、超限、截断 NUL、列数超限、非前缀 nonce、低迭代数等全套负控。
- **三端门禁**：Native、JVM、ASan+UBSan+LSan（0 泄漏、0 UB）及 26 包 `doc_metadata.py` 逐字节对拍全绿。

## 4. 不做的（理由）

- **不内置 TCP/TLS 套接字连接池与 SQL 类型反序列化**：本包专注 Sans-I/O 线协议与认证状态机，传输层由调用方按需结合 `std/net` 与 `packages/tls` 组装，避免耦合特定异步运行模型。
- **不实现 `SCRAM-SHA-256-PLUS` 通道绑定（`tls-server-end-point`）**：需要从底层 TLS 会话提取对端叶证书哈希，留待上层与 `packages/tls` 集成时扩展。
- **不实现旧版不安全 MD5 密码散列计算**：后端解码器识别 `AuthMd5(salt4)` 便于调用方拒绝或按需处理，但客户端认证状态机仅内置现代 SCRAM-SHA-256。
