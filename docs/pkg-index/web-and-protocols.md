# Web 与网络协议基础包设计文档索引

> 状态：current（纯 Dawn Web 与网络协议基础包（html、css、markdown、mime、http1、http2、net、email、graphql）设计文档分片索引。）

| 文档 | 状态 | 说明 |
|---|---|---|
| [pkg-html-design.md](../pkg-html-design.md) | current | `packages/html` 纯 Dawn 零外部依赖 HTML5 容错解析、CSS 选择器与 XSS 净化包设计。 |
| [pkg-css-design.md](../pkg-css-design.md) | current | `packages/css` 纯 Dawn 零依赖 CSS3 样式表/选择器解析、W3C 特异性计算、层叠与 `var()` 求值、格式化压缩与安全净化设计。 |
| [pkg-markdown-design.md](../pkg-markdown-design.md) | current | 纯 Dawn 零外部依赖 CommonMark + GFM 解析与安全渲染包 `packages/markdown`（`markdown/markdown`）：提供结构化 `Doc`/`Block`/`Inline` AST、ATX/Setext 标题、嵌套围栏与引用块、嵌套列表与 GFM 任务列表/对齐表格/删除线、引用链接与多反引号代码、O(n) 预扫防病态回溯与 64 层深度上限、去重 TOC slug、YAML/TOML Frontmatter 拆分及默认防 XSS 安全 HTML 渲染，Native/JVM/ASan 全绿。 |
| [pkg-mime-design.md](../pkg-mime-design.md) | current | 纯 Dawn 零外部依赖 MIME 与内容协商包 `packages/mime`（`mime/mime`）：提供 RFC 9110 Media-Type 解析与 `Accept`/`Accept-Encoding`/`Accept-Language` 千分位 q-value 内容协商、18 类 WHATWG 魔数文件类型嗅探与 90+ 扩展名注册表、Quoted-Printable、RFC 2047 UTF-8 `B`/`Q` 编码词与防 CRLF 注入的 RFC 5322 `multipart/alternative` 邮件编解码，Native/JVM/ASan 全绿。 |
| [pkg-http1-design.md](../pkg-http1-design.md) | current | `packages/http1` 纯 Dawn 零外部依赖 Sans-I/O RFC 9112/9110 HTTP/1.1 线协议、防请求走私、Chunked 流式编解码与 Cookie/Cache-Control 设计。 |
| [pkg-http2-design.md](../pkg-http2-design.md) | current | 纯 Dawn 零外部依赖 Sans-I/O RFC 9113 HTTP/2 与 RFC 7541 HPACK 基础包 `packages/http2`（`http2/http2`）：完整实现 61 项静态表、FIFO 动态表、256 符号规范 Huffman 编解码（通过 RFC 7541 Appendix C.1 至 C.6 全部官方向量逐字节对拍）、10 类标准二进制帧增量拆包与连接/流流量控制状态机，严格 fail-closed 拦截伪头违规、交错 `CONTINUATION`、压缩炸弹与窗口溢出，Native/JVM/ASan 全绿。 |
| [pkg-net-design.md](../pkg-net-design.md) | current | 纯 Dawn 零依赖网络地址、CIDR 路由与 RFC 1035 DNS 线协议基础包 `packages/net`（`net/net`）：提供 IPv4/IPv6（RFC 5952 规范压缩、内嵌 IPv4）、`SocketAddr`、RFC 6890 语义分类谓词、CIDR 网段包含/重叠/拆分、泛型最长前缀匹配（LPM）路由表 `RouteTable[T]` 及带压缩指针防环与越界拦截的 RFC 1035 DNS 报文编解码，Native/JVM/ASan 全绿。 |
| [pkg-email-design.md](../pkg-email-design.md) | current | `packages/email` 纯 Dawn 零依赖 RFC 5322/2045/2047 MIME 邮件编解码与 Sans-I/O RFC 5321 SMTP 协议原语设计。 |
| [pkg-graphql-design.md](../pkg-graphql-design.md) | current | `packages/graphql` 纯 Dawn 零依赖 GraphQL（October 2021）词法、Executable+SDL 解析、规范 §5 静态校验、查询深度/字段估算与格式化压缩设计。 |
