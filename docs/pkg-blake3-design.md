# `packages/blake3` 纯 Dawn 官方 BLAKE3 哈希、MAC、KDF 与 XOF 包设计

> 状态：current（2026-12-24）

## 1. 背景与目标

现代构建系统、内容寻址存储（CAS）、包摘要校验与现代密码协议普遍采用 BLAKE3 作为统一哈希、MAC、KDF 与可扩展输出函数（XOF）原语。此前仓内已有 `packages/sha2`，尚缺原生 BLAKE3 支持。

`packages/blake3`（模块 `blake3/blake3`）以 100% 纯 Dawn、零外部依赖、零 C FFI 完整实现官方 BLAKE3 规范，包括 7 轮压缩函数、1,024 字节 Chunk 状态机、二元 Merkle 树归并栈、三种域分离模式（`hash` / `keyed_hash` / `derive_key`）、任意长度 XOF 与增量流式 `Hasher`，在 Native、JVM 与 WASI 三端逐比特一致。

## 2. 核心设计

### 2.1 零 UBSan 溢出 32 位压缩核心与 `std/mem` 就地轮运算

- 全部 32 位无符号加法与右旋（`rotr32`）均显式掩码 `& 0xFFFFFFFF` 约束在 64 位 `Int` 正数域内，彻底消除 Native ASan+UBSan 下的有符号溢出未定义行为。
- `compress` 在 `mem.with_mem` 作用域内分配两块 16 槽平面 `I64Buf`（状态与消息字）执行 7 轮列/对角线 Quarter-Round `G` 与消息置换 `MSG_PERMUTATION`，避免每轮分配持久化列表。

### 2.2 Merkle 树流式状态机与完整 API

- **持久不可变 `Hasher`**：封装当前 1,024 字节 `ChunkState` 与二元 Merkle 树 `cv_stack`（最大高度 `<= 54`），每满 1,024 字节按总块数末尾零位数归并 `parent_cv`，支持任意切片大小的增量 `hasher_update` 及任意长度 `hasher_finalize_xof`（跨多 64 字节输出块递增 `counter`）。
- **三种官方模式与常量时间比较**：
  - 标准哈希：`hash`、`hash_hex`、`hash_xof`、`new_hasher`；
  - 密钥 MAC：`keyed_hash`、`keyed_hash_xof`、`new_keyed_hasher`（严格校验 32 字节密钥 fail-closed）；
  - 上下文派生 KDF：`derive_key`、`derive_key_xof`、`new_derive_key_hasher`（两阶段 `DERIVE_KEY_CONTEXT` + `DERIVE_KEY_MATERIAL`）；
  - 安全比较：`constant_time_eq` 按全字节异或累积避免早退侧信道。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- 逐比特通过官方 BLAKE3 测试向量（`input[i] = i % 251`）共 15 组长度（`0 / 1 / 2 / 3 / 7 / 63 / 64 / 65 / 1023 / 1024 / 1025 / 2048 / 2049 / 4096 / 10240` 字节）的 `hash`、`keyed_hash` 与 `derive_key` 全部 45 组 32 字节向量及 131 字节 XOF 扩展输出，并验证 1 / 17 / 1000 字节增量分片与一次性哈希逐字节等价；
- Native `./bin/dawn test packages/blake3`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/blake3` 与 ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/blake3`，0 泄漏 0 UB）全部通过；
- `./bin/dawn fmt packages/blake3 --check`、`./bin/dawn test site`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、26 包清单锁（`site/java-metadata.lock.json` 与 `scripts/native-cli-contract/doc_metadata.py`）与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不引入架构专用 SIMD / C 汇编加速路径**：保持 100% 纯 Dawn 与零 C FFI，确保 Native、JVM 与 WASI 三端共用一套权威实现；若后续有 GB/s 级吞吐需求，可由独立原生加速包以本包为逐比特对拍基准实现。
- **不提供非标准自定义输出长度截断默认哈希**：默认 `hash` 固定遵循官方 32 字节（256 位），需要其他长度时显式调用 `hash_xof` / `keyed_hash_xof` / `derive_key_xof`。
