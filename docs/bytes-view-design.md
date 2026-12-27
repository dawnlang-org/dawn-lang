# `std/view`（`BytesView` 零拷贝字节切片视图）设计文档

> 状态：**current**（Wave 1 `L4a`，随 `std/view.dawn` 落地；遵循后 `v0.110.0` 三模型共识总规划，零触碰 `std/bytes.dawn` 与 `TILE_PATHS`）。

## 1. 背景与动机

Dawn 的协议与格式解析包（`packages/web`、`http1`、`http2`、`toml`、`yaml`、`mime`、`multipart`、`ssh`、`redis`、`json`、`inflate` 等）长期使用手工 `(raw: Bytes, pos: Int, end: Int)` 游标配合反复调用 `bytes.slice`（全仓实测 `1,102` 处 `bytes.slice`、`77` 个包文件含手写字节游标）。每次 `bytes.slice` 都会分配并复制新的 `Bytes` 载荷，既增加堆分配与 Perceus RC 流量，又容易在解析边界处写出越界或错位偏移。

`std/view` 提供标准零拷贝不可变字节切片视图 `BytesView`，在不引入任何新表面语法、不改动编译器/运行时 ABI、且不触发 GPU 账本重录的前提下，统一字节解析器的窗口切片、有界扫描与显式脱离复制语义。

## 2. 为什么放在独立模块 `std/view.dawn` 而非 `std/bytes.dawn`

1. **守住 `TILE_PATHS` 隔离边界**：`scripts/tile-gpu-diff/inputs.py` 将 `std/bytes.dawn` 纳入 `TILE_PATHS` 摘要。若将 `BytesView` 写入 `std/bytes.dawn`，任何 `BytesView` 演进都会迫使三卡（`sm_86`/`sm_90`/`sm_100`）重录 66 份 GPU 差分账本。独立为 `std/view.dawn` 并置于 `std/modules.txt` 尾部可使 `TILE_PATHS` 摘要保持零漂移。
2. **依赖与测试自洽**：置于 `std/bytes`、`std/list`、`std/map` 之后，使得 `std/view.dawn` 自身内联测试即可直接验证 `Map[BytesView, V]` 跨缓冲查找与 `list.sort` 排序契约。
3. **无选择性效果导入**：`std/view.dawn` 仅使用模块限定导入（`use std/bytes`、`use std/list`、`use std/map`），零效果依赖，天然满足 `incremental-semantics-contract/identity.py` 约束。

## 3. 表示与四条强制不变量

`BytesView` 仿照 `std/bytes.dawn` 的 `Buf`/`BufRep` 采用名义不透明类型封装：

```dawn
type BytesViewRep = { buf: Bytes, lo: Int, hi: Int }
pub opaque type BytesView = BytesViewRep
```

1. **逻辑不可变且无捕获（`^{}`）**：`BytesView` 仅持有不可变 `Bytes` 与闭开区间 `[lo, hi)`（恒满足 `0 <= lo <= hi <= len(buf)`），绝不指向作用域 Arena 内存。
2. **严格有界扫描（不变量 1）**：`index_of_byte`、`index_of`、`starts_with`、`ends_with`、`strip_prefix`、`strip_suffix`、`split_once_byte`、`split_once`、`trim_ascii_ws` 与 `is_ascii` 全部严格限制在 `[v.lo, v.hi)` 内扫描，先钳相对偏移再相加，绝不在底层整块 `buf` 上做无界查找后再过滤，也绝不匹配横跨 `v.hi` 的分隔符或读取 `v.hi` 之后的字节。
3. **按窗口内容定义 `Eq`、`Ord`、`Hash`、`Show`（不变量 2）**：四个 trait 均仅依赖窗口 `[lo, hi)` 的长度与字节序列，完全忽略底层 `buf` 身份与偏移量（例如 `"aGET"[1:4]` 与 `"GETb"[0:3]` 必须相等、同哈希、可在 `Map[BytesView, V]` 互查，且 `Show` 绝不泄露窗口之外的字节）。
4. **显式区分 `copy(v)` 与 `to_bytes(v)`（不变量 3）**：
   - `copy(v)` 保证分配全新紧凑 `Bytes` 副本，彻底脱离底层大缓冲（即使 `lo == 0 && hi == len(buf)` 也复制），适用于长生命周期缓存、异步队列与跨域传递，防止钉住大缓冲；
   - `to_bytes(v)` 在整缓冲视图（`lo == 0 && hi == len(buf)`）下 O(1) 零拷贝直返底层 `Bytes`，否则返回紧凑切片。

## 4. 自举闭包分期

`selfhost/src/`、`std/`、`compiler-plan/`、`packages/json/` 与 `packages/inflate/` 位于编译器自举输入闭包内。在推进包含 `std/view` 的新种子（`seq6`）之前，上述自举闭包不引入 `use std/view`；非自举包（如 `packages/web`、`http1`、`toml`、`yaml`、`mime` 等）可在当前版本立即消费 `std/view`。

## 5. 不做的（理由）

- **暂不做 `StrView`**：在 `jvm-final` 裁决落地前，JVM 侧 `String` 为 UTF-16 `java.lang.String` 而原生侧为 UTF-8 字节数组，双后端零拷贝 `StrView` 语义与偏移单位分裂；按三模型共识推迟至 `jvm-final` 之后再评估。
- **不把物理传参 ABI 写入规范**：当前逻辑表示为 3 字段不可变记录值，C 后端小结构拆箱传参作为后续独立优化推进，不固化为语言规范承诺。
- **不引入新的底层运行时原语或修改 `std/bytes.dawn`**：首版以纯 Dawn 有界扫描满足正确性与 `TILE_PATHS` 零漂移目标；若后续真实大报文压测表明某扫描热路径受限于逐字节循环，再独立评估双端点有界 `RtBytes` 原语并随单次三卡 GPU 账本窗口合入。
- **不指向 Arena 内存**：保持 `BytesView` 恒为无捕获值类型（`^{}`），避免在业务解析接口层暴露 `@s` 作用域参数。
