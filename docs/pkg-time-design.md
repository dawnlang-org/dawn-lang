# `packages/time` 纯 Dawn 公历时间、Duration、网络日期与 Cron 调度包设计

> 状态：current（2026-12-24）

## 1. 背景与目标

Web 缓存头（`Date` / `Expires` / `If-Modified-Since`）、JWT 令牌过期校验、SQLite 时间列、结构化日志与定时任务调度均依赖精确、跨后端一致的日期时间原语。此前仓库仅在 `std/io` 提供单调时钟与墙钟原语，缺乏独立、可复用且覆盖公历运算、时间段解析、标准网络时间格式与 Cron 表达式求值的通用基础包。

`packages/time`（模块 `time/time`）以 100% 纯 Dawn、零外部依赖、零 C FFI 实现上述完整能力，在 Native、JVM 与 WASI 三端保持逐字节一致的确定性语义。

## 2. 核心设计

### 2.1 无溢出公历与时间戳原语（Howard Hinnant O(1) 算法）

- **公开值类型**：`Date(year, month, day)`、`Time(hour, minute, second, nanos)`、`Offset(total_seconds)`（含 `UTC` 与 `[-18:00, +18:00]` 范围约束）、`DateTime(date, time, offset)`、`Instant(unix_secs, nanos)`（规范化保证 `0 <= nanos < 1_000_000_000`）、`Duration(secs, nanos)`（同构欧几里得规范化，保证 `0 <= nanos < 1_000_000_000`）、`Weekday(Mon..Sun)` 与结构化错误 `TimeError`。
- **O(1) 公历转换**：`days_from_civil` 与 `civil_from_days` 采用 Howard Hinnant 400 年纪元闭式公式，零循环，正确处理 1970-01-01 纪元前后负时间戳、公元前天文年份以及 `1900`/`2000`/`2100`/`2400` 百年闰年规则。
- **日历派生与运算**：`is_leap_year`、`days_in_month`、`weekday`、`day_of_year`、`iso_week`（按 ISO 8601 周四归属法精确求 `(iso_year, iso_week)`）、`date_add_days`、`date_diff_days`、`to_instant`、`from_instant`、`instant_add`、`instant_sub`、`instant_diff` 与 `compare_instant`，全链路执行有符号 64 位整数溢出检查并 fail-closed 返回 `Err(TimeError)`。
- **`Duration` 构造、格式化与解析**：提供 `from_nanos`/`from_millis`/`from_secs`/`from_mins`/`from_hours` 与算术比较；`format_duration` 输出紧凑可读文本（如 `"1h30m5.25s"`、`"-500ms"`、`"0s"`）；`parse_duration` 支持 `ns`/`us`/`ms`/`s`/`m`/`h` 复合单位、小数部分与正负号，纯整数精确换算零浮点误差，溢出或畸形输入 fail-closed 报错。

### 2.2 RFC 3339 / ISO 8601 与 RFC 9110 HTTP-Date

- **RFC 3339（`parse_rfc3339` / `format_rfc3339` / `format_rfc3339_utc`）**：完整支持 `T`/`t`/空格日期时间分隔、`Z`/`z`/`+HH:MM`/`-HH:MM` 偏移、1 至 9 位小数秒（超过 9 位时按纯数字校验并零舍入截断至纳秒）；严格拒绝非闰年 `02-29`、`24:00:00`、`25:00:00`、越界偏移及尾部垃圾字符。
- **RFC 9110 HTTP-Date（`format_http_date` / `parse_http_date`）**：`format_http_date` 输出标准 §5.6.7 IMF-fixdate（如 `"Sun, 06 Nov 1994 08:49:37 GMT"`）；`parse_http_date` 兼容解析 IMF-fixdate、RFC 850（按 70/69 百年窗口映射两位年份）与 ANSI C `asctime()` 三种格式，并强制核验星期名称与公历日期完全一致。

### 2.3 标准 5 字段 Cron 表达式解析与跳跃式下次触发求值

- **`parse_cron`**：完整支持 `minute hour dom month dow` 语法（`*`、`*/step`、`a-b`、`a-b/step`、逗号列表、月份英文缩写 `JAN..DEC`、星期 `SUN..SAT`、`0` 与 `7` 均表示周日）及标准宏 `@yearly`/`@annually`/`@monthly`/`@weekly`/`@daily`/`@midnight`/`@hourly`。
- **`cron_matches` 与 `cron_next_after`**：严格实现 Vixie Cron 语义（当 `dom` 与 `dow` 均受限时取并集，否则取交集）；`cron_next_after` 采用年/月/日/时/分分级确定性跳跃而非逐分钟死循环，能瞬时跨越 2 月 29 日与百年非闰年（如 `2096-02-29` 直跳 `2104-02-29`），并以 100 年搜索上限对永不匹配表达式（如 `0 0 31 2 *`）fail-closed 返回错误。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- Native `./bin/dawn test packages/time`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/time` 与 ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/time`，0 泄漏 0 UB）全部通过；
- `./bin/dawn fmt packages/time --check`、`./bin/dawn test site`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、25 包清单锁与 `scripts/native-cli-contract/doc_metadata.py` 逐字节对拍以及 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不内置 IANA tzdata 时区数据库与夏令时规则**：时区数据库随各国政策持续变更，内置会引入庞大静态数据与陈旧维护债；本包聚焦固定偏移 `Offset` 与纯数学日历原语，命名时区数据库可由上层独立包提供。
- **不隐式调用系统墙钟 `!io`**：保持全部日历、解析、格式化与 Cron 求值为 100% 纯函数，避免引入副作用染色并保证全后端测试完全确定性；调用方可通过 `std/io` 获取当前时间戳后构造 `Instant`。
- **不实现闰秒（`second == 60`）**：Unix POSIX 时间戳与现代网络协议均采用平滑单调秒模型，且闰秒表同样依赖外部历史公告更新，严格限制秒域为 `0..59` 可保持 `Instant` 与公历一一双射。
