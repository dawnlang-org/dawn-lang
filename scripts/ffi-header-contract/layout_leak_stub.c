/* Negative encapsulation probes for runtime/c/dawn_ffi.h.
 *
 * Each guarded probe tries to cross the opaque C ABI 1.0 boundary (inspecting
 * sizeof(dawn_str), dereferencing s->len, calling dawn_arena_new, or invoking
 * dawn_fault). Against the real dawn_ffi.h every probe must fail to compile;
 * under mutate.py fence-open (which re-injects #include "dawn_rt.h"), all four
 * must compile cleanly under -Wall -Wextra -Werror. */
#include "dawn_ffi.h"

#ifdef LEAK_SIZEOF
size_t DAWN_EXTERN(t_leak_sizeof)(void) { return sizeof(dawn_str); }
#endif

#ifdef LEAK_FIELD
int64_t DAWN_EXTERN(t_leak_field)(const dawn_str *s) { return s->len; }
#endif

#ifdef LEAK_ARENA
void *DAWN_EXTERN(t_leak_arena)(void) { return dawn_arena_new(4096); }
#endif

#ifdef LEAK_FAULT
void DAWN_EXTERN(t_leak_fault)(void) { dawn_fault(dawn_str_lit("no", 2)); }
#endif
