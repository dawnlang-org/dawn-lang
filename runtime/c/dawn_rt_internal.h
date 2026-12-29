/* Internal cross-unit contract shared between dawn_rt.c (rt_core) and the
 * three optional runtime translation units (dawn_rt_net_linux.c,
 * dawn_rt_gpu_cuda.c, dawn_rt_domain.c).
 *
 * Emitted user C code includes only dawn_rt.h and never sees this header.
 * Keeping struct dawn_domain here preserves its L1 cache-line layout while
 * keeping dawn_domain opaque in the public ABI. The two default-NULL function
 * pointer hooks break the two reverse edges into dawn_rt_net_linux.c
 * (domain teardown and domain.chan_watch) with zero cyclic link dependencies
 * and without relying on platform-specific constructor attributes. */
#ifndef DAWN_RT_INTERNAL_H
#define DAWN_RT_INTERNAL_H

#include "dawn_rt.h"

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#ifndef __wasi__
#include <setjmp.h>
#include <unwind.h>
#endif

/* Raw libc allocator entry points defined in dawn_rt.c before its slab macros
 * redirect `malloc`/`realloc`/`free`. Used for domain structs, cross-thread
 * domain/channel/GPU tables, and per-domain network handle tables. */
void *dawn_sys_calloc(size_t count, size_t n);
#ifndef __wasi__
void *dawn_sys_malloc(size_t n);
void *dawn_sys_realloc(void *p, size_t n);
#endif
void dawn_sys_free(void *p);

/* Sanitizer & fiber-engine feature flags, placed ahead of `struct dawn_domain`
 * so per-domain stack/fiber storage matches the active backend. Under TSan,
 * fall back to portable pthread carriers unless DAWN_CTL_FIBER is explicitly
 * forced, so TSan tracks every carrier stack cleanly. */
#if defined(__SANITIZE_THREAD__)
#define DAWN_TSAN 1
#elif defined(__has_feature)
#if __has_feature(thread_sanitizer)
#define DAWN_TSAN 1
#endif
#endif
#ifndef DAWN_TSAN
#define DAWN_TSAN 0
#endif

#ifdef __wasi__
#define DAWN_STACK_LOCAL
#undef DAWN_CTL_FIBER
#define DAWN_CTL_FIBER 0
#elif (defined(__x86_64__) || defined(__aarch64__)) && \
      (defined(__linux__) || defined(__unix__) || defined(__APPLE__)) && !DAWN_TSAN
#ifndef DAWN_CTL_FIBER
#define DAWN_CTL_FIBER 1
#endif
#if DAWN_CTL_FIBER
#define DAWN_STACK_LOCAL
#else
#define DAWN_STACK_LOCAL _Thread_local
#endif
#else
#define DAWN_STACK_LOCAL _Thread_local
#ifndef DAWN_CTL_FIBER
#define DAWN_CTL_FIBER 0
#endif
#endif

#if defined(__SANITIZE_ADDRESS__)
#define DAWN_FIBER_ASAN 1
#elif defined(__has_feature)
#if __has_feature(address_sanitizer)
#define DAWN_FIBER_ASAN 1
#endif
#endif
#ifndef DAWN_FIBER_ASAN
#define DAWN_FIBER_ASAN 0
#endif

/* Forward declarations for types referenced by `struct dawn_domain`. */
typedef struct dawn_dict_entry dawn_dict_entry;
typedef struct dawn_handler dawn_handler;
typedef struct dawn_ctl dawn_ctl;
typedef struct dawn_carrier dawn_carrier;
typedef struct dawn_net_slot dawn_net_slot;
typedef struct dawn_sl_slab dawn_sl_slab;

typedef struct dawn_failure {
  dawn_str *msg;
  const char *kind;
  bool is_panic;
} dawn_failure;

struct dawn_handler {
#ifndef __wasi__
  jmp_buf jb;
#endif
  struct dawn_handler *prev;
  bool catches_panic;
  /* A bracket, as opposed to a barrier. A discard unwind lands at every one
   * of these on its way to the base and runs its release; it lands at no
   * barrier, because a discard is not a failure and `catch_panic`/`catch_fault`
   * are defined not to see it. */
  bool discard_lands;
#ifdef __wasi__
  size_t own_depth;
#endif
};

#if DAWN_CTL_FIBER
#if defined(__x86_64__)
/* Saved SysV AMD64 ABI callee-saved context for user-space fiber switches. */
typedef struct dawn_fiber_ctx {
  uint64_t rbx;   /* 0 */
  uint64_t rbp;   /* 8 */
  uint64_t r12;   /* 16 */
  uint64_t r13;   /* 24 */
  uint64_t r14;   /* 32 */
  uint64_t r15;   /* 40 */
  uint64_t rsp;   /* 48 */
  uint64_t rip;   /* 56 */
  uint32_t mxcsr; /* 64 */
  uint16_t fcw;   /* 68 */
  uint16_t _pad;  /* 70 */
} dawn_fiber_ctx;
#elif defined(__aarch64__)
/* Saved AAPCS64 callee-saved context for Linux aarch64 and macOS arm64 fiber
 * switches. Platform register x18 is never touched so Darwin ABI invariants
 * remain intact. */
typedef struct dawn_fiber_ctx {
  uint64_t x19;   /* 0 */
  uint64_t x20;   /* 8 */
  uint64_t x21;   /* 16 */
  uint64_t x22;   /* 24 */
  uint64_t x23;   /* 32 */
  uint64_t x24;   /* 40 */
  uint64_t x25;   /* 48 */
  uint64_t x26;   /* 56 */
  uint64_t x27;   /* 64 */
  uint64_t x28;   /* 72 */
  uint64_t x29;   /* 80 (fp) */
  uint64_t x30;   /* 88 (lr) */
  uint64_t sp;    /* 96 */
  uint64_t d8;    /* 104 */
  uint64_t d9;    /* 112 */
  uint64_t d10;   /* 120 */
  uint64_t d11;   /* 128 */
  uint64_t d12;   /* 136 */
  uint64_t d13;   /* 144 */
  uint64_t d14;   /* 152 */
  uint64_t d15;   /* 160 */
  uint32_t fpcr;  /* 168 */
  uint32_t fpsr;  /* 172 */
} dawn_fiber_ctx;
_Static_assert(offsetof(dawn_fiber_ctx, sp) == 96,
               "AAPCS64 dawn_fiber_ctx.sp offset must match assembly");
_Static_assert(offsetof(dawn_fiber_ctx, d8) == 104,
               "AAPCS64 dawn_fiber_ctx.d8 offset must match assembly");
_Static_assert(offsetof(dawn_fiber_ctx, fpcr) == 168,
               "AAPCS64 dawn_fiber_ctx.fpcr offset must match assembly");
_Static_assert(sizeof(dawn_fiber_ctx) == 176,
               "AAPCS64 dawn_fiber_ctx size must match assembly");
#endif

/* Per-stack failure and discard state for user-space fibers. Switching
 * `dawn_stack_cur` on every fiber switch gives each suspended stack the exact
 * same isolation `_Thread_local` previously gave each carrier thread, with
 * zero OS thread creation and zero impact on Perceus RC hot paths. */
typedef struct dawn_stack_state {
  dawn_handler *handlers;
  dawn_failure inflight;
  struct _Unwind_Exception uexc;
  dawn_handler *unwind_target;
  bool ctl_discard_walking;
  bool ctl_discarding;
  dawn_failure ctl_discard_owed;
  dawn_handler *ctl_discard_target;
} dawn_stack_state;

struct dawn_carrier {
  dawn_fiber_ctx ctx;
  dawn_carrier *caller;
  dawn_carrier *live_prev;
  dawn_carrier *live_next;
  void *stack_map;
  size_t stack_map_size;
  const void *stack_bottom;
  size_t stack_size;
  void *asan_fake_stack;
  dawn_stack_state st;
  bool finished;
  bool die;
  bool run_releases;
  dawn_ctl *act;
};

#if !DAWN_FIBER_ASAN
#define DAWN_FIBER_POOL_MAX 64
typedef struct {
  void *map;
  size_t map_size;
} dawn_fiber_pool_slot;
#endif
#endif /* DAWN_CTL_FIBER */

/* ---- share-nothing domain state (docs/domain-tls-design.md) -------------
 *
 * Every mutable per-domain runtime table sits in one `dawn_domain` owned by a
 * single OS thread, with `dawn_domain_head` at offset 0. Single-threaded
 * programs bind to `dawn_root_domain` automatically at thread startup without
 * any runtime call; worker threads call `dawn_domain_init` and release all
 * owned mappings and tables in `dawn_domain_destroy`. */
struct dawn_domain {
  dawn_domain_head head;
  /* Hot per-domain scalar pointers packed tightly right after `head` so slab,
   * ctl fiber switching, and epoll handle lookup share the same L1 cache lines
   * and 4 KiB page rather than straddling the 4 KiB slab-class arrays below. */
#if DAWN_SLAB_ACTIVE
  dawn_sl_slab *sl_grid;
#endif
#ifndef __wasi__
  dawn_ctl *ctl_top;
  dawn_ctl *ctl_pending;
  dawn_carrier *ctl_cur;
#if DAWN_CTL_FIBER
  dawn_stack_state *stack_cur;
#endif
  int64_t ctl_live;
  int64_t ctl_discard_depth;
#endif
  bool ctl_dying;
#if (defined(__linux__) || defined(__APPLE__)) && !defined(__wasi__)
  dawn_net_slot *net_table;
  int32_t *net_free_stack;
  uint32_t net_cap;
  uint32_t net_next_gen;
  uint32_t net_free_top;
  uint32_t net_high;
#endif
  dawn_dict_entry *dict_tab;
  size_t dict_cap;
  size_t dict_used;
  uint64_t scope_serial;
  void *reactor_state;
  dawn_domain_head *prev_dom;
#ifdef __wasi__
  int64_t wasi_live_objs;
  void ***wasi_owns;
  size_t wasi_own_len;
  size_t wasi_own_cap;
#endif
  /* Slab-class arrays and cold fiber pool follow the hot scalar block. */
#if DAWN_SLAB_ACTIVE
  dawn_sl_slab *sl_cur[DAWN_SLAB_CLASSES];
  dawn_sl_slab *sl_partial[DAWN_SLAB_CLASSES];
  dawn_sl_slab *sl_empty[DAWN_SLAB_CLASSES];
  uint32_t sl_empty_n[DAWN_SLAB_CLASSES];
  uint32_t sl_empty_low[DAWN_SLAB_CLASSES];
  dawn_sl_slab *sl_spare;
  uint32_t sl_next;
  uint32_t sl_pulse;
  int64_t sl_sweep_ms;
  uint64_t sl_live;
  uint64_t sl_retired;
#endif
#if !defined(__wasi__) && DAWN_CTL_FIBER
  dawn_stack_state root_stack_state;
  dawn_carrier root_carrier;
  dawn_carrier *ctl_live_head;
#if !DAWN_FIBER_ASAN
  dawn_fiber_pool_slot fiber_pool[DAWN_FIBER_POOL_MAX];
  size_t fiber_pool_len;
#endif
#endif
};

_Static_assert(offsetof(dawn_domain, head) == 0,
               "dawn_domain_head must sit at offset 0 of dawn_domain");
_Static_assert(offsetof(dawn_domain, head.sl_head) == 0,
               "sl_head must sit at offset 0 for zero-displacement slab fast path");

#define DAWN_DOM() ((dawn_domain *)dawn_dom)

#if (defined(__linux__) || defined(__APPLE__)) && !defined(__wasi__)
#define dawn_net_table      (DAWN_DOM()->net_table)
#define dawn_net_free_stack (DAWN_DOM()->net_free_stack)
#define dawn_net_cap        (DAWN_DOM()->net_cap)
#define dawn_net_next_gen   (DAWN_DOM()->net_next_gen)
#define dawn_net_free_top   (DAWN_DOM()->net_free_top)
#define dawn_net_high       (DAWN_DOM()->net_high)
#endif

#if !defined(__wasi__) && DAWN_CTL_FIBER
#define dawn_stack_cur           (DAWN_DOM()->stack_cur)
#define dawn_handlers            (dawn_stack_cur->handlers)
#define dawn_inflight            (dawn_stack_cur->inflight)
#define dawn_uexc                (dawn_stack_cur->uexc)
#define dawn_unwind_target       (dawn_stack_cur->unwind_target)
#define dawn_ctl_discard_walking (dawn_stack_cur->ctl_discard_walking)
#define dawn_ctl_discarding      (dawn_stack_cur->ctl_discarding)
#define dawn_ctl_discard_owed    (dawn_stack_cur->ctl_discard_owed)
#define dawn_ctl_discard_target  (dawn_stack_cur->ctl_discard_target)
#else
extern DAWN_STACK_LOCAL dawn_handler *dawn_handlers;
extern DAWN_STACK_LOCAL dawn_failure dawn_inflight;
#endif

/* Internal core helpers defined in dawn_rt.c and consumed by optional units. */
void *dawn_alloc(size_t n);
void dawn_hdr_init_ext(dawn_hdr *h, int32_t kind);
dawn_bytes *dawn_bytes_of(const unsigned char *p, int64_t len);
dawn_adt *dawn_ok(void *boxed);
dawn_adt *dawn_err(void *boxed);
bool dawn_has_nul(const dawn_str *s);
dawn_adt *dawn_io_foreign_err(const char *kind, const char *message);
dawn_str *dawn_str_from_os(const char *p, int64_t len);
bool dawn_mask_bit(const dawn_mask *m, int32_t n, int32_t i);
#ifndef __wasi__
void dawn_handler_landing(dawn_handler *h);
#endif

/* Zero-cycle hooks owned by dawn_rt.c (default NULL) and registered by
 * dawn_rt_net_register() in dawn_rt_net_linux.c. */
typedef void (*dawn_net_domain_cleanup_fn)(dawn_domain *d);
typedef int64_t (*dawn_net_alloc_eventfd_fn)(int dup_fd);

extern dawn_net_domain_cleanup_fn dawn_rt_net_cleanup_hook;
extern dawn_net_alloc_eventfd_fn dawn_rt_net_alloc_eventfd_hook;

/* Zero-cycle dispose hooks owned by dawn_rt.c (default NULL) and registered by
 * dawn_rt_domain.c when constructing DAWN_K_SHARED / DAWN_K_TCHAN wrappers. */
typedef void (*dawn_rt_obj_dispose_fn)(void *p);
extern dawn_rt_obj_dispose_fn dawn_rt_shared_dispose_hook;
extern dawn_rt_obj_dispose_fn dawn_rt_tchan_dispose_hook;

#ifndef __wasi__
extern uint32_t dawn_process_multithreaded;

static inline void dawn_rt_mark_multithreaded(void) {
  __atomic_store_n(&dawn_process_multithreaded, 1u, __ATOMIC_RELEASE);
}
#else
static inline void dawn_rt_mark_multithreaded(void) {}
#endif

#endif /* DAWN_RT_INTERNAL_H */
