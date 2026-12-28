/* Runtime safety contract for scoped arena guards (`DAWN_K_ARENA`, Wave 2 R3).
 *
 * Exercises the pure-C arena guard protocol directly against `dawn_rt.c` under
 * ASan + UBSan + LSan (`-fsanitize=address,undefined`, detect_leaks=1) and
 * `-DDAWN_OWN_CHECK` to prove all four §3.3 exit invariants before compiler
 * lowering lands:
 *
 * 1. 10,000-iteration allocation churn returns live arena & chunk counters to 0
 *    with zero memory leaks or out-of-bounds accesses.
 * 2. Alignment validation, integer overflow guards, zero-size, large-chunk,
 *    and `--rc=leak` fail-closed rejection.
 * 3. Nested `s1` / `s2` guard frames destroy `s2` strictly before `s1` on all
 *    four exit paths: normal return, panic/fault unwind (plus inner catch
 *    keeping outer `s1` live), explicit `discard(k)` (including throwing
 *    user release), and bare `DAWN_K_CTL` continuation drop.
 * 4. Bare `DAWN_K_CTL` continuation drop reclaims arena pages deterministically
 *    while executing ZERO user bracket release callbacks. */

#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE 1

#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "dawn_rt.h"
#include "dawn_rt_internal.h"

/* Empty Unicode table stubs required when linking dawn_rt.c standalone. */
const dawn_case_range dawn_upper_ranges[1] = {{0, 0, 0}};
const int64_t dawn_upper_ranges_n = 0;
const dawn_case_range dawn_lower_ranges[1] = {{0, 0, 0}};
const int64_t dawn_lower_ranges_n = 0;
const dawn_cp_range dawn_letter_ranges[1] = {{0, 0}};
const int64_t dawn_letter_ranges_n = 0;
const dawn_cp_range dawn_digit_ranges[1] = {{0, 0}};
const int64_t dawn_digit_ranges_n = 0;
const dawn_cp_range dawn_upper_class_ranges[1] = {{0, 0}};
const int64_t dawn_upper_class_ranges_n = 0;
const dawn_cp_range dawn_lower_class_ranges[1] = {{0, 0}};
const int64_t dawn_lower_class_ranges_n = 0;
const dawn_cp_range dawn_space_ranges[1] = {{0, 0}};
const int64_t dawn_space_ranges_n = 0;

extern uint64_t dawn_arena_test_destroyed_ids[];
extern size_t dawn_arena_test_destroyed_len;

static void reset_destroy_log(void) {
  dawn_arena_test_destroyed_len = 0;
}

static void assert_zero_live(const char *label) {
  uint64_t live_a = 999, live_c = 999, destroyed = 0;
  dawn_arena_stats(&live_a, &live_c, &destroyed);
  if (live_a != 0 || live_c != 0) {
    fprintf(stderr, "FAIL [%s]: live_arenas=%llu live_chunks=%llu\n",
            label, (unsigned long long)live_a, (unsigned long long)live_c);
    exit(1);
  }
}

/* ---- 1. 10,000-iteration allocation loop ---- */

static int64_t run_iter_body(dawn_arena *a, int iter) {
  static const size_t sizes[] = {0, 1, 7, 16, 63, 256, 1024, 4096};
  static const size_t aligns[] = {1, 2, 4, 8, 16, 64, 256, 4096};
  int64_t checksum = 0;
  for (size_t i = 0; i < 8; i++) {
    size_t sz = sizes[i];
    size_t al = aligns[(i + (size_t)iter) & 7u];
    unsigned char *p = (unsigned char *)dawn_arena_alloc(a, sz, al);
    assert(p != NULL);
    assert(((uintptr_t)p & (al - 1u)) == 0);
    if (sz > 0) {
      unsigned char tag = (unsigned char)((iter + (int)i) & 0xFF);
      memset(p, tag, sz);
      checksum += p[0] + p[sz - 1];
    }
  }
  unsigned char *z = (unsigned char *)dawn_arena_alloc_zero(a, 128, 64);
  assert(z != NULL);
  assert(((uintptr_t)z & 63u) == 0);
  for (size_t k = 0; k < 128; k++) {
    assert(z[k] == 0);
  }
  return checksum;
}

static int64_t with_arena_iter(int iter) {
  DAWN_OWN_FRAME(1);
  dawn_arena *a = dawn_arena_new(0);
  assert(a != NULL);
  dawn_own[1] = a;
  int64_t r = run_iter_body(a, iter);
  dawn_drop(dawn_take(&dawn_own[1]));
  DAWN_RETURN(r);
}

static void test_10000_iterations(void) {
  uint64_t la0 = 0, lc0 = 0, d0 = 0;
  dawn_arena_stats(&la0, &lc0, &d0);
  assert(la0 == 0 && lc0 == 0);
  int64_t acc = 0;
  for (int i = 0; i < 10000; i++) {
    acc += with_arena_iter(i);
  }
  assert(acc != 0);
  uint64_t la1 = 0, lc1 = 0, d1 = 0;
  dawn_arena_stats(&la1, &lc1, &d1);
  assert(la1 == 0 && lc1 == 0);
  assert(d1 == d0 + 10000u);
}

/* ---- 2. Alignment, overflow, zero-size, oversized & --rc=leak controls ---- */

static void *rc_leak_arena_body(dawn_clo *c, void *ev) {
  (void)c;
  dawn_drop(ev);
  (void)dawn_arena_new(0);
  return dawn_box_int(1);
}

static void test_edge_cases_and_rejections(void) {
  /* Reject oversized initial chunk request. */
  assert(dawn_arena_new(DAWN_ARENA_MAX_CHUNK + 1u) == NULL);
  assert(dawn_arena_new(SIZE_MAX) == NULL);

  /* Reject NULL arena. */
  assert(dawn_arena_alloc(NULL, 16, 8) == NULL);

  DAWN_OWN_FRAME(1);
  dawn_arena *a = dawn_arena_new(256);
  assert(a != NULL);
  dawn_own[1] = a;

  /* Alignment validation: 0, non-power-of-two, and > max align rejected. */
  assert(dawn_arena_alloc(a, 16, 0) == NULL);
  assert(dawn_arena_alloc(a, 16, 3) == NULL);
  assert(dawn_arena_alloc(a, 16, 6) == NULL);
  assert(dawn_arena_alloc(a, 16, 24) == NULL);
  assert(dawn_arena_alloc(a, 16, DAWN_ARENA_MAX_ALIGN * 2u) == NULL);

  /* Integer overflow guards. */
  assert(dawn_arena_alloc(a, SIZE_MAX, 1) == NULL);
  assert(dawn_arena_alloc(a, SIZE_MAX, 16) == NULL);
  assert(dawn_arena_alloc(a, SIZE_MAX - 1u, 8) == NULL);
  assert(dawn_arena_alloc(a, SIZE_MAX - 64u, 64) == NULL);
  assert(dawn_arena_alloc(a, SIZE_MAX - 4096u, 4096) == NULL);

  /* Zero-size allocations return distinct valid aligned non-NULL pointers. */
  void *z1 = dawn_arena_alloc(a, 0, 16);
  void *z2 = dawn_arena_alloc(a, 0, 16);
  assert(z1 != NULL && z2 != NULL && z1 != z2);
  assert(((uintptr_t)z1 & 15u) == 0);
  assert(((uintptr_t)z2 & 15u) == 0);

  /* Oversized allocation gets dedicated chunk without wasting active chunk. */
  size_t chunks_before = dawn_arena_chunk_count(a);
  size_t big_sz = DAWN_ARENA_MAX_CHUNK + 12345u;
  unsigned char *big = (unsigned char *)dawn_arena_alloc(a, big_sz, 64);
  assert(big != NULL);
  assert(((uintptr_t)big & 63u) == 0);
  big[0] = 0x5A;
  big[big_sz / 2u] = 0xA5;
  big[big_sz - 1u] = 0x3C;
  assert(dawn_arena_chunk_count(a) == chunks_before + 1u);

  /* Subsequent small allocation still fits in the original active chunk. */
  unsigned char *small = (unsigned char *)dawn_arena_alloc(a, 32, 8);
  assert(small != NULL);
  memset(small, 0x77, 32);
  assert(dawn_arena_chunk_count(a) == chunks_before + 1u);
  assert(big[0] == 0x5A && big[big_sz / 2u] == 0xA5 && big[big_sz - 1u] == 0x3C);

  dawn_drop(dawn_take(&dawn_own[1]));
  assert_zero_live("edge_cases");

  /* --rc=leak must fail-closed on dawn_arena_new. */
  dawn_rc_leak = true;
  dawn_clo *clo = dawn_clo_new((void *)rc_leak_arena_body, 0, 0);
  dawn_adt *res = dawn_catch_panic(clo, dawn_unit_box);
  dawn_rc_leak = false;
  assert(res != NULL && res->tag == 1); /* Err(ForeignError) */
  dawn_adt *fe = (dawn_adt *)res->fields[0].p;
  dawn_str *msg = (dawn_str *)fe->fields[1].p;
  assert(strstr(msg->p, "--rc=leak") != NULL);
  dawn_drop(res);
  dawn_drop(clo);
  assert_zero_live("rc_leak_reject");

  dawn_own[0] = 0;
}

/* ---- 3. Nested s1 / s2 across all 4 exit paths ---- */

typedef struct {
  uint64_t s1_id;
  uint64_t s2_id;
  int mode; /* 0=normal, 1=panic, 2=fault, 3=inner_catch */
} nested_ctx;

static int64_t inner_s2_body(dawn_arena *s2, nested_ctx *ctx) {
  unsigned char *buf2 = (unsigned char *)dawn_arena_alloc(s2, 2048, 32);
  assert(buf2 != NULL);
  memset(buf2, 0x22, 2048);
  if (ctx->mode == 1 || ctx->mode == 3) {
    dawn_panic(DAWN_LIT("nested-s2-panic"));
  }
  if (ctx->mode == 2) {
    dawn_fault(DAWN_LIT("nested-s2-fault"));
  }
  return 42;
}

static int64_t run_s2_guard(nested_ctx *ctx) {
  DAWN_OWN_FRAME(1);
  dawn_arena *s2 = dawn_arena_new(0);
  assert(s2 != NULL);
  dawn_own[1] = s2;
  ctx->s2_id = dawn_arena_id(s2);
  int64_t r = inner_s2_body(s2, ctx);
  dawn_drop(dawn_take(&dawn_own[1]));
  DAWN_RETURN(r);
}

static void *s2_panic_thunk(dawn_clo *c, void *ev) {
  dawn_drop(ev);
  nested_ctx *ctx = (nested_ctx *)c->caps[0].p;
  return dawn_box_int(run_s2_guard(ctx));
}

static int64_t run_s1_guard(nested_ctx *ctx) {
  DAWN_OWN_FRAME(1);
  dawn_arena *s1 = dawn_arena_new(0);
  assert(s1 != NULL);
  dawn_own[1] = s1;
  ctx->s1_id = dawn_arena_id(s1);
  unsigned char *buf1 = (unsigned char *)dawn_arena_alloc(s1, 1024, 16);
  assert(buf1 != NULL);
  memset(buf1, 0x11, 1024);

  int64_t r = 0;
  if (ctx->mode == 3) {
    /* Inner catch_panic catches s2's panic without unwinding s1. */
    dawn_clo *thunk = dawn_clo_new((void *)s2_panic_thunk, 1, 0);
    thunk->caps[0].p = ctx;
    dawn_adt *caught = dawn_catch_panic(thunk, dawn_dup(dawn_unit_box));
    assert(caught != NULL && caught->tag == 1);
    dawn_drop(caught);
    dawn_drop(thunk);

    /* s2 must already be destroyed, while s1 remains live and readable. */
    uint64_t live_a = 0, live_c = 0, destroyed = 0;
    dawn_arena_stats(&live_a, &live_c, &destroyed);
    assert(live_a == 1);
    assert(dawn_arena_test_destroyed_len == 1);
    assert(dawn_arena_test_destroyed_ids[0] == ctx->s2_id);
    for (size_t i = 0; i < 1024; i++) {
      assert(buf1[i] == 0x11);
    }
    r = 77;
  } else {
    r = run_s2_guard(ctx);
    /* Normal return: s2 already destroyed, s1 still live & readable. */
    assert(dawn_arena_test_destroyed_len == 1);
    assert(dawn_arena_test_destroyed_ids[0] == ctx->s2_id);
    for (size_t i = 0; i < 1024; i++) {
      assert(buf1[i] == 0x11);
    }
  }
  dawn_drop(dawn_take(&dawn_own[1]));
  DAWN_RETURN(r);
}

static void *s1_entry_thunk(dawn_clo *c, void *ev) {
  dawn_drop(ev);
  nested_ctx *ctx = (nested_ctx *)c->caps[0].p;
  return dawn_box_int(run_s1_guard(ctx));
}

static void test_nested_normal_panic_fault_catch(void) {
  /* Path 1: normal return. */
  reset_destroy_log();
  nested_ctx ctx = {0, 0, 0};
  assert(run_s1_guard(&ctx) == 42);
  assert(dawn_arena_test_destroyed_len == 2);
  assert(dawn_arena_test_destroyed_ids[0] == ctx.s2_id);
  assert(dawn_arena_test_destroyed_ids[1] == ctx.s1_id);
  assert_zero_live("nested_normal");

  /* Path 2a: panic unwind across s2 -> s1. */
  reset_destroy_log();
  ctx = (nested_ctx){0, 0, 1};
  dawn_clo *t1 = dawn_clo_new((void *)s1_entry_thunk, 1, 0);
  t1->caps[0].p = &ctx;
  dawn_adt *r1 = dawn_catch_panic(t1, dawn_dup(dawn_unit_box));
  assert(r1 != NULL && r1->tag == 1);
  dawn_drop(r1);
  dawn_drop(t1);
  assert(dawn_arena_test_destroyed_len == 2);
  assert(dawn_arena_test_destroyed_ids[0] == ctx.s2_id);
  assert(dawn_arena_test_destroyed_ids[1] == ctx.s1_id);
  assert_zero_live("nested_panic");

  /* Path 2b: fault unwind across s2 -> s1. */
  reset_destroy_log();
  ctx = (nested_ctx){0, 0, 2};
  dawn_clo *t2 = dawn_clo_new((void *)s1_entry_thunk, 1, 0);
  t2->caps[0].p = &ctx;
  dawn_adt *r2 = dawn_catch_fault(t2, dawn_dup(dawn_unit_box));
  assert(r2 != NULL && r2->tag == 1);
  dawn_drop(r2);
  dawn_drop(t2);
  assert(dawn_arena_test_destroyed_len == 2);
  assert(dawn_arena_test_destroyed_ids[0] == ctx.s2_id);
  assert(dawn_arena_test_destroyed_ids[1] == ctx.s1_id);
  assert_zero_live("nested_fault");

  /* Path 2c: inner catch_panic destroys s2 while keeping s1 live. */
  reset_destroy_log();
  ctx = (nested_ctx){0, 0, 3};
  assert(run_s1_guard(&ctx) == 77);
  assert(dawn_arena_test_destroyed_len == 2);
  assert(dawn_arena_test_destroyed_ids[0] == ctx.s2_id);
  assert(dawn_arena_test_destroyed_ids[1] == ctx.s1_id);
  assert_zero_live("nested_inner_catch");
}

/* ---- 4. Explicit discard(k) vs bare DAWN_K_CTL continuation drop ---- */

typedef struct {
  int64_t hid;
  uint64_t s1_id;
  uint64_t s2_id;
  int release_calls;
  int release_saw_live_arenas;
  bool release_panics;
  bool use_explicit_discard;
} ctl_arena_ctx;

static void *ctl_arm_fn(dawn_clo *arm, void *k, void *ev) {
  ctl_arena_ctx *ctx = (ctl_arena_ctx *)arm->caps[0].p;
  dawn_drop(ev);
  if (ctx->use_explicit_discard) {
    /* Path 3: explicit discard(k) runs bracket release, then unwinds s2 -> s1. */
    DAWN_OWN_FRAME(1);
    dawn_own[1] = k;
    (void)dawn_discard(k, dawn_unit_box);
    dawn_drop(dawn_take(&dawn_own[1]));
    DAWN_RETURN(dawn_box_int(303));
  } else {
    /* Path 4: bare continuation drop must reclaim s2 -> s1 with 0 user releases! */
    dawn_drop(k);
    return dawn_box_int(404);
  }
}

static void *ctl_bracket_release(dawn_clo *c, void *res, void *ev) {
  (void)res;
  (void)ev;
  ctl_arena_ctx *ctx = (ctl_arena_ctx *)c->caps[0].p;
  ctx->release_calls++;
  uint64_t la = 0, lc = 0, d = 0;
  dawn_arena_stats(&la, &lc, &d);
  ctx->release_saw_live_arenas = (int)la;
  dawn_drop(res);
  dawn_drop(ev);
  if (ctx->release_panics) {
    dawn_panic(DAWN_LIT("release-failed-during-discard"));
  }
  return dawn_dup(dawn_unit_box);
}

static void *ctl_bracket_use(dawn_clo *c, void *res, void *ev) {
  DAWN_OWN_FRAME(1);
  ctl_arena_ctx *ctx = (ctl_arena_ctx *)c->caps[0].p;
  dawn_drop(res);
  dawn_drop(ev);
  dawn_clo *arm = dawn_clo_new((void *)ctl_arm_fn, 1, 0);
  arm->caps[0].p = ctx;
  dawn_own[1] = arm;
  /* Suspend inside s1 -> s2 -> bracket. */
  void *r = dawn_ctl_yield(ctx->hid, arm, dawn_unit_box, 0, NULL);
  dawn_drop(dawn_take(&dawn_own[1]));
  DAWN_RETURN(r);
}

static void *ctl_s2_body(ctl_arena_ctx *ctx) {
  DAWN_OWN_FRAME(2);
  dawn_clo *rel = dawn_clo_new((void *)ctl_bracket_release, 1, 0);
  rel->caps[0].p = ctx;
  dawn_own[1] = rel;
  dawn_clo *use = dawn_clo_new((void *)ctl_bracket_use, 1, 0);
  use->caps[0].p = ctx;
  dawn_own[2] = use;
  void *r = dawn_bracket(dawn_unit_box, rel, use, dawn_unit_box);
  dawn_drop(dawn_take(&dawn_own[2]));
  dawn_drop(dawn_take(&dawn_own[1]));
  DAWN_RETURN(r);
}

static void *ctl_s2_guard(ctl_arena_ctx *ctx) {
  DAWN_OWN_FRAME(1);
  dawn_arena *s2 = dawn_arena_new(0);
  assert(s2 != NULL);
  dawn_own[1] = s2;
  ctx->s2_id = dawn_arena_id(s2);
  unsigned char *p2 = (unsigned char *)dawn_arena_alloc(s2, 4096, 64);
  assert(p2 != NULL);
  memset(p2, 0xBB, 4096);
  void *r = ctl_s2_body(ctx);
  dawn_drop(dawn_take(&dawn_own[1]));
  DAWN_RETURN(r);
}

static void *ctl_s1_guard(ctl_arena_ctx *ctx) {
  DAWN_OWN_FRAME(1);
  dawn_arena *s1 = dawn_arena_new(0);
  assert(s1 != NULL);
  dawn_own[1] = s1;
  ctx->s1_id = dawn_arena_id(s1);
  unsigned char *p1 = (unsigned char *)dawn_arena_alloc(s1, 4096, 64);
  assert(p1 != NULL);
  memset(p1, 0xAA, 4096);

  void *r = ctl_s2_guard(ctx);
  dawn_drop(dawn_take(&dawn_own[1]));
  DAWN_RETURN(r);
}

static void *ctl_body_clo(dawn_clo *c, void *evs) {
  ctl_arena_ctx *ctx = (ctl_arena_ctx *)c->caps[0].p;
  dawn_drop(evs);
  return ctl_s1_guard(ctx);
}

static void *ctl_enter_thunk(dawn_clo *c, void *ev) {
  dawn_drop(ev);
  DAWN_OWN_FRAME(1);
  ctl_arena_ctx *ctx = (ctl_arena_ctx *)c->caps[0].p;
  dawn_clo *body = dawn_clo_new((void *)ctl_body_clo, 1, 0);
  body->caps[0].p = ctx;
  dawn_own[1] = body;
  void *r = dawn_ctl_enter(ctx->hid, body, dawn_unit_box);
  dawn_drop(dawn_take(&dawn_own[1]));
  DAWN_RETURN(r);
}

static void test_ctl_discard_and_bare_drop(void) {
  /* Path 3a: explicit discard(k) runs bracket release while arenas are live,
   * then destroys s2 strictly before s1. */
  reset_destroy_log();
  ctl_arena_ctx ctx3a = {
    .hid = 9001, .s1_id = 0, .s2_id = 0,
    .release_calls = 0, .release_saw_live_arenas = 0,
    .release_panics = false, .use_explicit_discard = true
  };
  dawn_clo *body3a = dawn_clo_new((void *)ctl_body_clo, 1, 0);
  body3a->caps[0].p = &ctx3a;
  void *r3a = dawn_ctl_enter(ctx3a.hid, body3a, dawn_unit_box);
  assert(dawn_unbox_int(r3a) == 303);
  dawn_drop(body3a);
  assert(ctx3a.release_calls == 1);
  assert(ctx3a.release_saw_live_arenas == 2);
  assert(dawn_arena_test_destroyed_len == 2);
  assert(dawn_arena_test_destroyed_ids[0] == ctx3a.s2_id);
  assert(dawn_arena_test_destroyed_ids[1] == ctx3a.s1_id);
  assert_zero_live("ctl_explicit_discard");

  /* Path 3b: explicit discard(k) whose user release panics still destroys s2
   * strictly before s1 exactly once. */
  reset_destroy_log();
  ctl_arena_ctx ctx3b = {
    .hid = 9002, .s1_id = 0, .s2_id = 0,
    .release_calls = 0, .release_saw_live_arenas = 0,
    .release_panics = true, .use_explicit_discard = true
  };
  dawn_clo *t3b = dawn_clo_new((void *)ctl_enter_thunk, 1, 0);
  t3b->caps[0].p = &ctx3b;
  dawn_adt *r3b = dawn_catch_panic(t3b, dawn_dup(dawn_unit_box));
  assert(r3b != NULL && r3b->tag == 1);
  dawn_drop(r3b);
  dawn_drop(t3b);
  assert(ctx3b.release_calls == 1);
  assert(ctx3b.release_saw_live_arenas == 2);
  assert(dawn_arena_test_destroyed_len == 2);
  assert(dawn_arena_test_destroyed_ids[0] == ctx3b.s2_id);
  assert(dawn_arena_test_destroyed_ids[1] == ctx3b.s1_id);
  assert_zero_live("ctl_explicit_discard_release_panic");

  /* Path 4: bare DAWN_K_CTL drop executes ZERO user release callbacks, yet
   * deterministically destroys s2 strictly before s1 with 0 leaks. */
  reset_destroy_log();
  ctl_arena_ctx ctx4 = {
    .hid = 9003, .s1_id = 0, .s2_id = 0,
    .release_calls = 0, .release_saw_live_arenas = 0,
    .release_panics = false, .use_explicit_discard = false
  };
  dawn_clo *body4 = dawn_clo_new((void *)ctl_body_clo, 1, 0);
  body4->caps[0].p = &ctx4;
  void *r4 = dawn_ctl_enter(ctx4.hid, body4, dawn_unit_box);
  assert(dawn_unbox_int(r4) == 404);
  dawn_drop(body4);
  assert(ctx4.release_calls == 0);
  assert(dawn_arena_test_destroyed_len == 2);
  assert(dawn_arena_test_destroyed_ids[0] == ctx4.s2_id);
  assert(dawn_arena_test_destroyed_ids[1] == ctx4.s1_id);
  assert_zero_live("ctl_bare_drop");
}

static int run_all(void) {
  test_10000_iterations();
  test_edge_cases_and_rejections();
  test_nested_normal_panic_fault_catch();
  test_ctl_discard_and_bare_drop();
  assert_zero_live("final");
  return 0;
}

int main(int argc, char **argv) {
  dawn_rt_init(argc, argv);
  return run_all();
}
