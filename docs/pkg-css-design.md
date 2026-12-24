# `packages/css` 纯 Dawn 零依赖 CSS3 解析、特异性、层叠求值与压缩设计

> 状态：current

## 1. 背景与定位

静态站生成、邮件/富文本 HTML 内联样式净化、组件样式压缩与自动化样式分析都需要纯 Dawn 无依赖的 CSS3 处理能力。本包 `packages/css`（公开模块 `css/css`，零外部依赖）遵循 W3C CSS Syntax Level 3 与 Selectors Level 3/4 实现样式表与内联样式解析、精确 `(id, class, type)` 特异性计算、`!important` 层叠求值、带防环检测的 `var(--x, fallback)` 展开、规范格式化/最小化压缩以及安全内联样式净化，在 Native、ASan 与 JVM 三端表现一致。

## 2. 核心设计取舍

### 2.1 CSS3 词法扫描、引号/注释隔离与防 DoS 限额
- 词法器原生识别 `/* ... */` 注释（未闭合报错并携带精确 1-based `line:col`）、单/双引号字符串（含反斜杠转义及字符串内部的 `;`/`}`/`/*`，绝不提前截断声明或规则块）与括号平衡表达式。
- `CssLimits`（`max_depth`、`max_rules`、`max_tokens`）全程守卫深层 `@media`/`@supports` 嵌套与巨型样式表 DoS 输入。
- 区分包含嵌套规则的 `@media`/`@supports`/`@layer`/`@keyframes`、包含声明块的 `@font-face`/`@page` 以及分号结尾的 `@import`/`@charset`；属性名规范化为小写（自定义属性 `--*` 严格保留原大小写！）。

### 2.2 W3C Selectors Level 3/4 特异性 `(a, b, c)` 计算
- `selector_specificity` 按 W3C 规范精确分类：`#id` 计入 `ids`，`.class`、`[attr=...]` 与伪类（`:hover`、`:nth-child(...)`）计入 `classes`，元素名与伪元素（`::before`/`::after` 及传统单冒号 `:before`/`:after`/`:first-line`/`:first-letter`）计入 `types`，`*` 与组合子（空白/`>`/`+`/`~`）为 `(0, 0, 0)`。
- 完整支持功能性伪类：`:where(...)` 恒计 `(0, 0, 0)`；`:is(...)` 与 `:not(...)` 递归求参选择器列表的最大特异性。

### 2.3 层叠优先级、`var()` 循环保护与安全净化
- `compute_cascade` 严格遵循 CSS 层叠三层序：`!important` > `Specificity (ids, classes, types)` > `source_order`（同规则内按声明顺序递增），保序输出最终有效属性表。
- `resolve_custom_properties` 递归展开 `var(--name)` 与嵌套回退 `var(--name, var(--fallback, #000))`，并维护活动栈检测 `--a -> --b -> --a` 环依赖安全终止（不死循环，回退至默认值或保留原值）。
- `minify_stylesheet` 去除注释与末尾多余分号、折叠多余空白的同时保留 `calc(100% - 16px)` 内 `+`/`-` 运算符两侧必需空白，确保 `parse_stylesheet(minify_stylesheet(s))` 语义等价；`sanitize_inline_style` 严格白名单过滤属性并拦截 `expression(`、`javascript:`、`vbscript:`、`url(` 与 `@import`。

## 3. 验证与实测数据

- **完整往返、特异性与层叠测试**：覆盖 `@media` 嵌套、`@keyframes`、`@import`、`!important`、`/* 注释 */`、`content: "a;b}"` 与 `calc(100% - 2rem)` 的 `parse -> print -> parse` 与 `parse -> minify -> parse` 往返；覆盖 W3C 特异性经典用例（`#nav .item > a:hover::after` = `(1, 2, 2)`、`*` = `(0, 0, 0)`、`:where(#id)` = `(0, 0, 0)`、`:is(.a, #b)` = `(1, 0, 0)`、`:not(div.x)` = `(0, 1, 1)`）；覆盖层叠裁决、嵌套 `var()` 回退、循环变量保护、`sanitize_inline_style` 注入拦截及未闭合注释/引号/超深嵌套负控。
- **外部 `[deps]` 冒烟验证**：临时项目直接引用 `packages/css` 运行 README Quick Example 通过。
- **三端门禁**：Native、JVM、ASan+UBSan+LSan（0 泄漏、0 UB）及 26 包 `doc_metadata.py` 逐字节对拍全绿。

## 4. 不做的（理由）

- **不内置浏览器盒模型布局与渲染引擎**：布局计算（Flexbox/Grid/字体整形）属于独立渲染引擎范畴，本包专注语法解析、选择器特异性、层叠/变量求值、压缩与净化。
- **不实现完整 CSS Typed OM 单位换算（如 `em`/`vh` 依赖视口与字体上下文）**：静态层叠保留规范字符串值，由宿主渲染器结合视口上下文求值。
