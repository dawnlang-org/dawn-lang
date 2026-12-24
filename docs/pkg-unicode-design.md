# `packages/unicode` 纯 Dawn Unicode 编解码、LSP UTF-16 坐标、Punycode/IDNA 与文本折叠设计

> 状态：current（2026-12-24）

## 1. 背景与目标

Web 服务端、LSP 语言服务、国际化域名（IDNA）、终端界面渲染与全文搜索索引都依赖严格的 UTF-16/UTF-32 编解码、UTF-8 字节偏移与 UTF-16 列号互转、RFC 3492 Punycode/IDNA 编解码、终端显示宽度计算以及大小写与拉丁变音折叠。此前仓库内缺乏独立、零外部依赖的纯 Dawn 通用 Unicode 工具包。

`packages/unicode`（模块 `unicode/unicode`）以 100% 纯 Dawn、零外部依赖、零 C FFI 实现上述全部能力，在 Native、JVM 与 WASI 三端逐字节一致。

## 2. 核心设计

### 2.1 严格 UTF-16 / UTF-32 编解码与 LSP 位置互转

- **UTF-16 编解码**：提供 `encode_utf16_le`、`encode_utf16_be`、`decode_utf16_le`、`decode_utf16_be` 与 `decode_utf16_bom`（识别 LE `FF FE` 与 BE `FE FF` BOM，无 BOM 时按 RFC 2781 默认 BE）。完整编解码辅助平面代理对（`U+10000..U+10FFFF`），对奇数长度、孤立高代理、孤立低代理及反转代理对一律 fail-closed 返回带精确字节偏移的 `UnicodeError`。
- **UTF-32 编解码**：提供 `encode_utf32_le`、`encode_utf32_be`、`decode_utf32_le` 与 `decode_utf32_be`，严格拒收非 4 倍数长度、代理码点（`0xD800..0xDFFF`）与超界码点（`> 0x10FFFF`）。
- **LSP UTF-16 坐标**：提供 `utf16_code_unit_len`、`utf8_byte_to_utf16_col` 与 `utf16_col_to_utf8_byte`。利用 UTF-8 首字节直接判定序列字节宽（1 至 3 字节为 BMP 占 1 个 UTF-16 单元，4 字节为辅助平面占 2 个 UTF-16 单元），对越界偏移、落在多字节 UTF-8 字符内部的字节偏移以及落在 UTF-16 代理对中间的列号一律 fail-closed 返回 `InvalidOffset`。

### 2.2 RFC 3492 Punycode 与 IDNA 国际化域名

- **Bootstring 严格实现**：`punycode_encode` 与 `punycode_decode` 严格采用 RFC 3492 标准参数（`BASE=36`、`TMIN=1`、`TMAX=26`、`SKEW=38`、`DAMP=700`、`INITIAL_BIAS=72`、`INITIAL_N=128`），在每次乘法与加法前做 32 位上限溢出检查并验证解码结果属于合法 Unicode 标量值（`<= 0x10FFFF` 且非代理），杜绝整数溢出或非法码点构造。
- **IDNA 域名编解码**：`idna_to_ascii` 与 `idna_to_unicode` 按标签切分（兼容 `.` 及 `U+3002`/`U+FF0E`/`U+FF61` 域名分隔符），处理 `xn--` ACE 前缀、纯 ASCII 透传、大小写折叠、DNS 标签长度（`<= 63`）与总长（`<= 253`）约束，拒绝空标签、首尾连字符、控制字符与非法 Punycode 标签。

### 2.3 字符显示宽度、Case Folding 与拉丁变音折叠

- **显示宽度**：`is_combining_mark`、`char_width` 与 `display_width` 对控制字符与组合附标返回 0，对 ASCII 与窄字符返回 1，对 CJK 汉字/假名/韩文音节/全角字符及常用 Emoji 返回 2。
- **大小写与拉丁变音折叠**：`case_fold` 处理 ASCII、Latin-1、德语 `ß`/`ẞ -> ss`、希腊语词尾 `ς -> σ` 并结合 `std/str.to_lower` 覆盖多语种；`fold_latin_diacritics` 同时剥离 NFD 组合变音符号（`U+0300..U+036F`）并将预组合 Latin-1 与 Latin Extended-A 变音字母折叠至对应基础 ASCII（保留大小写），直接支撑不区分变音的搜索索引。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- 单元测试覆盖 UTF-16 LE/BE/BOM 与 UTF-32 LE/BE 含 Emoji 代理对往返及全套负控、LSP UTF-8/UTF-16 混合多字节与 Emoji 坐标互转及边界负控、RFC 3492 第 7.1 节多语种官方向量（阿拉伯语、简繁中文、捷克语、希伯来语、日语、韩语、俄语、西班牙语、德语 `bücher` 与 `3年B組金八先生`）及 `münchen.de`/`例え.jp`/`中文.org` IDNA 往返与负控、East-Asian 显示宽度与 `case_fold`/`fold_latin_diacritics`；
- Native `./bin/dawn test packages/unicode`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/unicode`、ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/unicode`，0 泄漏 0 UB）、`./bin/dawn test site`、`./bin/dawn fmt packages/unicode --check`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、26 包文档元数据双端逐字节对拍与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不内置完整 Unicode UCD NFC/NFKC 规范化巨型数据表**：完整规范化分解/组合表体积庞大且依赖自动生成流水线，会显著膨胀零依赖基础包体积；本包聚焦高频实用的编解码、LSP 坐标、Punycode/IDNA、显示宽度与搜索变音折叠。
- **不内置 UTR #39 混淆字符（Confusables）与完整 UTS #46 BiDi 规则引擎**：完整安全混淆表与双向文本校验属于独立的域名安全审计领域，保持 `idna_to_ascii`/`idna_to_unicode` 轻量且 fail-closed。
- **不做集群字素簇（UAX #29 Grapheme Cluster）状态机**：终端与编辑器大多数场景按码点列宽求和已满足需求，复杂 ZWJ 序列簇切分留给后续独立排版模块。
