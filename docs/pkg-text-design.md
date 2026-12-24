# `packages/text` 纯 Dawn 零依赖通用文本算法基础包设计

> 状态：current（2026-12-24）

## 1. 背景与目标

编译器拼写纠错、LSP 模糊补全、全文关键词扫描与替换、代码生成器命名风格转换以及 CLI 帮助文本排版均高度依赖一套稳定、确定、无外部依赖的基础文本算法库。

`packages/text`（模块 `text/text`）以 100% 纯 Dawn、零外部依赖、零 C FFI 提供三大能力域：Unicode 码点编辑距离与 IDE 模糊匹配、KMP 与 Aho-Corasick 线性多模式自动机，以及智能词切分、7 种命名风格转换、URL Slugify 与段落折行缩进规整，在 Native、JVM 与 WASI 三端保持完全一致的行为。

## 2. 核心设计

### 2.1 Unicode 编辑距离、Jaro-Winkler 与最优 DP 模糊匹配

- **编辑距离**：全部基于 `code_points` 标量码点序列计算，正确支持 ASCII、中文 CJK 与 Emoji：
  - `levenshtein(a, b)` 采用两行滚动动态规划，$O(nm)$ 时间、$O(\min(n, m))$ 空间；
  - `damerau_levenshtein(a, b)` 实现 OSA（Optimal String Alignment）三行滚动动态规划，支持单步相邻换位，满足非负性、自反性与对称性；
  - `normalized_similarity(a, b)` 将 Levenshtein 距离映射至 `[0.0, 1.0]`。
- **Jaro 与 Jaro-Winkler**：严格按标准窗口 `max(0, max(m, n) / 2 - 1)` 匹配字符并统计半换位计数，`jaro_winkler` 默认前缀加权 `p = 0.1`（最多 4 码点），精确吻合 `"MARTHA"`/`"MARHTA"`（`0.961111`）与 `"DIXON"`/`"DICKSONX"`（`0.813333`）经典参考值。
- **IDE 模糊匹配与建议**：
  - `fuzzy_match(pattern, candidate) -> Option[FuzzyMatch]` 采用二维动态规划求最优子序列打分与回溯位置列表（避免贪心算法误选分散前缀），对字符串开头、分隔符后词首、CamelCase 边界、连续命中与大小写精确匹配给予明确加分，对跳跃间隔施加惩罚；
  - `did_you_mean(query, candidates, max_results)` 结合大小写无关 Damerau-Levenshtein 相似度、Jaro-Winkler 与模糊命中加分进行排序与阈值过滤，并按确定性平局规则输出前 `max_results` 条建议。

### 2.2 KMP 与 Aho-Corasick 线性时间子串搜索

- **`kmp_find_all(text, pattern)`**：顺序构造 LPS 前缀函数并在 $O(n + m)$ 时间内找出全部重叠命中起始码点下标；空模式返回空列表。
- **`AhoCorasick` 多模式自动机**：
  - `ac_compile(patterns)` 拒绝空模式列表与任何空串模式（fail-closed）；通过 `Map[Int, Map[Int, Int]]` 构建 Unicode Trie，再以显式队头下标 BFS 构造失败指针 `fail` 与直达最近接受祖先的字典后缀链 `dict_link`，最终冻结为按状态下标 $O(1)$ 访问的 `List` 结构；
  - `ac_find_all(ac, text)` 在 $O(n + z)$ 扫描内顺着 `dict_link` 报告全部重叠命中，并按 `(start, end, pattern_index)` 确定性排序；
  - `ac_contains_any(ac, text)` 命中即刻短路返回；
  - `ac_replace_leftmost_longest(ac, text, replacements)` 校验替换列表长度一致后，按最左最长不重叠规则单趟构造替换结果。

### 2.3 智能命名风格转换、Slugify 与文本排版

- **`split_words(s)`**：按非字母数字分隔符、小写/数字到大写（`camelCase`、`xml2Json` -> `["xml2", "Json"]`）以及连续缩略词边界（`HTTPSServer` -> `["HTTPS", "Server"]`、`getHTTPResponse` -> `["get", "HTTP", "Response"]`）精准分词。
- **7 种命名转换与 Slugify**：`to_snake_case`、`to_screaming_snake_case`、`to_camel_case`、`to_pascal_case`、`to_kebab_case`、`to_title_case` 与 `slugify`。
- **文本排版**：`word_wrap(text, max_width)` 对 `max_width <= 0` fail-closed 拒绝，保留空行段落边界并按空白贪心折行（超长单词独占一行不断裂）；`dedent(text)` 剥离所有非空行最小公共前导空白；`indent(text, prefix)` 对所有非空行添加前缀。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- Native `./bin/dawn test packages/text`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/text` 与 ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/text`，0 泄漏 0 UB）全部通过；
- `./bin/dawn fmt packages/text --check`、`./bin/dawn test site`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、26 包清单锁（`site/java-metadata.lock.json` 与 `scripts/native-cli-contract/doc_metadata.py`）与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不内置正则表达式或全文倒排索引**：正则匹配由独立包 `packages/regex` 承担，BM25/HNSW 检索由 `packages/llm` 承担；`packages/text` 专注零依赖的纯字符串距离、线性精确多模式自动机与排版转换。
- **不做复杂 Unicode 音译（如全量拉丁音标表或汉字转拼音）**：避免将数百 KB 静态查表塞进基础包；`slugify` 专注标准 ASCII 字母数字归并与分隔符规整。
- **不在 `word_wrap` 中强行截断超长单词或 URL**：强行拆断 URL 或代码标识符会破坏 CLI 输出与文档链接语义，保留超长词独占一行更安全。
