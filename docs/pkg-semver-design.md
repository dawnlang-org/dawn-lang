# `packages/semver` 纯 Dawn SemVer 2.0.0 与版本约束求解包设计

> 状态：current（2026-12-24）

## 1. 背景与目标

包依赖规划、发版工具链、插件版本校验与协议能力协商均需要严格遵循 SemVer 2.0.0 规范且跨后端行为一致的版本解析、优先级排序、复合区间约束匹配与最小版本选择（MVS）求解器。此前仓库内尚未提供独立可复用的通用语义化版本包。

`packages/semver`（模块 `semver/semver`）以 100% 纯 Dawn、零外部依赖、零 C FFI 实现完整 SemVer 2.0.0 解析/优先级排序、Cargo/npm 风格复合约束求值以及最高/MVS 最小版本选择求解器，在 Native、JVM 与 WASI 三端语义完全一致。

## 2. 核心设计

### 2.1 严格 SemVer 2.0.0 数据模型与 §11 优先级

- **公开类型**：`PreIdent`（`PreNum(Int)` / `PreAlpha(String)`）、`Version(major, minor, patch, pre, build)` 与 `SemverError`。
- **严格 BNF 解析（`parse_version`）**：拒绝 `major`/`minor`/`patch` 及纯数字预发布段的前导零（如 `01.0.0`、`1.0.0-01`），允许含字母或连字符的预发布段前导零（如 `1.0.0-01a`）以及构建元数据前导零（如 `1.0.0+001`），对空段、负号、非法字符与 64 位整数溢出严格 fail-closed；`parse_version_lenient` 额外允许单个可选前导 `v`/`V`（如 `v0.108.0`）。
- **精确优先级比较（`compare_version` / `version_eq` / `version_exact_eq` / `sort_versions`）**：严格按 SemVer 2.0.0 §11 忽略 `+build` 元数据；正式版高于同三元组预发布版；数字预发布段低于字母数字段；数字按整数值比，非数字按 ASCII 字典序比，前缀相同时短列表优先；`sort_versions` 采用确定性归并排序，完整通过 §11.4.4 全部官方向量。

### 2.2 Cargo / npm 复合版本约束与预发布隔离（`VersionReq`）

- **比较器与逻辑组合**：`CompOp` 覆盖 `Exact`/`Greater`/`GreaterEq`/`Less`/`LessEq`/`Tilde`/`Caret`/`Wildcard`；`VersionReq` 支持逗号分隔的 AND 合取与 `||` 分隔的 OR 析取。
- **精确 Caret `^` 与 Tilde `~` 语义**：
  - `^1.2.3` -> `>=1.2.3, <2.0.0`；`^0.2.3` -> `>=0.2.3, <0.3.0`；`^0.0.3` -> `>=0.0.3, <0.0.4`；`^0.0` -> `>=0.0.0, <0.1.0`；`^0` -> `>=0.0.0, <1.0.0`；
  - `~1.2.3` -> `>=1.2.3, <1.3.0`；`~1.2` -> `>=1.2.0, <1.3.0`；`~1` -> `>=1.0.0, <2.0.0`；
  - 通配符支持 `*`、`1.*`、`1.2.*`、`1.x`、`1.2.X`（不区分大小写）。
- **预发布隔离规则**：`matches(req, v)` 默认遵守 Cargo/npm 隔离语义，仅当同一合取子句中存在同 `(major, minor, patch)` 且带预发布标签的比较器时才允许匹配预发布版本（避免 `^1.0.0` 意外选中 `1.2.0-alpha.1`）；需要放开时显式调用 `matches_including_prerelease(req, v)`。

### 2.3 版本选择求解与兼容性判定

- 提供 `select_highest`（最高满足版本）、`select_minimal`（MVS 最低满足版本）、`select_compatible`（多方约束最高公共兼容版本）、`select_minimal_compatible`（MVS 最低公共兼容版本）以及 `is_caret_compatible(from, to)`。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- Native `./bin/dawn test packages/semver`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/semver` 与 ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/semver`，0 泄漏 0 UB）全部通过；
- `./bin/dawn fmt packages/semver --check`、`./bin/dawn test site`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、25 包清单锁与 `scripts/native-cli-contract/doc_metadata.py` 逐字节对拍以及 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不实现任意图依赖回溯 SAT 求解器（如 PubGrub）**：Dawn 的包管理模型遵循 Go/MVS 最小版本选择哲学的单调确定性求解，保持 `packages/semver` 为轻量纯版本原语与多约束 MVS 选择器，避免将具体仓库清单格式耦合进通用版本包。
- **不接受非标准的四段版本或隐式缺省段**：`parse_version` 严格执行 SemVer 2.0.0 三段主次补丁规范（部分版本如 `1.2` 或 `1` 仅在约束解析 `parse_req` 中合法），避免模糊版本号在发布与依赖锁中引起静默歧义。
