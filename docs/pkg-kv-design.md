# `packages/kv` 纯 Dawn 零 C 崩溃安全嵌入式键值存储包设计

> 状态：current（2026-12-24，对应实现：`packages/kv/src/kv.dawn`）

## 1. 背景与定位

工具链缓存、配置状态库、轻量服务端会话与嵌入式元数据管理常需要一个无需 SQLite 或 C FFI、在 Native 与 JVM 两端一致可用的持久化键值引擎。本包 `packages/kv`（模块 `kv/kv`）基于标准库效应 `!Fs` 与 `inflate/crc32` 实现 Bitcask / Mini-LSM 风格的追加写预写日志（WAL）存储，兼顾崩溃恢复、原子批写入、有序前缀扫描与在线日志压缩。

## 2. 二进制日志格式与核心取舍

1. **文件头与帧结构**：文件以 5 字节固定头开头（4 字节魔数 `"DWNK"` + 1 字节格式版本 `1`）。其后为连续二进制帧 `[crc32: u32 LE][op: u8][payload_len: u32 LE][payload...]`，其中 `crc32` 覆盖 `op`、`payload_len` 与完整 `payload`，防止操作码或长度字段单比特翻转导致静默错位。
2. **单帧原子 `WriteBatch`**：`op = 1` 为 `Put`，`op = 2` 为 `Delete`，`op = 3` 为 `Batch`。`kv_write_batch` 将整批 `BatchPut`/`BatchDelete` 编码进单个受 CRC-32 保护的帧一次性追加，从而在结构上保证断电后要么整批生效、要么整批丢弃，绝不产生半批脏状态。
3. **尾部截断恢复与中部损坏 fail-closed 边界**：
   - `kv_open` 顺序回放日志；遇到文件头部魔数/版本错误、载荷超过 `MAX_RECORD_PAYLOAD_BYTES`（64 MiB）、CRC 通过但内部编码非法，或文件**中部**记录 CRC 校验失败（其后仍有字节）时，立即返回 `Err(KvError)` 拒绝静默丢数据。
   - 仅当文件**末尾**出现断电半写截断帧或尾帧 CRC 不符时，将日志原子截断回最后一个完整有效帧位置（经临时文件写回并 `rename`），并在 `KvStats.recovered_truncated_bytes` 如实记录回收字节数。
4. **有序扫描与在线原子压缩**：内存索引使用 `Map[Bytes, Bytes]` 提供 O(1) 点查与更新；`kv_keys_sorted` 与 `kv_scan_prefix` 按无符号字节字典序排序输出；`kv_compact` 将当前全部存活键按序写成新 WAL 临时文件、回读校验字节完全一致后执行 `io.rename` 原子替换原文件，清零 `dead_records`。

## 3. 不做的（理由）

- 不实现跨进程文件锁、多段 SSTable 分层合并与后台异步压缩线程，保持基于 `!Fs` 的纯同步可组合语义（天然支持 `std/memfs.with_fs` 与 `std/io.with_fs_real` 双模式测试），待高并发大库场景需要时再作为上层扩展。
- 不直接暴露内存底层 `Map` 字段（`KvStore` 声明为 `pub opaque type`），确保所有状态变更都经过 WAL 落盘与统计计数同步维护。
