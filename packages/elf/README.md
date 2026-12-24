# elf

Pure-Dawn, zero-dependency System V ABI ELF64 binary parser, validator, and
hardening inspector. Runs identically on both the Native and JVM backends with
zero C FFI and strict bounds and integer-overflow checks.

## Capabilities

- **ELF64 Header & Tables (`parse_elf64`, `elf_header`, `program_headers`,
  `section_headers`)**: Supports both `ELFDATA2LSB` (Little-Endian) and
  `ELFDATA2MSB` (Big-Endian). Fails closed on bad magic, non-ELF64 class,
  invalid version, truncated headers, `count * entsize` overflow, out-of-bounds
  program/section ranges, and invalid `shstrndx`.
- **Sections & Security Hardening (`find_section`, `section_bytes`,
  `interpreter`, `is_pie`, `has_nx_stack`, `has_relro`)**: Bounded section
  slicing (`SHT_NOBITS` returns empty `Bytes`), `PT_INTERP` extraction, PIE
  detection, NX stack verification (`PT_GNU_STACK` without `PF_X`), and
  `RelroNone` / `RelroPartial` / `RelroFull` classification.
- **Symbols, Dynamic Table, Relocations & Build-ID (`symbols`,
  `dynamic_symbols`, `dynamic_entries`, `needed_libraries`, `runpath`,
  `soname`, `relocations`, `notes`, `gnu_build_id`)**: Full `.symtab`,
  `.dynsym`, `.dynamic` + `.dynstr`, `SHT_RELA`, and 4/8-byte aligned
  `PT_NOTE`/`SHT_NOTE` parsing with lowercase hex `NT_GNU_BUILD_ID`.

## Example

```dawn
use elf/elf
use std/io

io.with_fs_real(() => {
  match io.read_bytes("/bin/true") {
    Ok(raw) -> {
      match elf.parse_elf64(raw) {
        Ok(bin) -> {
          let _pie = elf.is_pie(bin)
          let _nx = elf.has_nx_stack(bin)
          let _relro = elf.has_relro(bin)
        }
        Err(e) -> panic("${e}")
      }
    }
    Err(_) -> ()
  }
})
```
