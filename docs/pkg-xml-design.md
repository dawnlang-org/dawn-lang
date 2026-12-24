# `packages/xml` 纯 Dawn 零依赖 XML 1.0 解析、命名空间解析与规范序列化设计

> 状态：current（2026-12-24）

## 1. 背景与目标

WebDAV（`PROPFIND` / `DAV:multistatus`）、RSS/Atom 订阅源、Sitemap、SVG 与通用结构化配置场景均依赖标准 XML 1.0 解析与命名空间查询能力。此前 Dawn 生态缺少独立、零 C 依赖且天然免疫 XXE 的纯 Dawn XML 基础包。

`packages/xml`（模块 `xml/xml`）以 100% 纯 Dawn、零外部依赖、零 C FFI 提供完整 XML 1.0 解析器、W3C Namespaces in XML 1.0 作用域解析器、DOM 查询与构造工具以及紧凑/缩进序列化器，在 Native、JVM 与 WASI 三端语义完全一致。

## 2. 核心设计

### 2.1 DOM 模型与安全限额（Fail-Closed）

- **公开类型**：`XmlError(line, col, message)`、`XmlLimits(max_depth, max_nodes, max_attrs, max_bytes)`、`XmlAttr(name, value, namespace_uri, local_name, prefix)`、`XmlNode`（`Elem` / `Text` / `CData` / `Comment` / `Pi`）、`XmlElement` 与 `XmlDoc(version, encoding, root)`。
- **零 XXE / 零 Billion Laughs 安全边界**：
  - 解析器拒绝一切 `<!DOCTYPE`、`<!ENTITY`、`<!ELEMENT`、`<!ATTLIST` 声明，彻底阻断外部实体注入与实体指数膨胀攻击；
  - 默认限额 `default_limits()` 限制 `max_depth = 64`、`max_nodes = 100000`、`max_attrs = 256`、`max_bytes = 16777216`，所有超限、标签错配、多根元素、重复属性、未绑定前缀、注释内嵌 `--`、非法控制字符与代理码点均返回精确 1-based `line:col` 错误。

### 2.2 W3C XML 1.0 与命名空间作用域解析

- 支持 UTF-8 BOM 剥离、XML 1.0 换行规范化（`\r\n` 与孤立 `\r` 折合为 `\n`）、`<?xml ...?>` 声明、单/双引号属性、自闭合标签、`<![CDATA[...]]>`、注释与处理指令。
- 完整解码 5 个预定义实体（`&lt;`、`&gt;`、`&amp;`、`&quot;`、`&apos;`）及十进制/十六进制数值字符引用（`&#65;`、`&#x1F600;`），按 XML 1.0 §2.2 标量范围严格校验并拒绝 `&#0;`、非法 C0 控制字符与 UTF-16 代理码点。
- 对每个起始标签执行两阶段命名空间绑定：先收集本层 `xmlns` 与 `xmlns:p` 声明（拒绝非法空前缀 URI 及重绑 `xml:`/`xmlns:`），再解析元素与属性的 `(namespace_uri, local_name, prefix)`；严格遵循 W3C Namespaces in XML 1.0 §6.2（无前缀属性不继承默认命名空间）与 §6.3（拒绝展开后 `(ns, local_name)` 重复的属性）。

### 2.3 DOM 查询、构造与规范序列化

- 提供 `attr`、`attr_ns`、`text_content`、`child_elements`、`find_child`、`find_child_ns`、`find_children`、`find_children_ns` 查询接口，以及 `elem`、`xml_attr`、`text_node`、`cdata_node`、`escape_text`、`escape_attr` 构造与转义工具。
- 提供 `emit_xml`、`emit_doc` 与 `emit_xml_pretty`：空元素自动输出自闭合标签，保留命名空间声明属性以支持无损往返，CDATA 序列化自动拆分内嵌 `]]>` 边界确保输出始终良构；美化输出仅在纯元素子节点下缩进，避免破坏混合内容文本空白。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- Native `./bin/dawn test packages/xml`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/xml` 与 ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/xml`，0 泄漏）全部通过；
- `./bin/dawn fmt packages/xml --check`、`./bin/dawn test site`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、25 包清单锁（`site/java-metadata.lock.json` 与 `scripts/native-cli-contract/doc_metadata.py`）与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不支持 DTD / `<!DOCTYPE>` / 自定义实体展开**：外部实体（XXE）与内部实体指数膨胀（Billion Laughs）是 XML 解析器的首要安全风险；WebDAV、RSS/Atom、Sitemap 与现代配置场景均不需要 DTD，fail-closed 拒收是最清晰且零攻击面的设计。
- **不内置 XPath / XSLT / XML Schema 校验引擎**：保持基础包轻量无依赖，DOM 命名空间查询接口已足以覆盖服务端协议与配置提取，复杂查询引擎可作为独立上层包演进。
- **不引入流式拉解析（StAX/SAX）状态机**：当前面向协议消息与配置文件的 DOM 模型配合 `XmlLimits` 字节与节点上限已可安全控制内存，待确有百兆级流式 XML 需求时再另立独立流式模块。
