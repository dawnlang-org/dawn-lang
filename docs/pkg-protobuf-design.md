# `packages/protobuf` 纯 Dawn Protocol Buffers v3 线格式与动态模式编解码设计

> 状态：current（2026-12-24）

## 1. 背景与目标

分布式 RPC（gRPC）、OpenTelemetry 遥测导出以及机器学习模型 IR 广泛采用 Protocol Buffers v3（`proto3`）二进制线格式与 `.proto` 模式描述。此前仓库内缺乏独立、可复用且零外部依赖的纯 Dawn Protobuf 基础包。

`packages/protobuf`（模块 `protobuf/protobuf`）以 100% 纯 Dawn、零外部依赖、零 C FFI 实现完整的 Protobuf v3 线格式编解码器、fail-closed 限额防护、`proto3` IDL 模式解析器与模式驱动的动态消息编解码器，在 Native、JVM 与 WASI 三端逐字节一致。

## 2. 核心设计

### 2.1 零 UBSan 线格式原语与 Fail-Closed 安全限额

- **线类型与原始消息**：公开 `WireType`（`Varint`=0、`Fixed64`=1、`LengthDelimited`=2、`Fixed32`=5）、`RawValue`、`WireField`、`RawMessage`、`WireLimits(max_depth, max_fields, max_bytes)` 与 `default_limits()`（默认 64 层深度、100,000 字段、64 MiB）。
- **无符号位运算杜绝有符号溢出**：
  - `encode_varint` / `decode_varint` 全部使用逻辑右移 `>>>` 与掩码完成 64 位无符号 base-128 编解码；第 10 字节严格校验 `(byte & 0xFE) == 0`，超过 10 字节或高位非零均立即返回 `VarintOverflow`。
  - `zigzag_encode_32` / `zigzag_decode_32` / `zigzag_encode_64` / `zigzag_decode_64` 使用条件掩码与逻辑移位实现，避免对 `INT32_MIN` / `INT64_MIN` 执行有符号负号或有符号右移，在 ASan+UBSan+LSan 与 JVM 两侧均零 UB 且边界精确。
  - `encode_fixed32`/`decode_fixed32`、`encode_fixed64`/`decode_fixed64`、`encode_f32`/`decode_f32`（经 `std/narrow.round_f32` 与 `f32_bits`/`f32_of_bits` 保证 IEEE-754 最近偶数舍入）与 `encode_f64`/`decode_f64`（经 `float_to_bits`/`float_of_bits`）均采用小端字节序。
- **流式构包与无损透传**：`MessageBuilder` 封装 `std/bytes.Buf` 提供 `put_varint` 至 `put_packed_sint64s` 与 `build_message`；`decode_raw_message` / `decode_raw_message_with` 严格校验字段号 `1..536870911`、拒绝保留或非法线类型 `3`/`4`/`6`/`7`、拒绝负长度或截断载荷；`encode_raw_message` 逐字节无损重编码全部已知与未知字段。

### 2.2 纯 Dawn `proto3` IDL 模式解析与静态校验

- **词法与文法**：支持 `//` 行注释与 `/* */` 块注释（未闭合 fail-closed 报错）、`syntax = "proto3";`（拒绝缺失或 `proto2`）、`package`、顶层与任意嵌套 `message` / `enum`、`optional`/`repeated` 字段、`map<K, V>`、`oneof`、`reserved` 编号区间与名称、文件/消息/字段选项，全部错误携带精确 1-based `line:col`。
- **静态校验**：强制检查字段号范围 `1..536870911`、禁止使用实现保留段 `19000..19999` 与用户声明的 `reserved` 编号/字段名、拒绝重复字段号/字段名/类型名、拒绝非法 `map` 键类型（仅允许整型、`bool` 与 `string`）、校验 `proto3` 枚举首项为 0 且按 Protobuf 词法作用域链（由内层嵌套消息向外至包作用域，或绝对前导点路径）解析并拒绝未知类型引用。

### 2.3 动态消息编解码与 `proto3` 语义

- **`DynamicValue`**：覆盖 `DInt`、`DFloat`、`DBool`、`DString`、`DBytes`、`DEnum`、`DList`、`DMap` 与 `DMessage(fields, unknown)`，在动态层亦完整保留未知 `WireField`。
- **解码语义（`decode_dynamic` / `decode_dynamic_with`）**：按 `proto3` 规范提供标量默认值、`optional` 显式存在性、后写覆盖（last-one-wins）、嵌套消息递归合并、可打包重复字段 Packed 与 Unpacked 双向兼容解码、严格 UTF-8 校验（`bytes.decode_utf8_checked`）、跨层累计字段数上限与递归深度 `max_depth` 防护。
- **编码语义（`encode_dynamic` / `encode_dynamic_with`）**：按模式字段声明顺序确定性输出；普通标量省略默认值、`optional` 标量显式落线、可打包重复字段输出规范 Packed 形式、`map<K, V>` 输出标准 1/2 键值对条目消息，并将 `unknown` 字段原样附回尾部。

## 3. 验证概况

本包全部验证在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- 单元测试覆盖 Google 官方 Protobuf Encoding Guide 标准字节向量（`int32 a = 150` -> `08 96 01`、`string b = "testing"` -> `12 07 74 65 73 74 69 6e 67`、嵌套消息 `1a 03 08 96 01`、packed repeated `[3, 270, 86942]` -> `22 06 03 8e 02 9e a7 05`）、ZigZag 32/64 极值、IEEE-754 `f32`/`f64` 往返、未知字段透传、复杂嵌套 `proto3` 模式与 `enum`/`map<string, int64>` 动态编解码往返及全套负控（超 10 字节 varint、字段号 0、线类型 `3`/`4`/`6`/`7`、截断载荷、非法 UTF-8、深嵌套炸弹、保留字段号 `19000`）；
- Native `./bin/dawn test packages/protobuf`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/protobuf`、ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/protobuf`，0 泄漏 0 UB）、`./bin/dawn test site`、`./bin/dawn fmt packages/protobuf --check`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、26 包文档元数据双端逐字节对拍与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不支持 `proto2` 扩展、Group 线类型（3/4）与自定义默认值**：现代 RPC 与遥测协议统一收敛到 `proto3`，拒绝已废弃的 Group 线类型与 `proto2` 语法可保持实现精简且 fail-closed。
- **不支持跨文件 `import` 与磁盘文件读取**：保持 `parse_proto3` 为 100% 纯函数、零 `!Fs` 副作用，避免在核心编解码包中耦合文件系统路径策略。
- **不内置 gRPC HTTP/2 帧封装与代码生成器**：本包聚焦通用 wire 格式与模式/动态编解码底座，上层 RPC 传输与代码生成可在独立包中组合复用。
