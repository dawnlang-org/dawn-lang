# packages/tsdb 设计说明

> 状态：current。面向监控遥测、可观测性后端与流式指标分析的纯 Dawn 零外部依赖时序数据压缩、降采样与滚动聚合引擎设计。

## 定位与目标

`packages/tsdb` 提供纯值、零外部依赖、严格 Fail-Closed 的时序处理底座，覆盖四个高频核心模块：

1. **Facebook Gorilla (VLDB 2015) 位级无损压缩（`encode_gorilla` / `decode_gorilla`）**：
   - **时间戳 Delta-of-Delta 位级编码**：首点以固定 64 位（无符号高低 32 位半字组装）与首差值 64 位写入；后续样本计算二阶差分 `D = (t_n - t_{n-1}) - (t_{n-1} - t_{n-2})`，按 Gorilla 分桶（`0` -> 1 bit `0`；`[-63, 64]` -> `10` + 7 bit；`[-255, 256]` -> `110` + 9 bit；`[-2047, 2048]` -> `1110` + 12 bit；其余 -> `1111` + 64 bit）紧凑写入。所有移位与拼接均以非负无符号掩码分段完成，在 C UBSan 与 JVM 双端零有符号溢出 UB。
   - **IEEE-754 Float64 XOR 位级压缩**：通过 `std/bytes` 的 `pack_floats` / `unpack_floats` 获取 64 位大端原比特并拆成高低 32 位无符号半字，计算 `xor = bits(v_n) ^ bits(v_{n-1})`；`xor == 0` 写 1 bit `0`；若当前前导/尾随零落入上一有效位窗口内写 `10` + 有效位；否则写 `11` + 5 bit 前导零长度（钳位 `0..31`）+ 6 bit 有效位长（`meaningful_len - 1`，编码 `1..64`）+ 有效位。严格保留 `-0.0` 等所有 IEEE-754 有限比特位，100% 位级无损。
   - **防解压炸弹与结构校验**：头部携带 4 字节魔数 `"GRLA"`、版本 `1` 与样本数 `count`，解码通过 `TsLimits`（`max_samples`）先检再读，严格拒绝截断位流、非法魔数与超限样本数。
2. **Steinarsson 2013 LTTB 视觉保真降采样（`downsample_lttb`）**：
   - 精确保留首尾点，将中间样本按浮点桶宽均分为 `target_points - 2` 个桶，每桶选取与前一已选点及下一桶质心构成最大三角形面积的点，忠实保留监控曲线中的尖峰与谷值特征。
3. **对齐翻转窗口聚合与 Prometheus 风格计数器算子**：
   - `rollup_window(samples, window_ms, op)` 按 `floor(t / window_ms) * window_ms` 对齐分桶（处理负时间戳向负无穷取整），支持 `Avg`、`Min`、`Max`、`Sum`、`Count`、`P50`、`P95`、`P99`。
   - `counter_increase` 与 `counter_rate_per_sec` 自动识别服务重启导致的计数器回落（`v_i < v_{i-1}` 视作归零重启后累积 `v_i`），对齐 PromQL 核心单调计数器语义。
4. **统计异常点检测**：
   - `detect_zscore_anomalies`（Welford 单遍均值与标准差，零方差不误报）与 `detect_iqr_anomalies`（排序四分位距 `Q1 - factor * IQR` / `Q3 + factor * IQR`，对极端尖刺更具鲁棒性）。

## 关键取舍

- **块头携带精确样本计数而非哨兵值终止**：原始 Gorilla 流用特殊终止码标记结束；在自包含块格式中显式写入 4 字节 `count` 可以让 `decode_gorilla` 在读取任意位之前即对照 `TsLimits.max_samples` 拒绝解压炸弹，同时消除尾部填充位歧义。
- **所有 64 位位流操作拆为高低 32 位半字**：Dawn 的 `Int` 为有符号 64 位整数，所有大位宽读写通过高 32 位与低 32 位非负掩码完成，彻底规避 C 后端左移进入符号位的 UBSan 未定义行为。
- **严格输入校验**：拒绝非单调时间戳、`NaN`/`Infinity` 浮点值、`window_ms <= 0`、`target_points < 3`、非正阈值与损坏位流。

## 不做的（理由）

- **不做磁盘 LSM-Tree / WAL / 倒排标签索引存储引擎**：持久化段合并、页缓存与多维标签倒排索引属于完整数据库服务端范畴，应由上层组合 `packages/tsdb`、`packages/kv` 或文件系统实现。
- **不做无序乱序写入缓冲与分布式流式水位线（Watermark）**：本包聚焦单条已按时间排序序列的内存块压缩、降采样与窗口分析，保持纯值零副作用边界。
