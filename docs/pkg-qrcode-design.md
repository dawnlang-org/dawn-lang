# `packages/qrcode` 纯 Dawn 零外部依赖 ISO/IEC 18004 QR Code 编码器设计

> 状态：current

## 1. 背景与定位

双因素认证（`otpauth://` URI）、CLI 终端展示与 Web 站点都常需要生成标准可扫码的 QR Code。`packages/qrcode`（公开模块 `qrcode/qrcode`）以零外部依赖、零 C FFI 完整实现 ISO/IEC 18004 编码流水线（Version 1..40、L/M/Q/H 四档纠错、8 掩码自动选优与 SVG/ASCII/Unicode 半块渲染），在 Native、JVM 与 WASI 三端产生逐比特一致的符号矩阵。

## 2. 核心设计取舍

### 2.1 紧凑规范表与全 40 版本覆盖
- 直接内嵌 ISO/IEC 18004 全部 40 版本 x 4 纠错档位的每块纠错码字数表与分块数表，配合精确原始数据模块数公式与对齐图形坐标公式（覆盖 Version 32 特例），无需手写数千行冗余查找表即可精确覆盖 Version 1（21x21）至 Version 40（177x177，EcLow 最高 2,953 字节）。
- `encode_text` 自动探测最优模式（Numeric / Alphanumeric / Byte UTF-8）并挑选最小可容纳版本；`encode_text_with_version` 支持指定最小版本且对越界版本与超容量输入 fail-closed。

### 2.2 $GF(2^8)$ Reed-Solomon、多块交织与 BCH 校验
- 基于本原多项式 `0x11D` 实现 $GF(2^8)$ 乘法与任意阶生成多项式求余，按 ISO/IEC 18004 §7.5.2 与 §8.6 完成短块/长块拆分、数据码字交织与纠错码字交织。
- 精确计算 15 位 BCH(15,5) 格式信息（含 `0x5412` 异或掩码）与 Version 7 及以上的 18 位 BCH(18,6) 版本信息（如 V7 `0x07C94`、V40 `0x28C69`）。

### 2.3 基于 `std/mem` 的线性矩阵构建与 8 掩码罚分选优
- 矩阵填充、功能图形（定位符、分隔符、时序图形、暗模块、对齐图形）与 8 种掩码（`0..7`）的四项官方罚分规则（连续同色、2x2 块、1:1:3:1:1 伪定位符、暗块比例偏离）全部在 `std/mem.with_mem` 扁平缓冲内原地完成，使 Version 40 也保持 $O(N^2)$ 线性运行且在 ASan/LSan 下零泄漏。

### 2.4 矢量与终端渲染器
- `render_svg` 输出紧凑单 `<path>` 矢量 SVG；`render_ascii` 输出纯 ASCII；`render_unicode_compact` 通过码点构造 `U+2580`/`U+2584`/`U+2588` 半块字符将两行压为一行便于终端直接扫码。三者对负 `quiet_zone` 或非正 `module_px` 一律 fail-closed。

## 3. 验证与契约

包内 3 组完整单测核验 ISO/IEC 18004 Annex I `"01234567"`（V1-M）与 `"HELLO WORLD"`（V1-Q）数据码字与 Reed-Solomon 纠错字节、BCH 格式/版本位（V7 `0x07C94` / V40 `0x28C69`）、V1/V7/V10+ 长 `otpauth://` URI 定位符与时序图形几何不变量、三种渲染输出，以及超 2,953 字节容量、越界版本与负 `quiet_zone` 等全部 fail-closed 负控。Native、JVM、ASan+UBSan+LSan 三端与 26 包 `doc_metadata.py` 逐字节对拍全绿。

## 4. 不做的（理由）

- **不做图像识别解码器（相机扫描/透视矫正）**：QR 解码属于计算机视觉与图像二值化管线，与纯编码器职责正交。
- **不做 Micro QR / rMQR 或 Kanji Shift-JIS 模式**：现代扫码器与 `otpauth://` / URL 生态以标准 Model 2 QR + UTF-8 Byte/Alphanumeric/Numeric 为绝对主流，避免为罕见变体引入 Shift-JIS 大映射表。
