# Web 与网络协议基础包设计文档索引

> 状态：current（纯 Dawn Web 与网络协议基础包（html、css、markdown、mime、http1、http2、net、email、graphql）设计文档分片索引。）

| 文档 | 状态 | 说明 |
|---|---|---|
| [pkg-html-design.md](../pkg-html-design.md) | current | `packages/html` 纯 Dawn 零外部依赖 HTML5 容错解析、CSS 选择器与 XSS 净化包设计。 |
| [pkg-css-design.md](../pkg-css-design.md) | current | `packages/css` 纯 Dawn 零依赖 CSS3 样式表/选择器解析、W3C 特异性计算、层叠与 `var()` 求值、格式化压缩与安全净化设计。 |
| [pkg-markdown-design.md](../pkg-markdown-design.md) | current | 纯 Dawn 零外部依赖 CommonMark + GFM 解析与安全渲染包 `packages/markdown`（`markdown/markdown`）：提供结构化 `Doc`/`Block`/`Inline` AST、ATX/Setext 标题、嵌套围栏与引用块、嵌套列表与 GFM 任务列表/对齐表格/删除线、引用链接与多反引号代码、O(n) 预扫防病态回溯与 64 层深度上限、去重 TOC slug、YAML/TOML Frontmatter 拆分及默认防 XSS 安全 HTML 渲染，Native/JVM/ASan 全绿。 |
