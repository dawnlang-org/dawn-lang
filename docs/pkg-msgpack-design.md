# packages/msgpack 设计文档

> 状态：current（2026-12-24，纯 Dawn 零 C MessagePack 规范编解码、JSON 互转与零宏 Product 记录二进制序列化包）

## 1. 目标与边界

`packages/msgpack`（模块路径 `msgpack/msgpack`）提供纯 Dawn 零 C 实现的 MessagePack 完整规范编解码器（含 Timestamp 扩展类型 `-1`）、`Json` 互转与基于 `derive Product` / `TypeProxy[R]` 的零宏强类型记录紧凑二进制序列化。包依赖仅限同仓 `json = "../json"`，在 Native、JVM 与 WASI 三后端逐位一致。

## 2. 规范编码与零 UBSan 溢出设计

- **最短规范编码（`encode_msgpack`）**：
  - 整数覆盖 positive fixint（`0x00..0x7f`）、negative fixint（`0xe0..0xff`）、`uint8/16/32/64` 与 `int8/16/32/64`，所有 64 位整数拆字节均走无符号逻辑右移 `>>>`（完整覆盖 `INT64_MIN` 至 `INT64_MAX`，零有符号移位未定义行为）。
  - 浮点采用无损最短编码：当 `Float` 可在 IEEE-754 binary32 中逐位无损往返时发出 5 字节 `float32`（`0xca`），否则发出 9 字节 `float64`（`0xcb`）；解码同时支持 `0xca`（含次正规、负零、无穷与 NaN）与 `0xcb`，符号位通过常量 `INT64_MIN_VAL` 合成而非 `1 << 63`，杜绝 C UBSan 溢出。
  - 字符串、二进制、数组、映射与扩展完整覆盖 `fixstr/str8/16/32`、`bin8/16/32`、`fixarray/array16/32`、`fixmap/map16/32` 与 `fixext1/2/4/8/16`、`ext8/16/32`。
  - **Timestamp Extension（`type = -1`）**：按规范自动选取最短格式，支持 32 位（`fixext4`）、64 位（`fixext8`，拆高/低 32 位写入避免 `nanos << 34` 触碰符号位触发 UBSan）与 96 位（`ext8` 12 字节，支持纪元前负时间戳）。
- **Fail-Closed 解码安全限额**：`MpLimits` 默认限制 `max_depth = 64`、`max_items = 65536`、`max_bytes = 16 MiB` 及可选 `reject_duplicate_keys`；严格拒收保留字节 `0xc1`、非法 UTF-8、截断、尾随字节、数组/映射预分配炸弹、`uint64 > INT64_MAX` 溢出以及非法 Timestamp 长度或 `nanos >= 1_000_000_000`。

## 3. JSON 互转与零宏 Product 记录编解码

`json_to_msgpack` 与 `msgpack_to_json` 提供严格双向转换（对 `MpBin`/`MpExt`/`MpTimestamp`/非有限浮点/非字符串键 fail-closed）。`encode_msgpack_record` 与 `decode_msgpack_record` 直接复用 `json/codec` 的 `ToJsonFields`/`FromJsonFields` 关联类型约束，使任意嵌套 `derive Product` 记录无需手写任何 `impl` 即可紧凑往返 MessagePack 二进制流。

## 4. 不做的（理由）

- 不实现流式分块增量解码器：典型 RPC/配置/缓存载荷均已在 `Bytes` 中就绪，先确保内存内限额防护与规范完备，流式读取可在后续小版本叠加。
- 不支持超出有符号 64 位范围的 `uint64` 值：`Dawn` 的 `Int` 为有符号 64 位，超界 `uint64` 必须 fail-closed 报错而非静默回绕成负数。
