# `packages/svg` 设计文档

> 状态：**current**

## 1. 定位与架构取舍

`packages/svg`（模块 `svg/svg`）是纯 Dawn、零外部依赖的 SVG 1.1 矢量图形构建器与统计图表生成包，面向性能报告、静态站可视化、构建仪表盘与嵌入式文档输出。

核心设计取舍如下：

1. **安全优先的 XML 生成**：所有文本节点与属性值统一经 `escape_xml` 处理，严格拒绝 XML 1.0 非法控制字节并转义 `&`、`<`、`>`、`"`、`'`；所有标签名与属性名经 `validate_attr_name` 校验；所有坐标与数值拒绝 `NaN`/`Infinity`，杜绝内嵌 HTML 场景下的 XSS 注入与损坏标记。
2. **双端逐字节一致的浮点格式**：常规坐标范围使用有界 64 位整数定点缩放（保留最多 3 位小数、自动消去 `-0.0` 与尾随零），既避免 Native libc 与 JVM `Double.toString` 格式差异，也避免 C 后端 UBSan 溢出；极端量级回退到确定性 `std/fmt.dtoa`。
3. **两层清晰抽象**：底层提供强类型画布与矢量原语（`SvgDoc`/`SvgStyle`/`PathCmd`/`SvgNode`），上层直接复用于 5 类开箱即用统计图表。

## 2. 矢量画布原语与坐标轴刻度算法

### 2.1 底层矢量画布

- `SvgDoc` 描述画布尺寸、`viewBox`、背景色、`<defs>` 与元素树，由 `render_svg` 校验非负几何参数与合法 `opacity`（`0..1`）后输出标准 `xmlns="http://www.w3.org/2000/svg"` 文档。
- 提供 `svg_line`、`svg_rect`（圆角 `rx`/`ry`）、`svg_circle`、`svg_ellipse`、`svg_polyline`、`svg_polygon`、`svg_path`（类型安全 `PathCmd` 含 `MoveTo`/`LineTo`/`HLine`/`VLine`/`CubicTo`/`QuadTo`/`ArcTo`/`ClosePath`）、`svg_text`、`svg_group`（支持 `transform` 与 `<title>` 悬浮提示）与通用 `with_title`。

### 2.2 Heckbert 1-2-5 Nice-Numbers 刻度与无障碍色板

- `nice_ticks(min_val, max_val, target_count)` 实现经典 Heckbert 1-2-5 刻度算法，自动处理全相等常量数据（零值与非零值均自动扩展对称区间）、跨零负区间以及极小/极大数量级，输出整洁对齐的 `AxisScale`。
- 默认内置 Okabe-Ito 8 色色盲友好调色板 `DEFAULT_PALETTE`（`default_palette()`），以及面向热力图的 5 段 Viridis 连续色阶 `color_scale_viridis` 与自动文字对比度配色。

## 3. 高层统计图表组件

统一由 `ChartConfig`（画布尺寸、标题、X/Y 轴标签、网格线、图例与色板）配置：

- `line_chart`：多系列折线与可选半透明面积填充、数据点标记、悬浮 `<title>`、网格与图例；
- `bar_chart`：单系列与分组垂直柱状图，强制将 `y = 0` 纳入纵轴并绘制零基线，负值柱自动向下延伸；
- `scatter_chart`：多类别散点图，支持每系列自定义颜色与半径；
- `heatmap_chart`：二维矩阵热力图，严格校验行列维度一致，自动归一化映射色阶、单元格高对比度数值标注与连续色标条；
- `sparkline`：紧凑迷你趋势图，带柔和面积填充与末端圆点，适合内嵌表格与报告摘要。

## 4. 不做的（理由）

- **不做栅格渲染（PNG/WebP/Canvas 光栅化）与字体排版引擎**：矢量输出保持纯文本、零 C/Java 依赖与双端确定性；光栅化与字体度量留给浏览器或外部渲染器。
- **不内置交互式 JavaScript 脚本**：生成的 SVG 保持静态纯标记与严格 XML 转义，仅通过标准 `<title>` 提供零脚本悬浮提示，避免引入安全边界外的脚本执行面。
- **不做复杂 3D/地理投影绘图**：本包聚焦高频通用二维统计图表与矢量原语；地理空间运算由 `packages/geo` 独立承担，可按需组合输出。
