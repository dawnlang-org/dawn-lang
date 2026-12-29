# L4b-2：最小纯 ASCII `b"..."` 字面量与 `BytesView` 零拷贝序列/前缀模式

> 状态：**current**。Wave 3 收官表面语法（Dawn 1.0 硬封顶 4 项表面形式全部落地），对应实现见 `selfhost/src/{front,check,ir,c,jvm,lsp}/`。

## 1. 背景与目标

协议与文本解析器（`packages/{http1,http2,tls,url,yaml,toml,web}`）在按字节分派请求头、状态行与引号字段时，长期需要把前缀判断写成嵌套 `if view.starts_with(v, bytes.utf8("GET ")) { let rest = view.drop(v, 4) ... }` 或手写 `view.get(v, 0)` 下标分支。这些写法既冗长，又在每次比较时通过 `bytes.utf8("...")` 临时构造堆上 `Bytes`。

本设计落地 Dawn 1.0 前最后一项表面语法能力，由两块正交机制组成：

1. **最小纯 ASCII `b"..."` 字面量**（「`b"..."` 就是一串 `b'x'`」）：表达式位置定型为 `Bytes` 并以零分配常量形式降级；模式位置仅作用于 `BytesView`，用于精确匹配或字节前缀匹配。
2. **`BytesView` 零拷贝序列与前缀模式**：将现有列表模式（`[]`、`[a, b]`、`[b'"', ..rest]`、`[b'0'..=b'9' | b'A'..=b'Z', ..]`）封闭扩展至 `BytesView`，并引入专用字节前缀模式 `b"GET " ++ tail`，全程不复制底层载荷、不硬编码 `BytesView` 私有字段布局。

## 2. 词法、语法与格式化

### 2.1 最小纯 ASCII `b"..."` 词法（`BYTE_STRING`）

- 词法器在主扫描循环与字符串插值跳过循环同步识别紧邻的 `b"`，产出独立 token `BYTE_STRING`（`K_BYTE_STRING`），保留原文 `text` 供 `dawn fmt` 无损往返，解码后的纯 ASCII 载荷存于 `segs`（`[SText(...)]`）。
- 仅接受单行纯 ASCII 可打印字符（`0x20..0x7E`）与与 `b'x'` 完全一致的转义集（`\n`、`\r`、`\t`、`\0`、`\\`、`\'`、`\"`、`\x00..\x7F`）。
- **无插值**：`$` 是普通 ASCII 字节 `0x24`（`b"hello$world"` 直接表示 11 字节）。
- **拒绝项**：拒绝三引号多行 `b"""..."""`、反引号原始 `b`...``、非 ASCII 字符（如 `b"é"`）、高字节转义 `\x80..\xFF`、`\u{...}` 与未转义控制字符，均在词法期给出明确诊断与替代提示。

### 2.2 模式文法与专用前缀 AST 节点

- **表达式位置**：`EByteStr(v: Bytes, lo, hi)` 定型为 `Bytes`。
- **整视图字节匹配**：在模式位置单独出现 `b"HTTP/1.1"` 解析为 `PLit(EByteStr(...))`。
- **专用字节前缀模式**：当 `BYTE_STRING` 后紧跟 `++`（`PLUSPLUS`）时，解析为专用 AST 节点 `PBytePrefix(prefix: Bytes, tail: Pattern, lo, hi)`，支持任意合法子模式作尾部，例如：
  - `b"GET " ++ rest`
  - `b"HTTP/1." ++ [b'0'..=b'1']`
  - `b"POST " ++ [b'/', ..rest]`
  - `b"OK" ++ _`
  - `b"A" ++ b"B" ++ rest`
  - `let b"Bearer " ++ tok = hdr else { return Err("unauthorized") }`
- `++` 优先级高于或-模式 `|`，因此 `b"GET " ++ rest | b"POST " ++ rest` 按 `(b"GET " ++ rest) | (b"POST " ++ rest)` 解析。
- **禁止后缀与中缀**：在 `PBind`/`PWild`/`PList`/`PLit` 后出现 `++` 时解析器直接报错拒绝（例如 `rest ++ b"end"`），防止隐式回溯与 O(N) 扫描。
- **格式化（`dawn fmt`）**：`K_BYTE_STRING` 与 `K_STRING` 同属值终结 token，`b"..."` 原样保留（含转义与 `$`），`b"GET " ++ rest` 在 `++` 两侧各留一空格，无损幂等往返。

## 3. 类型检查与穷尽性

### 3.1 封闭类型白名单

- `BytesView`（`std/view.BytesView`）加入 `match` 审查值白名单（`scrut_ok`），其他不透明记录类型继续被拒绝。
- **序列模式 `PList` 封闭边界**：仅允许匹配 `List[T]` 与 `std/view.BytesView`；严禁开放给 `String`、`Bytes` 或用户 trait。在 `BytesView` 上：
  - 元素子模式定型为 `Int`（`0..255`，与 `b'x'`、`b'0'..=b'9'` 及 `view.at`/`view.get` 完全对称）；
  - `..rest` 绑定零拷贝切片 `rest: BytesView`。
- **`b"..."` 与 `b"..." ++ tail` 模式边界**：仅允许匹配 `std/view.BytesView`；在 `String`、`Bytes`、`List` 或其他类型上直接报错并给出提示（例如改用 `view.of(...)` 或字符串字面量）。`tail` 按 `BytesView` 递归检查，绑定变量在 `else` 块与或-模式中遵循既有规则。

### 3.2 穷尽性（`exhaustive.dawn`）

- 为 `SPat` 新增不透明不可穷尽原语 `SBytePat`（对应 `TPByteEq` 与 `TPBytePrefix`）。
- 在 `SWild` 检查中，`BytesView` 复用与 `List[Int]` 相同的长度探测规则：
  - `[]` 与 `[_, ..]`（或 `[b, ..rest]`）联合覆盖长度 `0` 与 `>= 1`，构成穷尽匹配；
  - 仅包含 `b"..."` / `b"..." ++ tail` 而无 `_` 或完整长度覆盖时始终视为开放、要求 `_` 兜底；
  - `let b"Bearer " ++ tok = hdr else { ... }` 判定为可反驳（合法）；`let [..all] = hdr else { ... }` 判定为不可反驳（报错，应改用普通 `let`）。

## 4. Core IR 常量零分配与 `BytesView` 受控降级协议

### 4.1 常量零分配 `CBytes(v: Bytes)`

在 Core IR（`ir/core.dawn`）新增 `CBytes(v: Bytes)`（与 `CStr(v: String)` 完全对称）：

- **Native C 后端（`c/emitc.dawn`）**：发射静态只读 `static const unsigned char _t_data[N+1]` 与 `static dawn_bytes _t_lit = {{DAWN_IMMORTAL, DAWN_K_BYTES}, _t_data, N}`，运行期零堆分配、零 RC 计数变更、零 ASan/LSan 泄漏、原生支持 `\0` 空字节与空载荷 `b""`。
- **JVM 后端（`jvm/emit.dawn`）**：复用既有的 `gen_load_const(..., CVBytes(v), TyBytes, ...)` 静态去重 `[B` 常量池字段，零次重复分配、原生支持 `\0`。
- **`comptime` 解释器（`ir/interp.dawn`）**：`CBytes(v)` 直接求值为 `VBytes(v)`，与运行期完全一致。

### 4.2 `BytesView` 受控降级协议（绝不硬猜私有字段布局）

`ir/lower.dawn` 严禁读取 `BytesViewRep` 的内部字段顺序或偏移，全部经由 `std/view` 公开接口受控降级，并依赖短路 `&&`（`CAnd`）严格保证长度下界：

1. **整视图相等 `TPByteEq(bs)`**：
   - 空字面量 `b""`：`len(subj) == 0`（经 `CImpl("std/view", LEN_ID, t, "len")`）；
   - 非空字面量：`len(subj) == len(bs) && std/view.starts_with(subj, CBytes(bs))`。
2. **字节前缀 `TPBytePrefix(bs, tail)`**：
   - 前缀谓词：`starts_with(subj, CBytes(bs))`（`std/view.starts_with` 内部先检 `len(bs) <= len(subj)` 再逐字节比较，绝不越界读）；
   - 若 `tail` 为 `TPWild`：仅求值前缀谓词，不调用 `drop`；
   - 若 `tail` 为 `TPBind(sym, _)`：仅在前缀匹配成功后绑定 `sym = std/view.drop(subj, len(bs))`（零拷贝窗口平移）；
   - 一般 `tail`（如 `[b'0'..=b'1']`、`[b'/', ..rest]`）：在前缀谓词短路通过后，对 `std/view.drop(subj, len(bs))` 递归执行子模式匹配与绑定。
3. **序列模式 `TPList`（当审查值类型为 `BytesView`）**：
   - 先验 `len(subj) >= pre + post`（有 `..`）或 `len(subj) == pre + post`（无 `..`）；
   - 短路通过后再按 `std/view.at(subj, i)`（前缀）与 `std/view.at(subj, len - j)`（后缀）读取单字节 `Int`；
   - `..rest` 通过 `std/view.drop`（无后缀时）或 `std/view.slice`（有后缀时）产出零拷贝 `BytesView`。

## 5. 自举种子边界

在 `v0.111.0` 双链种子晋级前，自举闭包（`selfhost/src/`、`std/`、`compiler-plan/` 与 `packages/{fspath,inflate,json,sha2}/`）严格禁止直接使用 `b"..."` 或 `BytesView` 模式语法，确保现行 `v0.110.0` 种子可稳定完成双链 `B == C` 自举。

## 6. 不做的（理由）

- **非 ASCII 字节串、三引号 `b"""..."""`、反引号原始 `b`...`` 与 `$` 插值**：违背「`b"..."` 就是一串 `b'x'`」的最小心智模型；非 ASCII 载荷已有 `bytes.utf8("...")` 与 `bytes.from([...])`。
- **后缀/中缀拼接模式（`rest ++ b"end"`、`a ++ b"-" ++ b`）**：引入隐式扫描与潜在回溯，且与「无隐式高代价操作」原则冲突；需要搜索分隔符请显式调用 `view.split_once` / `view.strip_suffix`。
- **`[.. "GET ", ..rest]` 混合展开语法**：在列表展开位置混入字节串字面量语义混乱，已由专用 `b"GET " ++ rest` 替代。
- **`String` 或 `Bytes` 上的序列/前缀模式**：`String` 切片涉及 UTF-8 码点边界与分配，`Bytes` 切片会产生堆拷贝；封闭限定于 `BytesView` 守住「模式匹配永不隐式复制载荷」不变量。
- **把 `BytesView` 或任何改动放入 `std/bytes.dawn`**：`std/bytes.dawn` 处于 `TILE_PATHS` 内，保持其零触碰可免去无谓的 66 份 GPU 账本重录。
