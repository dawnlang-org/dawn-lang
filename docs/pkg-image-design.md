# `packages/image` 纯 Dawn 零 C 2D 栅格图像与无损编解码包设计

> 状态：current

## 1. 背景与定位

Web 缩略图、图表导出、多模态图像预处理与图形工具需要统一的 RGBA8 栅格画布、无损图像编解码（PNG/QOI/PPM/BMP）以及缩放、裁剪、旋转、叠图与基础绘图原语。

`packages/image`（公开模块 `image/image`）零 C 依赖，仅复用主干 `packages/inflate` 的 `crc32` 与 `deflate`，在 Native、JVM 与 WASI 三端提供完全一致的编解码与像素运算语义。

## 2. 核心设计取舍

### 2.1 RGBA8 画布与防 OOM 像素限额
- `Image` 采用紧凑的行优先 4 字节/像素 `Bytes`（`len(pixels) == width * height * 4`）。
- 所有解码与缩放入口在分配像素缓冲前先校验 `ImageLimits`（`default_limits` 默认 `max_width = 16384`、`max_height = 16384`、`max_pixels = 16,777,216`），以防畸形文件头触发 OOM 解压炸弹。

### 2.2 QOI、PNG（RFC 2083）、PPM 与 BMP 编解码
- **QOI**：完整实现官方 Quite OK Image 规范（`"qoif"` 14 字节头、64 槽哈希索引、全部 6 种操作码与 8 字节尾标记），提供零压缩开销的 100% 无损 RGBA 往返。
- **PNG**：复用 `inflate/crc32` 逐块核验每个 chunk 的 IEEE CRC-32，复用 `inflate/deflate` 解压全部 DEFLATE 块类型并核验 RFC 1950 zlib 头与尾部 Adler-32；支持 8 位灰度、灰度+Alpha、RGB、RGBA 以及全部 5 种扫描线滤波器（`None`/`Sub`/`Up`/`Average`/`Paeth`）重建。编码器写出合法 8 位 RGBA PNG（zlib 封装无压缩存储块 + 标准 CRC-32）。
- **PPM (`P6`) 与 BMP**：支持带注释的 `P6` PPM 与 24/32 位无压缩 `BI_RGB`（含自底向上与自顶向下）BMP 编解码。

### 2.3 2D 变换、双线性缩放与 Porter-Duff 合成
- 扫描线滤波、叠图（`blit_over`）、填充矩形（`draw_rect`）与 Bresenham 直线（`draw_line`）均在 `std/mem.with_mem` 扁平缓冲内原地完成，避免逐像素拷贝 `Bytes` 导致 $O(N^2)$ 退化，且在 ASan/LSan 下零泄漏。
- `resize_bilinear` 采用像素中心对齐采样，保证纯色图像缩放不变性与单调渐变保序。

## 3. 验证与契约

包内 3 组完整单测覆盖渐变+透明+高频纹理图像在 QOI、PNG（全部 5 种滤波器 + Gray/GrayA/RGB/RGBA）、BMP、PPM 上的 100% 逐像素无损往返，4 次 90 度旋转还原、`crop`/`flip`/`to_grayscale`、双线性缩放纯色不变性与梯度单调性、Porter-Duff 半透明合成、Bresenham 画线，以及坏签名/坏 CRC/截断/10,000x10,000 OOM 像素炸弹/越界访问等全部 fail-closed 负控。Native、JVM、ASan+UBSan+LSan 三端与 26 包 `doc_metadata.py` 逐字节对拍全绿。

## 4. 不做的（理由）

- **不做有损 JPEG 编码或 WebP/AVIF 编解码**：有损 DCT/熵编码与现代视频帧内编解码体量庞大，应归属独立专用编解码包，不与通用 2D 无损画布包耦合。
- **不做 16 位通道或隔行扫描（Adam7）PNG**：现代 Web 与多模态预处理 99% 以上使用 8 位非隔行 PNG，保留实现简洁与可审计性。
