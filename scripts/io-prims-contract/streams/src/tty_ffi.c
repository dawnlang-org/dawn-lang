/* Minimal C FFI printf stub for scripts/io-prims-contract TTY line-buffering
 * verification. Kept as a real package-owned `extern c` source so the contract
 * proves C stdio calls (`printf`) observe `_IOLBF` under a PTY through
 * `dawn_ffi.h` without touching `dawn_rt.c`. */
#include "dawn_ffi.h"
#include <stdio.h>

dawn_unit DAWN_EXTERN(io_prims_ffi_printf)(void) {
  printf("ffi\n");
  return DAWN_UNIT;
}
