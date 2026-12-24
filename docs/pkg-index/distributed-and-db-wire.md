# 分布式与数据库线协议包设计索引

> 状态：**current**

| 文档 | 生命周期 | 说明 |
|---|---|---|
| [pkg-avro-design.md](../pkg-avro-design.md) | current | 纯 Dawn 零 C Apache Avro 1.11.1 协议包 `packages/avro`（`avro/avro`）：全 14 类型 Schema 解析校验、Parsing Canonical Form 与官方 CRC-64-AVRO 64 位 Rabin 指纹、无 UBSan 溢出 64 位 ZigZag Varint 与正负块计数二进制编解码、Writer 到 Reader Schema 演进解析及 `.avro` OCF 容器读写，Native/JVM/ASan 全绿。 |
| [pkg-bson-design.md](../pkg-bson-design.md) | current | 纯 Dawn 零 C BSON v1.1 二进制编解码、12 字节 ObjectId 与 MongoDB Extended JSON v2 包 `packages/bson`（`bson/bson`）：仅依赖 `packages/json`，覆盖全部 15 种 BSON 核心类型、多文档 `.bson` 流解码、Canonical/Relaxed Extended JSON v2 双向转换及 16 MiB / 64 层深度炸弹 fail-closed 防线，逐字节命中官方 22 字节与 49 字节向量，Native/JVM/ASan 全绿。 |
