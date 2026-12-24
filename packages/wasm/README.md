# packages/wasm

Pure-Dawn WebAssembly 1.0 (W3C Core Spec) binary decoder, encoder, structural
validator, WAT disassembler, and deterministic fuel-bounded MVP stack-machine
interpreter. Zero external dependencies, zero C FFI, and deterministic
sandboxing across Native, JVM, and WASI backends.

## Features

- **W3C WebAssembly 1.0 Binary Codec (`decode_module`, `encode_module`)**:
  - Strict validation of magic (`00 61 73 6d`), version (`01 00 00 00`), canonical ULEB128/SLEB128 bounds, strictly ascending non-custom section IDs (1..12) with arbitrary Custom (0) sections, exact section byte lengths, and zero trailing garbage.
  - Full core section coverage: Custom, Type, Import, Function, Table, Memory, Global, Export, Start, Element, Code, and Data, with round-trip encoding (`decode_module(encode_module(m))`).
- **Structural Validator & Readable WAT Disassembler (`validate_module`, `to_wat`)**:
  - Validates Function/Code count matching, unique export names, `[] -> []` start function signature, index bounds across type/func/table/memory/global spaces, and memory page limits (`<= 65536`).
  - Emits clean, indented `.wat` disassembly (`(module ...)`, `(type ...)`, `(import ...)`, `(func ...)`, `(memory ...)`, `(export ...)`, structured control blocks).
- **Deterministic Fuel-Bounded MVP Interpreter (`instantiate`, `call_export`, `memory_read`, `memory_write`)**:
  - `WasmValue` (`I32`, `I64`, `F64`), `ExecConfig(max_fuel, max_call_depth, max_memory_pages)`, and opaque `Instance` backed by a lazy 4 KiB-paged linear memory store.
  - Executes core control flow (`nop`, `unreachable`, `block`, `loop`, `if`/`else`/`end`, `br`, `br_if`, `br_table`, `return`, `call`), locals/globals, linear memory loads/stores/size/grow, and UB-free 32-bit/64-bit/f64 arithmetic and comparisons.
  - Fail-closed sandbox traps (`TrapDivideByZero`, `TrapIntegerOverflow`, `TrapMemoryOutOfBounds`, `TrapCallDepthExceeded`, `TrapFuelExhausted`, `TrapUnreachable`) returned as structured `WasmError`.

## Quick Example

```dawn
use wasm.{
  FuncBody, FuncType, I32, OpI32Add, OpLocalGet, VtI32,
  call_export, decode_module, default_exec_config, empty_module,
  encode_module, instantiate, to_wat, validate_module,
}

pub fn demo() -> Result[(List[wasm.WasmValue], String), wasm.WasmError] = {
  let m0 = empty_module()
  let m = wasm.WasmModule {
    types = [FuncType { params = [VtI32, VtI32], results = [VtI32] }],
    imports = m0.imports,
    functions = [0],
    tables = m0.tables,
    memories = m0.memories,
    globals = m0.globals,
    exports = [wasm.ExportDef { name = "add", kind = wasm.EkFunc, index = 0 }],
    start = None,
    elements = m0.elements,
    codes = [FuncBody { locals = [], body = [OpLocalGet(0), OpLocalGet(1), OpI32Add] }],
    datas = m0.datas,
    customs = m0.customs,
  }
  let bin = encode_module(m)
  let decoded = decode_module(bin)?
  validate_module(decoded)?
  let inst = instantiate(decoded, default_exec_config())?
  let (res, _) = call_export(inst, "add", [I32(20), I32(22)])?
  Ok((res, to_wat(decoded)))
}
```
