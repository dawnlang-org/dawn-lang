# `packages/net` 纯 Dawn 零依赖网络地址、CIDR 路由与 RFC 1035 DNS 线协议设计

> 状态：current（2026-12-24）

## 1. 背景与目标

服务端 ACL 白名单、反向代理 `X-Forwarded-For` 可信网段判定、按 `/24` 或 `/64` 维度限流、VPN/内网路由匹配以及 DNS 线协议编解码均需要严谨的纯函数网络地址原语。此前标准库 `std/net` 仅聚焦 TCP/UDP/DNS 系统调用，仓库缺少独立的纯 Dawn 地址运算、CIDR 最长前缀路由与 DNS 线协议基础包。

`packages/net`（模块 `net/net`）以 100% 纯 Dawn、零外部依赖、零 C FFI 提供 IPv4/IPv6（严格遵循 RFC 5952 与 RFC 6890）、`SocketAddr`、CIDR 运算、泛型 LPM 路由表 `RouteTable[T]` 与 RFC 1035 DNS 线协议编解码器，在 Native、JVM 与 WASI 三端语义一致。

## 2. 核心设计

### 2.1 IPv4 / IPv6、`SocketAddr` 与语义分类

- **地址表示与解析**：`Ipv4` 以 4 个字节字段（`a`/`b`/`c`/`d`）表示，`Ipv6` 以 8 个 16 位组表示（或 `Bytes` 互转），`IpAddr` 统一封装 `V4`/`V6`，`SocketAddr` 绑定 `(ip, port)`。
- **严格校验与 RFC 5952 规范压缩**：`parse_ipv4` 拒绝前导零（如 `01.2.3.4`）、越界与截断；`parse_ipv6` 支持 `::` 压缩、全 8 组 hex 与内嵌 IPv4（如 `::ffff:192.0.2.1`）并拒绝双 `::` 与超组数；`format_ipv6` 严格按 RFC 5952 仅压缩长度 `>= 2` 的最长全零段且平局取最左，对 IPv4 映射地址按 `::ffff:a.b.c.d` 输出。
- **RFC 1918 / 4193 / 6598 / 6890 分类谓词**：提供 `is_loopback`、`is_private`、`is_link_local`、`is_multicast`、`is_unspecified`、`is_global`、`is_ipv4_mapped`、`to_ipv4_mapped`，明确区分私有、CGNAT（`100.64.0.0/10`）、文档保留（`192.0.2.0/24` / `2001:db8::/32`）、链路本地与公网全局地址。

### 2.2 CIDR 运算与泛型 LPM 路由表

- **CIDR 原语**：`parse_cidr` 自动归一化主机位，`parse_cidr_strict` 严格拒收非零主机位；提供 `format_cidr`、`cidr_network`、`cidr_broadcast_v4`、`cidr_contains`、`cidr_overlaps`、`cidr_supernet` 与 `cidr_split`（`/n` 拆分为两个 `/n+1` 子网，`/32` 与 `/128` 返回 `None`）。
- **泛型最长前缀匹配（`RouteTable[T]`）**：按 IPv4 与 IPv6 分别存储路由项，`route_lookup` 在所有包含目标地址的网段中选取前缀长度最大者（覆盖 `/0` 默认路由至 `/32`/`/128` 主机路由），同前缀后插覆盖。

### 2.3 RFC 1035 DNS 线协议编解码与压缩指针防环

- 覆盖 `DnsHeader`、`DnsQuestion`、`DnsRecord`（`A`、`AAAA`、`CNAME`、`TXT`、`MX`、`NS`、`PTR`、`Raw`）与 `DnsMessage`。
- `encode_dns_message` 严格检查每段标签长度 `1..63` 字节与总域名长度 `<= 255` 字节（含终止零字节），防止构造非法报文。
- `decode_dns_message` 完整支持 RFC 1035 §4.1.4 压缩指针（`0xC0..`），内置已访问偏移集合与最大跳转次数（`32`）及总解码标签上限校验，彻底阻断自环、互环与越界截断等恶意 DNS 报文攻击。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- Native `./bin/dawn test packages/net`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/net` 与 ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/net`，0 泄漏）全部通过；
- `./bin/dawn fmt packages/net --check`、`./bin/dawn test site`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、25 包清单锁（`site/java-metadata.lock.json` 与 `scripts/native-cli-contract/doc_metadata.py`）与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不执行系统套接字 I/O 或系统解析器调用**：系统网络 I/O 由 `std/net` 承担，本包保持 100% 纯函数确定性可测，可在任意后端（含 WASI 与单元测试）零副作用运行。
- **不内置 DNSSEC 加密验证或 EDNS0 全选项注册表**：聚焦 RFC 1035 核心记录与压缩指针安全解码，未知 RR 类型通过 `RecRaw(rtype, rdata)` 无损透传，避免过度膨胀基础包体积。
- **不引入可变前缀树（Patricia Trie）内部状态**：不可变函数式 `RouteTable[T]` 与 Dawn 不可变集合风格一致，常见 ACL 与微服务路由表规模下查找简洁且零并发竞争。
