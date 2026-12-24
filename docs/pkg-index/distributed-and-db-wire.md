# 分布式与数据库线协议包设计索引

> 状态：**current**

| 文档 | 生命周期 | 说明 |
|---|---|---|
| [pkg-avro-design.md](../pkg-avro-design.md) | current | 纯 Dawn 零 C Apache Avro 1.11.1 协议包 `packages/avro`（`avro/avro`）：全 14 类型 Schema 解析校验、Parsing Canonical Form 与官方 CRC-64-AVRO 64 位 Rabin 指纹、无 UBSan 溢出 64 位 ZigZag Varint 与正负块计数二进制编解码、Writer 到 Reader Schema 演进解析及 `.avro` OCF 容器读写，Native/JVM/ASan 全绿。 |
| [pkg-bson-design.md](../pkg-bson-design.md) | current | 纯 Dawn 零 C BSON v1.1 二进制编解码、12 字节 ObjectId 与 MongoDB Extended JSON v2 包 `packages/bson`（`bson/bson`）：仅依赖 `packages/json`，覆盖全部 15 种 BSON 核心类型、多文档 `.bson` 流解码、Canonical/Relaxed Extended JSON v2 双向转换及 16 MiB / 64 层深度炸弹 fail-closed 防线，逐字节命中官方 22 字节与 49 字节向量，Native/JVM/ASan 全绿。 |
| [pkg-crdt-design.md](../pkg-crdt-design.md) | current | 纯 Dawn 零外部依赖分布式时钟与状态型 CvRDT 基础包 `packages/crdt`（`crdt/crdt`）：向量时钟 `VClock`、防漂移混合逻辑时钟 `HlcTimestamp`、`GCounter`/`PnCounter`/`LwwRegister`/`MvRegister`/`OrSet`（add-wins）/`LwwMap` 以及森林前序确定性收敛的 `RgaText` 协同文本 CRDT，全量验证结合半格三大公理，Native/JVM/ASan 全绿。 |
| [pkg-mqtt-design.md](../pkg-mqtt-design.md) | current | 纯 Dawn 零外部依赖 Sans-I/O MQTT 3.1.1 / 5.0 线协议与主题路由包 `packages/mqtt`（`mqtt/mqtt`）：全 14 类控制报文双版本编解码、可变字节整数与受界流式分片/粘包解码、OASIS §4.7 主题通配符匹配与分级字典树路由 `TopicRouter`、QoS 0/1/2 客户端会话状态机与去重重发，Native/JVM/ASan 全绿。 |
| [pkg-pgwire-design.md](../pkg-pgwire-design.md) | current | `packages/pgwire` 纯 Dawn 零 C Sans-I/O PostgreSQL v3.0 线协议编解码与 RFC 5802 / RFC 7677 SCRAM-SHA-256 双向认证状态机设计。 |
| [pkg-raft-design.md](../pkg-raft-design.md) | current | 纯 Dawn 零外部依赖 Sans-I/O Raft 分布式共识引擎与确定性网络仿真包 `packages/raft`（`raft/raft`）：遵循 Ongaro & Ousterhout（2014）论文与 §9.6 Pre-Vote 扩展，严格落实 Election Safety、Figure 8 当前任期提交铁律、Log Matching 快速回退与 `InstallSnapshot` 快照追平，内置 `ClusterSim` 支持分区/丢包仿真与三项核心安全不变量实时校验，Native/JVM/ASan 全绿。 |
| [pkg-redis-design.md](../pkg-redis-design.md) | current | 纯 Dawn 零依赖 Sans-I/O Redis RESP2 / RESP3 线协议编解码与管线解析包 `packages/redis`（`redis/redis`）：覆盖全部 17 种 RESP2/RESP3 类型、二进制安全载荷、三态逐字节增量拆包与经典 Inline 命令行解析、防 CRLF 注入与深层/大载荷炸弹限额、常用命令构造器及 RESP2/RESP3 双形态响应提取器，Native/JVM/ASan 全绿。 |
| [pkg-rpc-design.md](../pkg-rpc-design.md) | current | `packages/rpc` 纯 Dawn JSON-RPC 2.0 严格编解码、Sans-I/O `Content-Length`/NDJSON 帧协议、声明式路由分发与客户端请求关联器设计。 |
| [pkg-sql-design.md](../pkg-sql-design.md) | current | 纯 Dawn 零外部依赖多方言参数化安全 SQL 查询构建器与词法器包 `packages/sql`（`sql/sql`）：覆盖 SQLite/PostgreSQL/MySQL 三方言占位符与标识符严格转义、组合式类型安全 `SqlExpr`（含空 `IN` 安全降级 `1 = 0`）、完整 `SELECT`（CTE/JOIN/GROUP BY/HAVING/ORDER BY/LIMIT/OFFSET/UNION）、`INSERT`（批量/ON CONFLICT/RETURNING）、`UPDATE`/`DELETE`（无 `WHERE` 防护）以及支持美元引用与注释感知的 `tokenize_sql`/`split_statements`，Native/JVM/ASan 全绿。 |
| [pkg-ssh-design.md](../pkg-ssh-design.md) | current | `packages/ssh` 纯 Dawn 零 C OpenSSH `ssh-ed25519` 密钥、`SSHSIG` 签名协议与 RFC 4251/4253 SSH-2.0 Sans-I/O 线帧及 `curve25519-sha256` 密钥派生设计。 |
