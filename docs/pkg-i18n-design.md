# `packages/i18n` 纯 Dawn 国际化与本地化引擎设计

> 状态：current

## 1. 定位与动机

服务端、命令行与站点应用在多语言场景下常见两种极端：要么绑定体积庞大的原生 `libicu`/CLDR 数据库，破坏零依赖与跨后端一致性；要么退回手写字符串拼接，导致斯拉夫/阿拉伯语复数错乱、英语序数词边界失效、嵌套模板注入与浮点货币舍入误差。

`packages/i18n`（`i18n/i18n`）以零外部依赖的纯 Dawn 实现国际化最核心的四块能力：BCP 47 语言标签与 RFC 4647 `Accept-Language` 协商、主流语系 CLDR 基数/序数复数规则、可预编译的 ICU MessageFormat 递归模板引擎、多语言分级回退目录（`Catalog`）以及基于 64 位定点整数的分组数值与货币格式化，在 Native、JVM 与 WASI 三端保持逐字节一致。

## 2. BCP 47 标签与 RFC 4647 语言协商

- `Locale` 建模为规范化三元组 `(language, script, region)`：`parse_locale` 严格按 BCP 47 子标签长度与字符集校验并归一化大小写（如 `zh-Hans-CN`、`zh-Hant-TW`、`sr-Latn-RS`、`es-419`），拒绝空串、超 64 字节标签、下划线分隔与非法子标签顺序。
- `locale_fallback_chain` 按由具体到泛化生成回退链（`zh-Hans-CN -> zh-Hans -> zh`）。
- `parse_accept_language` 将 `q` 权重解析为整数千分比 `q_milli`（`0..1000`）以规避浮点比较误差，按权重降序稳定排序并跳过 `q=0` 拒绝项；`negotiate_locale` 在遵守 `q=0` 显式排除的前提下，按「精确匹配 -> 去除地区/文字回退链 -> 同语言同文字前缀 -> 同主语言前缀 -> 默认语言」逐级匹配。

## 3. 主流语系 CLDR 复数规则

`plural_cardinal` 与 `plural_ordinal` 对整数使用防溢出的绝对值取模（直接对 `n % 10` / `n % 100` 调整符号，绝不对 `Int.MIN` 取负，彻底消除 C UBSan 风险）：

- 基数复数覆盖东亚无变化语系（`zh`/`ja`/`ko`/`vi`/`th`）、英德西意荷（`en`/`de`/`es`/`it`/`nl`）、法语（`fr`，0 与 1 均为 `One`）、东斯拉夫（`ru`/`uk`，精确模 10/模 100 区分 `One`/`Few`/`Many`）、波兰语（`pl`，区分 1 与 21）以及完整六分类阿拉伯语（`ar`：`Zero`/`One`/`Two`/`Few`/`Many`/`Other`）。
- 序数复数精确实现英语 `1st`/`2nd`/`3rd`/`4th`（正确将 `11th`/`12th`/`13th` 归入 `Other`）与法语 `1er`/`2e`。

## 4. ICU MessageFormat 语法与安全边界

- 预编译 `parse_message` 输出不可变 `MessageAst`，`render_message` 与 `format_message` 执行渲染；支持 `{name}`、`plural`（含 `=N` 精确匹配、可选 `offset:N` 与 `#` 替换为 `count - offset`）、`selectordinal`、`select` 及任意合法嵌套。
- 单引号转义遵循 ICU 规则：`''` 恒输出字面单引号，仅当单引号紧接 `{`、`}` 或复数块内 `#` 时开启字面转义段，使英语自然缩写（如 `It's {name}`）无需额外转义。
- 解析器在 UTF-8 字节层线性扫描（ASCII 语法分隔符永不落入多字节续字节），零拷贝保留任意多字节 UTF-8 文本；同时强制 `other` 分支必选、拒绝未闭合括号/重复分支/缺参/类型不匹配，并将最大嵌套深度钉死为 `16`（`MaxDepthExceeded`）以阻断恶意模板深度炸弹。

## 5. 目录回退与定点数值/货币格式化

- `Catalog` 在 `catalog_add` 时即校验 locale 与模板语法（尽早 fail-closed），`catalog_t` 依次遍历请求语言回退链与默认语言回退链，缺失键返回 `MissingKey`。
- `format_int_grouped`、`format_fixed_decimal` 与 `format_currency` 直接在 64 位整数的十进制数字串上执行分段与小数点切分，零浮点舍入漂移、全值域（含 `Int.MIN`）无溢出；`format_currency` 依 ISO 4217 常见辅币精度（`JPY`/`KRW`/`VND` 为 0 位，`KWD`/`BHD`/`OMR` 为 3 位，其余 2 位）与区域符号习惯输出（如 `en-US` `"$1,234.56"`、`de-DE` `"1.234,56 EUR"`、`zh-CN` `"CNY 1,234.56"`、`ja-JP` `"JPY 123,456"`）。

## 6. 不做的（理由）

- **不内置完整 CLDR 全语种大表**：全量 CLDR（数百种小语种复数/日期月份名/时区译名/货币符号表）体积数兆且需持续追踪上游季度发行，违背基础包紧凑、零依赖与快速编译的定位；有全语种需求的应用可在上层按需加载外部数据。
- **不做 ICU 双向排版（BiDi）与复数小数位数 `v`/`f` 规则**：当前聚焦高确定性的服务端与 CLI 文本模板与定点金额，避免引入复杂浮点小数位表示分歧。
