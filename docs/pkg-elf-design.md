# `packages/elf` 纯 Dawn 零依赖 ELF64 二进制解析、校验与检查包设计

> 状态：current（2026-12-24，对应实现：`packages/elf/src/elf.dawn`）

## 1. 背景与定位

Dawn 的 native 后端直接产出 Linux ELF64 可执行文件（`dawnc` 及其编译出的全部用户程序），且发布资格核验、安全加固检查（PIE / NX 栈 / RELRO）、动态库依赖审计与 GNU Build-ID 指纹采集均需要可靠的 ELF64 检查能力。本包 `packages/elf`（模块 `elf/elf`）完全以纯 Dawn 实现 System V ABI ELF64 解析器，零外部依赖、零 C FFI，与 Dawn 自身 native ELF 产物形成直接互补，并可在 Native 与 JVM 双端逐字节一致运行。

## 2. 核心设计取舍与安全防线

1. **双端字节序与零 UBSan 溢出读数**：
   - 同时支持 `ELFDATA2LSB`（小端）与 `ELFDATA2MSB`（大端）整数读取。
   - 针对 C 后端有符号 `int64_t` 语义，所有文件偏移与长度字段采用 `read_u64_checked`，一旦高 32 位最高位为 1 即 fail-closed 返回 `integer_overflow`，彻底避免 C11 符号位左移未定义行为；虚拟地址、动态表值与有符号重定位加数 `r_addend` 采用两步减去 `2^62` 的无溢出补码还原；`r_info` 直接拆读高/低 32 位提取 `sym_index` 与 `r_type`。
2. **先除法再乘法的越界防线**：
   - 表结构边界校验（`phoff + phnum * phentsize`、`shoff + shnum * shentsize` 以及符号表/重定位表/动态表遍历）一律先检 `entsize >= 最小记录长度` 与 `count <= (total_len - offset) / entsize`，杜绝任何 `count * entsize` 有符号 64 位乘法回绕。
   - `parse_elf64` 阶段即对所有 `filesz > 0` 的 Program Header、非 `SHT_NOBITS`/`SHT_NULL` 节以及 `shstrndx` 边界执行严格核验；`section_bytes` 对 `SHT_NOBITS` 返回空 `Bytes`，其余严格有界切片。
3. **安全加固与元数据解析**：
   - `is_pie` 结合 `ET_DYN`、`DF_1_PIE`、`PT_INTERP` 与入口点/无 `DT_SONAME` 区分位置无关可执行文件与普通共享库。
   - `has_nx_stack` 检查 `PT_GNU_STACK` 且未置 `PF_X`；`has_relro` 综合 `PT_GNU_RELRO` 与 `DT_BIND_NOW`/`DF_BIND_NOW`/`DF_1_NOW` 判定 `RelroNone` / `RelroPartial` / `RelroFull`。
   - `notes` 尊重 `PT_NOTE` 的 4 字节与 8 字节对齐（兼容 `.note.gnu.build-id` 4 字节对齐与 `.note.gnu.property` 8 字节对齐），并在无 `PT_NOTE` 段时回退读取 `SHT_NOTE` 节。

## 3. 不做的（理由）

- 不解析 ELF32（`ELFCLASS32` 显式 fail-closed 报错）、DWARF 调试段或特定架构指令反汇编，保持聚焦于 64 位二进制结构、依赖、重定位与安全加固检查。
- 不做 ELF 二进制修改/重写或静态链接器功能，保持纯只读分析与零副作用 API。
