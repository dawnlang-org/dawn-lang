# packages/git 设计说明

> 状态：current。面向工具链、包管理器、构建系统与代码托管后端的纯 Dawn 零外部依赖 Git 核心数据与线协议基础包设计。

## 定位与目标

`packages/git` 提供不依赖系统 `git` 命令行、不引入 C FFI、不依赖网络与文件系统副作用的纯值级 Git 协议与对象底座，覆盖五个高频基础能力：

1. **Git SHA-1 对象哈希与松散对象（Loose Object）**：内置纯 Dawn 32 位掩码运算实现的 FIPS 180-4 SHA-1（全路径避开有符号 64 位溢出，保证 C UBSan 与 JVM 双端零未定义行为），提供 `Oid`（20 字节原始字节与 40 位小写十六进制严格互转）、`ObjectKind`（`Blob` / `Tree` / `Commit` / `Tag`）、`hash_object`、`encode_loose_object` 与 `decode_loose_object`。
2. **Tree、Commit、Annotated Tag 结构化编解码**：
   - `Tree` 严格遵循上游 Git 的规范文件模式（`100644`、`100755`、`120000`、`40000`、`160000`，其中目录模式在线格式中不带前导零）、目录名尾部补 `/` 的排序键规则 `git_tree_sort_key`，并拒绝空名、`.`、`..`、含 `/` 或 `\0` 路径名、重名条目与未排序树对象，从入口阻断目录穿越与非规范树构造。
   - `Commit` 与 `Tag` 支持 `Signature`（作者/提交者/标签者姓名、邮箱、时间戳与 `[+-]HHMM` 时区校验）以及 `gpgsig` / `encoding` 等多行续行扩展头（续行以单空格缩进）。
3. **Git `pkt-line` v1/v2 流式帧协议**：支持 `PktData`、`PktFlush`（`0000`）、`PktDelim`（`0001`）、`PktResponseEnd`（`0002`），支持增量逐字节分片解码（返回 `PktIncomplete`），严格拒绝 `0003`、非法十六进制头、超过 `65520` 字节的总帧长与超过 `65516` 字节的数据载荷。
4. **`git-check-ref-format` 完整规则引擎**：逐条实现上游 `git-check-ref-format(1)` 全部十条硬规则（空名、首尾 `/` 与连续 `//`、`..`、`@{`、单独 `@`、任意路径段以 `.` 开头或以 `.lock` 结尾、控制字符与非法元字符、尾随 `.`、默认要求至少一个 `/` 且可通过 `allow_onelevel` 控制），并与本机真实 `git check-ref-format` 在 41 组边界用例上逐项对拍一致。
5. **`.gitconfig` 解析器**：完整支持大小写无关的 `[section]` 与键名、大小写敏感且支持 `\"` / `\\` 转义的 `[section "subsection"]`、`#` / `;` 注释、反斜杠续行、无 `=` 裸布尔键、多值保留顺序以及 `k` / `m` / `g` 大小写无关整数单位后缀。

## 关键取舍

- **零外部依赖与纯值 Sans-I/O 边界**：本包不依赖 `packages/inflate`、`std/net` 或文件系统接口。松散对象的 zlib 压缩/解压与传输层套接字由调用方按需组合，避免把网络或压缩依赖强加给只需要校验引用名、构造对象哈希或解析 `.gitconfig` 的工具。
- **内置 SHA-1 而非扩展 `packages/sha2`**：Git 传统对象标识基于 SHA-1（20 字节），与现代密码学 SHA-256 定位不同；将其收口在 `packages/git` 内既保持零依赖，又避免将 SHA-1 暴露为通用安全哈希原语。
- **严格 Fail-Closed 校验**：所有解码与校验接口遇到非规范模式（如 `040000`）、前导零十进制长度、大写 OID、非法 `0003` pkt-line、未排序或含穿越字符的 Tree 均返回结构化 `GitError`，绝不静默容错。

## 不做的（理由）

- **不做完整网络 `git clone` / `fetch` / `push` 客户端**：传输层涉及 HTTP/SSH/TLS 协商、认证与长连接调度，应由上层组合 `packages/git`、`packages/tls` 与 `packages/inflate` 实现，而不是写死在无副作用的基础协议包内。
- **不做 Packfile（`.pack` / `.idx`）增量压缩与 `.git` 目录文件锁管理**：Packfile 涉及窗口启发式 delta 搜索、大文件随机 I/O 与原子 `.lock` 文件协议，超出零依赖纯值对象与线协议包的边界。
- **不做 SHA-256（`objectFormat = sha256`）仓库扩展**：首版聚焦当前生态占绝对主流的 SHA-1 20 字节 OID 与标准线格式，待后续有真实跨仓库 SHA-256 互操作需求时再单独评估扩展。
