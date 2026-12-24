# 分布式与数据库线协议包设计索引

> 状态：**current**

| 文档 | 生命周期 | 说明 |
|---|---|---|
| [pkg-avro-design.md](../pkg-avro-design.md) | current | 纯 Dawn 零 C Apache Avro 1.11.1 协议包 `packages/avro`（`avro/avro`）：全 14 类型 Schema 解析校验、Parsing Canonical Form 与官方 CRC-64-AVRO 64 位 Rabin 指纹、无 UBSan 溢出 64 位 ZigZag Varint 与正负块计数二进制编解码、Writer 到 Reader Schema 演进解析及 `.avro` OCF 容器读写，Native/JVM/ASan 全绿。 |
