/* Runtime safety contract for dawn_rt_domain.c wire rollback and DomainHandle
 * join ownership.
 *
 * Pure Dawn tests cannot trigger internal wire allocation failures (OOM at
 * every nested allocation point) or pthread_create rollback deterministically,
 * and future static sendability checks will reject unsendable captures before
 * runtime. Keeping this C harness under -DDAWN_DOMAIN_TEST_HOOKS permanently
 * verifies both invariants under ASan/UBSan/LSan and TSan:
 *
 * 1. Wire failure rollback: partial ADT/array capture encoding must stage
 *    children and leave `out` zeroed on failure (unsendable closure, depth
 *    limit exceeded, or OOM at every allocation point) so outer rollback never
 *    double-frees or dereferences NULL children.
 * 2. DomainHandle ownership & lifecycle: only the spawning domain may join a
 *    RUNNING handle; self-join, sibling non-owner join, unpublished CREATING
 *    handles, stale/forged IDs, and double joins must be refused without
 *    revoking the slot or freeing a still-running worker's task. */

#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE 1

#include <assert.h>
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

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

extern int dawn_dom_test_fail_alloc_at;
extern int dawn_dom_test_alloc_count;
extern int dawn_dom_test_fail_pthread_create;

static void check_err_kind(dawn_adt *res, const char *want_kind, const char *label) {
  if (res == NULL || res->tag != 1) {
    fprintf(stderr, "FAIL [%s]: expected Err(tag=1), got tag=%d\n",
            label, res ? res->tag : -1);
    exit(1);
  }
  dawn_adt *fe = (dawn_adt *)res->fields[0].p;
  dawn_str *k = (dawn_str *)fe->fields[0].p;
  if ((size_t)k->len != strlen(want_kind) ||
      memcmp(k->p, want_kind, (size_t)k->len) != 0) {
    fprintf(stderr, "FAIL [%s]: expected kind '%s', got '%.*s'\n",
            label, want_kind, (int)k->len, k->p);
    exit(1);
  }
}

static int64_t unwrap_ok_int(dawn_adt *res, const char *label) {
  if (res == NULL || res->tag != 0) {
    fprintf(stderr, "FAIL [%s]: expected Ok(tag=0), got tag=%d\n",
            label, res ? res->tag : -1);
    exit(1);
  }
  int64_t v = dawn_unbox_int(dawn_dup(res->fields[0].p));
  dawn_drop(res);
  return v;
}

static void *noop_worker(dawn_clo *c, void *u) {
  (void)c;
  (void)u;
  return dawn_box_int(7);
}

/* ---- Wire Failure Rollback & OOM Injection ---- */

static void test_wire_two_field_adt(void) {
  dawn_str *s = dawn_str_copy("first-field-string", 18);
  dawn_clo *bad = dawn_clo_new((void *)noop_worker, 0, 0);
  dawn_adt *rec = dawn_adt_new(0, 2, 0x3u);
  rec->fields[0].p = s;
  rec->fields[1].p = bad;

  dawn_clo *entry = dawn_clo_new((void *)noop_worker, 1, 0x1u);
  entry->caps[0].p = rec;

  dawn_adt *res = dawn_io_domain_spawn(entry);
  check_err_kind(res, "domain.unsendable_capture", "wire_two_field_adt");
  dawn_drop(res);
  dawn_drop(entry);
}

static void test_wire_two_elem_array(void) {
  dawn_array *arr = dawn_array_new();
  arr = dawn_array_push_own(arr, dawn_str_copy("elem0", 5));
  arr = dawn_array_push_own(arr, dawn_clo_new((void *)noop_worker, 0, 0));

  dawn_clo *entry = dawn_clo_new((void *)noop_worker, 1, 0x1u);
  entry->caps[0].p = arr;

  dawn_adt *res = dawn_io_domain_spawn(entry);
  check_err_kind(res, "domain.unsendable_capture", "wire_two_elem_array");
  dawn_drop(res);
  dawn_drop(entry);
}

static void test_wire_nested_rejection(void) {
  dawn_adt *inner = dawn_adt_new(1, 2, 0x3u);
  inner->fields[0].p = dawn_str_copy("nested-ok", 9);
  inner->fields[1].p = dawn_clo_new((void *)noop_worker, 0, 0);

  unsigned char *raw = (unsigned char *)dawn_alloc(5);
  memcpy(raw, "abcd", 5);
  dawn_bytes *bs = dawn_bytes_of(raw, 4);

  dawn_array *arr = dawn_array_new();
  arr = dawn_array_push_own(arr, bs);
  arr = dawn_array_push_own(arr, inner);

  dawn_adt *outer = dawn_adt_new(0, 2, 0x3u);
  outer->fields[0].p = dawn_str_copy("outer-str", 9);
  outer->fields[1].p = arr;

  dawn_clo *entry = dawn_clo_new((void *)noop_worker, 2, 0x3u);
  entry->caps[0].p = dawn_str_copy("cap0-ok", 7);
  entry->caps[1].p = outer;

  dawn_adt *res = dawn_io_domain_spawn(entry);
  check_err_kind(res, "domain.unsendable_capture", "wire_nested_rejection");
  dawn_drop(res);
  dawn_drop(entry);
}

static void test_wire_depth_limit(void) {
  dawn_adt *deep = dawn_adt_new(0, 1, 0x1u);
  deep->fields[0].p = dawn_str_copy("leaf", 4);
  for (int i = 0; i < 270; i++) {
    dawn_adt *next = dawn_adt_new(0, 1, 0x1u);
    next->fields[0].p = deep;
    deep = next;
  }
  dawn_adt *pair = dawn_adt_new(0, 2, 0x3u);
  pair->fields[0].p = dawn_str_copy("sibling-allocated-first", 23);
  pair->fields[1].p = deep;

  dawn_clo *entry = dawn_clo_new((void *)noop_worker, 1, 0x1u);
  entry->caps[0].p = pair;

  dawn_adt *res = dawn_io_domain_spawn(entry);
  check_err_kind(res, "domain.capture_too_deep", "wire_depth_limit");
  dawn_drop(res);
  dawn_drop(entry);
}

static void test_wire_oom_every_alloc_point(void) {
  dawn_adt *inner = dawn_adt_new(2, 2, 0x3u);
  inner->fields[0].p = dawn_str_copy("deep-str", 8);
  inner->fields[1].p = dawn_box_int_heap(999999999999LL);

  unsigned char *raw = (unsigned char *)dawn_alloc(6);
  memcpy(raw, "12345", 6);
  dawn_bytes *bs = dawn_bytes_of(raw, 5);

  dawn_array *arr = dawn_array_new();
  arr = dawn_array_push_own(arr, bs);
  arr = dawn_array_push_own(arr, inner);

  dawn_adt *outer = dawn_adt_new(1, 2, 0x3u);
  outer->fields[0].p = dawn_str_copy("top-str", 7);
  outer->fields[1].p = arr;

  dawn_clo *entry = dawn_clo_new((void *)noop_worker, 2, 0x3u);
  entry->caps[0].p = dawn_str_copy("cap0", 4);
  entry->caps[1].p = outer;

  /* Probe exact wire allocation count and verify pthread_create rollback. */
  dawn_dom_test_fail_alloc_at = 0;
  dawn_dom_test_alloc_count = 0;
  dawn_dom_test_fail_pthread_create = EAGAIN;
  dawn_adt *probe = dawn_io_domain_spawn(entry);
  check_err_kind(probe, "domain.spawn_failed", "wire_probe_pthread_fail");
  dawn_drop(probe);
  int total_allocs = dawn_dom_test_alloc_count;
  dawn_dom_test_fail_pthread_create = 0;
  assert(total_allocs >= 6);

  for (int k = 1; k <= total_allocs; k++) {
    dawn_dom_test_alloc_count = 0;
    dawn_dom_test_fail_alloc_at = k;
    dawn_adt *r = dawn_io_domain_spawn(entry);
    check_err_kind(r, "domain.oom", "wire_oom_sweep");
    dawn_drop(r);
  }
  dawn_dom_test_fail_alloc_at = 0;
  dawn_dom_test_alloc_count = 0;

  /* Verify clean spawn + join works after rollback. */
  int64_t h = unwrap_ok_int(dawn_io_domain_spawn(entry), "post_oom_spawn");
  int64_t ret = unwrap_ok_int(dawn_io_domain_join(h), "post_oom_join");
  assert(ret == 7);
  dawn_drop(entry);
}

/* ---- DomainHandle Ownership, Self-Join, Sibling-Join & Stale Join ---- */

static void *self_join_worker(dawn_clo *c, void *u) {
  (void)u;
  int64_t ch_in = c->caps[0].i;
  int64_t ch_out = c->caps[1].i;
  int64_t should_panic = c->caps[2].i;

  dawn_adt *r = dawn_io_domain_chan_recv_int(ch_in, true);
  dawn_adt *opt = (dawn_adt *)r->fields[0].p;
  int64_t my_handle = dawn_unbox_int(dawn_dup(opt->fields[0].p));
  dawn_drop(r);

  dawn_adt *jr = dawn_io_domain_join(my_handle);
  check_err_kind(jr, "domain.self_join", "self_join_worker");
  dawn_drop(jr);

  dawn_drop(dawn_io_domain_chan_send_int(ch_out, 1, true));
  usleep(10000);
  if (should_panic) {
    dawn_panic(dawn_str_lit("intentional-child-panic", 23));
  }
  return dawn_box_int(12345);
}

static void *sibling_attacker_worker(dawn_clo *c, void *u) {
  (void)u;
  int64_t ch_in = c->caps[0].i;
  int64_t ch_out = c->caps[1].i;

  dawn_adt *r = dawn_io_domain_chan_recv_int(ch_in, true);
  dawn_adt *opt = (dawn_adt *)r->fields[0].p;
  int64_t victim_handle = dawn_unbox_int(dawn_dup(opt->fields[0].p));
  dawn_drop(r);

  dawn_adt *jr = dawn_io_domain_join(victim_handle);
  check_err_kind(jr, "domain.not_owner", "sibling_attacker_worker");
  dawn_drop(jr);

  dawn_drop(dawn_io_domain_chan_send_int(ch_out, 2, true));
  return dawn_box_int(6789);
}

static void test_join_ownership_and_self_join(void) {
  int64_t ch_in = unwrap_ok_int(dawn_io_domain_chan_new(4), "ch_in");
  int64_t ch_out = unwrap_ok_int(dawn_io_domain_chan_new(4), "ch_out");
  int64_t ch_sib_in = unwrap_ok_int(dawn_io_domain_chan_new(4), "ch_sib_in");
  int64_t ch_sib_out = unwrap_ok_int(dawn_io_domain_chan_new(4), "ch_sib_out");

  dawn_clo *e1 = dawn_clo_new((void *)self_join_worker, 3, 0x0u);
  e1->caps[0].i = ch_in;
  e1->caps[1].i = ch_out;
  e1->caps[2].i = 0;
  int64_t h1 = unwrap_ok_int(dawn_io_domain_spawn(e1), "spawn_h1");
  dawn_drop(e1);

  dawn_clo *e_sib = dawn_clo_new((void *)sibling_attacker_worker, 2, 0x0u);
  e_sib->caps[0].i = ch_sib_in;
  e_sib->caps[1].i = ch_sib_out;
  int64_t h_sib = unwrap_ok_int(dawn_io_domain_spawn(e_sib), "spawn_sib");
  dawn_drop(e_sib);

  dawn_drop(dawn_io_domain_chan_send_int(ch_in, h1, true));
  dawn_drop(dawn_io_domain_chan_send_int(ch_sib_in, h1, true));

  dawn_drop(dawn_io_domain_chan_recv_int(ch_out, true));
  dawn_drop(dawn_io_domain_chan_recv_int(ch_sib_out, true));

  assert(unwrap_ok_int(dawn_io_domain_join(h1), "parent_join_h1") == 12345);
  assert(unwrap_ok_int(dawn_io_domain_join(h_sib), "parent_join_sib") == 6789);

  dawn_adt *dj = dawn_io_domain_join(h1);
  check_err_kind(dj, "domain.closed", "double_join_h1");
  dawn_drop(dj);

  dawn_adt *fj = dawn_io_domain_join(0x7FFF00001234LL);
  check_err_kind(fj, "domain.invalid_handle", "forged_join");
  dawn_drop(fj);

  /* Self-join followed by worker panic verifies task->failed/fail_msg write. */
  dawn_clo *e2 = dawn_clo_new((void *)self_join_worker, 3, 0x0u);
  e2->caps[0].i = ch_in;
  e2->caps[1].i = ch_out;
  e2->caps[2].i = 1;
  int64_t h2 = unwrap_ok_int(dawn_io_domain_spawn(e2), "spawn_h2");
  dawn_drop(e2);
  dawn_drop(dawn_io_domain_chan_send_int(ch_in, h2, true));
  dawn_drop(dawn_io_domain_chan_recv_int(ch_out, true));

  dawn_adt *pj = dawn_io_domain_join(h2);
  check_err_kind(pj, "domain.panic", "parent_join_panicked_h2");
  dawn_drop(pj);

  dawn_drop(dawn_io_domain_chan_close(ch_in));
  dawn_drop(dawn_io_domain_chan_drop(ch_in));
  dawn_drop(dawn_io_domain_chan_close(ch_out));
  dawn_drop(dawn_io_domain_chan_drop(ch_out));
  dawn_drop(dawn_io_domain_chan_close(ch_sib_in));
  dawn_drop(dawn_io_domain_chan_drop(ch_sib_in));
  dawn_drop(dawn_io_domain_chan_close(ch_sib_out));
  dawn_drop(dawn_io_domain_chan_drop(ch_sib_out));
}

static void test_concurrent_self_join_stress(void) {
  const int N = 8;
  int64_t ch_in[8];
  int64_t ch_out[8];
  int64_t hs[8];
  for (int i = 0; i < N; i++) {
    ch_in[i] = unwrap_ok_int(dawn_io_domain_chan_new(4), "stress_ch_in");
    ch_out[i] = unwrap_ok_int(dawn_io_domain_chan_new(4), "stress_ch_out");
    dawn_clo *e = dawn_clo_new((void *)self_join_worker, 3, 0x0u);
    e->caps[0].i = ch_in[i];
    e->caps[1].i = ch_out[i];
    e->caps[2].i = 0;
    hs[i] = unwrap_ok_int(dawn_io_domain_spawn(e), "stress_spawn");
    dawn_drop(e);
  }
  for (int i = 0; i < N; i++) {
    dawn_drop(dawn_io_domain_chan_send_int(ch_in[i], hs[i], true));
  }
  for (int i = 0; i < N; i++) {
    dawn_drop(dawn_io_domain_chan_recv_int(ch_out[i], true));
  }
  for (int i = 0; i < N; i++) {
    assert(unwrap_ok_int(dawn_io_domain_join(hs[i]), "stress_join") == 12345);
    dawn_drop(dawn_io_domain_chan_close(ch_in[i]));
    dawn_drop(dawn_io_domain_chan_drop(ch_in[i]));
    dawn_drop(dawn_io_domain_chan_close(ch_out[i]));
    dawn_drop(dawn_io_domain_chan_drop(ch_out[i]));
  }
}

int main(void) {
  dawn_rt_init(0, NULL);
  test_wire_two_field_adt();
  test_wire_two_elem_array();
  test_wire_nested_rejection();
  test_wire_depth_limit();
  test_wire_oom_every_alloc_point();
  test_join_ownership_and_self_join();
  test_concurrent_self_join_stress();
  return 0;
}
