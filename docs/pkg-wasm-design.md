# `packages/wasm` 纯 Dawn WebAssembly 1.0 二进制编解码、校验、反汇编与确定性沙箱解释器设计

> 状态：current（2026-12-24）

## 1. 背景与目标

插件沙箱、工具链二进制检视、教学实验与可移植字节码执行都需要零外部依赖、无不安全内存操作且具备严格资源上限的 WebAssembly 1.0 编解码与执行底座。此前仓库内缺乏独立、可复用的纯 Dawn WebAssembly 工具包。

`packages/wasm`（模块 `wasm/wasm`）以 100% 纯 Dawn、零外部依赖、零 C FFI 实现 W3C WebAssembly 1.0 二进制解码器、编码器、结构校验器、WAT 文本反汇编器与燃料限步 MVP 栈机解释器，在 Native、JVM 与 WASI 三端语义一致。

## 2. 核心设计

### 2.1 严格二进制编解码与零 UB LEB128

- **模块 AST 与全段支持**：`WasmModule` 完整表示 Custom（0）、Type（1）、Import（2）、Function（3）、Table（4）、Memory（5）、Global（6）、Export（7）、Start（8）、Element（9）、Code（10）与 Data（11）段，支持 `decode_module(bytes)` 与 `encode_module(module)` 完整往返。
- **Fail-Closed 二进制校验**：严格检查 Magic（`00 61 73 6d`）、Version（`01 00 00 00`）、ULEB32（最多 5 字节且第 5 字节高 4 位为零）、SLEB32（最多 5 字节且符号扩展位一致）、SLEB64（最多 10 字节且第 10 字节仅允许 `0x00`/`0x7F`）、非 Custom 段 ID 严格单调递增无重复、每段载荷长度精确匹配无残留字节以及合法 UTF-8 名称。
- **结构化控制流指令树**：将 `block`、`loop`、`if`/`else`/`end` 直接解码为结构化 `Instr` AST，使 `encode_module`、`to_wat` 缩进反汇编与解释器标签跳转均保持清晰且无需二次扫描修复偏移。

### 2.2 结构校验与可读 WAT 反汇编

- **`validate_module(module)`**：校验 `len(functions) == len(codes)`、全部 Export 名称唯一、Start 函数签名为 `[] -> []`、Type/Func/Table/Memory/Global 索引越界检查、MVP 单表/单内存上限及 Memory 页数上限 `<= 65536` 且 `min <= max`。
- **`to_wat(module)`**：输出标准缩进 WebAssembly Text 格式（含 `(module ...)`、`(type ...)`、`(import ...)`、`(memory ...)`、`(global ...)`、`(export ...)`、`(func ...)` 及结构化指令流），便于人工审计与调试真实 `.wasm` 二进制。

### 2.3 确定性燃料限步 MVP 栈机解释器

- **无符号截断防 C UBSan**：所有 32 位算术与移位操作均先归约至合法范围，例如 `i32.mul` 在有符号 32 位域相乘（绝对值 `<= 2^62 < INT64_MAX`）后再截断符号扩展，右移按无符号逻辑右移与位掩码实现，杜绝 C 后端有符号溢出未定义行为；`i32.div_s(INT32_MIN, -1)` 严格按规范触发 `TrapIntegerOverflow`，`i32.rem_s(INT32_MIN, -1)` 返回 `0`。
- **延迟分页线性内存与资源沙箱**：`Instance` 以 4 KiB 延迟按需页映射实现线性内存（未写入页零分配且读为 0），同时严格按 `mem_pages * 65536` 执行越界检查；`ExecConfig(max_fuel, max_call_depth, max_memory_pages)` 对每条指令扣减燃料并对每次函数调用检查栈深，所有除零、整数溢出、内存越界、燃料耗尽、栈深超限与 `unreachable` 均返回结构化 `Err(WasmError)`，永不崩溃或死循环。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- 单元测试覆盖多段 `.wasm` 模块的 `encode_module -> decode_module -> validate_module -> to_wat` 往返、递归阶乘、迭代 Fibonacci、线性内存冒泡排序与内存累加、`memory.grow`、`global.get`/`set`、`br_table` 与外部 `memory_read`/`memory_write`，以及全套负控（非法 Magic/Version、乱序与重复段、超长/溢出 ULEB/SLEB、段长度不匹配、除零 trap、`INT32_MIN / -1` 溢出 trap、内存越界 trap、无限循环燃料耗尽 trap、递归深度溢出 trap、`unreachable` trap、重复导出与非法 Start 签名）；
- Native `./bin/dawn test packages/wasm`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/wasm`、ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/wasm`，0 泄漏 0 UB）、`./bin/dawn test site`、`./bin/dawn fmt packages/wasm --check`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、26 包文档元数据双端逐字节对拍与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不内置 WASI 系统调用宿主导入与 JIT 机器码编译**：本包定位为零依赖、100% 纯函数确定性沙箱解释器与编解码器，不引入 `!io` 宿主副作用或平台相关汇编生成。
- **不内置 WebAssembly 2.0 SIMD（v128）、GC、线程原子与多内存提案**：保持核心覆盖 W3C WebAssembly 1.0 MVP 指令与段集合，体积精简且语义边界清晰。
- **不内置 `.wat` 文本解析器（仅提供 `.wasm` 二进制编解码与 `.wat` 反汇编）**：二进制格式是工具链与运行时的权威交换格式，文本解析器可在独立包中按需扩展。
