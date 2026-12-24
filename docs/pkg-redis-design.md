# `packages/redis` 纯 Dawn 零依赖 Sans-I/O Redis RESP2 / RESP3 协议包设计

> 状态：current（2026-12-24，对应实现：`packages/redis/src/redis.dawn`）

## 1. 背景与定位

缓存、队列、分布式锁与实时发布订阅广泛依赖 Redis 线协议。采用 Sans-I/O（无网络、无并发运行时绑定）设计实现 `packages/redis`（模块 `redis/redis`），使同一套纯函数编解码与管线状态机既可直接接入 `std/net` 与 `web/reactor` 的协作式原生套接字，也可在 JVM 后端或纯内存测试中逐字节一致运行，零外部依赖、零 C FFI。

## 2. 核心设计取舍与安全边界

1. **RESP2 + RESP3 全量 17 类型模型**：`RespValue` 统一建模 RESP2 全部 7 种类型（`+`/`-`/`:`/`$`/`$-1`/`*`/`*-1`）与 RESP3 全部 10 种扩展类型（`_`/`#`/`,`/`(`/`!`/`=`/`%`/`~`/`>`/`|`）。其中 `BulkString`/`BulkError`/`VerbatimString` 均以 `Bytes` 表示，天然二进制安全（支持任意 `\r\n` 与 `0x00` 字节）；`Double` 保留经过语法验证的文本表示，保证 `inf`/`-inf`/`nan` 与十进制字面量无损往返；`Attributed` 将 `|` 属性头直接附着在紧随的值上，响应提取器（`as_ok`/`as_bytes`/`as_string`/`as_int`/`as_array`/`as_map_pairs`）自动剥离外层属性头，同时 `as_map_pairs` 兼容 RESP2 偶长度 `Array` 与 RESP3 `Map` 两种 `HGETALL` 形态。
2. **三态增量拆包与 Inline 命令行解析**：
   - `decode_one(buf, offset, limits)` 返回 `Decoded(value, next_offset)` / `Incomplete` / `Invalid(RespError)`。对每个尚未收齐的帧头、长度行、二进制载荷、尾部 `\r\n` 或聚合元素精确返回 `Incomplete`，单字节逐片喂入与多条粘包管线（`decode_all_complete`）行为完全确定。
   - `decode_inline_command` 支持经典 Redis 纯文本命令行（双引号转义 `\n`/`\r`/`\t`/`\xHH` 与单引号转义），未闭合引号或闭合引号后紧接非法字符立即 fail-closed 返回 `Invalid`。
3. **防注入、防炸弹与零 UBSan 溢出**：
   - `encode_value` 严格拦截 `SimpleString`/`SimpleError`/`Double`/`BigNumber` 中的 `\r` 与 `\n`，彻底阻断 CRLF 协议注入，并校验 `VerbatimString` 恰好 3 字节格式前缀。
   - `RespLimits`（默认 `max_depth = 64`、`max_bulk_bytes = 64 MiB`、`max_aggregate_len = 1,048,576`）在进入聚合递归与读取块载荷前即刻拦截栈炸弹与大内存分配炸弹；`parse_i64_strict` 按正负上界先判再乘，兼容 `INT64_MIN` 且零 C 有符号整数溢出 UB。

## 3. 不做的（理由）

- 不内置 TCP/TLS 连接管理、连接池、Sentinel/Cluster 槽位路由与重试策略，保持 Sans-I/O 纯协议层职责单一，便于调用方自由组合 `std/net`、`packages/tls` 或同步/反应堆调度模型。
- 不做命令名拼写校验或服务端全命令表注册，命令构造器覆盖最高频读写/哈希/列表/有序集合/发布订阅/事务原语，其余命令通过通用的 `encode_command` / `encode_command_str` / `encode_pipeline` 零成本发送。
