# L6b-Diag：离线复用与借用诊断（`dawn check --explain reuse`）设计

> 状态：**current**

## 1. 背景与定位

Dawn 的 C 后端基于 Perceus 引用计数实现三类核心零分配优化：

1. **全程序参数借用推断（`c/infer.dawn`）**：将只读引用参数标为 `borrowed`，消除调用点 `dup` 与退出点 `drop`。
2. **ADT 原地复用（`c/rc.dawn` `CReset` / `CReuse`）**：当死亡的拥有态 ADT 绑定后继同类型构造器或记录更新时，将其释放改写为 `CReset` 令牌并交由 `CReuse` 复用原内存块。
3. **字段窃取与线性容器转移（`c/rc.dawn` `CSteal` 与 `intr_owned_args`）**：取消 `CReset` 之前的字段 `dup`+`drop` 对，并在 `array_steal` / `array_with` / `array_push` 等原语末次消费时直接转移所有权。

按照后 `v0.110.0` 语言演进共识，Dawn 刻意**不**引入 `fip` / `fbip` 关键字或函数属性（避免将 C 后端具体优化启发式固化为语言语法破坏面），而是以离线只读诊断工具 `dawn check --explain reuse` 与白盒契约探针的形态提供可观测性。

## 2. 零开销架构与不变量

- **正常编译路径 0 改动、0 开销**：`selfhost/src/c/rc.dawn` 的 `rc_module(m, modes)` 及其状态结构 `RSt`、`RCx` 保持原样，不增加状态字段、不改写热路径分支，也不改动任何变异门禁锚点。
- **同源保真**：`rc_module_explained` 先直接调用生产 `rc_module(m, modes)`，随后对 `(pre_rc, post_rc)` 逐函数做只读结构化分析，从源头保证诊断结果与真实代码生成 100% 一致且对 `emitc` 产出零字节影响。
- **缓存隔离**：在原生驱动 `selfhost/src/nmain.dawn` 中，携带 `--explain` 的 `dawn check` 既不读取也不写入常规 `cli_cache`，防止热缓存把报告短路成 `ok` 或污染缓存状态。
- **对称 CLI 与 fail-closed**：支持 `--explain reuse` 与 `--explain=reuse`（Native 与 JVM 驱动一致）；对未知主题（如 `--explain foo`）或缺失主题参数在加载 std 与目标前直接返回退出码 `2`；不修改既有 `dawn --help` 与无 `--explain` 路径输出。

## 3. 诊断分类明细

### 3.1 参数借用推断（`params:`）

针对每个非字典引用参数及证据参数，报告最终模式与原因：

| 模式 | 原因标签 | 含义 |
| :--- | :--- | :--- |
| `borrowed` | `read-only` | 所有使用均为借用读位置，零 `dup` / 零 `drop` |
| `owned` | `fn-typed` | 函数类型参数（高阶调用约定固定为 `owned`） |
| `owned` | `closure-or-default-body` | 闭包体或 trait 默认方法（无借用表键） |
| `owned` | `closure-pinned` | 函数被闭包捕获，调用点无法读取借用表 |
| `owned` | `list-primitive-owned` | `std/pvec` 列表原语消费槽位 |
| `owned` | `rebuilt-adt-projection` | 拆解并重建同 ADT，刻意保持 `owned` 以触发 `CReset`/`CReuse` |
| `owned` | `consumed-in-body` | 在函数体内直接进入消费位置（返回、构造、赋值或 owned 原语） |
| `owned` | `propagated-owned` | 传递给下游 `owned` 参数的跨过程传播 |

### 3.2 构造器复用、字段窃取与线性原语（`events:`）

- `[reuse-hit]`：`CReuse` 命中，标明目标 `Adt.Ctor(slots=N)`、复用的源变量与窃取字段索引列表。
- `[reuse-miss]`：堆分配构造器（`arity >= 1`；零元静态单例不计入未命中）未复用，按优先级给出精准原因：
  - `arity-over-64`（超过 64 槽位复用上限）
  - `short-circuit-pinned`（位于 `&&` / `||` 右侧条件求值区）
  - `token-across-loop-boundary`（同 ADT 令牌跨循环边界不可消费）
  - `source-loop-carried`（同 ADT 源变量跨循环迭代存活）
  - `source-still-live`（同 ADT 源变量在构造点之后仍有引用/多处别名）
  - `source-not-reset`（同 ADT 源变量仍在作用域或分支内持有）
  - `source-borrowed`（同 ADT 源变量为借用参数或视图，调用方不拥有其释放权）
  - `adt-or-slot-mismatch`（存在存活复位令牌，但归属其他 ADT，不可跨类型复用）
  - `no-dead-adt-source`（纯新分配，作用域内无可用死亡同 ADT 绑定）
- `[reset-unused]`：`CReset` 生成的令牌在函数内从未被任何 `CReuse` 消费。
- `[field-steal-hit]` / `[field-steal-miss]`：字段窃取命中（省去 `dup`+`drop`）或被阻断（`non-pure-barrier`、`duplicate-field-extract`、`field-index-over-63`）。
- `[owned-intr-hit]` / `[owned-intr-miss]`：`array_steal`、`array_with`、`array_push`、`array_set`、`array_pop`、`bytes_push` 等 owned 原语参数的末次所有权转移或 `CDup` 退化原因（`short-circuit-pinned`、`borrowed-param`、`borrowed-view`、`still-live-after`、`loop-carried`）。

## 4. 使用示例

```bash
./bin/dawn check --explain reuse path/to/file.dawn
./bin/dawn check --explain=reuse path/to/project
```

每个模块按源码声明行号与函数名确定性排序输出，并在末尾汇总 `functions / resets / reuses / missed_ctors / field_steals / field_steal_misses / owned_intr_hits / owned_intr_misses`。

## 5. 验证覆盖

- 单元测试：[selfhost/src/c/rc.test.dawn](../selfhost/src/c/rc.test.dawn)（覆盖单消费复用 + 字段窃取、多消费别名未命中、借用参数未命中、非纯屏障阻断字段窃取、跨 ADT 槽位不匹配、`array_push` 命中/未命中与 `rc_module` 逐节点等价证明）。
- 端到端白盒契约：[selfhost/src/contract/reuse_explain.dawn](../selfhost/src/contract/reuse_explain.dawn)（真实 Dawn 源码端到端校验及 `cdriver.c_text` 逐字节无影响证明）。
- CLI 合约：[selfhost/src/nmain.dawn](../selfhost/src/nmain.dawn) 与 [selfhost/src/main.dawn](../selfhost/src/main.dawn)（覆盖非法 `--explain` 退出码 `2`、`--help` 兼容与缓存隔离）。

## 6. 不做的（理由）

- **不新增 `fip` / `fbip` 关键字、注解或类型系统断言**：会固化 C 后端具体 `rc.dawn` 启发式并把优化器细节变成语言破坏面；性能回归继续由白盒契约门禁守护。
- **不输出 JSON Schema 版本化协议**：当前为人类与内部测试直接消费的纯文本确定性格式，避免过早冻结机器协议。
