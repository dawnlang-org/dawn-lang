# `packages/opt` 纯 Dawn 零依赖线性规划、非线性最优化与求根包设计

> 状态：current（2026-12-24）

包名：`packages/opt`（导入路径 `opt/opt`），纯 Dawn 实现（Native / JVM / WASI 一致，零 C FFI，零外部依赖）。

## 1. 背景与目标

资源配比、调度分配、曲线拟合、参数校准与方程求根是科学计算、运筹优化与工程调参的通用基础能力。`packages/opt` 在零外部依赖的前提下提供线性规划、一维数值求根/极值与多维无约束最优化全套经典算法，并保持 Native / JVM / WASI 行为完全一致。

核心目标：

1. **二阶段单纯形线性规划（`solve_lp`）**：支持 `Minimize`/`Maximize`、混合 `Le`/`Ge`/`Eq` 约束与负右端项自动翻转；Phase I 判定可行性（`LpInfeasible`）并驱逐退化零值人工变量，Phase II 优化原目标并识别无界问题（`LpUnbounded`）；全程采用 **Bland's Rule**（最小进基列下标与比值并列时最小出基变量下标）彻底杜绝退化单纯形死循环。
2. **一维求根与无导数极小化**：实现 Brent (1973) 求根（`brent_root`，严格校验异号括号，结合逆二次插值/割线/二分保证不越界超线性收敛）与黄金分割搜索（`golden_minimize`，每步复用一次求值）。
3. **多维无约束非线性最优化**：实现无导数 Nelder-Mead 单纯形法（`nelder_mead`，完整反射/扩展/外收缩/内收缩/整体缩并）与带 Armijo 回溯线搜索的 BFGS 拟牛顿法（`bfgs`、`numerical_gradient`、`bfgs_finite_diff`），逆 Hessian 更新严格受曲率条件 `s^T y > 1e-12` 保护，退化或非下降方向时自动重置 `H = I`。
4. **严格 Fail-Closed 数值守卫**：所有入口校验非空维度、约束系数长度、有限性（拒绝 `NaN`/`Infinity`）、异号括号、`tol > 0` 与 `max_iters > 0`，并在每次函数求值后立即校验有限性，防 NaN 静默扩散与死循环。

## 2. 架构与关键取舍

### 2.1 平面 `F64Buf` 单纯形表与 Bland 防循环规则

`solve_lp` 在 `std/mem.with_mem` 作用域内分配 `(m + 1) * (ncols + 1)` 平面 `F64Buf@s` 单纯形表与 `I64Buf@s` 基变量下标表，消元与枢轴变换完全原位更新、零列表重建开销。选入列取首个 `r_j < -1e-9` 的最小下标列，出基行在最小非负比值容差 `1e-11` 内按 `basis[i]` 最小下标决胜，在经典 Beale 退化循环 LP 上稳定收敛至精确解 `1.25`。

### 2.2 O(n^2) 对称秩 2 BFGS 更新

BFGS 采用代数等价于 $(I - \rho s y^T) H (I - \rho y s^T) + \rho s s^T$ 的对称秩 2 展开式，单步复杂度仅 $O(n^2)$ 且天然保持 $H$ 对称性；当曲率 `s^T y <= 1e-12` 或搜索方向满足 `p^T g >= 0` 时自动回退到最速下降并重置 `H = I`，配合 Armijo 回溯（最多 50 次减半）在 2D Rosenbrock 香蕉谷与 Beale 函数上均稳定收敛至精度 `< 1e-5`。

## 3. 公开 API 概览（`opt/opt`）

- 类型：`OptError`、`LpSense`、`ConstraintOp`、`LpConstraint`、`LpProblem`、`LpStatus`、`RootResult`、`Min1dResult`、`OptResult`
- 线性规划：`solve_lp`
- 一维求解：`brent_root`、`golden_minimize`
- 多维最优化：`nelder_mead`、`numerical_gradient`、`bfgs`、`bfgs_finite_diff`

## 4. 不做的（理由）

1. **不做混合整数规划（MIP / 分支定界 / 割平面）**：通用 MIP 求解器需要预求解、分支策略、启发式与大规模稀疏 LU 分解，复杂度超出零依赖通用基础包边界。
2. **不做内点法与非线性约束 SQP**：保持代码体积紧凑、零第三方线性代数依赖，覆盖日常 LP、求根与无约束拟合/优化需求。
