# `packages/sqlite` 零宏类型安全行编解码 (`sqlite/codec`) 设计

> 状态：current（2026-12-20）

## 1. 背景与目标

`packages/sqlite` 0.1.0 通过 C extern ABI 提供了作用域连接 (`with_db`)、事务 (`with_tx`) 与物化查询 (`query(db, sql, args, cols) -> Result[Rows, ForeignError]`)，但业务代码（例如 `dawnop-site` 的博客、网盘与会话查询）每条查询都需要手写：

1. 与 `SELECT` 列一一对应的 `[ColInt, ColText, ...]` 转换清单；
2. 逐列下标读取 `row[0]`、`row[1]` 并做 `match` 解包与 `Null` 判空；
3. `INSERT`/`UPDATE` 时的逐字段 `[Integer(...), Text(...), ...]` 参数拼装。

手工按位置下标拆装容易在列增删或顺序变动时悄然错位，且排查时缺乏字段名定位。借助近期落地的两项领域中立语言底座，可以在**零过程宏、零运行时反射、零改动 `sqlite_stub.c`** 的前提下彻底消除上述样板代码：

- `derive Product`（[derive-product-design.md](derive-product-design.md)）：在 prelude 提供 `HNil`/`HCons[H, T]` 与 `Product[R]`（`to_product`、`from_product`、`field_names`）。
- 轻量静态 Supertrait 蕴含约束（[supertrait-design.md](supertrait-design.md)）：允许 `RowDecode[R]: Product[R]`、`RowEncode[R]: Product[R]` 与菱形组合 `RowCodec[R]: RowDecode[R] + RowEncode[R]` 在编译期静态强制产品结构约束，并让默认方法 `row_fields` 直接调用父类 `Product.field_names`。

本文档记录 `packages/sqlite` 0.2.0 新增模块 `sqlite/codec` 的架构、类型推断设计与边界取舍。

## 2. 分层协议与类型推断设计

`packages/sqlite/src/codec.dawn` 按三层组织，全部构建在标准 `sqlite/sqlite` 公开面之上：

### 2.1 标量编解码层：`FromSql[T]` 与 `ToSql[T]`

- `pub type Proxy[T] = Proxy`：零尺寸类型载体，使调用方在尚未构造 `R` 值之前即可按静态类型查询列转换种类与字段名。
- `FromSql[T]` 提供四项静态能力：`sql_col(Proxy[T]) -> sqlite.Col`、`sql_type_name(Proxy[T]) -> String`、`sql_sample(Proxy[T]) -> T`、`from_sql(sqlite.Value) -> Result[T, ForeignError]`。
- `ToSql[T]` 提供 `to_sql(T) -> sqlite.Value`。
- 内建标量实现覆盖：`Int`、`Float`、`Bool`（SQLite `INTEGER` `0`/`1`，拒绝其他整数并返回 `sqlite.type_mismatch`）、`String`、`Bytes`（经 `std/bytes.to_hex`/`from_hex` 无损编码为小写十六进制 `TEXT`，非法十六进制报 `sqlite.type_mismatch`）以及泛型可空列 `impl[T: FromSql] FromSql[Option[T]]` / `impl[T: ToSql] ToSql[Option[T]]`（将 `sqlite.Null` 映射为 `None`，并沿用内层类型 `T` 的 `sql_col` 转换请求）。

### 2.2 异构列表递归层：`FromRowList[L]` 与 `ToParamsList[L]`

- `FromRowList[L]` 沿 `HNil` 与 `HCons[H, T]` 结构递归合成：
  - `list_cols` 递归收集与记录字段声明顺序完全一致的 `List[sqlite.Col]`；
  - `list_sample` 递归构造占位 `L`；
  - `decode_list(values, offset, fields)` 按列下标逐项解码，遇到缺列、多余列或标量类型不匹配时附带列序号与编译器生成的字段名 `fields[offset]`。
- `ToParamsList[L]` 沿 `HNil` 与 `HCons[H, T]` 将记录值无样板展开为 `List[sqlite.Value]`。

### 2.3 Supertrait 编解码层与零 `HCons` 标注推导

Dawn 采用局部双向类型推断且不支持 `where R.Repr: FromRowList` 关联类型约束。为此 `codec.dawn` 提供三个桥接辅助函数：

- `product_cols[R: Product, L: FromRowList](p: Proxy[R], to_repr: fn(R) -> L) -> List[sqlite.Col]`
- `product_sample[R: Product, L: FromRowList](p: Proxy[R], to_repr: fn(R) -> L, from_repr: fn(L) -> R) -> R`
- `decode_product_row[R: Product, L: FromRowList](values: List[sqlite.Value], to_repr: fn(R) -> L, from_repr: fn(L) -> R) -> Result[R, ForeignError]`

关键设计取舍在于**将 `to_repr: fn(R) -> L` 置于 `from_repr: fn(L) -> R` 之前**：

1. `p: Proxy[R]` 或期望返回类型 `Result[R, ForeignError]` 先绑定具体记录类型 `R`；
2. 校验 `r => to_product(r)` 时，参数 `r` 获得具体类型 `R`，`to_product(r)` 急切归约 `R.Repr` 为具体的 `HCons[..., HNil]` 并立即绑定 `L`；
3. 随后校验 `repr => from_product(repr)` 时，`repr` 已拥有具体类型 `L`，编译器自动求解 `FromRowList[L]` 字典，用户代码全程无需手写任何 `HCons` 类型或字段名列表。

在此之上建立菱形 Supertrait 体系：

- `pub trait RowDecode[R]: Product[R]`：要求 `row_cols`、`row_sample`、`decode_row_values`，并通过默认方法 `fn row_fields(p: Proxy[R]) -> List[String] = field_names(row_sample(p))` 直接复用父类 `Product.field_names`。
- `pub trait RowEncode[R]: Product[R]`：要求 `encode_row_values(row: R) -> List[sqlite.Value]`。
- `pub trait RowCodec[R]: RowDecode[R] + RowEncode[R] { }`：双向标记子 trait。

高层查询与绑定接口全部基于 `RowDecode`/`RowEncode`：

- `decode_row[R: RowDecode](values)`：解码单行，列数或类型不匹配时返回带字段名的 `sqlite.column_count` / `sqlite.type_mismatch`。
- `query_as[R: RowDecode](db, sql, args)`：自动推导 `List[sqlite.Col]` 执行查询并逐行解码；底层 `sqlite.column_count` 错误同样补全预期列数与 `[field1, field2, ...]` 列表，逐行错误前缀 `row <idx>:`。
- `query_one_as[R: RowDecode](db, sql, args)`：严格要求恰有 1 行，0 行返回 `sqlite.no_rows`，多于 1 行返回 `sqlite.too_many_rows`。
- `query_opt_as[R: RowDecode](db, sql, args)`：0 行返回 `Ok(None)`，1 行返回 `Ok(Some(r))`，多于 1 行返回 `sqlite.too_many_rows`。
- `bind_record[R: RowEncode](row)`：按字段声明顺序生成 `List[sqlite.Value]` 绑定参数列表。

## 3. 错误契约与向后兼容性

1. **既有 `sqlite/sqlite` 零破坏**：未修改 `packages/sqlite/src/sqlite.dawn`、`sqlite_stub.c`、`sqlite_api.h`，现有 `Value`/`Col` 的穷举 `match` 与 `scripts/sqlite-contract/mutate.py` 全部 27 组 ABI 变异锚点保持原样。
2. **新增可恢复错误码（沿用 `sqlite.` 前缀）**：`sqlite.type_mismatch`、`sqlite.no_rows`、`sqlite.too_many_rows`。
3. **跨后端一致性**：纯编解码接口（`FromSql`、`ToSql`、`FromRowList`、`ToParamsList`、`decode_row`、`bind_record`）在 JVM 与 Native 双后端语义完全一致；实时查询接口（`query_as`、`query_one_as`、`query_opt_as`）委托 `sqlite.query`，在 JVM 与 WASI 上稳定返回 `sqlite.unsupported_backend`。
4. **合同版本同步**：`packages/sqlite/dawn.toml` 升级至 `0.2.0` 后，`scripts/sqlite-contract/run.py` 的 `url_consumer` 从 `packages/sqlite/dawn.toml` 动态读取包版本号，避免未来次版本升级再次出现硬编码版本漂移。

## 4. 不做的（理由）

- **不在 0.2.0 为 `sqlite.Value` / `sqlite.Col` 新增 `Blob` / `ColBlob` 变体**：向现有公开和类型追加构造器会破坏下游对 `Value`/`Col` 的穷举模式匹配，且需要改动 `sqlite_stub.c` 并扩展 `sqlite-contract` 的 C ABI 变异矩阵。0.2.0 通过 `std/bytes.to_hex`/`from_hex` 以小写十六进制 `TEXT` 无损承载 `Bytes`（与 SQLite 内建 `hex()`/`unhex()` 互通）；若未来需要原生 `BLOB` 二进制线格式，应作为独立 ABI 提案与主版本升级推进。
- **不引入按列名 (`Rows.names`) 动态哈希查找或大小写折叠映射**：按 `SELECT` 列位置与 `Product` 字段声明顺序静态一一对应，开销为 O(k) 无哈希分配，且天然兼容 `AS` 别名、表达式列与重复列名；同时错误信息仍通过 `Product.field_names` 指出目标字段名，兼顾确定性与可读性。
- **不做 SQL 语句生成、ORM 或编译期 SQL 校验**：保持 `sqlite/codec` 为薄、可组合、显式 SQL 的行编解码层，把 SQL 控制权完整留给调用方。
- **不增加编译器内建 `derive RowCodec` 专有派生**：编译器保持领域中立，不认识 SQLite；通过通用的 `derive Product` 与静态 Supertrait，只需几行样板即可将任意记录接入 `RowCodec`，并把同一套机制复用到 JSON、表单与 GPU 参数包等所有领域。
