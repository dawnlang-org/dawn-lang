# `packages/bson` 纯 Dawn 零 C BSON v1.1 二进制编解码与 Extended JSON v2 包设计

> 状态：current（2026-12-24，对应实现：`packages/bson/src/bson.dawn`）

## 1. 背景与定位

文档数据库导出（`mongodump` `.bson` 流）、二进制 RPC 载荷与带显式类型标注的半结构化存储广泛采用 BSON v1.1 与 MongoDB Extended JSON v2 规范。本包 `packages/bson`（模块 `bson/bson`）仅依赖 `packages/json`，以纯 Dawn 实现零 C FFI 的 BSON v1.1 双向编解码器、12 字节 `ObjectId` 工具与 Canonical/Relaxed Extended JSON v2 双向转换，在 Native 与 JVM 两端逐字节一致。

## 2. 核心设计取舍与安全防线

1. **完整 15 类 BSON v1.1 类型与有序文档表示**：`BsonDoc` 以有序 `List[BsonField]` 保留原始字段顺序（严格贴合 BSON 文档语义）；15 种类型逐一对齐规范字节码（`0x01` 至 `0x12`、`0x7F`、`0xFF`）。IEEE-754 64 位双精度浮点直接经 `std/bytes` 公开的 `bytes.pack_floats`/`bytes.unpack_floats` 读写 8 字节小端位模式，整数采用 32 位高低半字无溢出补码读写，完整保留特殊位模式且零 UBSan 移位/溢出未定义行为。
2. **严格 Fail-Closed 解码与资源上限**：
   - `BsonLimits` 默认 `max_doc_bytes = 16 MiB`（对齐 MongoDB 单文档规范上限）与 `max_depth = 64`。
   - `decode_doc` 强制校验头部长度 `>= 5`、实际消费字节严格等于头部声明长度且末字节必为 `0x00`；`BUtf8` 强制校验长度 `>= 1`、末字节 `0x00` 与合法 UTF-8；`BBool` 仅接受 `0x00`/`0x01`；`BArray` 强制按 `"0"`, `"1"`, ... 连续键名顺序校验；`BInt32` 强制范围 `-2^31..2^31-1`；`BRegex` 与字段名严禁内嵌 `\0`。
   - `decode_doc_stream` 支持连续拼接的多文档 `.bson` 二进制流并逐文档校验边界。
3. **MongoDB Extended JSON v2 双模式无损往返**：
   - `to_extended_json_canonical` 对整数、长整型、浮点（含 `Infinity`/`-Infinity`/`NaN`）、`ObjectId`、UTC 毫秒日期、Base64 二进制、时间戳、正则与 `MinKey`/`MaxKey` 全部输出规范显式包装对象。
   - `to_extended_json_relaxed` 按规范将常规数值与 `1970..9999` 年区间日期转为可读 JSON 与 ISO-8601 UTC 字符串；`from_extended_json` 完整解析两种模式，保证 `from_extended_json(to_extended_json_canonical(doc))` 无损还原。

## 3. 不做的（理由）

- 不实现 MongoDB 线协议（`OP_MSG`）、连接池、SCRAM 认证或复制集拓扑发现，保持纯数据编解码包职责单一，避免与特定网络驱动耦合。
- 不实现已废弃的 BSON 历史类型（如 `0x06 Undefined`、`0x0C DBPointer`、`0x0E Symbol`）与 128 位十进制浮点 `Decimal128`，遇未知类型码严格 fail-closed 报错。
