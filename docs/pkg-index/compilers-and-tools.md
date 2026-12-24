# 编译器、解析器与工具包设计索引

> 状态：**current**

| 文档 | 生命周期 | 说明 |
|---|---|---|
| [pkg-elf-design.md](../pkg-elf-design.md) | current | 纯 Dawn 零依赖 System V ABI ELF64 二进制解析、校验与安全加固检查包 `packages/elf`（`elf/elf`）：支持小端/大端头段节解析、无 UBSan 溢出边界防线、`.symtab`/`.dynsym`/`.dynamic`/`SHT_RELA`/4 与 8 字节对齐 `PT_NOTE`（含小写 hex GNU Build-ID）提取，以及 PIE、NX 栈与 RELRO（None/Partial/Full）检查，实测对拍本机 `/bin/true` 与 `dawnc` 且 Native/JVM/ASan 全绿。 |
| [pkg-expr-design.md](../pkg-expr-design.md) | current | 纯 Dawn 零依赖沙箱化 CEL 风格表达式与规则求值引擎包 `packages/expr`（`expr/expr`）：Pratt 运算符优先级解析器、精确 1-based 行列号诊断、静态自由变量提取 `free_variables`、燃料与内存上限沙箱求值器、严格短路逻辑、只读 `let` 词法作用域、CEL 风格 `all`/`exists`/`filter`/`map` 推导宏与安全内置函数方法库，Native/JVM/ASan 全绿。 |
| [pkg-git-design.md](../pkg-git-design.md) | current | `packages/git` 纯 Dawn 零外部依赖 Git 对象模型（SHA-1/松散对象/Tree/Commit/Tag）、`pkt-line` 线协议、`git-check-ref-format` 规则与 `.gitconfig` 解析设计。 |
| [pkg-i18n-design.md](../pkg-i18n-design.md) | current | 纯 Dawn 零依赖国际化与本地化基础包 `packages/i18n`（`i18n/i18n`）：提供 BCP 47 语言标签解析规范化、RFC 4647 `Accept-Language` 权重协商、主流语系 CLDR 基数/序数复数规则、可预编译 ICU MessageFormat 递归模板（`plural`/`select`/`selectordinal`/`offset`/`#`/单引号转义与深度上限）、分级回退 `Catalog` 与定点整数货币格式化，Native/JVM/ASan 全绿。 |
| [pkg-ical-design.md](../pkg-ical-design.md) | current | `packages/ical` 纯 Dawn 零外部依赖 RFC 5545 iCalendar（`.ics`）内容行折叠、组件模型与 `RRULE` 周期展开引擎设计。 |
| [pkg-jsonpath-design.md](../pkg-jsonpath-design.md) | current | 纯 Dawn 零 C IETF RFC 9535 JSONPath 规范查询引擎包 `packages/jsonpath`（`jsonpath/jsonpath`）：完整实现 RFC 9535 正式文法与全部 5 类选择器（名称含 `\uXXXX` 代理对、通配符、I-JSON 整数索引、正/负/零步长切片、逻辑过滤）、`length`/`count`/`value` 内置函数、§2.7 Normalized Path 规范路径输出、`Nothing == Nothing` 与深度对象相等语义及 `QueryLimits` 防爆炸上限，Native/JVM/ASan 全绿。 |
| [pkg-parsec-design.md](../pkg-parsec-design.md) | current | 纯 Dawn 零外部依赖通用解析器组合子基础包 `packages/parsec`（`parsec/parsec`）：基于不可变 UTF-8 字节偏移游标 `Input` 与按需 1-based `line:col` 诊断（`Pos`/`Span`/`format_error`），区分可回溯失败 `Failed` 与 `cut` 提交硬错 `Fatal`，内置零进展循环守卫、`lazy` 递归组合、`ws`/`ident`/溢出安全 `int_lit`/`quoted_string` 及 `chainl1`/`chainr1` 优先级表达式构建块，Native/JVM/ASan 全绿。 |
| [pkg-sat-design.md](../pkg-sat-design.md) | current | 纯 Dawn 零外部依赖 CDCL 布尔可满足性求解器与约束建模包 `packages/sat`（`sat/sat`）：基于 `std/mem` 扁平缓冲实现 2-Watched Literals、1-UIP 冲突学习与非时序回跳、VSIDS/Phase Saving/Luby 重启、增量假设求解与独立模型校验，提供 DIMACS CNF 编解码及 Sinz 线性 `O(n)` AMO/EO 与 Tseitin 门编码，实测覆盖 9x9 数独、8 皇后、PHP(6,5) 与图 3 着色，Native/JVM/ASan 全绿。 |
| [pkg-search-design.md](../pkg-search-design.md) | current | 纯 Dawn 零外部依赖嵌入式全文搜索引擎包 `packages/search`（`search/search`）：完整实现多字段加权倒排索引与增删改、五步 Porter 词干提取、停用词与 CJK 双字切词、布尔/短语/前缀/字段限定查询解析器、多字段加权 Okapi BM25 确定性排序及 UTF-8 安全高密度摘要高亮，Native/JVM/ASan 全绿。 |
| [pkg-tui-design.md](../pkg-tui-design.md) | current | 纯 Dawn 零依赖 Sans-I/O 终端 UI 缓冲、最小 ANSI 差分渲染、约束布局与键鼠事件解析包 `packages/tui`（`tui/tui`）：提供防 ESC 注入与 CJK 宽字符对齐的双缓冲网格、`render_diff` 零闪烁最小差分发射、`Fixed`/`Percent`/`Min`/`Fill` 约束布局、框/折行文本/进度条/滚动列表/8 阶柱块 Sparkline 组件及增量 VT100/CSI/SS3/SGR-1006 鼠标/Bracketed Paste 解析器，Native/JVM/ASan 全绿。 |
| [pkg-wasm-design.md](../pkg-wasm-design.md) | current | 纯 Dawn 零外部依赖 WebAssembly 1.0 二进制编解码、结构校验、WAT 反汇编与确定性燃料限步 MVP 解释器包 `packages/wasm`（`wasm/wasm`）：覆盖全核心段与严格 LEB128/段序校验、`to_wat` 缩进反汇编、延迟分页线性内存、无符号截断防 UBSan 算术及除零/越界/栈深/燃料耗尽全沙箱 trap，Native/JVM/ASan 全绿。 |
