# 编译器、解析器与工具包设计索引

> 状态：**current**

| 文档 | 生命周期 | 说明 |
|---|---|---|
| [pkg-elf-design.md](../pkg-elf-design.md) | current | 纯 Dawn 零依赖 System V ABI ELF64 二进制解析、校验与安全加固检查包 `packages/elf`（`elf/elf`）：支持小端/大端头段节解析、无 UBSan 溢出边界防线、`.symtab`/`.dynsym`/`.dynamic`/`SHT_RELA`/4 与 8 字节对齐 `PT_NOTE`（含小写 hex GNU Build-ID）提取，以及 PIE、NX 栈与 RELRO（None/Partial/Full）检查，实测对拍本机 `/bin/true` 与 `dawnc` 且 Native/JVM/ASan 全绿。 |
