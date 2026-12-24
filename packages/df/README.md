# df

Pure-Dawn, zero-dependency immutable columnar DataFrame and relational
analytics engine with typed nullable columns (`Int`, `Float`, `String`, `Bool`),
relational algebra operators, stable multi-key sorting, deterministic hash
joins, grouped aggregations, summary statistics, and ASCII / Markdown / CSV
formatting.

Why this package exists. Structured tabular analytics (joining tables,
filtering, grouping, sorting, summarizing numeric columns, and exporting clean
tables or CSV) is a foundational workflow across CLI tools, benchmarks, and
data pipelines. `packages/df` stores each column as a homogeneous typed
nullable list inside an immutable `DataFrame` with zero external dependencies
and identical deterministic behavior across Native, JVM, and WASI targets.

## Features

- **Typed Columnar Model**: `ColType` (`ColInt`, `ColFloat`, `ColStr`,
  `ColBool`), `Cell` (`CellInt`, `CellFloat`, `CellStr`, `CellBool`,
  `CellNull`), `Column`, and `DataFrame` enforcing equal column lengths and
  unique non-empty column names fail-closed (`DfError`).
- **Projection & Cleaning**: `df_select`, `df_drop`, `df_rename`,
  `df_with_column`, `df_fill_null`, `df_drop_nulls`, `df_head`, `df_tail`,
  `df_slice`.
- **Filtering, Distinct & Stable Sorting**: `df_filter`, `df_filter_rows`,
  `df_distinct` (first-seen order), and $O(n \log n)$ stable merge-sort
  `df_sort_by` supporting multiple `SortKey`s with per-key `ascending` and
  `nulls_last`.
- **GroupBy & Aggregations**: `df_group_by` with `AggCount`,
  `AggCountNonNull`, `AggSum`, `AggMean`, `AggMin`, `AggMax`, deterministic
  first-seen group order, automatic `Null` skipping, and strict type checks.
- **Hash Joins**: `df_join` supporting `InnerJoin`, `LeftJoin`, and `RightJoin`
  (1:1, 1:N, M:N), automatic `_right` suffixing on colliding non-key columns,
  and exact `CellNull` padding on unmatched outer rows.
- **Summaries & Rendering**: `df_describe`, `df_to_ascii_table`,
  `df_to_markdown`, and RFC 4180 `df_to_csv`.

## Quick Example

```dawn
use df/df.{
  AggCount,
  AggSum,
  DfError,
  LeftJoin,
  SortKey,
  col_int,
  col_str,
  df_from_columns,
  df_group_by,
  df_join,
  df_sort_by,
  df_to_markdown,
}

pub fn sales_summary() -> Result[String, DfError] = {
  let orders = df_from_columns([
    col_int("cust_id", [Some(1), Some(2), Some(1)]),
    col_int("amount", [Some(100), Some(50), Some(250)]),
  ])?
  let customers = df_from_columns([
    col_int("cust_id", [Some(1), Some(2)]),
    col_str("region", [Some("East"), Some("West")]),
  ])?
  let joined = df_join(orders, customers, "cust_id", "cust_id", LeftJoin)?
  let grouped = df_group_by(joined, ["region"], [
    AggCount(out_name = "orders"),
    AggSum(col_name = "amount", out_name = "total"),
  ])?
  let sorted = df_sort_by(grouped, [SortKey { col_name = "total", ascending = false, nulls_last = true }])?
  Ok(df_to_markdown(sorted))
}
```

## Non-Goals

Lazy query planners, predicate pushdown optimizers, and out-of-core disk
streaming are intentionally excluded so `packages/df` remains a small,
predictable, zero-dependency in-memory relational library.
