# `packages/diff` 纯 Dawn 零外部依赖行级 Diff、Unified Patch 与三路合并设计

> 状态：current

## 1. 背景与定位

版本控制、代码审查、编辑器增量同步与自动打补丁工具需要最短编辑脚本（Myers）、面向人类可读的锚点差分（Patience）、标准 Unified Diff 编解码/校验打补丁以及三路文本合并（`diff3`）。

`packages/diff`（公开模块 `diff/diff`）以零外部依赖、全迭代实现提供上述完整闭环，不调用外部 `diff`/`patch` 进程，在 Native、JVM 与 WASI 三端产生逐字节一致的结果。

## 2. 核心设计取舍

### 2.1 全迭代 Myers 与 Patience 算法
- **`diff_myers`**：先裁剪公共前后缀，再按 $O((N+M)D)$ 前向步进并将每轮对角线快照存入 `Map[Int, Int]`，回溯还原精确最短编辑脚本，无递归栈溢出风险。
- **`diff_patience`**：统计两侧行频并筛选双方均恰好出现一次的公共行，以 $O(k \log k)$ 耐心排序求解最长递增子序列（LIS）作为锚点，配合显式 LIFO 工作栈分治区间，锚点间空隙回落 `diff_myers`，在函数移动与重复花括号场景显著提升可读性。

### 2.2 严格校验的 Unified Diff 编解码与可逆补丁应用
- `make_unified_patch` 与 `format_unified_patch` 按标准 `---`/`+++`/`@@ -a,b +c,d @@` 格式合并相邻上下文窗口并处理空文件边界（`0,0`）。
- `parse_unified_patch` 支持可选 `\ No newline at end of file` 标记，严格核对每个 hunk 声明的旧/新行数与实际正文行计数，任何错配或非法前缀均 fail-closed 返回带行号的 `DiffError`。
- `apply_patch` 在修改目标前逐 hunk 核验全部上下文与待删行（支持受限偏移且不越过前一 hunk 边界），上下文漂移直接拒打补丁不破坏原文本；`reverse_patch` 精确互换文件头、行号区间与增删方向，满足 `apply_patch(apply_patch(a, p), reverse_patch(p)) == a`。

### 2.3 三路合并（`diff3`：`merge3`）
- 分别计算 `base -> ours` 与 `base -> theirs` 的 Myers 编辑脚本并归并为基准行区间编辑，按最小重叠簇同步遍历。
- 单侧修改自动采用；双侧产生完全相同替换时视为无冲突收敛（convergent edit）；双侧不同修改则输出标准 `<<<<<<< <ours>` / `=======` / `>>>>>>> <theirs>` 冲突标记并精确统计 `conflict_count`。

## 3. 验证与契约

包内 3 组完整单测覆盖 Myers 经典论文最短距离验证、Patience 在插入函数与重复花括号上的锚点对齐、Unified Diff 生成 -> 格式化 -> 解析 -> `apply_patch` -> `reverse_patch` 全闭环（含空文件、纯增、纯删、多 hunk 与中文 UTF-8）、`\ No newline at end of file`、三路合并全部四类分支以及畸形 hunk 与上下文漂移负控。Native、JVM、ASan+UBSan+LSan 三端与 26 包 `doc_metadata.py` 逐字节对拍全绿。

## 4. 不做的（理由）

- **不做二进制 delta 补丁（xdelta/bsdiff）**：二进制差分面向大体积制品分发，算法与行级文本补丁完全正交，应归属独立二进制编码包。
- **不做模糊行相似度（fuzz 跳过上下文不匹配行）**：弱化上下文校验容易在错位位置静默误打补丁；本包坚持严格精确匹配上下文，宁可 fail-closed 报错也不损坏文件。
