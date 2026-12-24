# `packages/markdown` 纯 Dawn CommonMark + GFM 解析与安全渲染包设计

> 状态：current（2026-12-24）

## 1. 背景与目标

博客系统、技术文档站、静态站点生成器与 LLM 对话渲染均需要一套零外部依赖、结构化 AST 与默认防 XSS 的 Markdown 解析与渲染基础设施。此前仓内仅在 `site` 内部维护面向静态站的专用子集，缺乏面向通用场景的独立标准包。

`packages/markdown`（模块 `markdown/markdown`）以 100% 纯 Dawn、零外部依赖、零 C FFI 实现 CommonMark 核心与 GFM 扩展（表格、任务列表、删除线、围栏代码块、自动链接）解析器、目录 TOC 提取器、YAML/TOML Frontmatter 拆分器、纯文本摘要提取器与默认防 XSS 的 HTML 渲染器，在 Native、JVM 与 WASI 三端语义完全一致。

## 2. 核心设计

### 2.1 结构化 AST 与两趟解析

- **公开 AST**：
  - `Doc`、`Block`（`Heading(level, text, inlines, slug)`、`Paragraph`、`CodeBlock`、`BlockQuote`、`BulletList`、`OrderedList`、`ListItem(checked, blocks)`、`Table(headers, aligns, rows)`、`ThematicBreak`）
  - `Inline`（`Text`、`Code`、`SoftBreak`、`HardBreak`、`Emph`、`Strong`、`Strikethrough`、`Link`、`Image`）、`TableAlign`、`TocEntry` 与 `RenderOptions`
- **块级与行内能力**：
  - 首趟跳过围栏代码块收集全篇引用链接定义 `[ref]: url "title"`（支持前向引用与大小写/空白折叠匹配）；
  - 块级解析覆盖 ATX/Setext 标题、反引号/波浪线围栏代码块（长围栏内嵌短围栏与 info string）、缩进代码块、嵌套引用块、紧密/松散无序与有序列表（含缩进嵌套与 GFM `- [ ]`/`- [x]` 任务列表）、GFM 对齐管道表格（支持 `\|` 转义与行列宽规整）及分隔线；
  - 行内解析覆盖多反引号代码（含首尾单空格剥离）、强调/加粗/三重组合、GFM 删除线、内联与引用链接/图片、ASCII 标点转义、自动链接与硬/软换行。
- **线性时间与防爆栈保护**：
  - 行内解析前单趟 O(n) 预扫各闭合界符（右括弧、右翼 `*`/`_`、`~~`、`>`）的最右可达位置，避免对 `[[[[...`、`*a *a ...` 等未闭合病态输入退化为指数回溯；
  - 块级与行内递归统一设置 `MAX_DEPTH = 64` 深度上限，免疫超深嵌套引用或列表导致栈溢出。

### 2.2 默认 XSS 纵深防御、TOC 与 Frontmatter

- **`RenderOptions` 安全默认值**：`allow_raw_html = false`、`sanitize_urls = true`、`add_heading_ids = true`、`hard_breaks = false`；全部文本、代码与属性值均做严格 HTML 实体转义；URL 清洗先剥离 ASCII 控制字符与空白再按协议白名单校验（放行相对路径、`http`/`https`/`mailto`/`ftp`/`tel` 与图片专用位图 `data:image/{png,jpeg,gif,webp};base64,`），直接中性化大小写/空白混淆的 `javascript:`、`vbscript:`、`data:text/html` 与 `data:image/svg+xml`。
- **目录与摘要工具**：`parse` 期间为所有标题分配文档级去重 GitHub 风格 `slug`（同名依次追加 `-1`、`-2`），`extract_toc(doc)` 与 `render_html(doc)` 锚点严格一致；`plain_text(doc)` 提取纯文本供检索索引；`split_frontmatter(input)` 无损拆分顶部 `---`（YAML）或 `+++`（TOML）元信息块。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- Native `./bin/dawn test packages/markdown`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/markdown` 与 ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/markdown`，0 泄漏 0 UB）全部通过；
- `./bin/dawn fmt packages/markdown --check`、`./bin/dawn test site`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、25 包清单锁（`site/java-metadata.lock.json` 与 `scripts/native-cli-contract/doc_metadata.py`）与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不内置 HTML 实体全量 2,200+ 命名表与 Raw HTML AST 解析器**：默认场景以安全转义为优先，引入完整 HTML5 解析树与全量命名实体表会显著增大包体并扩大 XSS 攻击面；确需直出 HTML 的受控场景可通过 `allow_raw_html = true` 显式打开。
- **不在本包内耦合具体 YAML/TOML 解析器依赖**：`split_frontmatter` 以 `(format, raw_text)` 无损切分头部，调用方可按需交由 `packages/toml` 等包解析，保持 `packages/markdown` 零外部包依赖。
