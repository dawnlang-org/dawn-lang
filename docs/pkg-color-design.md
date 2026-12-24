# `packages/color` 纯 Dawn 零外部依赖色彩空间、WCAG 2.1 对比度与终端量化包设计

> 状态：current

## 1. 背景与定位

前端主题系统、TUI/CLI 终端渲染与设计系统工具常需要 Hex 色彩解析、感知均匀混色（OKLab/OKLCH）、WCAG 2.1 无障碍对比度检查以及 ANSI 24 位真彩与 256 色终端量化。

`packages/color`（公开模块 `color/color`）完全建立在标准库 `std/math`（精确 binary64 fdlibm）与 `std/char`/`std/str` 之上，零外部依赖、零 C FFI，在 Native、JVM 与 WASI 三端产生逐位一致的色彩转换与对比度数值。

## 2. 核心设计取舍

### 2.1 色彩模型与严格 Hex 编解码
- 提供 `Rgba`、`RgbF`、`Hsl`、`Hsv`、`Oklab`、`Oklch` 与 `ColorError`。
- `rgba_new` 对越界通道 fail-closed；`parse_hex` 支持 `#RGB`、`#RGBA`、`#RRGGBB`、`#RRGGBBAA`（有无 `#` 前缀与大小写均兼容），对空串、非法位数或非法十六进制字符 fail-closed。

### 2.2 IEC 61966-2-1、HSL/HSV 与 OKLab/OKLCH
- `srgb_to_linear`/`linear_to_srgb` 实现 IEC 61966-2-1 精确分段传输曲线（阈值 `0.04045` / `0.0031308`）。
- `rgb_to_oklab`/`oklab_to_rgb` 采用 Björn Ottosson 公布的 LMS 与立方根矩阵，并提供极坐标 `oklab_to_oklch`/`oklch_to_oklab`、感知均匀混色 `mix_oklab` 以及 Porter-Duff 源覆盖合成 `alpha_over`。

### 2.3 WCAG 2.1 无障碍对比度与 ANSI 终端量化
- `relative_luminance` 与 `contrast_ratio` 严格遵循 WCAG 2.1 公式（黑白精确 `21.0`，同色精确 `1.0`），并给出 `meets_wcag_aa`（`4.5` / `3.0`）、`meets_wcag_aaa`（`7.0` / `4.5`）与 `best_text_color`。
- `ansi_fg_truecolor`/`ansi_bg_truecolor` 输出标准 24 位 ANSI 转义序列；`rgb_to_ansi256` 同时计算 6x6x6 色立方体（`16..231`）与 24 级灰阶（`232..255`）的欧氏平方距离并择优映射。

## 3. 验证与契约

包内 3 组完整单测覆盖全部 Hex 变体与负控、OKLab 红/绿/蓝/白/黑参考点（`< 1e-4`）、sRGB <-> Linear <-> HSL <-> HSV <-> OKLab <-> OKLCH 全闭环往返、WCAG 2.1 黑白 `21.0` 与 `#767676` AA/AAA 经典边界、Porter-Duff 合成以及 ANSI 24-bit/256 色映射；Native、JVM、ASan+UBSan+LSan 三端与 26 包 `doc_metadata.py` 逐字节对拍全绿。

## 4. 不做的（理由）

- **不做 ICC 配置文件解析或广色域 Display-P3/CMYK 印刷管理**：这些面向专业印前与图像管线，依赖大型查找表与色彩管理引擎，超出通用零依赖基础包范围。
- **不内置 CSS 全部 148 个命名色表**：命名色表体积大且业务各异，上层 UI 库按需映射即可。
