# 数据格式与标识符基础包设计文档索引

> 状态：current（纯 Dawn 数据格式与标识符基础包（url、uuid、csv、yaml、xml、ini、msgpack、protobuf）设计文档分片索引。）

| 文档 | 状态 | 说明 |
|---|---|---|
| [pkg-url-design.md](../pkg-url-design.md) | current | 纯 Dawn 零外部依赖 RFC 3986 URI/URL 解析、规范化、相对引用解析与查询参数包 `packages/url`（`url/url`）：支持严格 IPv4/IPv6（RFC 5952 压缩与内嵌 IPv4）主机校验、端口边界与默认端口规范化、完整 RFC 3986 §5.4 全部 42 组官方向量及空路径合并、严格 UTF-8 百分号编解码与 `application/x-www-form-urlencoded` 查询参数增删改查，Native/JVM/ASan 全绿。 |
| [pkg-uuid-design.md](../pkg-uuid-design.md) | current | 纯 Dawn 零依赖 RFC 9562 UUID（v4/v5/v7/Nil/Max，内置纯 Dawn SHA-1）、ULID（Crockford Base32 时间有序 128 位 ID 与单调递增）与通用二进制文本编码套件（Hex、RFC 4648 Base64/Base64url/Base32 严格尾比特校验、Bitcoin Base58）基础包 `packages/uuid`（`uuid/uuid`），覆盖 RFC 9562 Appendix A 与 RFC 4648 §10 全套标准向量，Native/JVM/ASan 全绿。 |
| [pkg-yaml-design.md](../pkg-yaml-design.md) | current | 纯 Dawn YAML 1.2 Core Schema 解析、规范序列化与零宏记录编解码包 `packages/yaml`（`yaml/yaml`）：支持多文档流（`---`/`...`）、块级/跨行行内集合、字面与折叠块标量（`|`/`>`/`-`/`+`/缩进数字）、免疫 Billion Laughs 指数炸弹的锚点/别名/合并键（`&`/`*`/`<<`）、严格 YAML 1.2 标量（杜绝挪威问题）、`Json` 互转与复用 `json/codec` 的零 `impl` `Product` 记录编解码，Native/JVM/ASan 全绿。 |
| [pkg-xml-design.md](../pkg-xml-design.md) | current | 纯 Dawn 零依赖 XML 1.0 解析、W3C 命名空间作用域解析与规范序列化基础包 `packages/xml`（`xml/xml`）：完整支持 XML 声明、UTF-8 BOM、预定义实体与数值字符引用、`<![CDATA[...]]>`、注释与处理指令、默认与前缀命名空间继承覆盖（无前缀属性不继承默认命名空间），内置零 XXE / 零 DTD 拒收与 `XmlLimits` 资源限额，提供 DOM 命名空间查询、`emit_xml`/`emit_doc`/`emit_xml_pretty` 无损序列化，Native/JVM/ASan 全绿。 |
| [pkg-ini-design.md](../pkg-ini-design.md) | current | 纯 Dawn 零外部依赖 INI、systemd、`.gitconfig` 与 Java `.properties` 配置包 `packages/ini`（`ini/ini`）：支持多值重复键、大小写选项、带引号子节、单/双引号转义、行尾续行、UTF-8 BOM 剥离、强类型 `ini_get_int`/`ini_get_bool` 与规范写出 `emit_ini`，并完整实现 Java `.properties` 分隔、续行与 `\uXXXX`（含 UTF-16 代理对）无损编解码，Native/JVM/ASan 全绿。 |
| [pkg-msgpack-design.md](../pkg-msgpack-design.md) | current | 纯 Dawn 零 C MessagePack 完整规范编解码包 `packages/msgpack`（`msgpack/msgpack`）：覆盖全部整数/无损 float32+float64/str/bin/array/map/ext 与 32/64/96 位 Timestamp Extension（`-1`，含负时间戳），内置防炸弹 `MpLimits` 与严格 UTF-8/保留字节/超界 uint64 fail-closed 解码，提供 `Json` 互转与零宏 `Product` 强类型记录紧凑二进制编解码，Native/JVM/ASan 全绿。 |
| [pkg-protobuf-design.md](../pkg-protobuf-design.md) | current | 纯 Dawn 零外部依赖 Protocol Buffers v3 线格式与动态模式编解码包 `packages/protobuf`（`protobuf/protobuf`）：完整覆盖无符号 Varint/ZigZag 32/64/Fixed32/64/IEEE-754 浮点、fail-closed 安全限额、流式 `MessageBuilder`、未知字段无损保留、`proto3` IDL 模式解析校验与模式驱动动态消息编解码，Native/JVM/ASan 全绿。 |
