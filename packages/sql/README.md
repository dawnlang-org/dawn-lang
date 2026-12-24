# packages/sql

Pure-Dawn zero-dependency multi-dialect parameterized SQL query builder and
lexer (`sql/sql`). Eliminates SQL injection by construction across SQLite,
PostgreSQL, and MySQL while providing an exact, fail-closed SQL tokenizer and
statement splitter with zero external dependencies and identical behavior
across Native, JVM, and WASI backends.

## Features

- **Dialect and parameterized safety model**:
  - `Dialect`: `Sqlite` (`?` and `"ident"`), `Postgres` (`$1`, `$2`, ... and
    `"ident"`), and `Mysql` (`?` and `` `ident` ``).
  - `SqlParam`: `PNull`, `PBool(Bool)`, `PInt(Int)`, `PFloat(Float)`,
    `PString(String)`, `PBytes(Bytes)`.
  - `quote_ident` and `quote_qualified`: fail-closed against empty names, NUL
    bytes, and ASCII control characters while escaping embedded quote
    delimiters (`""` or `` `` ``).
- **Composable type-safe expression AST (`SqlExpr`)**:
  - `col`, `qcol`, `param` (`p_null`, `p_bool`, `p_int`, `p_float`, `p_str`,
    `p_bytes`), comparisons (`eq`, `neq`, `lt`, `lte`, `gt`, `gte`, `like`,
    `ilike`), null checks (`is_null`, `is_not_null`), `between`, `in_params`
    (empty list compiles safely to `1 = 0`, never invalid `IN ()`), boolean
    combinators (`and_all`, `or_all`, `not_expr`), aggregates (`count_all`,
    `count_col`, `sum_col`, `avg_col`, `min_col`, `max_col`), and `expr_as`.
- **DML, CTE, and set-operation builders**:
  - `SelectQuery`: `select_from`, `select_cols`, `select_distinct`, `join`
    (`Inner`/`Left`/`Right`/`Full`), `where_expr`, `group_by`, `having`,
    `order_by` (`Asc`/`Desc` and `NullsDefault`/`NullsFirst`/`NullsLast`),
    `limit`, `offset`, `with_cte`, `union_with`, `union_all_with`,
    `build_select`.
  - `InsertQuery`: `insert_into`, `add_row` (strict arity check),
    `on_conflict_do_nothing`, `on_conflict_do_update`, `returning`,
    `build_insert`.
  - `UpdateQuery` and `DeleteQuery`: `set_col`, `where_expr`, `returning`, and
    fail-closed guard requiring explicit `allow_unbounded` when `WHERE` is
    omitted.
- **SQL lexer and statement splitter**:
  - `tokenize_sql`: scans single/double/backtick-quoted literals, PostgreSQL
    dollar-quoted strings (`$$...$$` and `$tag$...$tag$`), `--` and `/* */`
    comments, numbers, keywords/identifiers, `?` / `$1` placeholders, and
    operators; fails closed on unterminated strings or comments.
  - `split_statements`: splits multi-statement scripts at top-level `;` while
    ignoring semicolons inside quotes, dollar-quotes, and comments.
