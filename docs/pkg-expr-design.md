# `packages/expr` 纯 Dawn 沙箱化 CEL 风格表达式与规则求值引擎设计

> 状态：current（2026-12-24）

## 1. 背景与目标

RBAC/ABAC 权限策略、特性开关（feature flag）、监控告警条件与路由过滤普遍需要安全执行由配置或用户提供的轻量表达式。这类场景既要求接近 CEL（Common Expression Language）的直观语法与严格短路语义，又要求绝对无副作用、无死循环、无内存膨胀攻击，且具备静态变量依赖提取能力。

`packages/expr`（模块 `expr/expr`）以 100% 纯 Dawn、零外部依赖、零 C FFI 实现 Pratt 运算符优先级解析器、静态自由变量分析与燃料计费沙箱求值器，在 Native、JVM 与 WASI 三端保持完全一致的行为与诊断。

## 2. 核心设计

### 2.1 数据模型、限额与行列号诊断

- **运行时值 `Value`**：`VNull`、`VBool(Bool)`、`VInt(Int)`、`VFloat(Float)`、`VString(String)`、`VList(List[Value])` 与 `VMap(List[(String, Value)])`（保留键插入顺序）。
- **预编译表达式 `Expr`**：不透明 AST 句柄，每个语法节点携带 1-based `line`/`col` 源码坐标，支持一次编译、多次按不同上下文求值，并使运行期错误同样精确定位到对应子表达式。
- **沙箱限额 `EvalLimits`**：
  - `max_steps`：总求值燃料上限（默认 `10000`），覆盖节点求值、运算符、函数调用、集合遍历与深度相等比较，耗尽即刻 fail-closed 报错；
  - `max_depth`：最大语法与求值嵌套深度（默认 `64`），解析期与求值期双重拦截深括号与深调用炸弹；
  - `max_string_bytes`：单字符串 UTF-8 字节上限（默认 `65536`），在字符串拼接、`join` 与 `replace` 分配前严格预检；
  - `max_list_len`：单列表元素上限（默认 `4096`），拦截列表拼接、`split`、`filter`、`map` 的线性/倍增膨胀。
- **诊断类型 `ExprError`**：`{ line: Int, col: Int, message: String }`，并提供 `format_error`。

### 2.2 词法、Pratt 优先级解析与静态分析

- **字面量与词法**：支持 `null`、`true`/`false`、64 位有符号十进制整数（含溢出检测）、有限 IEEE-754 浮点、双/单引号字符串（支持 `\n`/`\r`/`\t`/`\\`/`\"`/`\'`/`\0`/`\uXXXX`/`\UXXXXXXXX` 与非法代理码点拦截）、列表 `[a, b]`、映射 `{"k": v}`（严格拒收重复键）以及 `//` 单行注释。
- **完整优先级与语义**：
  1. 只读局部绑定 `let x = e1; e2`（右结合，词法作用域遮蔽，禁止绑定保留字）；
  2. 条件三元 `cond ? a : b`（右结合，严格短路）；
  3. 逻辑 `||` 与 `&&`（严格短路，仅接受布尔操作数）；
  4. 相等 `==`/`!=` 与关系 `<`/`<=`/`>`/`>=`/`in`（`in` 支持列表成员、映射键存在与子串包含）；
  5. 加减 `+`/`-` 与乘除模 `*`/`/`/`%`（严格除零/模零、`INT64_MIN / -1` 溢出与 `NaN`/`Inf` 拒绝）；
  6. 一元 `-`/`!` 与后缀链（`a.b`、`a[i]`、`f(...)`、`x.m(...)` 以及 CEL 推导宏 `all`/`exists`/`filter`/`map` 的函数与方法双形态）。
- **静态自由变量提取 `free_variables(expr)`**：静态遍历 AST 并维护词法绑定集合（`let` 绑定变量与推导宏迭代变量），按首次出现顺序去重返回所有外部上下文变量名，不把内置函数名误判为上下文变量。

### 2.3 安全内置库与 Fail-Closed 护栏

- **通用内置**：`len`、`has(map, key)`、`type_of(v)`、`coalesce(a, b, ...)`（严格短路）、`min`、`max`、`abs`、`clamp`、`int`、`float`、`string`。
- **字符串内置**：`contains`、`starts_with`、`ends_with`、`lower`、`upper`、`trim`、`split`、`join`、`replace`（同时支持函数与方法调用，空匹配串 `replace(s, "", rep)` 严格拒绝防膨胀）。
- **集合高阶推导**：`all(list, x, pred)`、`exists(list, x, pred)`、`filter(list, x, pred)`、`map(list, x, body)`（同时支持 `list.all(x, pred)` 形态；`all`/`exists` 支持短路退出，每轮迭代严格扣减燃料）。
- **Fail-Closed 原则**：除零/模零、64 位有符号算术溢出、`NaN`/`Inf`、越界下标、未知变量或字段、类型错配、燃料耗尽与字符串/列表膨胀均返回明确 `ExprError`，不发生静默强制转换或崩溃。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- Native `./bin/dawn test packages/expr`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/expr` 与 ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/expr`，0 泄漏 0 UB）全部通过；
- `./bin/dawn fmt packages/expr --check`、`./bin/dawn test site`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、26 包清单锁（`site/java-metadata.lock.json` 与 `scripts/native-cli-contract/doc_metadata.py`）与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不支持用户自定义 `while`/递归函数或任意宿主回调**：表达式引擎定位为可安全执行不可信策略规则的非图灵完备沙箱，禁止无界循环与宿主副作用才能在编译与运行期以简单燃料模型保证必定终止。
- **不引入正则表达式依赖**：保持 `packages/expr` 零外部依赖，基础字符串匹配由 `contains`/`starts_with`/`ends_with` 覆盖，复杂模式匹配交由独立正则包组合。
- **不做隐式弱类型转换（如 `"1" + 2` 或非布尔值真值转换）**：策略与告警条件中最常见的生产缺陷源自静默类型强转；整数与浮点允许显式算术升级，其余类型差异要求显式调用 `int()`/`float()`/`string()`。
