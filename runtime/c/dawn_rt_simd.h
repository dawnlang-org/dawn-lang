/*
 * On-demand C11 SIMD runtime primitives for std/simd (CPU SIMD Tier-2).
 *
 * Included by generated C translation units only when reachability sees an
 * RtSimd intrinsic or SIMD vector type (`rt_units.simd == true`), so programs
 * that do not use std/simd pay zero compile-time or header-parse overhead.
 *
 * Design choices:
 *   - Uses portable GCC/Clang `vector_size(N)` value types across all targets
 *     so 128-bit and 256-bit vectors live in registers with zero heap
 *     allocation and zero Perceus RC traffic under both GCC and Clang.
 *   - Default x86_64 compilation targets portable SSE2 with zero unguarded
 *     SSSE3/AVX2/AVX-512 instructions; compiling with `-mavx2 -mfma` or
 *     `-march=native` unlocks native YMM/VFMADD/VPROLD/PSHUFB paths.
 *   - `aarch64` maps directly to NEON (`arm_neon.h`), `wasm32-wasi -msimd128`
 *     maps directly to Wasm SIMD128 (`wasm_simd128.h`), and scalar targets
 *     (including `wasm32-wasi` without `-msimd128`) fall back cleanly to
 *     bit-exact C11 loops with zero warnings under `-Wall -Wextra -Werror`.
 *   - When a vector crosses an erased/boxed boundary (Option, tuple, List,
 *     ADT field, or closure capture), `dawn_simd_box` stores raw bytes inside
 *     a `DAWN_K_BOX` allocation via `memcpy` to avoid 32-byte alignment UB
 *     under ASan/UBSan while integrating transparently with `dawn_drop`.
 */

#ifndef DAWN_RT_SIMD_H
#define DAWN_RT_SIMD_H

#include "dawn_rt.h"
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/* 256-bit ext_vector_type parameters in SSE2-baseline x86_64 builds trigger
 * Clang/GCC's -Wpsabi notice; Dawn SIMD functions are internal to one build
 * with uniform target flags, never part of an external C ABI. */
#if defined(__clang__)
#pragma clang diagnostic ignored "-Wpsabi"
#elif defined(__GNUC__)
#pragma GCC diagnostic ignored "-Wpsabi"
#endif

#if defined(__x86_64__) || defined(_M_X64)
#include <emmintrin.h>
#if defined(__SSSE3__)
#include <tmmintrin.h>
#endif
#if defined(__AVX2__) || defined(__FMA__)
#include <immintrin.h>
#endif
#elif defined(__aarch64__)
#include <arm_neon.h>
#elif defined(__wasm_simd128__)
#include <wasm_simd128.h>
#endif

/* ---- fixed-width portable vector value types ---- */

typedef uint8_t  dawn_u8x16 __attribute__((vector_size(16)));
typedef int32_t  dawn_i32x4 __attribute__((vector_size(16)));
typedef uint32_t dawn_u32x4 __attribute__((vector_size(16)));
typedef float    dawn_f32x4 __attribute__((vector_size(16)));
typedef double   dawn_f64x2 __attribute__((vector_size(16)));
typedef uint8_t  dawn_u8x32 __attribute__((vector_size(32)));
typedef uint32_t dawn_u32x8 __attribute__((vector_size(32)));
typedef float    dawn_f32x8 __attribute__((vector_size(32)));
typedef double   dawn_f64x4 __attribute__((vector_size(32)));

#if defined(__GNUC__) || defined(__clang__)
#define DAWN_SIMD_INLINE static inline __attribute__((always_inline))
#else
#define DAWN_SIMD_INLINE static inline
#endif

/* ---- panic & bounds helpers ---- */

static inline __attribute__((noreturn, cold)) void dawn_simd_panic(const char *msg) {
  dawn_str s = {{DAWN_IMMORTAL, DAWN_K_STR}, (int64_t)strlen(msg), msg};
  dawn_panic(&s);
  __builtin_unreachable();
}

DAWN_SIMD_INLINE void dawn_simd_check_range(int64_t off, int64_t width, int64_t len, const char *msg) {
  if (len < 0) __builtin_unreachable();
  if (__builtin_expect(off < 0 || width > len || off > len - width, 0)) {
    dawn_simd_panic(msg);
  }
}

DAWN_SIMD_INLINE void dawn_simd_check_lane(int64_t lane, int64_t width) {
  if (__builtin_expect((uint64_t)lane >= (uint64_t)width, 0)) {
    dawn_simd_panic("simd: lane index out of range");
  }
}

/* ---- erased / ADT / closure boxing (DAWN_K_BOX, alignment-safe memcpy) ---- */

typedef struct {
  dawn_hdr h;
  uint8_t bytes[32];
} dawn_simd_box;

DAWN_SIMD_INLINE dawn_simd_box *dawn_simd_box_alloc(void) {
  dawn_simd_box *b = (dawn_simd_box *)malloc(sizeof(dawn_simd_box));
  if (__builtin_expect(!b, 0)) dawn_simd_panic("simd: out of memory");
  b->h.rc = 1;
  b->h.kind = DAWN_K_BOX;
  return b;
}

#define DAWN_DEFINE_SIMD_BOX(NAME, CTYPE)                                       \
  DAWN_SIMD_INLINE void *dawn_box_##NAME(CTYPE v) {                                \
    dawn_simd_box *b = dawn_simd_box_alloc();                                   \
    memcpy(b->bytes, &v, sizeof(CTYPE));                                        \
    return (void *)b;                                                           \
  }                                                                             \
  DAWN_SIMD_INLINE CTYPE dawn_peek_##NAME(void *p) {                               \
    CTYPE v;                                                                    \
    memcpy(&v, ((const dawn_simd_box *)p)->bytes, sizeof(CTYPE));               \
    return v;                                                                   \
  }                                                                             \
  DAWN_SIMD_INLINE CTYPE dawn_unbox_##NAME(void *p) {                              \
    CTYPE v = dawn_peek_##NAME(p);                                              \
    dawn_drop(p);                                                               \
    return v;                                                                   \
  }

DAWN_DEFINE_SIMD_BOX(u8x16, dawn_u8x16)
DAWN_DEFINE_SIMD_BOX(i32x4, dawn_i32x4)
DAWN_DEFINE_SIMD_BOX(u32x4, dawn_u32x4)
DAWN_DEFINE_SIMD_BOX(f32x4, dawn_f32x4)
DAWN_DEFINE_SIMD_BOX(f64x2, dawn_f64x2)
DAWN_DEFINE_SIMD_BOX(u8x32, dawn_u8x32)
DAWN_DEFINE_SIMD_BOX(u32x8, dawn_u32x8)
DAWN_DEFINE_SIMD_BOX(f32x8, dawn_f32x8)
DAWN_DEFINE_SIMD_BOX(f64x4, dawn_f64x4)

#undef DAWN_DEFINE_SIMD_BOX

/* ---- capability query ---- */

DAWN_SIMD_INLINE bool dawn_simd_has_avx2_fma(void) {
#if (defined(__x86_64__) || defined(_M_X64)) && (defined(__clang__) || defined(__GNUC__))
  static int cached = -1;
  if (__builtin_expect(cached < 0, 0)) {
    cached = (__builtin_cpu_supports("avx2") && __builtin_cpu_supports("fma")) ? 1 : 0;
  }
  return cached != 0;
#else
  return false;
#endif
}

/* ---- splat ---- */

DAWN_SIMD_INLINE dawn_u8x16 dawn_simd_splat_u8x16(int64_t v) {
  uint8_t x = (uint8_t)(v & 0xFF);
  return (dawn_u8x16){x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x};
}
DAWN_SIMD_INLINE dawn_i32x4 dawn_simd_splat_i32x4(int64_t v) {
  int32_t x = (int32_t)(uint32_t)v;
  return (dawn_i32x4){x, x, x, x};
}
DAWN_SIMD_INLINE dawn_u32x4 dawn_simd_splat_u32x4(int64_t v) {
  uint32_t x = (uint32_t)v;
  return (dawn_u32x4){x, x, x, x};
}
DAWN_SIMD_INLINE dawn_f32x4 dawn_simd_splat_f32x4(double v) {
  float x = (float)v;
  return (dawn_f32x4){x, x, x, x};
}
DAWN_SIMD_INLINE dawn_f64x2 dawn_simd_splat_f64x2(double v) {
  return (dawn_f64x2){v, v};
}
DAWN_SIMD_INLINE dawn_u8x32 dawn_simd_splat_u8x32(int64_t v) {
  uint8_t x = (uint8_t)(v & 0xFF);
  return (dawn_u8x32){
    x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x,
    x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x
  };
}
DAWN_SIMD_INLINE dawn_u32x8 dawn_simd_splat_u32x8(int64_t v) {
  uint32_t x = (uint32_t)v;
  return (dawn_u32x8){x, x, x, x, x, x, x, x};
}
DAWN_SIMD_INLINE dawn_f32x8 dawn_simd_splat_f32x8(double v) {
  float x = (float)v;
  return (dawn_f32x8){x, x, x, x, x, x, x, x};
}
DAWN_SIMD_INLINE dawn_f64x4 dawn_simd_splat_f64x4(double v) {
  return (dawn_f64x4){v, v, v, v};
}

/* ---- extract & replace (bounds-checked) ---- */

DAWN_SIMD_INLINE int64_t dawn_simd_extract_u8x16(dawn_u8x16 v, int64_t lane) {
  dawn_simd_check_lane(lane, 16);
  return (int64_t)v[lane];
}
DAWN_SIMD_INLINE int64_t dawn_simd_extract_i32x4(dawn_i32x4 v, int64_t lane) {
  dawn_simd_check_lane(lane, 4);
  return (int64_t)v[lane];
}
DAWN_SIMD_INLINE int64_t dawn_simd_extract_u32x4(dawn_u32x4 v, int64_t lane) {
  dawn_simd_check_lane(lane, 4);
  return (int64_t)(uint64_t)v[lane];
}
DAWN_SIMD_INLINE double dawn_simd_extract_f32x4(dawn_f32x4 v, int64_t lane) {
  dawn_simd_check_lane(lane, 4);
  return (double)v[lane];
}
DAWN_SIMD_INLINE double dawn_simd_extract_f64x2(dawn_f64x2 v, int64_t lane) {
  dawn_simd_check_lane(lane, 2);
  return v[lane];
}
DAWN_SIMD_INLINE int64_t dawn_simd_extract_u8x32(dawn_u8x32 v, int64_t lane) {
  dawn_simd_check_lane(lane, 32);
  return (int64_t)v[lane];
}
DAWN_SIMD_INLINE int64_t dawn_simd_extract_u32x8(dawn_u32x8 v, int64_t lane) {
  dawn_simd_check_lane(lane, 8);
  return (int64_t)(uint64_t)v[lane];
}
DAWN_SIMD_INLINE double dawn_simd_extract_f32x8(dawn_f32x8 v, int64_t lane) {
  dawn_simd_check_lane(lane, 8);
  return (double)v[lane];
}
DAWN_SIMD_INLINE double dawn_simd_extract_f64x4(dawn_f64x4 v, int64_t lane) {
  dawn_simd_check_lane(lane, 4);
  return v[lane];
}

DAWN_SIMD_INLINE dawn_u8x16 dawn_simd_replace_u8x16(dawn_u8x16 v, int64_t lane, int64_t x) {
  dawn_simd_check_lane(lane, 16);
  v[lane] = (uint8_t)(x & 0xFF);
  return v;
}
DAWN_SIMD_INLINE dawn_i32x4 dawn_simd_replace_i32x4(dawn_i32x4 v, int64_t lane, int64_t x) {
  dawn_simd_check_lane(lane, 4);
  v[lane] = (int32_t)(uint32_t)x;
  return v;
}
DAWN_SIMD_INLINE dawn_u32x4 dawn_simd_replace_u32x4(dawn_u32x4 v, int64_t lane, int64_t x) {
  dawn_simd_check_lane(lane, 4);
  v[lane] = (uint32_t)x;
  return v;
}
DAWN_SIMD_INLINE dawn_f32x4 dawn_simd_replace_f32x4(dawn_f32x4 v, int64_t lane, double x) {
  dawn_simd_check_lane(lane, 4);
  v[lane] = (float)x;
  return v;
}
DAWN_SIMD_INLINE dawn_f64x2 dawn_simd_replace_f64x2(dawn_f64x2 v, int64_t lane, double x) {
  dawn_simd_check_lane(lane, 2);
  v[lane] = x;
  return v;
}
DAWN_SIMD_INLINE dawn_u8x32 dawn_simd_replace_u8x32(dawn_u8x32 v, int64_t lane, int64_t x) {
  dawn_simd_check_lane(lane, 32);
  v[lane] = (uint8_t)(x & 0xFF);
  return v;
}
DAWN_SIMD_INLINE dawn_u32x8 dawn_simd_replace_u32x8(dawn_u32x8 v, int64_t lane, int64_t x) {
  dawn_simd_check_lane(lane, 8);
  v[lane] = (uint32_t)x;
  return v;
}
DAWN_SIMD_INLINE dawn_f32x8 dawn_simd_replace_f32x8(dawn_f32x8 v, int64_t lane, double x) {
  dawn_simd_check_lane(lane, 8);
  v[lane] = (float)x;
  return v;
}
DAWN_SIMD_INLINE dawn_f64x4 dawn_simd_replace_f64x4(dawn_f64x4 v, int64_t lane, double x) {
  dawn_simd_check_lane(lane, 4);
  v[lane] = x;
  return v;
}

/* ---- block bounds-checked loads from Bytes (unaligned little-endian) ---- */

#define DAWN_DEFINE_SIMD_BYTES_LOAD(NAME, CTYPE, NBYTES)                        \
  DAWN_SIMD_INLINE CTYPE dawn_simd_load_##NAME(const void *bp, int64_t off) {      \
    const dawn_bytes *b = (const dawn_bytes *)bp;                               \
    dawn_simd_check_range(off, (NBYTES), b->len, "simd: load out of range");    \
    CTYPE v;                                                                    \
    memcpy(&v, b->p + off, (NBYTES));                                           \
    return v;                                                                   \
  }

DAWN_DEFINE_SIMD_BYTES_LOAD(u8x16, dawn_u8x16, 16)
DAWN_DEFINE_SIMD_BYTES_LOAD(i32x4, dawn_i32x4, 16)
DAWN_DEFINE_SIMD_BYTES_LOAD(u32x4, dawn_u32x4, 16)
DAWN_DEFINE_SIMD_BYTES_LOAD(f32x4, dawn_f32x4, 16)
DAWN_DEFINE_SIMD_BYTES_LOAD(f64x2, dawn_f64x2, 16)
DAWN_DEFINE_SIMD_BYTES_LOAD(u8x32, dawn_u8x32, 32)
DAWN_DEFINE_SIMD_BYTES_LOAD(u32x8, dawn_u32x8, 32)
DAWN_DEFINE_SIMD_BYTES_LOAD(f32x8, dawn_f32x8, 32)
DAWN_DEFINE_SIMD_BYTES_LOAD(f64x4, dawn_f64x4, 32)

#undef DAWN_DEFINE_SIMD_BYTES_LOAD

/* ---- block bounds-checked loads & stores on F64Buf@s / I64Buf@s ---- */

DAWN_SIMD_INLINE dawn_f64x2 dawn_simd_load_f64x2_buf(const void *bp, int64_t idx) {
  const dawn_f64buf *b = (const dawn_f64buf *)bp;
  dawn_simd_check_range(idx, 2, b->len, "simd: f64buf load out of range");
  dawn_f64x2 v;
  memcpy(&v, b->data + idx, 16);
  return v;
}
DAWN_SIMD_INLINE dawn_unit dawn_simd_store_f64x2_buf(void *bp, int64_t idx, dawn_f64x2 v) {
  dawn_f64buf *b = (dawn_f64buf *)bp;
  dawn_simd_check_range(idx, 2, b->len, "simd: f64buf store out of range");
  memcpy(b->data + idx, &v, 16);
  return DAWN_UNIT;
}
DAWN_SIMD_INLINE dawn_f64x4 dawn_simd_load_f64x4_buf(const void *bp, int64_t idx) {
  const dawn_f64buf *b = (const dawn_f64buf *)bp;
  dawn_simd_check_range(idx, 4, b->len, "simd: f64buf load out of range");
  dawn_f64x4 v;
  memcpy(&v, b->data + idx, 32);
  return v;
}
DAWN_SIMD_INLINE dawn_unit dawn_simd_store_f64x4_buf(void *bp, int64_t idx, dawn_f64x4 v) {
  dawn_f64buf *b = (dawn_f64buf *)bp;
  dawn_simd_check_range(idx, 4, b->len, "simd: f64buf store out of range");
  memcpy(b->data + idx, &v, 32);
  return DAWN_UNIT;
}

#define DAWN_DEFINE_SIMD_I64BUF_RW(NAME, CTYPE, NSLOTS, NBYTES)                 \
  DAWN_SIMD_INLINE CTYPE dawn_simd_load_##NAME##_buf(const void *bp, int64_t idx) {\
    const dawn_i64buf *b = (const dawn_i64buf *)bp;                             \
    dawn_simd_check_range(idx, (NSLOTS), b->len, "simd: i64buf load out of range"); \
    CTYPE v;                                                                    \
    memcpy(&v, b->data + idx, (NBYTES));                                        \
    return v;                                                                   \
  }                                                                             \
  DAWN_SIMD_INLINE dawn_unit dawn_simd_store_##NAME##_buf(void *bp, int64_t idx, CTYPE v) { \
    dawn_i64buf *b = (dawn_i64buf *)bp;                                         \
    dawn_simd_check_range(idx, (NSLOTS), b->len, "simd: i64buf store out of range"); \
    memcpy(b->data + idx, &v, (NBYTES));                                        \
    return DAWN_UNIT;                                                           \
  }

DAWN_DEFINE_SIMD_I64BUF_RW(u32x4, dawn_u32x4, 2, 16)
DAWN_DEFINE_SIMD_I64BUF_RW(u32x8, dawn_u32x8, 4, 32)
DAWN_DEFINE_SIMD_I64BUF_RW(u8x16, dawn_u8x16, 2, 16)
DAWN_DEFINE_SIMD_I64BUF_RW(u8x32, dawn_u8x32, 4, 32)
DAWN_DEFINE_SIMD_I64BUF_RW(f32x8, dawn_f32x8, 4, 32)

#undef DAWN_DEFINE_SIMD_I64BUF_RW

/* ---- lane arithmetic (2's complement wrap for ints, IEEE 754 for floats) ---- */

#define DAWN_DEFINE_SIMD_ARITH(NAME, CTYPE)                                     \
  DAWN_SIMD_INLINE CTYPE dawn_simd_add_##NAME(CTYPE a, CTYPE b) { return a + b; }  \
  DAWN_SIMD_INLINE CTYPE dawn_simd_sub_##NAME(CTYPE a, CTYPE b) { return a - b; }  \
  DAWN_SIMD_INLINE CTYPE dawn_simd_mul_##NAME(CTYPE a, CTYPE b) { return a * b; }

DAWN_DEFINE_SIMD_ARITH(u8x16, dawn_u8x16)
DAWN_DEFINE_SIMD_ARITH(i32x4, dawn_i32x4)
DAWN_DEFINE_SIMD_ARITH(u32x4, dawn_u32x4)
DAWN_DEFINE_SIMD_ARITH(f32x4, dawn_f32x4)
DAWN_DEFINE_SIMD_ARITH(f64x2, dawn_f64x2)
DAWN_DEFINE_SIMD_ARITH(u8x32, dawn_u8x32)
DAWN_DEFINE_SIMD_ARITH(u32x8, dawn_u32x8)
DAWN_DEFINE_SIMD_ARITH(f32x8, dawn_f32x8)
DAWN_DEFINE_SIMD_ARITH(f64x4, dawn_f64x4)

#undef DAWN_DEFINE_SIMD_ARITH

DAWN_SIMD_INLINE dawn_f32x4 dawn_simd_div_f32x4(dawn_f32x4 a, dawn_f32x4 b) { return a / b; }
DAWN_SIMD_INLINE dawn_f64x2 dawn_simd_div_f64x2(dawn_f64x2 a, dawn_f64x2 b) { return a / b; }
DAWN_SIMD_INLINE dawn_f32x8 dawn_simd_div_f32x8(dawn_f32x8 a, dawn_f32x8 b) { return a / b; }
DAWN_SIMD_INLINE dawn_f64x4 dawn_simd_div_f64x4(dawn_f64x4 a, dawn_f64x4 b) { return a / b; }

/* ---- explicit single-rounding FMA ---- */

DAWN_SIMD_INLINE dawn_f32x4 dawn_simd_fma_f32x4(dawn_f32x4 a, dawn_f32x4 b, dawn_f32x4 c) {
#if defined(__FMA__) && (defined(__x86_64__) || defined(_M_X64))
  return (dawn_f32x4)_mm_fmadd_ps((__m128)a, (__m128)b, (__m128)c);
#elif defined(__aarch64__)
  return (dawn_f32x4)vfmaq_f32((float32x4_t)c, (float32x4_t)a, (float32x4_t)b);
#else
  dawn_f32x4 r;
  r[0] = fmaf(a[0], b[0], c[0]);
  r[1] = fmaf(a[1], b[1], c[1]);
  r[2] = fmaf(a[2], b[2], c[2]);
  r[3] = fmaf(a[3], b[3], c[3]);
  return r;
#endif
}

DAWN_SIMD_INLINE dawn_f64x2 dawn_simd_fma_f64x2(dawn_f64x2 a, dawn_f64x2 b, dawn_f64x2 c) {
#if defined(__FMA__) && (defined(__x86_64__) || defined(_M_X64))
  return (dawn_f64x2)_mm_fmadd_pd((__m128d)a, (__m128d)b, (__m128d)c);
#elif defined(__aarch64__)
  return (dawn_f64x2)vfmaq_f64((float64x2_t)c, (float64x2_t)a, (float64x2_t)b);
#else
  dawn_f64x2 r;
  r[0] = fma(a[0], b[0], c[0]);
  r[1] = fma(a[1], b[1], c[1]);
  return r;
#endif
}

DAWN_SIMD_INLINE dawn_f32x8 dawn_simd_fma_f32x8(dawn_f32x8 a, dawn_f32x8 b, dawn_f32x8 c) {
#if defined(__AVX2__) && defined(__FMA__) && (defined(__x86_64__) || defined(_M_X64))
  return (dawn_f32x8)_mm256_fmadd_ps((__m256)a, (__m256)b, (__m256)c);
#elif defined(__aarch64__)
  float32x4_t a0, a1, b0, b1, c0, c1, r0, r1;
  memcpy(&a0, &a, 16); memcpy(&a1, ((const uint8_t *)&a) + 16, 16);
  memcpy(&b0, &b, 16); memcpy(&b1, ((const uint8_t *)&b) + 16, 16);
  memcpy(&c0, &c, 16); memcpy(&c1, ((const uint8_t *)&c) + 16, 16);
  r0 = vfmaq_f32(c0, a0, b0);
  r1 = vfmaq_f32(c1, a1, b1);
  dawn_f32x8 r;
  memcpy(&r, &r0, 16); memcpy(((uint8_t *)&r) + 16, &r1, 16);
  return r;
#else
  dawn_f32x8 r;
  for (int i = 0; i < 8; i++) r[i] = fmaf(a[i], b[i], c[i]);
  return r;
#endif
}

DAWN_SIMD_INLINE dawn_f64x4 dawn_simd_fma_f64x4(dawn_f64x4 a, dawn_f64x4 b, dawn_f64x4 c) {
#if defined(__AVX2__) && defined(__FMA__) && (defined(__x86_64__) || defined(_M_X64))
  return (dawn_f64x4)_mm256_fmadd_pd((__m256d)a, (__m256d)b, (__m256d)c);
#elif defined(__aarch64__)
  float64x2_t a0, a1, b0, b1, c0, c1, r0, r1;
  memcpy(&a0, &a, 16); memcpy(&a1, ((const uint8_t *)&a) + 16, 16);
  memcpy(&b0, &b, 16); memcpy(&b1, ((const uint8_t *)&b) + 16, 16);
  memcpy(&c0, &c, 16); memcpy(&c1, ((const uint8_t *)&c) + 16, 16);
  r0 = vfmaq_f64(c0, a0, b0);
  r1 = vfmaq_f64(c1, a1, b1);
  dawn_f64x4 r;
  memcpy(&r, &r0, 16); memcpy(((uint8_t *)&r) + 16, &r1, 16);
  return r;
#else
  dawn_f64x4 r;
  r[0] = fma(a[0], b[0], c[0]);
  r[1] = fma(a[1], b[1], c[1]);
  r[2] = fma(a[2], b[2], c[2]);
  r[3] = fma(a[3], b[3], c[3]);
  return r;
#endif
}

/* ---- bitwise, shifts (masked, zero UB), and rotates ---- */

#define DAWN_DEFINE_SIMD_BITS(NAME, CTYPE, MASK)                                \
  DAWN_SIMD_INLINE CTYPE dawn_simd_bit_and_##NAME(CTYPE a, CTYPE b) { return a & b; } \
  DAWN_SIMD_INLINE CTYPE dawn_simd_bit_or_##NAME(CTYPE a, CTYPE b)  { return a | b; } \
  DAWN_SIMD_INLINE CTYPE dawn_simd_bit_xor_##NAME(CTYPE a, CTYPE b) { return a ^ b; } \
  DAWN_SIMD_INLINE CTYPE dawn_simd_bit_not_##NAME(CTYPE a)          { return ~a; }    \
  DAWN_SIMD_INLINE CTYPE dawn_simd_shl_##NAME(CTYPE v, int64_t n) {                \
    int k = (int)(n & (MASK));                                                  \
    return v << k;                                                              \
  }                                                                             \
  DAWN_SIMD_INLINE CTYPE dawn_simd_shr_##NAME(CTYPE v, int64_t n) {                \
    int k = (int)(n & (MASK));                                                  \
    return v >> k;                                                              \
  }

DAWN_DEFINE_SIMD_BITS(u8x16, dawn_u8x16, 7)
DAWN_DEFINE_SIMD_BITS(i32x4, dawn_i32x4, 31)
DAWN_DEFINE_SIMD_BITS(u32x4, dawn_u32x4, 31)
DAWN_DEFINE_SIMD_BITS(u8x32, dawn_u8x32, 7)
DAWN_DEFINE_SIMD_BITS(u32x8, dawn_u32x8, 31)

#undef DAWN_DEFINE_SIMD_BITS

DAWN_SIMD_INLINE dawn_u32x4 dawn_simd_rotl_u32x4(dawn_u32x4 v, int64_t n) {
  uint32_t k = (uint32_t)(n & 31);
  if (k == 0) return v;
  return (v << k) | (v >> (32u - k));
}

DAWN_SIMD_INLINE dawn_u32x8 dawn_simd_rotl_u32x8(dawn_u32x8 v, int64_t n) {
  uint32_t k = (uint32_t)(n & 31);
  if (k == 0) return v;
  return (v << k) | (v >> (32u - k));
}

/* ---- comparison bitmasks (LSB = lane 0) & byte swizzle ---- */

#if defined(__aarch64__)
DAWN_SIMD_INLINE uint16_t dawn_simd_neon_movemask_u8x16(uint8x16_t mask) {
  static const uint8_t bits[16] = {
    1, 2, 4, 8, 16, 32, 64, 128,
    1, 2, 4, 8, 16, 32, 64, 128
  };
  uint8x16_t m = vandq_u8(mask, vld1q_u8(bits));
  uint8x8_t lo = vget_low_u8(m);
  uint8x8_t hi = vget_high_u8(m);
  uint8x8_t p1 = vpadd_u8(lo, hi);
  uint8x8_t p2 = vpadd_u8(p1, p1);
  uint8x8_t p3 = vpadd_u8(p2, p2);
  return vget_lane_u16(vreinterpret_u16_u8(p3), 0);
}
#endif

DAWN_SIMD_INLINE int64_t dawn_simd_eq_mask_u8x16(dawn_u8x16 a, dawn_u8x16 b) {
#if defined(__x86_64__) || defined(_M_X64)
  __m128i va, vb;
  memcpy(&va, &a, 16);
  memcpy(&vb, &b, 16);
  return (int64_t)(uint32_t)_mm_movemask_epi8(_mm_cmpeq_epi8(va, vb));
#elif defined(__aarch64__)
  return (int64_t)(uint32_t)dawn_simd_neon_movemask_u8x16(
      vceqq_u8((uint8x16_t)a, (uint8x16_t)b));
#elif defined(__wasm_simd128__)
  return (int64_t)(uint32_t)wasm_i8x16_bitmask(wasm_i8x16_eq((v128_t)a, (v128_t)b));
#else
  uint32_t m = 0;
  for (int i = 0; i < 16; i++) {
    if (a[i] == b[i]) m |= (1u << i);
  }
  return (int64_t)m;
#endif
}

DAWN_SIMD_INLINE int64_t dawn_simd_lt_mask_u8x16(dawn_u8x16 a, dawn_u8x16 b) {
#if defined(__x86_64__) || defined(_M_X64)
  __m128i va, vb;
  memcpy(&va, &a, 16);
  memcpy(&vb, &b, 16);
  __m128i bias = _mm_set1_epi8((char)0x80);
  __m128i cmp = _mm_cmplt_epi8(_mm_xor_si128(va, bias), _mm_xor_si128(vb, bias));
  return (int64_t)(uint32_t)_mm_movemask_epi8(cmp);
#elif defined(__aarch64__)
  return (int64_t)(uint32_t)dawn_simd_neon_movemask_u8x16(
      vcltq_u8((uint8x16_t)a, (uint8x16_t)b));
#elif defined(__wasm_simd128__)
  return (int64_t)(uint32_t)wasm_i8x16_bitmask(wasm_u8x16_lt((v128_t)a, (v128_t)b));
#else
  uint32_t m = 0;
  for (int i = 0; i < 16; i++) {
    if (a[i] < b[i]) m |= (1u << i);
  }
  return (int64_t)m;
#endif
}

DAWN_SIMD_INLINE int64_t dawn_simd_eq_mask_u8x32(dawn_u8x32 a, dawn_u8x32 b) {
#if defined(__AVX2__) && (defined(__x86_64__) || defined(_M_X64))
  __m256i va, vb;
  memcpy(&va, &a, 32);
  memcpy(&vb, &b, 32);
  return (int64_t)(uint32_t)_mm256_movemask_epi8(_mm256_cmpeq_epi8(va, vb));
#else
  dawn_u8x16 a0, a1, b0, b1;
  memcpy(&a0, &a, 16); memcpy(&a1, ((const uint8_t *)&a) + 16, 16);
  memcpy(&b0, &b, 16); memcpy(&b1, ((const uint8_t *)&b) + 16, 16);
  uint32_t lo = (uint32_t)dawn_simd_eq_mask_u8x16(a0, b0);
  uint32_t hi = (uint32_t)dawn_simd_eq_mask_u8x16(a1, b1);
  return (int64_t)(uint64_t)(lo | (hi << 16));
#endif
}

DAWN_SIMD_INLINE int64_t dawn_simd_lt_mask_u8x32(dawn_u8x32 a, dawn_u8x32 b) {
#if defined(__AVX2__) && (defined(__x86_64__) || defined(_M_X64))
  __m256i va, vb;
  memcpy(&va, &a, 32);
  memcpy(&vb, &b, 32);
  __m256i bias = _mm256_set1_epi8((char)0x80);
  __m256i cmp = _mm256_cmpgt_epi8(_mm256_xor_si256(vb, bias), _mm256_xor_si256(va, bias));
  return (int64_t)(uint32_t)_mm256_movemask_epi8(cmp);
#else
  dawn_u8x16 a0, a1, b0, b1;
  memcpy(&a0, &a, 16); memcpy(&a1, ((const uint8_t *)&a) + 16, 16);
  memcpy(&b0, &b, 16); memcpy(&b1, ((const uint8_t *)&b) + 16, 16);
  uint32_t lo = (uint32_t)dawn_simd_lt_mask_u8x16(a0, b0);
  uint32_t hi = (uint32_t)dawn_simd_lt_mask_u8x16(a1, b1);
  return (int64_t)(uint64_t)(lo | (hi << 16));
#endif
}

DAWN_SIMD_INLINE dawn_u8x16 dawn_simd_swizzle_u8x16(dawn_u8x16 table, dawn_u8x16 idx) {
#if defined(__SSSE3__) && (defined(__x86_64__) || defined(_M_X64))
  __m128i vt, vi;
  memcpy(&vt, &table, 16);
  memcpy(&vi, &idx, 16);
  /* pshufb clears lane only when bit 7 is set; mark any idx >= 16 with bit 7 */
  __m128i hi_nibble = _mm_and_si128(vi, _mm_set1_epi8((char)0xF0));
  __m128i oob = _mm_cmpeq_epi8(hi_nibble, _mm_setzero_si128());
  __m128i safe_idx = _mm_or_si128(vi, _mm_andnot_si128(oob, _mm_set1_epi8((char)0x80)));
  __m128i res = _mm_shuffle_epi8(vt, safe_idx);
  dawn_u8x16 out;
  memcpy(&out, &res, 16);
  return out;
#elif defined(__aarch64__)
  return (dawn_u8x16)vqtbl1q_u8((uint8x16_t)table, (uint8x16_t)idx);
#elif defined(__wasm_simd128__)
  return (dawn_u8x16)wasm_i8x16_swizzle((v128_t)table, (v128_t)idx);
#else
  dawn_u8x16 out;
  for (int i = 0; i < 16; i++) {
    uint8_t j = idx[i];
    out[i] = (j < 16u) ? table[j] : 0u;
  }
  return out;
#endif
}

/* ---- widen, numeric cast, and zero-cost bitcast ---- */

DAWN_SIMD_INLINE dawn_u32x8 dawn_simd_widen_u8x8_to_u32x8(const void *bp, int64_t off) {
  const dawn_bytes *b = (const dawn_bytes *)bp;
  dawn_simd_check_range(off, 8, b->len, "simd: widen out of range");
  const uint8_t *p = b->p + off;
  dawn_u32x8 r = {
    (uint32_t)p[0], (uint32_t)p[1], (uint32_t)p[2], (uint32_t)p[3],
    (uint32_t)p[4], (uint32_t)p[5], (uint32_t)p[6], (uint32_t)p[7]
  };
  return r;
}

DAWN_SIMD_INLINE dawn_f32x8 dawn_simd_u32x8_to_f32x8(dawn_u32x8 v) {
  return __builtin_convertvector(v, dawn_f32x8);
}

DAWN_SIMD_INLINE dawn_f32x4 dawn_simd_i32x4_to_f32x4(dawn_i32x4 v) {
  return __builtin_convertvector(v, dawn_f32x4);
}

DAWN_SIMD_INLINE dawn_f32x8 dawn_simd_bitcast_u32x8_to_f32x8(dawn_u32x8 v) {
  dawn_f32x8 out;
  memcpy(&out, &v, 32);
  return out;
}

DAWN_SIMD_INLINE dawn_u32x8 dawn_simd_bitcast_f32x8_to_u32x8(dawn_f32x8 v) {
  dawn_u32x8 out;
  memcpy(&out, &v, 32);
  return out;
}

/* ---- fixed binary-tree reductions (bit-exact across Native & JVM) ---- */

DAWN_SIMD_INLINE float dawn_simd_f32_min(float a, float b) {
  if (isnan(a)) return a;
  if (isnan(b)) return b;
  if (a == 0.0f && b == 0.0f) return signbit(a) ? a : b;
  return (a < b) ? a : b;
}

DAWN_SIMD_INLINE float dawn_simd_f32_max(float a, float b) {
  if (isnan(a)) return a;
  if (isnan(b)) return b;
  if (a == 0.0f && b == 0.0f) return signbit(a) ? b : a;
  return (a > b) ? a : b;
}

DAWN_SIMD_INLINE double dawn_simd_f64_min(double a, double b) {
  if (isnan(a)) return a;
  if (isnan(b)) return b;
  if (a == 0.0 && b == 0.0) return signbit(a) ? a : b;
  return (a < b) ? a : b;
}

DAWN_SIMD_INLINE double dawn_simd_f64_max(double a, double b) {
  if (isnan(a)) return a;
  if (isnan(b)) return b;
  if (a == 0.0 && b == 0.0) return signbit(a) ? b : a;
  return (a > b) ? a : b;
}

DAWN_SIMD_INLINE double dawn_simd_reduce_add_f32x4(dawn_f32x4 v) {
  float s0 = v[0] + v[2];
  float s1 = v[1] + v[3];
  return (double)(s0 + s1);
}

DAWN_SIMD_INLINE double dawn_simd_reduce_add_f64x2(dawn_f64x2 v) {
  return v[0] + v[1];
}

DAWN_SIMD_INLINE double dawn_simd_reduce_add_f32x8(dawn_f32x8 v) {
  float p0 = v[0] + v[4];
  float p1 = v[1] + v[5];
  float p2 = v[2] + v[6];
  float p3 = v[3] + v[7];
  return (double)((p0 + p1) + (p2 + p3));
}

DAWN_SIMD_INLINE double dawn_simd_reduce_add_f64x4(dawn_f64x4 v) {
  return (v[0] + v[2]) + (v[1] + v[3]);
}

DAWN_SIMD_INLINE double dawn_simd_reduce_min_f32x4(dawn_f32x4 v) {
  return (double)dawn_simd_f32_min(dawn_simd_f32_min(v[0], v[1]), dawn_simd_f32_min(v[2], v[3]));
}
DAWN_SIMD_INLINE double dawn_simd_reduce_max_f32x4(dawn_f32x4 v) {
  return (double)dawn_simd_f32_max(dawn_simd_f32_max(v[0], v[1]), dawn_simd_f32_max(v[2], v[3]));
}
DAWN_SIMD_INLINE double dawn_simd_reduce_min_f64x2(dawn_f64x2 v) {
  return dawn_simd_f64_min(v[0], v[1]);
}
DAWN_SIMD_INLINE double dawn_simd_reduce_max_f64x2(dawn_f64x2 v) {
  return dawn_simd_f64_max(v[0], v[1]);
}
DAWN_SIMD_INLINE double dawn_simd_reduce_min_f32x8(dawn_f32x8 v) {
  float m0 = dawn_simd_f32_min(dawn_simd_f32_min(v[0], v[1]), dawn_simd_f32_min(v[2], v[3]));
  float m1 = dawn_simd_f32_min(dawn_simd_f32_min(v[4], v[5]), dawn_simd_f32_min(v[6], v[7]));
  return (double)dawn_simd_f32_min(m0, m1);
}
DAWN_SIMD_INLINE double dawn_simd_reduce_max_f32x8(dawn_f32x8 v) {
  float m0 = dawn_simd_f32_max(dawn_simd_f32_max(v[0], v[1]), dawn_simd_f32_max(v[2], v[3]));
  float m1 = dawn_simd_f32_max(dawn_simd_f32_max(v[4], v[5]), dawn_simd_f32_max(v[6], v[7]));
  return (double)dawn_simd_f32_max(m0, m1);
}
DAWN_SIMD_INLINE double dawn_simd_reduce_min_f64x4(dawn_f64x4 v) {
  return dawn_simd_f64_min(dawn_simd_f64_min(v[0], v[1]), dawn_simd_f64_min(v[2], v[3]));
}
DAWN_SIMD_INLINE double dawn_simd_reduce_max_f64x4(dawn_f64x4 v) {
  return dawn_simd_f64_max(dawn_simd_f64_max(v[0], v[1]), dawn_simd_f64_max(v[2], v[3]));
}

#endif /* DAWN_RT_SIMD_H */
