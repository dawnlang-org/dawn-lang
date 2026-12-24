# `packages/font` 设计文档

> 状态：**current**

## 1. 定位与架构取舍

`packages/font`（模块 `font/font`）是纯 Dawn、零外部依赖的 TrueType / OpenType（SFNT `.ttf`/`.otf`）字体解析、Unicode 字符映射、水平排版度量与字形轮廓提取包，面向文档排版、SVG/PDF 文本宽度计算与图形工具链。

核心取舍如下：

1. **零 FreeType / HarfBuzz C 依赖**：直接在纯 Dawn 中解析大端 SFNT 二进制结构，使 Native 与 JVM 两端输出完全一致的度量与轮廓结果。
2. **严格 Fail-Closed 边界校验**：所有表偏移与长度、表内段数组、`loca` 区间、`glyf` 标志压缩与增量坐标读取均在 64 位非负整数域上做边界检查，绝不出现 C UBSan 溢出或越界读取；`head` 校验魔数 `0x5F0F3CF5`、`units_per_em` 合法区间 `16..16384` 与 `index_to_loc_format`（`0`/`1`）。
3. **复合字形防循环炸弹**：`glyf` 复合字形递归解码设置硬上限 `MAX_COMPOSITE_DEPTH = 16`，防止恶意自引用组件图触发无限递归。

## 2. SFNT 目录与核心元数据

- `parse_font(bytes)` 支持 TrueType（`0x00010000` / `'true'`）与 OpenType CFF（`'OTTO'`），拒绝截断头、重复表标签与越界表记录；提供 `table_tags`、`has_table`、`table_bytes` 与无符号模 `2^32` 校验和 `sfnt_checksum`。
- `font_metrics(face)` 返回 `head`/`hhea`/`maxp` 聚合全局度量；`font_names(face)` 解析 `name` 表，按 Platform 3（UTF-16BE，含代理对）> Platform 0 > Platform 1（MacRoman）优先级提取 `family`/`subfamily`/`full_name`/`version`/`postscript_name`。

## 3. `cmap` 映射、`hmtx`/`kern` 度量与 `loca`/`glyf` 轮廓

- `glyph_index(face, codepoint)` 优先使用 `cmap` Format 12（二分查找 32 位全 Unicode 码点，支持 Emoji 与扩展 CJK），否则使用 Format 4（16 位 BMP 段映射，支持 `idRangeOffset == 0` 与 `glyphIdArray` 间接查找），未命中返回 `.notdef`（`0`）。
- `glyph_metrics(face, gid)` 完整实现 `hmtx` 规范：当 `gid >= number_of_h_metrics` 时复用最后一个 `advance_width` 并读取尾部独立 `lsb` 数组。
- `kerning(face, left_gid, right_gid)` 二分查找 `kern` Format 0 水平字偶距表；`measure_text_units` 与 `measure_text_px` 逐 Unicode 码点累加字宽与相邻字偶距。
- `glyph_outline(face, gid)` 解码 `loca`（short `16-bit * 2` 与 long `32-bit`）+ `glyf`：空字形返回 `Ok(None)`；简单字形支持 `REPEAT_FLAG` 压缩与短/长增量坐标；复合字形支持 8/16 位偏移与 F2Dot14 缩放/2x2 线性变换。

## 4. 不做的（理由）

- **不做 OpenType GSUB / GPOS 复杂文字整形（连字、阿拉伯/天城文重排、双向文本）**：完整复杂整形属于 HarfBuzz 级引擎范围；本包提供精确基础字宽、经典 `kern` 与轮廓提取，保持小而清晰的无依赖核心。
- **不做 CFF / CFF2 CharString 解码与光栅化抗锯齿渲染**：CFF 字体可正常提取全局度量、`cmap` 与字宽，调用 `glyph_outline` 时明确返回 `Err(UnsupportedFormat)`；栅格化留给图形后端。
- **不做 TTC 字体集合解包与 WOFF/WOFF2 压缩封装**：单面 SFNT 是统一底层表示，WOFF 外壳解压可在上层与 `packages/inflate` 组合。
