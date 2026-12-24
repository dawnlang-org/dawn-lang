# `packages/pdf` 纯 Dawn 零依赖 PDF 1.4 文档生成与结构校验设计

> 状态：current

## 1. 背景与定位

报表导出、账单发票、审计凭证、评测报告与架构文档归档都需要自洽的 PDF 生成能力。传统方案依赖外部 C 库（如 `libharu`、`cairo`、`wkhtmltopdf`）或 Python 生态（`reportlab`、`weasyprint`），无法随纯 Dawn 原生单二进制直接交付。本包 `packages/pdf`（公开模块 `pdf/pdf`，零外部依赖）严格按 ISO 32000-1 / PDF 1.4 规范实现完整的文档构建、标准 14 字体排版、矢量图形、多列斑马纹表格、去重光栅图像 XObject 与独立字节级结构校验器，在 Native、ASan 与 JVM 后端输出逐字节一致。

## 2. 核心设计取舍

### 2.1 精确字节偏移装配与严格 20 字节 `xref` 表
- 使用线性 `ByteWriter`（基于 `std/bytes.Buf` 与精确累加字节计数）输出标准头 `%PDF-1.4\n%\xE2\xE3\xCF\xD3\n`、顺序编号的间接对象 `N 0 obj ... endobj`、20 字节固定行宽 `xref` 表（首项 `0000000000 65535 f \n`，每对象 10 位零填充十进制偏移 `00000 n \n`）、`trailer` 字典与 `startxref\n<offset>\n%%EOF\n`。
- 浮点数统一经定点数格式化器输出（保留最多 4 位小数并裁剪尾零），彻底消除科学计数法（PDF 1.4 语法禁止 `1e-5`）、`-0` 及跨端 `dtoa` 差异，并在渲染前拦截 `NaN` / `Infinity` 与非正尺寸。

### 2.2 WinAnsi 字符串安全转义、AFM 宽度度量与自动换行
- 所有元数据和页面文本均通过 `encode_pdf_string` 编码：严格转义 `\`、`(`、`)`、`\r`、`\n`、`\t` 与控制字节；WinAnsi Latin-1 区间（`0xA0..0xFF`）以标准 3 位八进制 `\NNN` 输出；超出单字节 WinAnsi 范围的字符安全降级为 `?`，杜绝语法注入与非法流破坏。
- 内置 7 种常用标准 Type 1 字体（`Helvetica`、`HelveticaBold`、`HelveticaOblique`、`TimesRoman`、`TimesBold`、`Courier`、`CourierBold`）的 Adobe AFM 字符宽度表（`Courier` 严格 `600/1000` 等宽），支持 `measure_text_width`、`wrap_text`（保留显式换行、按词贪心折行并在超宽单词处按字符边界安全断行）与返回底部 Y 坐标的 `draw_wrapped_text`。
- 字体对象按文档去重，且每页 `/Resources /Font` 仅声明该页实际使用的字体，不产生冗余对象。

### 2.3 矢量图形、表格引擎与光栅图像 XObject 去重
- 坐标系采用 PDF 原生用户空间（左下角原点，单位 `1/72` 英寸点），提供线、水平分隔线、描边/填充/双绘矩形、4 段标准三次贝塞尔圆（`k = 0.5522847498`）、折线、多边形与虚线模式 `set_dash`。
- `draw_table` 封装表头高亮、单元格自动换行、左/中/右三向对齐、斑马纹底色与实线边框，并返回表底 Y 坐标便于连续排版。
- `image_rgb` / `image_gray` 严格校验宽高上界与精确字节数（防整数乘法溢出），`render_pdf` 对跨页复用的相同图像自动去重为单一 8-bit `DeviceRGB` / `DeviceGray` Image XObject。

### 2.4 独立结构校验器 `validate_pdf`
- 直接在原始 `Bytes` 上独立解析 `%PDF-1.x` 头、尾端 `%%EOF`、`startxref` 整数偏移、`xref` 20 字节表项、每个活跃对象起始处精确匹配 `<id> <gen> obj` 且存在配对 `endobj`、`/Size` / `/Root` / `/Info` 合法性以及 `/Type /Page` 页数统计，形成自产自检闭环并 fail-closed 拒绝截断、错误偏移或篡改魔数。

## 3. 验证与实测数据

- **内置往返与负控单测**：覆盖多页综合报表（标题、自动换行、矢量圆/折线/虚线、斑马纹三向对齐表格、RGB/Gray 图像去重与特殊字符元数据）的 `render_pdf -> validate_pdf` 闭环、二次渲染逐字节幂等校验，以及空文档、非法尺寸、图像字节数不匹配、截断与篡改 `xref` 偏移等负控。
- **外部 Poppler 工具实测**：生成多页综合样例 PDF 后，使用本机 `pdfinfo` 与 `pdftotext` 实测验证 PDF 版本、页数、页面尺寸、元数据转义字段与全部正文及表格文本提取均精确通过。
- **三端门禁**：Native、JVM、ASan+UBSan+LSan（0 泄漏、0 UB）及 26 包 `doc_metadata.py` 逐字节对拍全绿。

## 4. 不做的（理由）

- **不嵌入 TrueType / OpenType 子集字体与 CJK 整形**：TTF/OTF 表解析与字形子集化属于独立的大型字体工程，超出零依赖轻量化 PDF 1.4 生成器边界。
- **不引入 FlateDecode 压缩流或加密（RC4/AES）**：保持 `packages/pdf` 零外部依赖契约，未压缩内容流与原始 8-bit 图像流在所有 ISO 32000-1 阅读器下均可无损直读；需要流压缩时可在上层或后续可选扩展中组合 `packages/inflate`。
- **不做通用任意 PDF 渲染器或增量更新解析**：`validate_pdf` 专注标准 PDF 1.4 交叉引用表与对象偏移完整性核验，不解析 PDF 1.5+ 对象流（`/ObjStm`）或交叉引用流。
