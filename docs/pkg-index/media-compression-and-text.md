# 媒体、压缩与文本处理包设计索引

> 状态：**current**

| 文档 | 生命周期 | 说明 |
|---|---|---|
| [pkg-image-design.md](../pkg-image-design.md) | current | `packages/image` 纯 Dawn 零 C 2D 栅格图像与无损编解码包设计。 |
| [pkg-wav-design.md](../pkg-wav-design.md) | current | `packages/wav` 纯 Dawn 零依赖 RIFF/WAVE 音频编解码（PCM 8/16/24/32 + IEEE Float32 + Extensible）与基础音频 DSP 处理包设计。 |
| [pkg-pdf-design.md](../pkg-pdf-design.md) | current | `packages/pdf` 纯 Dawn 零依赖 PDF 1.4 文档生成与独立 `xref` 结构校验器设计（标准 14 字体度量、自动换行、矢量图形、表格排版与去重 Image XObject）。 |
| [pkg-svg-design.md](../pkg-svg-design.md) | current | 纯 Dawn 零外部依赖 SVG 1.1 矢量图形与统计图表生成包 `packages/svg`（`svg/svg`）：严格 XML 1.0 安全转义防 XSS、双端逐字节一致浮点格式、完整矢量原语与 `PathCmd` 路径构建器、Heckbert 1-2-5 刻度与 Okabe-Ito/Viridis 配色，以及折线/面积、分组柱状（含负值零基线）、散点、标注热力图与 Sparkline 5 类图表，Native/JVM/ASan 全绿。 |
| [pkg-font-design.md](../pkg-font-design.md) | current | 纯 Dawn 零 C TrueType / OpenType（`.ttf`/`.otf`）字体解析、字符映射、字宽度量与轮廓提取包 `packages/font`（`font/font`）：SFNT 表目录与校验和、`head`/`hhea`/`maxp`/`name`、`cmap` Format 4 & 12、`hmtx` + `kern` Format 0 文本宽度测量以及 `loca`+`glyf` 简单与复合字形轮廓提取（含递归深度防线），Native/JVM/ASan 全绿。 |
| [pkg-qrcode-design.md](../pkg-qrcode-design.md) | current | `packages/qrcode` 纯 Dawn 零外部依赖 ISO/IEC 18004 QR Code 编码器设计。 |
| [pkg-color-design.md](../pkg-color-design.md) | current | `packages/color` 纯 Dawn 零外部依赖色彩空间、WCAG 2.1 对比度与终端量化包设计。 |
