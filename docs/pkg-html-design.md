# `packages/html` 纯 Dawn 零外部依赖 HTML5 容错解析、CSS 选择器与 XSS 净化包设计

> 状态：current

## 1. 背景与定位

网页正文抓取、博客/论坛富文本安全净化（类似 Ammonia/DOMPurify）、OG 元信息提取与 RAG 网页预处理都需要一套不因畸形标签崩溃、具备防炸弹上限、且基于真实 DOM 的 HTML5 解析与净化引擎。

`packages/html`（公开模块 `html/html`）零外部依赖、零 C FFI，提供容错 HTML5 词法与树构建、CSS 选择器查询、白名单 XSS 净化器、正文/链接提取与规范安全序列化，在 Native、JVM 与 WASI 三端保持完全一致的行为。

## 2. 核心设计取舍

### 2.1 容错 HTML5 解析与三道资源上限
- 显式内置 `HtmlLimits(max_depth, max_nodes, max_bytes)`（默认深度 128、节点 100,000、输入 16 MiB），在超过任意阈值时 fail-closed，阻断深嵌套与节点爆炸攻击。
- 规范小写化标签与属性名；正确处理全部 14 种 HTML5 void 空元素（永不吞并后续兄弟节点）、`<!DOCTYPE>`、注释、`<script>`/`<style>` 原始文本区（避免内部 `<` 误拆标签）、单/双/无引号与布尔属性以及缺失结束标签的栈回退自动闭合。
- `decode_entities` 覆盖常用命名实体及十进制/十六进制数值实体，并将零值、代理区或越界码点安全替换为 `U+FFFD`。

### 2.2 自顶向下 CSS 选择器引擎
- 支持标签、`*`、`#id`、`.class`、6 种属性操作符（`[a]`、`=`、`^=`、`$=`、`*=`、`~=`）、复合选择器、后代（`A B`）、直接子代（`A > B`）与逗号分组（`A, B`）。
- 匹配时按文档顺序遍历树并自右向左验证祖先链，同时对空选择器、悬挂组合符、未闭合属性括号或非法操作符 fail-closed 报错。

### 2.3 基于 DOM 的白名单 XSS 净化（拒绝正则洗标签）
- `sanitize_html` 先完整解析 DOM（已完成实体解码），再按 `SanitizePolicy` 白名单重建子树：
  - `script`/`style`/`iframe`/`object`/`embed`/`svg`/`math`/`noscript`/`template` 连同子树整体剥离；
  - 所有以 `on` 开头的事件属性一律剥离；
  - `href`/`src` 先剔除 ASCII 空白与 C0 控制字符，再严格核对协议白名单（`http`/`https`/`mailto` 或相对路径），彻底拦截 `&#106;avascript:`、`JaVa\t\nScRiPt:`、`vbscript:`、`data:text/html` 等混淆绕过。

## 3. 验证与契约

包内 3 组完整单测覆盖含 `<!DOCTYPE>`/void 标签/原始 `<script>`/缺闭合标签/多类实体的真实网页解析、CSS 选择器全套语法与非法选择器负控、XSS 攻防矩阵与正常安全 HTML 保留、`extract_text`/`extract_links` 以及深嵌套/超节点/超字节三类 DOM 炸弹拦截。Native、JVM、ASan+UBSan+LSan 三端与 26 包 `doc_metadata.py` 逐字节对拍全绿。

## 4. 不做的（理由）

- **不实现 WHATWG 完整 Adoption Agency 错位标签重排算法与 Foster Parenting**：这些用于浏览器渲染历史遗留畸形表格页面；通用解析、抓取与净化场景采用规范栈回退自动闭合即可满足安全与确定性需求，同时保持实现清晰可审计。
- **不支持复杂 CSS 伪类（`:nth-child`/`:has()`）**：保留核心高频选择器子集，避免引入完整样式计算引擎复杂度。
