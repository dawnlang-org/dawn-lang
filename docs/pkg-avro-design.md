# `packages/avro` 设计文档

> 状态：**current**

## 1. 定位与架构取舍

`packages/avro`（模块 `avro/avro`）是纯 Dawn、零 C 绑定的 Apache Avro 1.11.1 协议栈包，仅依赖仓库内的 `packages/json` 解析 JSON Schema 与转义规范字符串，完整提供 Schema 校验、Parsing Canonical Form、CRC-64-AVRO 64 位 Rabin 指纹、二进制编解码、Writer 到 Reader Schema 演进以及 `.avro` Object Container File (OCF) 容器读写能力。

核心取舍如下：

1. **零 C UBSan 溢出**：64 位 ZigZag Varint 编解码与 CRC-64-AVRO Rabin 指纹（多项式 `0xc15d213aa4d7a795`）均将 64 位无符号字拆为非负双 32 位半字 `(hi, lo)` 运算，在 `INT64_MIN`、`INT64_MAX` 与最高位为 1 的指纹上绝不产生 C 有符号左移或减法溢出。
2. **受界 Fail-Closed**：`AvroLimits` 显式限制递归深度（`max_depth`）、单段字节与块体积（`max_bytes`）以及数组/映射/容器条目总数（`max_items`），在读取块计数时即先行拒绝畸形放大报文，并严格拒绝末尾未消费垃圾字节。
3. **仅依赖 `packages/json`**：保持与仓库其他数据序列化包的最小依赖边界，Native 与 JVM 两端执行同一份纯 Dawn 代码并输出逐字节一致的二进制流与指纹。

## 2. Schema 解析、规范形式与 Rabin 指纹

- `parse_schema` 完整支持 Avro 1.11.1 全部 8 种基本类型（`null`/`boolean`/`int`/`long`/`float`/`double`/`bytes`/`string`）与 6 种复杂类型（`record`/`enum`/`array`/`map`/`union`/`fixed`），实现 `namespace` 继承与全名解析、命名类型重定义拒绝、字段与枚举符号唯一性校验、嵌套 `union` 与重复分支拒绝以及字段 `default` 值解析。
- `canonical_form` 按规范输出 Parsing Canonical Form：去除 `doc`/`aliases`/`default`/空白、固定属性顺序、同名类型首次完整展开后续仅输出全名字符串。
- `rabin_fingerprint_64` 与 `rabin_fingerprint_hex` 基于 Parsing Canonical Form 的 UTF-8 字节计算官方 CRC-64-AVRO 指纹（例如 `"null"` 为 `0x63dd24e7cc258f8a`）。

## 3. 二进制编解码与 Schema 演进

- `encode_datum` / `decode_datum` 实现 ZigZag Varint、IEEE-754 小端 32/64 位浮点、Array/Map 正负块计数（负计数后跟块字节长度并在块末核对精确消费字节数）、Union 分支索引与 Fixed 精确长度校验。
- `decode_resolved(writer_schema, reader_schema, data, limits)` 落实 Avro 1.11.1 Schema Resolution：支持 `int -> long/float/double`、`long -> float/double`、`float -> double`、`string <-> bytes` 提升；支持 Record 字段重排、跳过 Reader 已删除的 Writer 字段、为 Reader 新增字段填充 `default` 默认值（缺默认值时返回 `Err(ResolutionError)`）；支持 Union 单向与双向分支解析。

## 4. Object Container File (`.avro` OCF)

- `encode_ocf(schema, records, sync_marker)` 与 `decode_ocf(data, limits)` 严格遵循 OCF 规范：`Obj\x01` 4 字节魔数、Avro `map<bytes>` 元数据头（`avro.schema` 与 `avro.codec = "null"`）、16 字节头同步标记、以及每个数据块的 `object_count`、`byte_size`、串联编码记录与尾部 16 字节同步标记逐字节校验。

## 5. 不做的（理由）

- **不内置 `deflate` / `snappy` / `zstandard` OCF 块压缩编解码**：保持 `packages/avro` 仅依赖 `packages/json` 的最小依赖图，遇到非 `"null"` 的 `avro.codec` 明确 fail-closed 报错；压缩集成可在上层组合 `packages/inflate` 实现。
- **不内置逻辑类型（`decimal`/`date`/`timestamp-millis`）高阶日期货币包装与 RPC 传输层**：基础底层字节与整数表达已完备，逻辑类型解释留给应用层与 `packages/time` 按需组合。
- **不支持跨循环自引用无限递归 Schema**：`parse_schema` 面向有向无环命名类型图并在深度 64 截断，避免非受控递归构型。
