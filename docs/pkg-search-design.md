# `packages/search` 纯 Dawn 多字段加权倒排索引、BM25 与全文搜索引擎设计

> 状态：current（2026-12-24）

## 1. 背景与目标

静态文档站、个人博客、本地知识库与服务端检索都需要零外部依赖、确定性排序的嵌入式全文搜索引擎，覆盖词干归一化、中文检索、布尔/短语/前缀/字段限定查询、多字段加权 Okapi BM25 相关性排序及摘要高亮。此前仓库内缺乏独立、可复用的纯 Dawn 全文搜索包。

`packages/search`（模块 `search/search`）以 100% 纯 Dawn、零外部依赖、零 C FFI 实现完整分析器、倒排索引、查询解析求值与摘要高亮，在 Native、JVM 与 WASI 三端语义一致。

## 2. 核心设计

### 2.1 文本分析器、Porter 词干提取与 CJK 双字切词

- **分析配置与词元**：`AnalyzerConfig(lowercase, use_stemmer, filter_stopwords, cjk_bigrams)`、`default_analyzer_config()` 与 `Token(term, position, byte_start, byte_end)`。词法扫描直接跟踪 UTF-8 原始字节偏移与单调递增位置编号；过滤英文停用词时保留位置增量，避免被删停用词两侧的词误拼成相邻短语。
- **完整五步 Porter Stemmer（`porter_stem`）**：纯 `Bytes` 实现标准 Martin Porter（1980）Steps 1a 至 5b 词干提取（`running -> run`、`compilers -> compil`、`generalizations -> gener`、`relational -> relat`），避免逐字符 UTF-8 重扫描。
- **CJK 双字切词**：对连续汉字/假名/韩文段在 `cjk_bigrams = true` 时切分重叠双字（单字保留单字）并记录精确跨字 UTF-8 字节区间，使中文短语、词项与前缀检索均原生可用。

### 2.2 多字段加权倒排索引与增删改（`SearchIndex`）

- **数据结构**：不透明类型 `SearchIndex` 基于持久化 `std/map` 维护三层倒排表 `term -> (doc_id -> (field_name -> List[Int] positions))`、文档元信息表 `docs`（含每字段词数与文档所含 `(field, term)` 集合）与每字段总词数 `total_field_len`。
- **精确维护统计量**：`index_upsert` 在覆写既有 `doc_id` 前先调用 `index_remove` 清理旧倒排项、扣减旧字段总词数并剔除空词条，保证 `index_doc_count`、`index_term_count`、文档频率 DF 与字段平均长度 `avgdl` 始终精确无残留。

### 2.3 查询解析、Okapi BM25 排序与 UTF-8 安全高亮

- **递归下降查询解析（`parse_query`）**：构建 `Query` AST（`QTerm`、`QPrefix`、`QPhrase`、`QNot`、`QAnd`、`QOr`），运算符优先级为 `OR` < 显式/隐式 `AND` < `-`/`NOT` < 括号与字段限定项；对空查询、未闭合引号、空短语、不匹配括号、裸通配符 `*` 及非法二元运算符位置 fail-closed 报错。
- **多字段加权 Okapi BM25（`search` / `search_query`）**：采用平滑正值 IDF `ln(1 + (N - df + 0.5) / (df + 0.5))` 与按字段权重叠加的 BM25 计分，精确验证短语连续位置差；结果按分数降序、相同分数按 `doc_id` 字典序确定性破平局。
- **高密度摘要高亮（`build_snippet`）**：按 Unicode 标量边界滑动 `max_chars` 窗口选取命中密度最高的上下文，合并重叠命中字节区间（包括重叠 CJK 双字），绝不截断多字节 UTF-8 码点。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- 单元测试覆盖多字段 BM25 相关性排序（`title` 权重高于 `body`）、文档覆写与删除后旧词条清零且 DF/平均长度精确、短语位置精确匹配（区分 `"fast compiler"` 与 `"compiler is fast"`）、前缀 `comp*` 与嵌套 `(A OR B) AND -C` 布尔查询、中文 UTF-8 双字检索与摘要高亮不截断多字节码点、Porter 词干典型用例，以及空查询、未闭合引号、不匹配括号、未知字段、非法 BM25 参数与负数 `limit` 等全套负控；
- Native `./bin/dawn test packages/search`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/search`、ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/search`，0 泄漏 0 UB）、`./bin/dawn test site`、`./bin/dawn fmt packages/search --check`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、26 包文档元数据双端逐字节对拍与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不内置磁盘段文件（SSTable / mmap）持久化**：保持 `SearchIndex` 为纯值数据结构、零 `!Fs` 副作用，便于直接嵌入静态站点生成、测试与内存检索服务；持久化序列化可在应用层按需组合。
- **不内置模糊编辑距离（Levenshtein 自动机）与同义词词典**：核心包聚焦精确倒排、Porter 词干、前缀与位置短语检索，避免引入额外状态机与语料词典体积。
- **不内置中文分词词典（如 Jieba HMM）**：重叠 CJK 双字切词零词典体积即可兼顾中文召回率与短语精确度，适合零依赖嵌入式基础包定位。
