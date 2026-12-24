# `packages/df` 纯 Dawn 零依赖列式 DataFrame 与关系分析引擎设计

> 状态：current（2026-12-24）

包名：`packages/df`（导入路径 `df/df`），纯 Dawn 实现（Native / JVM / WASI 一致，零 C FFI，零外部依赖）。

## 1. 背景与目标

数据分析管线、基准汇总脚本、CLI 报表工具与规则统计场景频繁需要对结构化表格做投影、过滤、去重、稳定排序、分组聚合与多表连接。此前 Dawn 生态已有 CSV/JSON/SQLite 等读写与存储包，但缺少内存中的通用关系代数与列式表计算层。

`packages/df` 以不可变类型化列式存储为核心，达成以下目标：

1. **严格类型化且支持缺失值的列式模型**：每列为同构 `Option` 列表（`IntData` / `FloatData` / `StrData` / `BoolData`）；构造 `DataFrame` 时即 fail-closed 强制所有列长度一致、列名非空且唯一。
2. **完整核心关系代数算子**：提供投影与列变换（`df_select` / `df_drop` / `df_rename` / `df_with_column` / `df_fill_null` / `df_drop_nulls`）、行过滤与去重（`df_filter` / `df_filter_rows` / `df_distinct`）、$O(n \log n)$ 稳定多键归并排序（`df_sort_by`，支持每键独立升/降序及 `nulls_last`）、确定性首次出现序分组聚合（`df_group_by`：`Count` / `CountNonNull` / `Sum` / `Mean` / `Min` / `Max`，自动跳过 `Null` 并拒绝非数值列做 `Sum`/`Mean`）以及支持 1:N / M:N 的哈希连接（`InnerJoin` / `LeftJoin` / `RightJoin`，同名非键列自动加 `_right` 后缀，外连接未匹配精确补 `CellNull`）。
3. **描述统计与多格式渲染**：`df_describe` 为所有数值列生成 `count`/`nulls`/`mean`/`min`/`max` 摘要表；内置对齐 ASCII 框表（`df_to_ascii_table`）、GFM Markdown 表（`df_to_markdown`）与 RFC 4180 安全引号转义 CSV（`df_to_csv`）。

## 2. 架构与关键取舍

### 2.1 同构列存与显式 `Option` 缺失值

不采用按行存放 `Map[String, Cell]` 的动态行存方案，而将列数据封装为 `IntData` / `FloatData` / `StrData` / `BoolData` 四种变体：

- 数值聚合、描述统计与排序比较直接遍历同构列，避免每格动态类型分派；
- `None` 一等表示缺失值，避免 NaN 或哨兵整数污染；浮点排序内置全序 NaN 比较函数（`cmp_float_total`），保证稳定排序无反对称违约。

### 2.2 双射复合键编码与确定性顺序

`df_distinct`、`df_group_by` 与 `df_join` 需要按单列或多列构造哈希键。采用类型前缀加长度前缀编码（如 `N;`、`I2:42;`、`S3:foo;`、`B1:1;`），严格消除 `Null`、`""`、`"0"`、`0`、`0.0` 与 `false` 之间的哈希碰撞，同时保持首次出现组序与左/右表连接行序在 Native / JVM / WASI 三端完全一致。

## 3. 公开 API 概览（`df/df`）

- 类型：`DfError`、`ColType`、`Cell`、`ColumnData`、`Column`、`DataFrame`（不透明）、`SortKey`、`AggSpec`、`JoinKind`
- 列与表构造访问：`col_int`、`col_float`、`col_str`、`col_bool`、`col_type`、`col_len`、`df_empty`、`df_from_columns`、`df_shape`、`df_columns`、`df_column`、`df_cell`、`df_head`、`df_tail`、`df_slice`
- 关系算子：`df_select`、`df_drop`、`df_rename`、`df_with_column`、`df_fill_null`、`df_drop_nulls`、`df_filter`、`df_filter_rows`、`df_distinct`、`df_sort_by`、`df_group_by`、`df_join`
- 统计与渲染：`df_describe`、`df_to_ascii_table`、`df_to_markdown`、`df_to_csv`

## 4. 不做的（理由）

1. **不做惰性查询计划与谓词下推优化器**：引入逻辑/物理计划树、表达式重写与代价模型会大幅膨胀源码体积，超出轻量零依赖内存表格包的定位；当前严格按调用顺序即时求值，语义清晰易调试。
2. **不做流式外存分块与 Arrow/Parquet 零拷贝绑定**：避免引入外部 C 依赖或 IO 效应，保持 100% 纯函数跨后端一致。
