/* The public header of the Dawn C extern surface (docs/ffi-extern-design.md).
 *
 * Why this file exists. A package that binds C (`fn f(..) = extern c "sym"`)
 * ships a C stub, and the stub has to read Dawn arguments and build Dawn
 * return values (`Result`, `Option`, `String`, `Bytes`). dawn_rt.h is the
 * runtime's own header (allocator, object headers, tagged immediates,
 * handlers, continuations, slot masks) and any line of it may evolve without
 * notice. This header is completely self-contained and never includes
 * dawn_rt.h: runtime types are opaque forward declarations, and every
 * operation crosses an explicit extern C ABI 1.0 function exported by
 * dawn_rt.c. Internal runtime layouts and symbols are physically invisible to
 * C and C++ stubs rather than hidden behind a compiler-specific poison list.
 *
 * What a stub gets: read borrowed arguments (Int, Float, and Bool arrive as
 * plain C scalars; String and Bytes through the readers below), build owned
 * return values (`ok`, `err`, `some`, `none`, fresh strings or bytes), inspect
 * returned `Option`/`Result` values, and refuse an invalid caller contract
 * (`dawn_ffi_panic`).
 *
 * What a stub deliberately does not get:
 *   - dup and drop. Arguments are BORROWED for the duration of the call, and
 *     constructors COPY C inputs and hand back OWNED references. A stub keeps
 *     no Dawn value past the call and performs zero reference counting.
 *   - `dawn_fault`. A fault unwinds past emitted frames without running C
 *     cleanups; outside-world failures return `dawn_ffi_err(...)`.
 *   - Object layout. `dawn_str`, `dawn_bytes`, and `dawn_adt` are incomplete
 *     opaque types; stubs can neither take their `sizeof` nor read fields. */
#ifndef DAWN_FFI_H
#define DAWN_FFI_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Portable C11 / C++11+ compile-time assertion, noreturn, and symbol export
 * markers so C and C++ stubs share one standard header without GCC-only
 * extensions. */
#ifdef __cplusplus
#define DAWN_FFI_STATIC_ASSERT(cond, msg) static_assert((cond), msg)
#define DAWN_FFI_NORETURN [[noreturn]]
#else
#define DAWN_FFI_STATIC_ASSERT(cond, msg) _Static_assert((cond), msg)
#define DAWN_FFI_NORETURN _Noreturn
#endif

#ifndef DAWN_FFI_API
#define DAWN_FFI_API extern
#endif

/* Major and minor ABI version numbers. Major (`DAWN_FFI_ABI`) only increments
 * on breaking changes; additive helpers increment `DAWN_FFI_ABI_MINOR`. */
#define DAWN_FFI_ABI 1
#define DAWN_FFI_ABI_MINOR 0

#define DAWN_FFI_REQUIRE(n)                                                  \
  DAWN_FFI_STATIC_ASSERT((n) == DAWN_FFI_ABI,                                \
                         "this C stub was written for a different dawn_ffi.h ABI; " \
                         "see docs/ffi-extern-design.md")

#define DAWN_FFI_REQUIRE_MIN(major, minor)                                   \
  DAWN_FFI_STATIC_ASSERT((major) == DAWN_FFI_ABI &&                          \
                             DAWN_FFI_ABI_MINOR >= (minor),                  \
                         "this C stub requires a newer dawn_ffi.h minor ABI; " \
                         "see docs/ffi-extern-design.md")

/* The linker name of an extern's stub. The compiler spells `extern c "sym"`
 * as `dawn_x_sym`, keeping externs isolated from libc symbols.
 *
 * In C++ stubs, every `DAWN_EXTERN(sym)` definition MUST have C linkage so the
 * linker symbol matches emitted Dawn code without C++ name mangling. Mark
 * individual definitions with `DAWN_FFI_LINKAGE`, or wrap a block of stub
 * definitions in `DAWN_FFI_BEGIN_STUBS` .. `DAWN_FFI_END_STUBS` (both expand
 * to nothing in C translation units). */
#ifndef DAWN_EXTERN
#define DAWN_EXTERN(sym) dawn_x_##sym
#endif

#ifdef __cplusplus
#define DAWN_FFI_LINKAGE extern "C"
#define DAWN_FFI_BEGIN_STUBS extern "C" {
#define DAWN_FFI_END_STUBS }
#else
#define DAWN_FFI_LINKAGE
#define DAWN_FFI_BEGIN_STUBS
#define DAWN_FFI_END_STUBS
#endif

/* Unit is a 1-byte scalar value across the extern boundary. */
#ifndef DAWN_UNIT
typedef unsigned char dawn_unit;
#define DAWN_UNIT ((dawn_unit)0)
#endif

/* Opaque forward declarations for Dawn runtime values. Their definitions live
 * strictly inside runtime/c/dawn_rt.h. */
typedef struct dawn_str dawn_str;
typedef struct dawn_bytes dawn_bytes;
typedef struct dawn_adt dawn_adt;

/* ---- reading arguments ---------------------------------------------------
 *
 * Int (`int64_t`), Float (`double`), and Bool (`bool`) arrive as C scalars.
 * NULL inputs fail closed (0 / NULL) rather than dereferencing NULL. */

DAWN_FFI_API int64_t dawn_ffi_str_len(const dawn_str *s);

/* Bytes of a Dawn string (`dawn_ffi_str_len(s)` bytes), NOT necessarily a C
 * string because Dawn strings may contain embedded NUL bytes. Borrowed. */
DAWN_FFI_API const char *dawn_ffi_str_data(const dawn_str *s);

/* Borrowed NUL-terminated C string view, or NULL when `s` is NULL or contains
 * an embedded NUL byte (never truncated). Valid only for the call duration. */
DAWN_FFI_API const char *dawn_ffi_cstr(const dawn_str *s);

DAWN_FFI_API int64_t dawn_ffi_bytes_len(const dawn_bytes *b);
DAWN_FFI_API const unsigned char *dawn_ffi_bytes_data(const dawn_bytes *b);

/* ---- building results ----------------------------------------------------
 *
 * Every constructor returns an owned value and copies C inputs. `box_*` build
 * erased payloads consumed by `dawn_ffi_ok` and `dawn_ffi_some`. */

DAWN_FFI_API void *dawn_ffi_box_int(int64_t v);
DAWN_FFI_API void *dawn_ffi_box_bool(bool v);
DAWN_FFI_API void *dawn_ffi_box_float(double v);
DAWN_FFI_API void *dawn_ffi_box_unit(void);

DAWN_FFI_API dawn_str *dawn_ffi_str_copy(const char *p, int64_t n);
DAWN_FFI_API dawn_str *dawn_ffi_str_from_cstr(const char *c);
DAWN_FFI_API dawn_bytes *dawn_ffi_bytes_copy(const void *p, int64_t n);

/* `Ok(payload)` consumes `payload`'s reference. */
DAWN_FFI_API dawn_adt *dawn_ffi_ok(void *payload);

/* `Err(ForeignError { kind, message, cause: None })`, copying both strings. */
DAWN_FFI_API dawn_adt *dawn_ffi_err(const char *kind, const char *message);

/* `Some(payload)` consumes `payload`'s reference; `None` returns the singleton. */
DAWN_FFI_API dawn_adt *dawn_ffi_some(void *payload);
DAWN_FFI_API dawn_adt *dawn_ffi_none(void);

/* ---- reading results -----------------------------------------------------
 *
 * Returned pointers are borrowed from the inspected `Option` or `Result`. */

DAWN_FFI_API bool dawn_ffi_is_ok(const dawn_adt *r);
DAWN_FFI_API bool dawn_ffi_is_some(const dawn_adt *o);
DAWN_FFI_API void *dawn_ffi_payload(const dawn_adt *a);
DAWN_FFI_API const dawn_str *dawn_ffi_err_kind(const dawn_adt *r);
DAWN_FFI_API const dawn_str *dawn_ffi_err_message(const dawn_adt *r);

DAWN_FFI_API int64_t dawn_ffi_peek_int(const void *payload);
DAWN_FFI_API bool dawn_ffi_peek_bool(const void *payload);
DAWN_FFI_API double dawn_ffi_peek_float(const void *payload);

/* ---- refusing to continue ------------------------------------------------
 *
 * Unwinds through Dawn frames without running C cleanups; call only on a
 * caller contract violation before acquiring C resources. */
DAWN_FFI_NORETURN DAWN_FFI_API void dawn_ffi_panic(const char *message);

#ifdef __cplusplus
}
#endif

#endif /* DAWN_FFI_H */
