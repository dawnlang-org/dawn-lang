# `packages/http2` Sans-I/O HTTP/2 与 HPACK 协议基础包设计

> 状态：current（已实现，Native / JVM / ASan+UBSan+LSan 三端全绿）

## 1. 为什么做 Sans-I/O 的 `packages/http2`

Dawn 生态已有原生反应堆服务器（`packages/web`）与 OpenSSL 3 内存状态机 TLS 客户端（`packages/tls`），但缺乏与底层传输解耦的 HTTP/2 协议核心。参考 Python `hyper-h2` 与 Rust `h2` 的 Sans-I/O 架构，`packages/http2`（`http2/http2`）将 HTTP/2 帧编解码、HPACK 压缩解压与流状态机做成**零外部依赖、零网络 I/O 的纯函数/值类型协议引擎**：

1. **传输无关**：不绑定 `std/net` 或 `packages/tls`，调用方可在明文 h2c、ALPN `h2` TLS 通道、内存管道或确定性单元测试中复用同一套状态机。
2. **双端一致与零 UB**：全程基于 `std/bytes` 显式大端字节序与 64 位有符号安全算术，避免 C 后端有符号左移未定义行为，Native / JVM / ASan+UBSan+LSan 表现完全一致。
3. **默认 Fail-Closed 防御**：面对畸形帧、非法伪头、非零流 ID 的连接级帧、交错 `CONTINUATION`、压缩炸弹与窗口溢出均返回带精确 RFC 9113 `ErrorCode` 的 `H2Error`，绝不静默容忍。

## 2. RFC 7541 HPACK 压缩与规范 Huffman 编解码

- **静态表与动态表**：完整内置 RFC 7541 Appendix A 全部 61 项静态表（索引 1..61）与 FIFO 动态表。每条动态表记录严格按 `len(utf8(name)) + len(utf8(value)) + 32` 计费；插入超大条目时先清空动态表再按规范跳过入表；动态表大小更新（`001xxxxx`）只允许出现在头部块最前部且不得超过对端确认的 `max_allowed_size`。
- **任意前缀位长整数编解码（§5.1）**：支持 `1..8` 位前缀编码与解码；解码端对延续位移施加严格上界，防止恶意超长延续序列触发 64 位整数溢出。
- **256 符号规范 Huffman（§5.2 与 Appendix B）**：内置经 Kraft 等式（$\sum_{i=0}^{256} 2^{30-L_i} = 2^{30}$）与规范排序双重验证的 256 符号位长表，并按位长桶构造紧凑规范解码表（`first_code`、`count`、`base_idx`、`syms`），避免 512 节点指针树分配。解码端严格校验：
  - 拒绝数据流中出现 30 位 EOS 符号（`0x3fffffff`）；
  - 拒绝末尾填充位超过 7 bit；
  - 拒绝末尾填充位存在非 `1` 比特。
- **防压缩炸弹**：`HpackDecoder` 维护 `max_header_list_size` 上限，在解码循环中逐条累计未压缩头部大小，超限立即中止并返回 `CompressionError`，防止几十字节的高压缩载荷展开成数百 MB 内存。
- **官方向量覆盖**：内嵌完整 RFC 7541 Appendix C 测试向量，包括 C.1 整数、C.2 四种逐字/索引表示、C.3 无 Huffman 连续三请求、C.4 带 Huffman 连续三请求逐字节精确对拍、C.5/C.6 256 字节受限动态表连续三响应淘汰对拍。

## 3. RFC 9113 二进制帧与流状态机

- **序言与全部标准帧**：提供 `CLIENT_PREFACE`（24 字节）增量校验 `check_client_preface`，以及 9 字节帧头与全部 10 类标准帧（`Data`、`Headers`、`Priority`、`RstStream`、`Settings`、`PushPromise`、`Ping`、`GoAway`、`WindowUpdate`、`Continuation`）加未知扩展帧 `UnknownFrame` 的编解码；`decode_frame` / `decode_frames` 支持任意分片拆包（不足一帧返回 `Incomplete(needed)`，超 `max_frame_size` 返回 `FrameSizeError`）。
- **帧级严格校验**：
  - `SETTINGS`、`PING`、`GOAWAY` 强制 `stream_id == 0`；`DATA`、`HEADERS`、`PRIORITY`、`RST_STREAM`、`PUSH_PROMISE`、`CONTINUATION` 强制 `stream_id != 0`；
  - `SETTINGS` 校验 ACK 长度必须为 0、非 ACK 长度为 6 的倍数、`ENABLE_PUSH` 仅允许 `0/1`、`INITIAL_WINDOW_SIZE <= 2^31 - 1`、`MAX_FRAME_SIZE` 落在 `[16384, 16777215]`；
  - `PING` 长度严格 8 字节、`PRIORITY` 严格 5 字节且禁止自依赖、`RST_STREAM` 与 `WINDOW_UPDATE` 严格 4 字节且 `increment` 落在 `[1, 2^31 - 1]`。
- **连接与流状态机（`H2Connection`）**：
  - 维护 `Idle`、`Open`、`HalfClosedLocal`、`HalfClosedRemote`、`Closed` 状态流转与流 ID 单调性/奇偶校验；
  - 强制 `HEADERS + CONTINUATION` 头部块连续性，禁止期间插入任意其他流或同流非 `CONTINUATION` 帧，也拒绝无前导 `HEADERS` 的孤立 `CONTINUATION`；
  - 强制 RFC 9113 §8.2 伪头与头名规则：禁止大写头名、禁止连接级逐跳头（`connection`、`keep-alive`、`proxy-connection`、`transfer-encoding`、`upgrade`）与非 `trailers` 的 `te`、伪头必须先于普通头、请求必须含 `:method`/`:scheme`/`:path` 且非空、响应必须含 3 位数字 `:status`；
  - 维护连接级与流级发送/接收流量控制窗口，`DATA` 消费超窗与 `WINDOW_UPDATE` / `INITIAL_WINDOW_SIZE` 累加超 `2^31 - 1` 均返回 `FlowControlError`。

## 4. DoS 与资源上限防护

1. `max_frame_size` 严格夹在 `[16384, 16777215]`，超限帧在读取帧头后即刻拒绝，不等待接收完恶意大包。
2. `max_header_list_size` 与 `max_allowed_size`（默认 64 KiB / 4 KiB）双层限制防止 HPACK 展开炸弹与动态表膨胀。
3. 合并中的 `HEADERS + CONTINUATION` 原始片段总字节同样受 `max_header_list_size` 约束，避免无限拼接未设 `END_HEADERS` 的 `CONTINUATION` 耗尽内存。
4. HPACK 整数解码限制延续位宽，流与连接窗口严格检查 `2^31 - 1` 上溢与 `< 0` 下溢。

## 5. 不做的（及理由）

1. **不做 Socket / TLS I/O 驱动**：保持纯 Sans-I/O 零依赖，网络与 ALPN 协商留给 `packages/web` 与 `packages/tls` 组合，避免引入循环依赖。
2. **不做 RFC 7540 已废弃的优先级树调度器**：RFC 9113 已正式废弃流优先级树，本包仅保留 `PRIORITY` 帧与 `HEADERS` 优先级字段的线格式解析与自依赖检查，不维护复杂依赖权重树。
3. **不做 Server Push 自动发射策略**：现代浏览器与 RFC 9113 均弱化 Server Push，本包完整支持 `PUSH_PROMISE` 线格式编解码与 `SETTINGS_ENABLE_PUSH` 校验，不内建服务端推送决策。
