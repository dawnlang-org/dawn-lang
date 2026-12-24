# `packages/sat` 设计文档

> 状态：**current**

## 1. 定位与工程取舍

`packages/sat`（模块 `sat/sat`）是纯 Dawn、零外部依赖的 MiniSat-2 风格 CDCL 布尔可满足性（SAT）求解器、DIMACS CNF 编解码器与约束建模包，服务包依赖冲突求解、调度约束、图着色、组合规划与验证场景。

核心设计取舍如下：

1. **内部线性 `std/mem` 扁平缓冲 + 外部纯函数接口**：全部可变赋值表、决策栈、扁平子句池与监视链表封装在 `mem.with_mem` 内部，公开 API 保持纯函数签名，同时让单位传播与冲突学习在 Native 与 JVM 两端均维持 O(1) 原地读写与零每步堆分配。
2. **现代 CDCL 五大组件完备落地**：2-Watched Literals 延迟监视、1-UIP 冲突分析与非时序回跳、VSIDS 活跃度衰减缩放、Phase Saving 相位记忆以及 Luby 序列重启。
3. **独立模型校验与受界退出**：`verify_model` 脱离求解器内部状态独立遍历原始子句校验解的正确性；`SolveLimits`（`max_conflicts`、`max_decisions`）保证难例触顶时安全返回 `Unknown`。

## 2. CDCL 求解引擎与增量假设

- **2-Watched Literals（2WL）**：子句在扁平整数池中以槽 0/1 存放当前两个监视文字；文字变为假时仅扫描其监视链表并在原节点 O(1) 重挂到替换文字链表，发现单元子句立即压入 `trail` 队列，发现冲突立刻中止 BCP 进入分析。
- **1-UIP 与非时序回跳**：利用递增时间戳 `seen_stamp` 避免每轮冲突清空数组，沿蕴含图逆序归结至当前决策层仅余 1 个文字（1-UIP），将第二高决策层文字置入槽 1 以保持 2WL 不变量，回跳至该层并保存被撤销变量的相位。
- **VSIDS 与 Luby 重启**：冲突涉及变量按 `var_inc` 累加活跃度、按 `0.95` 因子衰减并在超 `1e20` 时统一重标定；重启间隔遵循 `luby(restarts + 1) * 100`。
- **增量假设求解**：`solve_with_assumptions` 在自由决策前按序将假设文字置于前 `len(assumptions)` 个决策层，若与已传播单元或前序假设矛盾则安全判定 `Unsat`。

## 3. DIMACS CNF 与高级约束编码

- `parse_dimacs` 与 `format_dimacs` 完整支持 `c` 注释行、`p cnf <nvars> <nclauses>`、跨行 `0` 终止子句与严格变量越界/未终止子句/非法整数拒收。
- `encode_at_most_one` 对 `n <= 4` 采用零辅助变量两两互斥，对 `n >= 5` 采用 Sinz（2005）顺序计数器线性编码（`n - 1` 辅助变量、`3n - 4` 二元子句）；配合 `encode_exactly_one`、`encode_implies`、`encode_iff`、`encode_xor`、`encode_and`、`encode_or` 可直接构建数独、N 皇后、图着色与依赖求解模型。

## 4. 不做的（理由）

- **不做 SMT（线性整数算术、位向量、数组理论）求解**：SMT 理论求解器架构远超纯命题 SAT 核心范围，保持单一聚焦的轻量零依赖命题引擎。
- **不做 DRAT / LRAT UNSAT 证明日志输出与子句库删除压缩（ReduceDB）**：当前定位面向中小规模（千变量、万子句级）嵌入式规划与验证场景，避免引入额外磁盘 I/O 与证明校验复杂度；如需在超大工业算例上长期运行，可在后续迭代无破坏地增加定期低 LBD 学习子句回收。
- **不做 MaxSAT 软子句加权优化**：上层可通过 `solve_with_assumptions` 迭代核心放松或顺序计数器实现有界优化。
