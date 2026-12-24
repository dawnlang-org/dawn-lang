# `packages/tui` 纯 Dawn 零依赖 Sans-I/O 终端 UI 与差分渲染包设计

> 状态：current（2026-12-24，对应实现：`packages/tui/src/tui.dawn`）

## 1. 背景与定位

交互式 CLI 面板、实时监控仪表盘与开发工具需要可靠的终端布局、无闪烁重绘与键鼠事件解析能力。采用 Sans-I/O（无 `termios`/TTY 系统调用耦合）设计实现 `packages/tui`（模块 `tui/tui`），零外部依赖、零 C FFI，将双缓冲网格、最小 ANSI 差分算法、约束布局器、核心组件与 VT100/CSI/SGR 输入解析器完全沉淀为纯函数，可在 Native、JVM 与自动化快照测试中逐字节一致运行。

## 2. 核心设计取舍

1. **双缓冲网格与最小 ANSI 差分渲染**：
   - `Buffer` 声明为 `pub opaque type`，内部以稀疏 `Map[Int, Cell]` 表示二维单元网格，空网格 O(1) 创建、单格更新 O(1) 持久化。
   - `buffer_set_cell` 与 `buffer_set_str` 过滤全部 C0（含 `0x1B` ESC）、DEL 与 C1 控制字符，从源头杜绝不可信文本注入原始终端转义序列；依据 Unicode 东亚宽字符规则计算列宽（CJK 宽字符占 2 列），维护右半延续格 `continuation = true`，行尾仅剩 1 列时不劈半写入。
   - `render_diff(prev, next)` 逐格比对，相同帧直接返回空串 `""`；仅对变更格发射最少的光标定位（连续同行变更省略重复 `\x1b[r;cH`）与 SGR 样式切换，结尾统一输出 `\x1b[0m` 复位。
2. **声明式约束布局引擎**：
   - `layout_split` 支持 `Horizontal`/`Vertical` 与 `Fixed`/`Percent`/`Min`/`Fill(weight)` 四类约束：首轮按基础需求分配并防越界钳位，次轮将剩余空间按权重确定性分配给 `Fill`（无 `Fill` 时均分给 `Min`），保证子矩形严格落在父矩形内、零重叠且无负尺寸。
3. **开箱即用组件与增量键鼠解析器**：
   - 内置 `draw_block`（`Ascii`/`Single`/`Double`/`Rounded` 四种边框，返回内裁剪客户区）、`draw_paragraph`（宽字符感知自动折行）、`draw_gauge`（自动钳位 `0.0..1.0`）、`draw_list`（可滚动高亮列表）与 `draw_sparkline`（Unicode 8 阶柱块）。
   - `parse_input_event` 按增量流式三态（`Parsed` / `InputIncomplete` / `InputInvalid`）解析 UTF-8 字符、`Ctrl`/`Alt` 组合、CSI 修饰键、SS3/CSI `F1..F12`、SGR 1006 鼠标事件（坐标归一化为 0 基缓冲坐标）及 Bracketed Paste，并对超长恶意 CSI（`> 128 B`）与超长粘贴（`> 64 KiB`）fail-closed 拦截。

## 3. 不做的（理由）

- 不内置 POSIX `termios` 原始模式切换、`SIGWINCH` 信号监听或事件循环驱动，保持零平台 FFI 与纯 Sans-I/O 边界，调用方只需将标准输入字节喂给 `parse_input_event` 并将 `render_diff` 输出写往终端即可。
- 不做完整 Unicode Grapheme Cluster（ZWJ 组合序列）切分表，聚焦主流 ASCII、BMP 与东亚宽字符显示宽度模型。
