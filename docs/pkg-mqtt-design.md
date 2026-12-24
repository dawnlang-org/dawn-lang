# `packages/mqtt` 设计文档

> 状态：**current**

## 1. 定位与 Sans-I/O 架构取舍

`packages/mqtt`（模块 `mqtt/mqtt`）是纯 Dawn、零外部依赖的 Sans-I/O OASIS MQTT 3.1.1 与 MQTT 5.0 协议栈包。该包将协议编解码、主题通配符路由与 QoS 0/1/2 客户端会话状态机完全表达为基于 `Bytes` 与不可变数据结构的纯函数，不绑定任何底层传输层。

采用 Sans-I/O 架构的核心取舍如下：

1. **传输解耦**：MQTT 既可跑在原生 `std/net` TCP 套接字上，也可跑在 `packages/tls` 加密流、`packages/web` WebSocket 隧道或纯内存确定性测试夹具中。将 I/O 与定时器留给调用方，协议核心在 Native 与 JVM 两端无需任何平台分支即可保持逐字节一致。
2. **双版本统一抽象**：MQTT 3.1.1 与 5.0 共享同一套强类型控制报文代数类型 `MqttPacket`，并在编解码边界按 `ProtocolVersion` 严格执行版本约束（如 3.1.1 禁止携带属性、禁止无用户名仅带密码、禁止非零 `DISCONNECT` 原因码；5.0 支持完整属性表、紧凑 2 字节确认报文与配合 `TopicAlias` 的空主题发布）。
3. **严格 Fail-Closed**：所有资源上限通过 `MqttLimits` 显式传入，头部声明长度超限时在尚未收齐报文体之前即返回 `Invalid(PacketTooLarge)`，防止恶意流触发无界缓冲。

## 2. 线协议编码与流式增量解码

### 2.1 可变字节整数与零未定义行为

OASIS MQTT 可变字节整数（Remaining Length 与 Properties Length）最多 4 字节，范围 `0..268,435,455`。实现采用受界整数倍增（`1, 128, 16384, 2097152`）而非移位运算，彻底杜绝 C 后端 UBSan 下的有符号移位溢出；同时按 OASIS MQTT 5.0 §1.5.5 拒绝超过 4 字节及非最短编码（尾字节为 0 的多字节形式）。

### 2.2 全 14 类控制报文与严格标志校验

完整覆盖 `CONNECT`、`CONNACK`、`PUBLISH`、`PUBACK`、`PUBREC`、`PUBREL`、`PUBCOMP`、`SUBSCRIBE`、`SUBACK`、`UNSUBSCRIBE`、`UNSUBACK`、`PINGREQ`、`PINGRESP`、`DISCONNECT`：

- 拒绝保留报文类型 `0` 与 `15`；
- 强制校验固定头保留标志位（`PUBREL`/`SUBSCRIBE`/`UNSUBSCRIBE` 必须为 `0x02`，其余非 `PUBLISH` 报文必须为 `0x00`）；
- `PUBLISH` 拒绝 `QoS = 3`、`QoS = 0` 且 `DUP = 1`、`QoS > 0` 缺失或零 `packet_id`；
- 所有 UTF-8 字符串强制拒绝内嵌 `U+0000` 及非法 UTF-8 字节序列；
- `SUBSCRIBE`/`UNSUBSCRIBE` 拒绝空过滤列表，`SUBACK` 拒绝空返回码列表。

### 2.3 流式分片与粘包拆包

- `decode_packet(ver, buf, offset, limits)` 返回三态 `DecodeOutcome`（`Decoded(pkt, next_offset)`、`Incomplete`、`Invalid(MqttError)`），支持从任意偏移单字节逐片喂入；
- `decode_all_packets(ver, buf, limits)` 循环解出粘包缓冲中的全部完整报文，并返回剩余半包的起始偏移 `next_offset`。

## 3. OASIS §4.7 主题校验与字典树路由

- `validate_topic_name` 强制非空、不超过 65535 UTF-8 字节、禁止 `U+0000` 与 `+`/`#`。
- `validate_topic_filter` 强制非空、不超过 65535 UTF-8 字节、禁止 `U+0000`、`+` 必须独占整级、`#` 必须独占末级。
- `topic_matches` 按字节切分主题层级（精确保留前导 `/` 与空层级 `a//b`），完整遵循 §4.7 边角语义：
  - `$` 开头系统主题（如 `$SYS/...`）绝不被 `#` 或 `+/...` 匹配，仅匹配显式 `$` 前缀过滤器；
  - `sport/tennis/#` 匹配零级父主题 `sport/tennis` 以及全部子主题；
  - `+` 不匹配 `/finance`，而 `+/+` 与 `/+` 均匹配 `/finance`。
- `TopicRouter` 采用持久化分级字典树（显式区分字面子级、`+` 子级、`#` 订阅集合与精确订阅集合），支持 `router_subscribe`、`router_unsubscribe`（空分支自动裁剪）与 `router_match`（返回去重并按字典序排序的确定性订阅者列表）。

## 4. Sans-I/O QoS 0/1/2 客户端会话状态机

`MqttSession` 提供纯函数会话推进接口：

- `session_alloc_packet_id` 按 `1..65535` 单调递增并回绕分配非零报文 ID，自动跳过仍在途的出站 ID，受 `max_inflight` 上限保护；
- `session_publish` 针对 QoS 0 直接发出报文不占在途表，针对 QoS 1 记入 `WaitPubAck`，针对 QoS 2 记入 `WaitPubRec`；
- `session_receive` 处理全部服务端回包与入站发布，驱动出站 QoS 2 四步握手（`PUBLISH -> PUBREC -> PUBREL -> PUBCOMP`，含 MQTT 5.0 失败原因码 `>= 0x80` 提前终止）、入站 QoS 2 重复 `PUBLISH` 去重确认与幂等 `PUBREL -> PUBCOMP` 回复，并拒绝意外 `PUBACK`/`PUBREC`/`PUBCOMP`；
- `session_retransmit_packets` 按升序报文 ID 生成确定性重发报文列表，自动为未确认 `PUBLISH` 置 `dup = true`，为进入第二阶段的 QoS 2 发出 `PUBREL`。

## 5. 不做的（理由）

- **不内置 TCP/TLS/WebSocket 传输驱动与事件循环**：保持零外部依赖与纯 Sans-I/O 边界，调用方可根据场景自由组合 `std/net`、`packages/tls`、`packages/web` 或离线测试流。
- **不内置 `AUTH`（报文类型 15）增强认证状态机与共享订阅 `$share/{group}/...` 负载均衡策略**：`AUTH` 交互与多消费者队列调度属于具体 broker/认证插件策略，留待上层按需扩展。
- **不内置离线磁盘持久化队列**：内存持久化不可变会话状态已满足纯逻辑需求，落盘存储策略留给具体应用与 `packages/sqlite` 组合实现。
