# packages/ical 设计说明

> 状态：current。面向日程系统、周期调度与日历同步服务的纯 Dawn 零外部依赖 RFC 5545 iCalendar（`.ics`）与 `RRULE` 展开引擎设计。

## 定位与目标

`packages/ical` 提供纯值、无外部依赖、严格 Fail-Closed 的 RFC 5545 iCalendar 解析、序列化与重复规则展开能力，覆盖四个核心层次：

1. **RFC 5545 内容行（Content Line）折叠/展开与文本转义**：
   - 解析阶段按 RFC 5545 §3.1 完整展开 `CRLF`/`LF` 后接单个空格或单个水平制表符的续行（unfolding），并精确拆分 `name *(;param=val) : value`（支持双引号参数值与逗号分隔多值参数）。
   - 序列化阶段按 75 字节行宽自动折行（`\r\n `），在切分点向前避让 UTF-8 续字节（`0x80..0xBF`），确保绝不劈断任何多字节 Unicode 码点；文本值遵循 §3.3.11 处理 `\\`、`\n`/`\N`、`\,`、`\;` 转义。
2. **严格公历日期/时间与算术**：
   - 提供 `IcalDate`（`YYYYMMDD`）与 `IcalDateTime`（`YYYYMMDDTHHMMSS[Z]`，支持浮时、UTC 与带 `TZID` 参数），严格校验公历闰年（接受 `2024-02-29`，拒绝 `2025-02-29`）与合法时分秒范围。
   - 使用 Howard Hinnant `days_from_civil` / `civil_from_days` 整数公历算法（全部采用向零截断安全的 `era` 偏移形式），在 C UBSan 与 JVM 双端零溢出。
3. **结构化日历组件模型**：
   - 建模 `Calendar`（`VCALENDAR`）、`VEvent`（`VEVENT`）、`VTodo`（`VTODO`）与 `VAlarm`（`VALARM`），保留扩展属性 `extra_props`，`parse_calendar` 与 `format_calendar` 保证结构化往返语义一致，拒绝缺失 `BEGIN:VCALENDAR`/`END:VCALENDAR` 或组件嵌套不匹配。
4. **RFC 5545 §3.3.10 `RRULE` 周期展开引擎**：
   - 支持 `DAILY`、`WEEKLY`（含多 `BYDAY` 与 `WKST` 周起始日语义）、`MONTHLY`（含 `BYMONTHDAY` 正负日如 `31` 自动跳过短月与 `-1` 月末、`BYDAY` 序数如 `2MO`/`-1FR`、`BYSETPOS` 如 `-1` 月末最后一个工作日）与 `YEARLY`（含 `BYMONTH`+`BYDAY` 如每年 11 月第 4 个周四、闰日 `02-29` 自动跳至下一闰年）。
   - 严格拒绝 `COUNT` 与 `UNTIL` 共存、`INTERVAL < 1`、越界月份/月日、零 `BYSETPOS` 与未知键；`expand_rrule` 与 `expand_event_occurrences`（自动合并 `RDATE`、剔除 `EXDATE` 并升序去重）均强制要求 `max_results` 上限与空周期熔断，防止病态或无界规则导致无限展开。

## 关键取舍

- **零外部依赖与纯值模型**：不引入文件系统、网络或 C FFI，可直接嵌入 Web 后端、CLI 工具与定时任务引擎。
- **确定性日期键比较**：`expand_rrule` 与 `expand_event_occurrences` 按日历墙钟元组与日序号确定性展开与去重，不在底层隐式读取宿主系统时区状态。
- **严格 Fail-Closed**：非法闰日、冲突的 `COUNT`+`UNTIL`、未知 `RRULE` 键与未闭合组件均返回结构化 `IcalError`。

## 不做的（理由）

- **不做完整 Olson / IANA 时区数据库（TZDB）与 `VTIMEZONE` 夏令时历史换算**：完整 TZDB 需要定期随外部数据更新且体量庞大；本包在 `IcalDateTime` 上无损保留 `tzid` 字段与 `is_utc` 标记，由上层结合外部时区表按需完成跨时区墙钟换算。
- **不做 `SECONDLY` / `MINUTELY` / `HOURLY` 高频亚日级 `RRULE` 展开**：实际日历互操作规范（如 CalDAV / RFC 5545 生态实践）普遍限制亚日级展开以防 DoS 放大；本包聚焦日程与调度主流的 `DAILY` / `WEEKLY` / `MONTHLY` / `YEARLY` 四类频率。
- **不做 `VFREEBUSY` / `VJOURNAL` 专用领域对象建模**：未知组件或扩展属性以透明跳过或 `extra_props` 保留边界处理，保持核心 API 精炼。
