/* Runtime safety contract for std/shared compact snapshots & typed channels
 * (Wave 2 R4).
 *
 * Exercises `dawn_rt_domain.c`'s R4 primitives under BOTH ASan+UBSan+LSan
 * (`-fsanitize=address,undefined`, detect_leaks=1) AND 8-domain TSan
 * (`-fsanitize=thread`, `setarch -R`), covering every §6 adversarial case:
 *
 * 1. Two `BytesView`s sharing one 16 MiB backing with the same length (8 B)
 *    and different offsets: zero visited-table collision, compact box size
 *    << 16 MiB, materialized `lo = 0`, invalid views rejected.
 * 2. `Pair(x, x)` vs `Pair(copy(x), copy(x))` exact critical `max_bytes`
 *    parity (`L` succeeds, `L - 1` fails identically) plus 50-level exponential
 *    DAG rejected in O(50) time without blowup.
 * 3. Same-backing dual-length `dawn_array` (`len=3` vs `len=5`) with hidden
 *    tail `[len, high)` (`high=32, cap=64`) holding an unsendable closure.
 * 4. Deep chains (over `max_depth` rejected; 2,000-deep succeeds iteratively),
 *    self & 2-node cycles (`DAWN_SHARED_ERR_CYCLE`), unsendable kinds
 *    (`CLO`, `ARENA`, `SHARED`, `TCHAN`).
 * 5. Slot generation exhaustion permanently retires slots instead of wrapping.
 * 6. Typed channel wrong-type send/recv including distinct `opaque type`s
 *    sharing identical `Int` layout; head-preservation on `TypeMismatch`;
 *    `Chan[Chan[T]]` transfer while `freeze(Chan[T])` stays rejected.
 * 7. Producer domain exits & joins completely before consumer receives.
 * 8. 8 concurrent worker domains running `dawn_shared_get` + aggressive
 *    private `dawn_array_push_own` / `dawn_array_with` / `dawn_str_concat`
 *    mutations with 0 data races, 0 leaks, and all refcounts returning to 0. */

#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE 1

#include <assert.h>
#include <pthread.h>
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

extern void dawn_shared_test_set_slot_gen(uint32_t idx, uint32_t gen);
extern void dawn_shared_test_set_max_slots(uint32_t max_slots);
extern void dawn_shared_test_reset_slots(void);

static const dawn_type_desc DESC_ANY = {
  .module_id = "test/shared", .type_name = "AnyVal",
  .type_args_sig = "", .layout_sig = "Any", .version = 1, .is_opaque = false
};

static const dawn_type_desc DESC_PAIR_VIEW = {
  .module_id = "test/shared", .type_name = "Pair",
  .type_args_sig = "[BytesView,BytesView]", .layout_sig = "ADT(0:2)",
  .version = 1, .is_opaque = false
};

static const dawn_type_desc DESC_USER_ID = {
  .module_id = "app/auth", .type_name = "UserId",
  .type_args_sig = "", .layout_sig = "Int", .version = 1, .is_opaque = true
};

static const dawn_type_desc DESC_ORDER_ID = {
  .module_id = "app/auth", .type_name = "OrderId",
  .type_args_sig = "", .layout_sig = "Int", .version = 1, .is_opaque = true
};

static const dawn_type_desc DESC_PLAIN_INT = {
  .module_id = "std/prelude", .type_name = "Int",
  .type_args_sig = "", .layout_sig = "Int", .version = 1, .is_opaque = false
};

static const dawn_type_desc DESC_PAYLOAD = {
  .module_id = "test/shared", .type_name = "Payload",
  .type_args_sig = "", .layout_sig = "ADT(0:5)", .version = 1, .is_opaque = false
};

static const dawn_shape SHAPE_BYTES_VIEW = {
  .kind = DAWN_SHAPE_BYTES_VIEW, .nfields = 0, .fields = NULL, .elem = NULL
};

static const uint64_t WIDE_70_MASK[2] = { UINT64_C(1), UINT64_C(1) << 5 };

static void *noop_clo_fn(dawn_clo *c, void *x) {
  (void)c;
  return x;
}

static void assert_all_zero_live(const char *label) {
  uint64_t lb = 99, fb = 0, lc = 99, fc = 0, ls = 99, rs = 0;
  dawn_shared_stats(&lb, &fb, &lc, &fc, &ls, &rs);
  if (lb != 0 || lc != 0 || ls != 0) {
    fprintf(stderr, "FAIL [%s]: live_boxes=%llu live_chans=%llu live_slots=%llu\n",
            label, (unsigned long long)lb, (unsigned long long)lc, (unsigned long long)ls);
    exit(1);
  }
}

static dawn_bytes *make_bytes_filled(size_t len, unsigned char fill) {
  unsigned char *p = (unsigned char *)dawn_alloc(len + 1u);
  if (len > 0) memset(p, fill, len);
  p[len] = 0;
  return dawn_bytes_of(p, (int64_t)len);
}

static dawn_adt *make_bytes_view(dawn_bytes *backing, int64_t lo, int64_t hi) {
  dawn_adt *v = dawn_adt_new(0, 3, UINT64_C(1));
  v->fields[0].p = dawn_dup(backing);
  v->fields[1].i = lo;
  v->fields[2].i = hi;
  return v;
}

/* ---- 1. Two BytesViews on same 16 MiB backing, same length, diff offsets ---- */

static void test_bytes_view_same_backing_diff_offsets(void) {
  size_t backing_len = (size_t)16 << 20; /* 16 MiB */
  dawn_bytes *backing = make_bytes_filled(backing_len, 0xCC);
  unsigned char *mutp = (unsigned char *)backing->p;
  memcpy(mutp + 100, "ABCDEFGH", 8);
  memcpy(mutp + 200, "12345678", 8);

  dawn_adt *v1 = make_bytes_view(backing, 100, 108);
  dawn_adt *v2 = make_bytes_view(backing, 200, 208);
  dawn_adt *pair = dawn_adt_new(0, 2, UINT64_C(3));
  pair->fields[0].p = v1;
  pair->fields[1].p = v2;

  static const dawn_shape *const pair_fields[2] = { &SHAPE_BYTES_VIEW, &SHAPE_BYTES_VIEW };
  const dawn_shape pair_shape = {
    .kind = DAWN_SHAPE_ADT, .nfields = 2, .fields = pair_fields, .elem = NULL
  };

  /* Budget far smaller than 16 MiB proves only [lo, hi) slices are copied/billed. */
  dawn_shared_limits lim = dawn_shared_default_limits();
  lim.max_bytes = 4096;
  dawn_shared_handle *sh = NULL;
  assert(dawn_shared_freeze(pair, &pair_shape, &DESC_PAIR_VIEW, &lim, &sh) == DAWN_SHARED_OK);
  assert(sh != NULL);
  assert(dawn_shared_image_bytes(sh) < 1024u);
  assert(dawn_shared_logical_bytes(sh) < 256u);

  void *mat = NULL;
  assert(dawn_shared_get(sh, &DESC_PAIR_VIEW, &mat) == DAWN_SHARED_OK);
  dawn_adt *mp = (dawn_adt *)mat;
  dawn_adt *mv1 = (dawn_adt *)mp->fields[0].p;
  dawn_adt *mv2 = (dawn_adt *)mp->fields[1].p;
  dawn_bytes *mb1 = (dawn_bytes *)mv1->fields[0].p;
  dawn_bytes *mb2 = (dawn_bytes *)mv2->fields[0].p;

  assert(mv1->fields[1].i == 0 && mv1->fields[2].i == 8);
  assert(mv2->fields[1].i == 0 && mv2->fields[2].i == 8);
  assert(mb1->len == 8 && memcmp(mb1->p, "ABCDEFGH", 8) == 0);
  assert(mb2->len == 8 && memcmp(mb2->p, "12345678", 8) == 0);
  assert(mb1 != backing && mb2 != backing && mb1 != mb2);

  /* Invalid BytesView bounds must be rejected fail-closed. */
  dawn_adt *bad1 = make_bytes_view(backing, -1, 4);
  dawn_adt *bad2 = make_bytes_view(backing, 10, 5);
  dawn_adt *bad3 = make_bytes_view(backing, 0, (int64_t)backing_len + 1);
  dawn_shared_handle *tmp = NULL;
  assert(dawn_shared_freeze(bad1, &SHAPE_BYTES_VIEW, &DESC_ANY, &lim, &tmp) ==
         DAWN_SHARED_ERR_INVALID_VIEW);
  assert(dawn_shared_freeze(bad2, &SHAPE_BYTES_VIEW, &DESC_ANY, &lim, &tmp) ==
         DAWN_SHARED_ERR_INVALID_VIEW);
  assert(dawn_shared_freeze(bad3, &SHAPE_BYTES_VIEW, &DESC_ANY, &lim, &tmp) ==
         DAWN_SHARED_ERR_INVALID_VIEW);
  assert(tmp == NULL);

  dawn_drop(bad1);
  dawn_drop(bad2);
  dawn_drop(bad3);
  dawn_drop(mp);
  dawn_drop(sh);
  dawn_drop(pair);
  dawn_drop(backing);
  assert_all_zero_live("bytes_view");
}

/* ---- 2. Pair(x, x) vs Pair(copy(x), copy(x)) max_bytes parity + 50-level DAG ---- */

static dawn_adt *build_sample_subtree(void) {
  dawn_array *arr = dawn_array_new();
  arr = dawn_array_push_own(arr, dawn_str_copy("alpha-0123456789", 16));
  arr = dawn_array_push_own(arr, dawn_str_copy("beta-9876543210", 15));
  dawn_bytes *bs = make_bytes_filled(64, 0x42);
  dawn_adt *node = dawn_adt_new(3, 3, UINT64_C(7));
  node->fields[0].p = arr;
  node->fields[1].p = bs;
  node->fields[2].p = dawn_box_int_heap(1234567890123LL);
  return node;
}

static void test_pair_sharing_max_bytes_parity_and_dag(void) {
  dawn_adt *x = build_sample_subtree();
  dawn_adt *x_copy1 = build_sample_subtree();
  dawn_adt *x_copy2 = build_sample_subtree();

  dawn_adt *pair_shared = dawn_adt_new(0, 2, UINT64_C(3));
  pair_shared->fields[0].p = dawn_dup(x);
  pair_shared->fields[1].p = dawn_dup(x);

  dawn_adt *pair_unshared = dawn_adt_new(0, 2, UINT64_C(3));
  pair_unshared->fields[0].p = x_copy1;
  pair_unshared->fields[1].p = x_copy2;

  dawn_shared_limits lim = dawn_shared_default_limits();
  dawn_shared_handle *s1 = NULL, *s2 = NULL;
  assert(dawn_shared_freeze(pair_shared, NULL, &DESC_ANY, &lim, &s1) == DAWN_SHARED_OK);
  assert(dawn_shared_freeze(pair_unshared, NULL, &DESC_ANY, &lim, &s2) == DAWN_SHARED_OK);

  uint64_t l1 = dawn_shared_logical_bytes(s1);
  uint64_t l2 = dawn_shared_logical_bytes(s2);
  assert(l1 == l2 && l1 > 100u);
  /* Physical compact image deduplicates shared subtree while logical budget matches. */
  assert(dawn_shared_image_bytes(s1) < dawn_shared_image_bytes(s2));
  dawn_drop(s1);
  dawn_drop(s2);

  /* Critical threshold: max_bytes == L succeeds for BOTH; L - 1 fails for BOTH! */
  lim.max_bytes = l1;
  assert(dawn_shared_freeze(pair_shared, NULL, &DESC_ANY, &lim, &s1) == DAWN_SHARED_OK);
  assert(dawn_shared_freeze(pair_unshared, NULL, &DESC_ANY, &lim, &s2) == DAWN_SHARED_OK);
  dawn_drop(s1);
  dawn_drop(s2);

  lim.max_bytes = l1 - 1u;
  s1 = NULL;
  s2 = NULL;
  assert(dawn_shared_freeze(pair_shared, NULL, &DESC_ANY, &lim, &s1) ==
         DAWN_SHARED_ERR_LIMIT_EXCEEDED);
  assert(dawn_shared_freeze(pair_unshared, NULL, &DESC_ANY, &lim, &s2) ==
         DAWN_SHARED_ERR_LIMIT_EXCEEDED);
  assert(s1 == NULL && s2 == NULL);

  dawn_drop(pair_shared);
  dawn_drop(pair_unshared);
  dawn_drop(x);

  /* 50-level exponential DAG (2^50 logical nodes): must reject in O(50) steps! */
  void *dag = dawn_str_copy("leaf", 4);
  for (int i = 0; i < 50; i++) {
    dawn_adt *p = dawn_adt_new(0, 2, UINT64_C(3));
    p->fields[0].p = dawn_dup(dag);
    p->fields[1].p = dag;
    dag = p;
  }
  dawn_shared_limits dlim = dawn_shared_default_limits();
  dawn_shared_handle *s_dag = NULL;
  assert(dawn_shared_freeze(dag, NULL, &DESC_ANY, &dlim, &s_dag) ==
         DAWN_SHARED_ERR_LIMIT_EXCEEDED);
  assert(s_dag == NULL);
  dawn_drop(dag);
  assert_all_zero_live("pair_sharing_and_dag");
}

/* ---- 3. Same-backing dual-length dawn_array + hidden tail [len, high) ---- */

static dawn_array *make_hidden_tail_array_pair(dawn_array **out_arr5) {
  /* Build a real backing buffer with cap=64, high=32, where slots 0..4 hold
   * valid strings and slots 5..31 hold unsendable closures! */
  dawn_array *base = dawn_array_new();
  for (int i = 0; i < 64; i++) {
    char tmp[16];
    int n = snprintf(tmp, sizeof tmp, "el-%d", i);
    base = dawn_array_push_own(base, dawn_str_copy(tmp, n));
  }
  /* Shrink logical `len` down to 3 and poison hidden tail slot 5 with a closure. */
  dawn_array_buf *buf = base->buf;
  assert(buf->cap >= 64 && buf->high == 64);
  /* Replace slots 32..63 and lower `high` to 32 cleanly. */
  for (int32_t i = 32; i < 64; i++) {
    dawn_drop(buf->data[i]);
    buf->data[i] = NULL;
  }
  buf->high = 32;
  /* Put an unsendable closure in hidden slot 5 (past both arr3.len=3 and arr5.len=5). */
  dawn_drop(buf->data[5]);
  buf->data[5] = dawn_clo_new((void *)noop_clo_fn, 0, 0);

  base->len = 3; /* arr3 */

  /* Second wrapper sharing the EXACT same buf with logical len=5. */
  dawn_array *arr5 = (dawn_array *)dawn_alloc(sizeof(dawn_array));
  dawn_hdr_init_ext(&arr5->h, DAWN_K_ARRAY);
  arr5->buf = (dawn_array_buf *)dawn_dup(buf);
  arr5->len = 5;
  *out_arr5 = arr5;
  return base;
}

static void test_array_dual_length_and_hidden_tail(void) {
  dawn_array *arr5 = NULL;
  dawn_array *arr3 = make_hidden_tail_array_pair(&arr5);
  assert(arr3->buf == arr5->buf);
  assert(arr3->len == 3 && arr5->len == 5 && arr3->buf->high == 32);

  dawn_adt *pair = dawn_adt_new(0, 2, UINT64_C(3));
  pair->fields[0].p = arr3;
  pair->fields[1].p = arr5;

  dawn_shared_handle *sh = NULL;
  assert(dawn_shared_freeze(pair, NULL, &DESC_ANY, NULL, &sh) == DAWN_SHARED_OK);

  void *mat = NULL;
  assert(dawn_shared_get(sh, &DESC_ANY, &mat) == DAWN_SHARED_OK);
  dawn_adt *mp = (dawn_adt *)mat;
  dawn_array *m3 = (dawn_array *)mp->fields[0].p;
  dawn_array *m5 = (dawn_array *)mp->fields[1].p;

  assert(m3->len == 3 && m3->buf->high == 3);
  assert(m5->len == 5 && m5->buf->high == 5);
  assert(m3->buf != m5->buf && m3->buf != arr3->buf && m5->buf != arr3->buf);

  dawn_str *s2 = (dawn_str *)m3->buf->data[2];
  dawn_str *s4 = (dawn_str *)m5->buf->data[4];
  assert(s2->len == 4 && memcmp(s2->p, "el-2", 4) == 0);
  assert(s4->len == 4 && memcmp(s4->p, "el-4", 4) == 0);

  dawn_drop(mp);
  dawn_drop(sh);
  dawn_drop(pair);
  assert_all_zero_live("array_hidden_tail");
}

/* ---- 4. Deep chains, cycles & unsendable kinds ---- */

static void test_depth_cycle_and_unsendable_kinds(void) {
  /* 300-deep chain exceeds default max_depth=256. */
  void *chain = dawn_str_copy("bottom", 6);
  for (int i = 0; i < 300; i++) {
    dawn_adt *n = dawn_adt_new(0, 1, UINT64_C(1));
    n->fields[0].p = chain;
    chain = n;
  }
  dawn_shared_handle *sh = NULL;
  assert(dawn_shared_freeze(chain, NULL, &DESC_ANY, NULL, &sh) ==
         DAWN_SHARED_ERR_LIMIT_EXCEEDED);
  assert(sh == NULL);
  dawn_drop(chain);

  /* 2,000-deep chain succeeds iteratively when max_depth=4096. */
  chain = dawn_str_copy("deep-ok", 7);
  for (int i = 0; i < 2000; i++) {
    dawn_adt *n = dawn_adt_new(0, 1, UINT64_C(1));
    n->fields[0].p = chain;
    chain = n;
  }
  dawn_shared_limits dlim = dawn_shared_default_limits();
  dlim.max_depth = 4096;
  assert(dawn_shared_freeze(chain, NULL, &DESC_ANY, &dlim, &sh) == DAWN_SHARED_OK);
  void *mat = NULL;
  assert(dawn_shared_get(sh, &DESC_ANY, &mat) == DAWN_SHARED_OK);
  void *cur = mat;
  for (int i = 0; i < 2000; i++) {
    cur = ((dawn_adt *)cur)->fields[0].p;
  }
  dawn_str *leaf = (dawn_str *)cur;
  assert(leaf->len == 7 && memcmp(leaf->p, "deep-ok", 7) == 0);
  dawn_drop(mat);
  dawn_drop(sh);
  dawn_drop(chain);

  /* Self-cycle (a -> a) and 2-node cycle (a -> b -> a). */
  dawn_adt *cyc = dawn_adt_new(0, 1, UINT64_C(1));
  cyc->fields[0].p = cyc;
  assert(dawn_shared_freeze(cyc, NULL, &DESC_ANY, NULL, &sh) == DAWN_SHARED_ERR_CYCLE);
  cyc->fields[0].p = NULL;
  dawn_drop(cyc);

  dawn_adt *ca = dawn_adt_new(0, 1, UINT64_C(1));
  dawn_adt *cb = dawn_adt_new(0, 1, UINT64_C(1));
  ca->fields[0].p = cb;
  cb->fields[0].p = ca;
  assert(dawn_shared_freeze(ca, NULL, &DESC_ANY, NULL, &sh) == DAWN_SHARED_ERR_CYCLE);
  cb->fields[0].p = NULL;
  dawn_drop(ca);

  /* Unsendable kinds: CLO, ARENA, SHARED, TCHAN. */
  dawn_clo *clo = dawn_clo_new((void *)noop_clo_fn, 0, 0);
  assert(dawn_shared_freeze(clo, NULL, &DESC_ANY, NULL, &sh) == DAWN_SHARED_ERR_UNSENDABLE);
  dawn_drop(clo);

  dawn_arena *ar = dawn_arena_new(0);
  assert(dawn_shared_freeze(ar, NULL, &DESC_ANY, NULL, &sh) == DAWN_SHARED_ERR_UNSENDABLE);
  dawn_drop(ar);

  dawn_shared_handle *inner_sh = NULL;
  assert(dawn_shared_freeze(dawn_box_int(9), NULL, &DESC_PLAIN_INT, NULL, &inner_sh) ==
         DAWN_SHARED_OK);
  assert(dawn_shared_freeze(inner_sh, NULL, &DESC_ANY, NULL, &sh) ==
         DAWN_SHARED_ERR_UNSENDABLE);
  dawn_drop(inner_sh);

  dawn_tchan_handle *tc = NULL;
  assert(dawn_tchan_new(&DESC_USER_ID, 4, &tc) == DAWN_SHARED_OK);
  assert(dawn_shared_freeze(tc, NULL, &DESC_ANY, NULL, &sh) == DAWN_SHARED_ERR_UNSENDABLE);
  /* Even nested inside Option[Chan[UserId]] (an ADT holding a channel)! */
  dawn_adt *opt_chan = dawn_adt_new(0, 1, UINT64_C(1));
  opt_chan->fields[0].p = tc;
  assert(dawn_shared_freeze(opt_chan, NULL, &DESC_ANY, NULL, &sh) ==
         DAWN_SHARED_ERR_UNSENDABLE);
  dawn_drop(opt_chan);
  assert_all_zero_live("depth_cycle_unsendable");
}

/* ---- 5. Slot generation exhaustion permanently retires slots ---- */

static void test_slot_generation_exhaustion_retirement(void) {
  dawn_shared_test_reset_slots();
  dawn_shared_test_set_max_slots(2u);

  dawn_shared_handle *sh = NULL;
  assert(dawn_shared_freeze(dawn_box_int(77), NULL, &DESC_USER_ID, NULL, &sh) == DAWN_SHARED_OK);

  int64_t h0 = 0;
  assert(dawn_shared_slot_register(sh, &h0) == DAWN_SHARED_OK);
  assert((uint32_t)((uint64_t)h0 >> 32) == 0u);

  /* Wrong-type acquire must be refused cleanly. */
  dawn_shared_handle *bad_acq = NULL;
  assert(dawn_shared_slot_acquire(h0, &DESC_ORDER_ID, &bad_acq) == DAWN_SHARED_ERR_TYPE_MISMATCH);
  assert(bad_acq == NULL);

  /* Force slot 0 gen to UINT32_MAX, then release -> permanently retired! */
  dawn_shared_test_set_slot_gen(0u, UINT32_MAX);
  int64_t h0_max = (int64_t)(((uint64_t)0u << 32) | (uint64_t)UINT32_MAX);
  assert(dawn_shared_slot_release(h0_max) == DAWN_SHARED_OK);
  /* Stale handle must fail closed. */
  assert(dawn_shared_slot_acquire(h0_max, &DESC_USER_ID, &bad_acq) == DAWN_SHARED_ERR_CLOSED);

  uint64_t lb, fb, lc, fc, ls, rs;
  dawn_shared_stats(&lb, &fb, &lc, &fc, &ls, &rs);
  assert(ls == 0u && rs == 1u);

  /* Next register MUST allocate slot 1, never wrap slot 0. */
  int64_t h1 = 0;
  assert(dawn_shared_slot_register(sh, &h1) == DAWN_SHARED_OK);
  assert((uint32_t)((uint64_t)h1 >> 32) == 1u);

  dawn_shared_test_set_slot_gen(1u, UINT32_MAX);
  int64_t h1_max = (int64_t)(((uint64_t)1u << 32) | (uint64_t)UINT32_MAX);
  assert(dawn_shared_slot_release(h1_max) == DAWN_SHARED_OK);
  dawn_shared_stats(&lb, &fb, &lc, &fc, &ls, &rs);
  assert(ls == 0u && rs == 2u);

  /* Both slots permanently retired -> SLOT_EXHAUSTED! */
  int64_t h2 = 0;
  assert(dawn_shared_slot_register(sh, &h2) == DAWN_SHARED_ERR_SLOT_EXHAUSTED);

  dawn_drop(sh);
  dawn_shared_test_reset_slots();
  assert_all_zero_live("slot_retirement");
}

/* ---- 6. Typed channel opaque mismatch & head preservation ---- */

static void test_typed_channel_opaque_mismatch_and_head_preservation(void) {
  assert(!dawn_type_desc_eq(&DESC_USER_ID, &DESC_ORDER_ID));
  assert(!dawn_type_desc_eq(&DESC_USER_ID, &DESC_PLAIN_INT));
  assert(dawn_type_desc_eq(&DESC_USER_ID, &DESC_USER_ID));

  dawn_tchan_handle *ch = NULL;
  assert(dawn_tchan_new(&DESC_USER_ID, 4, &ch) == DAWN_SHARED_OK);

  dawn_shared_handle *u_val = NULL, *o_val = NULL;
  assert(dawn_shared_freeze(dawn_box_int(4242), NULL, &DESC_USER_ID, NULL, &u_val) ==
         DAWN_SHARED_OK);
  assert(dawn_shared_freeze(dawn_box_int(9999), NULL, &DESC_ORDER_ID, NULL, &o_val) ==
         DAWN_SHARED_OK);

  /* Wrong-type send rejected without mutating queue or leaking refs. */
  assert(dawn_tchan_send_shared(ch, o_val, false) == DAWN_SHARED_ERR_TYPE_MISMATCH);
  /* Correct-type send succeeds. */
  assert(dawn_tchan_send_shared(ch, u_val, false) == DAWN_SHARED_OK);
  assert(dawn_shared_box_refc(u_val) == 2u);

  /* Wrong-type recv (opaque OrderId and non-opaque Int) returns TypeMismatch
   * AND preserves queue head intact with 0 stolen refs! */
  dawn_shared_handle *rx = NULL;
  assert(dawn_tchan_recv_shared(ch, &DESC_ORDER_ID, false, &rx) == DAWN_SHARED_ERR_TYPE_MISMATCH);
  assert(rx == NULL && dawn_shared_box_refc(u_val) == 2u);
  assert(dawn_tchan_recv_shared(ch, &DESC_PLAIN_INT, false, &rx) == DAWN_SHARED_ERR_TYPE_MISMATCH);
  assert(rx == NULL && dawn_shared_box_refc(u_val) == 2u);

  /* Correct-type recv pops the preserved head cleanly. */
  assert(dawn_tchan_recv_shared(ch, &DESC_USER_ID, false, &rx) == DAWN_SHARED_OK);
  assert(rx != NULL);
  void *v = NULL;
  assert(dawn_shared_get(rx, &DESC_ORDER_ID, &v) == DAWN_SHARED_ERR_TYPE_MISMATCH);
  assert(dawn_shared_get(rx, &DESC_USER_ID, &v) == DAWN_SHARED_OK);
  assert(dawn_unbox_int(v) == 4242);

  /* Chan[Chan[UserId]] send/recv works (Sendable), while freeze(Chan) is refused. */
  dawn_tchan_handle *outer_ch = NULL;
  assert(dawn_tchan_new(&DESC_USER_ID, 2, &outer_ch) == DAWN_SHARED_OK);
  assert(dawn_tchan_send_chan(outer_ch, ch, false) == DAWN_SHARED_OK);
  dawn_tchan_handle *rx_ch = NULL;
  assert(dawn_tchan_recv_chan(outer_ch, &DESC_ORDER_ID, false, &rx_ch) ==
         DAWN_SHARED_ERR_TYPE_MISMATCH);
  assert(dawn_tchan_recv_chan(outer_ch, &DESC_USER_ID, false, &rx_ch) == DAWN_SHARED_OK);
  assert(rx_ch != NULL);

  dawn_drop(rx_ch);
  dawn_drop(outer_ch);
  dawn_drop(rx);
  dawn_drop(u_val);
  dawn_drop(o_val);
  dawn_drop(ch);
  assert_all_zero_live("typed_channel_mismatch");
}

/* ---- 7. Producer domain exits before consumer receives ---- */

typedef struct {
  dawn_tchan_handle *ch_for_producer; /* owned ref created on producer thread */
  dawn_tchan *raw_ch;                 /* transferred via clone on main */
} prod_exit_arg;

static void *producer_exit_early_worker(void *arg) {
  dawn_tchan_handle *main_clone = (dawn_tchan_handle *)arg;
  /* Re-bind onto a fresh worker domain. */
  dawn_domain *d = dawn_domain_init();
  dawn_tchan_handle *local_ch = dawn_tchan_clone(main_clone);

  dawn_str *msg = dawn_str_copy("from-exited-producer", 20);
  dawn_adt *node = dawn_adt_new(1, 2, UINT64_C(1));
  node->fields[0].p = msg;
  node->fields[1].i = 20261228;

  dawn_shared_handle *sh = NULL;
  assert(dawn_shared_freeze(node, NULL, &DESC_ANY, NULL, &sh) == DAWN_SHARED_OK);
  assert(dawn_tchan_send_shared(local_ch, sh, true) == DAWN_SHARED_OK);

  /* Producer drops ALL of its local handles and exits completely. */
  dawn_drop(sh);
  dawn_drop(node);
  dawn_drop(local_ch);
  dawn_domain_destroy(d);
  return NULL;
}

static void test_producer_exits_before_consumer_receives(void) {
  dawn_tchan_handle *ch = NULL;
  assert(dawn_tchan_new(&DESC_ANY, 4, &ch) == DAWN_SHARED_OK);

  pthread_t th;
  assert(pthread_create(&th, NULL, producer_exit_early_worker, ch) == 0);
  assert(pthread_join(th, NULL) == 0);

  /* Producer domain is 100% gone; queue slot alone keeps the box alive! */
  uint64_t lb, fb, lc, fc, ls, rs;
  dawn_shared_stats(&lb, &fb, &lc, &fc, &ls, &rs);
  assert(lb == 1u);

  dawn_shared_handle *rx = NULL;
  assert(dawn_tchan_recv_shared(ch, &DESC_ANY, false, &rx) == DAWN_SHARED_OK);
  assert(dawn_shared_box_refc(rx) == 1u);

  void *mat = NULL;
  assert(dawn_shared_get(rx, &DESC_ANY, &mat) == DAWN_SHARED_OK);
  dawn_adt *node = (dawn_adt *)mat;
  dawn_str *s = (dawn_str *)node->fields[0].p;
  assert(s->len == 20 && memcmp(s->p, "from-exited-producer", 20) == 0);
  assert(node->fields[1].i == 20261228);

  dawn_drop(node);
  dawn_drop(rx);
  dawn_drop(ch);
  assert_all_zero_live("producer_exits_early");
}

/* ---- 8. 8-domain concurrent shared.get + aggressive private mutations ---- */

typedef struct {
  int worker_id;
  int64_t slot_handle;
  dawn_tchan_handle *ch;
} worker8_arg;

static void *worker8_main(void *arg) {
  worker8_arg *wa = (worker8_arg *)arg;
  dawn_domain *d = dawn_domain_init();

  /* Acquire box from both the typed channel and the checked slot registry. */
  dawn_tchan_handle *local_ch = dawn_tchan_clone(wa->ch);
  dawn_shared_handle *from_chan = NULL;
  assert(dawn_tchan_recv_shared(local_ch, &DESC_PAYLOAD, true, &from_chan) == DAWN_SHARED_OK);

  for (int iter = 0; iter < 200; iter++) {
    dawn_shared_handle *from_slot = NULL;
    assert(dawn_shared_slot_acquire(wa->slot_handle, &DESC_PAYLOAD, &from_slot) ==
           DAWN_SHARED_OK);

    void *mat = NULL;
    const dawn_shared_handle *src = (iter & 1) ? from_slot : from_chan;
    assert(dawn_shared_get(src, &DESC_PAYLOAD, &mat) == DAWN_SHARED_OK);
    dawn_adt *pay = (dawn_adt *)mat;

    /* 1. Mutate materialized array aggressively (push_own + in-place with). */
    dawn_array *arr = (dawn_array *)dawn_dup(pay->fields[0].p);
    assert(arr->len == 3 && arr->buf->high == 3);
    for (int k = 0; k < 32; k++) {
      arr = dawn_array_push_own(arr, dawn_box_int(wa->worker_id * 1000 + k));
    }
    assert(arr->len == 35);
    arr = dawn_array_with(arr, 0, dawn_str_copy("mutated-private", 15));
    dawn_str *m0 = (dawn_str *)arr->buf->data[0];
    assert(m0->len == 15 && memcmp(m0->p, "mutated-private", 15) == 0);
    dawn_drop(arr);

    /* 2. Check BytesView reset to lo=0, hi=8. */
    dawn_adt *bv = (dawn_adt *)pay->fields[1].p;
    dawn_bytes *bvb = (dawn_bytes *)bv->fields[0].p;
    assert(bv->fields[1].i == 0 && bv->fields[2].i == 8);
    assert(bvb->len == 8 && memcmp(bvb->p, "VIEWDATA", 8) == 0);

    /* 3. Concatenate empty string & non-empty string (never borrows box!). */
    dawn_str *empty_s = (dawn_str *)pay->fields[2].p;
    dawn_str *seed_s = (dawn_str *)pay->fields[3].p;
    assert(empty_s->len == 0);
    dawn_str *c1 = dawn_str_concat(empty_s, seed_s);
    dawn_str *c2 = dawn_str_concat(seed_s, empty_s);
    assert(c1->len == 11 && memcmp(c1->p, "shared-seed", 11) == 0);
    assert(c2->len == 11 && memcmp(c2->p, "shared-seed", 11) == 0);
    dawn_drop(c1);
    dawn_drop(c2);

    /* 4. Check 70-field wide ADT. */
    dawn_adt *wide = (dawn_adt *)pay->fields[4].p;
    assert(wide->nfields == 70);
    dawn_str *w0 = (dawn_str *)wide->fields[0].p;
    dawn_str *w69 = (dawn_str *)wide->fields[69].p;
    assert(w0->len == 5 && memcmp(w0->p, "wide0", 5) == 0);
    assert(w69->len == 6 && memcmp(w69->p, "wide69", 6) == 0);
    assert(wide->fields[33].i == 3333);

    dawn_drop(pay);
    dawn_drop(from_slot);
  }

  dawn_drop(from_chan);
  dawn_drop(local_ch);
  dawn_domain_destroy(d);
  return NULL;
}

static void test_8_domains_concurrent_get_and_private_mutations(void) {
  dawn_array *unused_arr5 = NULL;
  dawn_array *arr3 = make_hidden_tail_array_pair(&unused_arr5);
  dawn_drop(unused_arr5);

  dawn_bytes *bv_back = make_bytes_filled(4096, 0xEE);
  memcpy((unsigned char *)bv_back->p + 10, "VIEWDATA", 8);
  dawn_adt *bv = make_bytes_view(bv_back, 10, 18);
  dawn_drop(bv_back);

  dawn_adt *wide = dawn_adt_new_wide(7, 70, WIDE_70_MASK);
  for (int i = 0; i < 70; i++) wide->fields[i].i = i * 101;
  wide->fields[0].p = dawn_str_copy("wide0", 5);
  wide->fields[69].p = dawn_str_copy("wide69", 6);

  dawn_adt *payload = dawn_adt_new(0, 5, UINT64_C(0x1F));
  payload->fields[0].p = arr3;
  payload->fields[1].p = bv;
  payload->fields[2].p = dawn_str_copy("", 0);
  payload->fields[3].p = dawn_str_copy("shared-seed", 11);
  payload->fields[4].p = wide;

  static const dawn_shape *const pay_fields[5] = {
    NULL, &SHAPE_BYTES_VIEW, NULL, NULL, NULL
  };
  const dawn_shape pay_shape = {
    .kind = DAWN_SHAPE_ADT, .nfields = 5, .fields = pay_fields, .elem = NULL
  };

  dawn_shared_handle *sh = NULL;
  assert(dawn_shared_freeze(payload, &pay_shape, &DESC_PAYLOAD, NULL, &sh) == DAWN_SHARED_OK);
  dawn_drop(payload);

  int64_t slot_h = 0;
  assert(dawn_shared_slot_register(sh, &slot_h) == DAWN_SHARED_OK);

  dawn_tchan_handle *ch = NULL;
  assert(dawn_tchan_new(&DESC_PAYLOAD, 8, &ch) == DAWN_SHARED_OK);
  for (int i = 0; i < 8; i++) {
    assert(dawn_tchan_send_shared(ch, sh, true) == DAWN_SHARED_OK);
  }
  /* Drop producer's local handle before workers finish so refc hits 0 cleanly. */
  dawn_drop(sh);

  pthread_t ths[8];
  worker8_arg args[8];
  for (int i = 0; i < 8; i++) {
    args[i].worker_id = i;
    args[i].slot_handle = slot_h;
    args[i].ch = ch;
    assert(pthread_create(&ths[i], NULL, worker8_main, &args[i]) == 0);
  }
  for (int i = 0; i < 8; i++) {
    assert(pthread_join(ths[i], NULL) == 0);
  }

  assert(dawn_shared_slot_release(slot_h) == DAWN_SHARED_OK);
  dawn_drop(ch);
  assert_all_zero_live("8_domains_concurrent");
}

/* ---- 9. domain_spawn cap_shapes compacts 16 MiB BytesView to 8 bytes ---- */

static void *spawn_bytes_view_worker(dawn_clo *self, void *unit_arg) {
  (void)unit_arg;
  dawn_adt *v = (dawn_adt *)self->caps[0].p;
  assert(v != NULL && v->h.kind == DAWN_K_ADT && v->nfields == 3);
  dawn_bytes *bs = (dawn_bytes *)v->fields[0].p;
  assert(bs != NULL && bs->h.kind == DAWN_K_BYTES);
  /* Materialized window MUST be compacted to 8 bytes at offset [0, 8), never 16 MiB! */
  assert(bs->len == 8);
  assert(v->fields[1].i == 0 && v->fields[2].i == 8);
  for (int i = 0; i < 8; i++) {
    assert(bs->p[i] == 0x5Au);
  }
  return dawn_box_int(808);
}

static void test_domain_spawn_bytes_view_compaction(void) {
  const size_t BIG = (size_t)16 << 20;
  unsigned char *raw = (unsigned char *)dawn_alloc(BIG + 1u);
  memset(raw, 0x11u, BIG);
  memset(raw + ((size_t)8 << 20), 0x5Au, 8u);
  raw[BIG] = 0;
  dawn_bytes *backing = dawn_bytes_of(raw, (int64_t)BIG);
  dawn_adt *v8 = make_bytes_view(backing, (int64_t)((size_t)8 << 20),
                                 (int64_t)(((size_t)8 << 20) + 8u));

  static const dawn_shape *const cap_sh[1] = { &SHAPE_BYTES_VIEW };
  dawn_clo *clo = dawn_clo_new((void *)spawn_bytes_view_worker, 1, UINT64_C(1));
  clo->caps[0].p = dawn_dup(v8);
  clo->cap_shapes = cap_sh;

  dawn_adt *spawn_res = dawn_io_domain_spawn(clo);
  assert(spawn_res != NULL && spawn_res->tag == 0); /* Ok(handle) */
  uint64_t wire_bytes = dawn_dom_last_spawn_wire_bytes();
  assert(wire_bytes > 0 && wire_bytes < 4096u);

  int64_t handle = dawn_unbox_int(spawn_res->fields[0].p);
  dawn_adt *join_res = dawn_io_domain_join(handle);
  assert(join_res != NULL && join_res->tag == 0 &&
         dawn_unbox_int(join_res->fields[0].p) == 808);

  dawn_drop(join_res);
  dawn_drop(spawn_res);
  dawn_drop(clo);
  dawn_drop(v8);
  dawn_drop(backing);
  assert_all_zero_live("domain_spawn_bytes_view_compaction");
}

static void test_domain_spawn_generic_cap_dict_compaction(void) {
  const size_t BIG = (size_t)16 << 20;
  unsigned char *raw = (unsigned char *)dawn_alloc(BIG + 1u);
  memset(raw, 0x22u, BIG);
  memset(raw + ((size_t)8 << 20), 0x5Au, 8u);
  raw[BIG] = 0;
  dawn_bytes *backing = dawn_bytes_of(raw, (int64_t)BIG);
  dawn_adt *v8 = make_bytes_view(backing, (int64_t)((size_t)8 << 20),
                                 (int64_t)(((size_t)8 << 20) + 8u));

  static const dawn_type_desc td_bv = {
      "std/view", "BytesView", "", "opaque(O:std/view::BytesView)=bytes_view", 1, true
  };
  static void *const dict_slots[2] = { (void *)&td_bv, (void *)&SHAPE_BYTES_VIEW };
  static const dawn_dict dict_bv = { 2, dict_slots, 0, NULL };

  /* Simulate generic `domain_spawn[T: Sendable](x: T)`: static `cap_shapes` is NULL,
   * while `dawn_clo_set_cap_dict` attaches `Sendable[BytesView]` to slot 0. */
  dawn_clo *clo0 = dawn_clo_new((void *)spawn_bytes_view_worker, 1, UINT64_C(1));
  clo0->caps[0].p = dawn_dup(v8);
  assert(clo0->cap_shapes == NULL);
  dawn_clo *clo = dawn_clo_set_cap_dict(clo0, 0, &dict_bv);
  dawn_drop(clo0);

  dawn_adt *spawn_res = dawn_io_domain_spawn(clo);
  assert(spawn_res != NULL && spawn_res->tag == 0); /* Ok(handle) */
  uint64_t wire_bytes = dawn_dom_last_spawn_wire_bytes();
  assert(wire_bytes > 0 && wire_bytes < 4096u);

  int64_t handle = dawn_unbox_int(spawn_res->fields[0].p);
  dawn_adt *join_res = dawn_io_domain_join(handle);
  assert(join_res != NULL && join_res->tag == 0 &&
         dawn_unbox_int(join_res->fields[0].p) == 808);

  dawn_drop(join_res);
  dawn_drop(spawn_res);
  dawn_drop(clo);
  dawn_drop(v8);
  dawn_drop(backing);
  assert_all_zero_live("domain_spawn_generic_cap_dict_compaction");
}

static void *spawn_mixed_tuple_worker(dawn_clo *self, void *unit_arg) {
  (void)unit_arg;
  dawn_adt *pair = (dawn_adt *)self->caps[0].p;
  assert(pair != NULL && pair->h.kind == DAWN_K_ADT && pair->nfields == 2);
  dawn_adt *v0 = (dawn_adt *)pair->fields[0].p;
  dawn_adt *v1 = (dawn_adt *)pair->fields[1].p;
  assert(v0 != NULL && v0->h.kind == DAWN_K_ADT && v0->nfields == 3);
  assert(v1 != NULL && v1->h.kind == DAWN_K_ADT && v1->nfields == 3);
  dawn_bytes *bs0 = (dawn_bytes *)v0->fields[0].p;
  dawn_bytes *bs1 = (dawn_bytes *)v1->fields[0].p;
  assert(bs0 != NULL && bs0->h.kind == DAWN_K_BYTES);
  assert(bs1 != NULL && bs1->h.kind == DAWN_K_BYTES);
  /* BOTH tuple elements MUST be compacted to 8 bytes at [0, 8), never 16 MiB! */
  assert(bs0->len == 8 && v0->fields[1].i == 0 && v0->fields[2].i == 8);
  assert(bs1->len == 8 && v1->fields[1].i == 0 && v1->fields[2].i == 8);
  for (int i = 0; i < 8; i++) {
    assert(bs0->p[i] == 0x5Au);
    assert(bs1->p[i] == 0x59u);
  }
  return dawn_box_int(909);
}

static void test_domain_spawn_mixed_tuple_cap_dict_compaction(void) {
  const size_t BIG = (size_t)16 << 20;
  unsigned char *raw0 = (unsigned char *)dawn_alloc(BIG + 1u);
  unsigned char *raw1 = (unsigned char *)dawn_alloc(BIG + 1u);
  memset(raw0, 0x11u, BIG);
  memset(raw0 + ((size_t)8 << 20), 0x5Au, 8u);
  raw0[BIG] = 0;
  memset(raw1, 0x22u, BIG);
  memset(raw1 + ((size_t)4 << 20), 0x59u, 8u);
  raw1[BIG] = 0;
  dawn_bytes *b0 = dawn_bytes_of(raw0, (int64_t)BIG);
  dawn_bytes *b1 = dawn_bytes_of(raw1, (int64_t)BIG);
  dawn_adt *v0 = make_bytes_view(b0, (int64_t)((size_t)8 << 20),
                                 (int64_t)(((size_t)8 << 20) + 8u));
  dawn_adt *v1 = make_bytes_view(b1, (int64_t)((size_t)4 << 20),
                                 (int64_t)(((size_t)4 << 20) + 8u));
  dawn_adt *pair = dawn_adt_new(0, 2, UINT64_C(3));
  pair->fields[0].p = dawn_dup(v0);
  pair->fields[1].p = dawn_dup(v1);

  /* Partial static cap_shapes only knows field 0 (`(BytesView, T)` with NULL
   * for field 1); full dynamic cap_dicts knows `(BytesView, DAWN_SHAPE_ARG(0))`
   * instantiated with `BytesView` and MUST take precedence over `cap_shapes`. */
  static const dawn_shape *const partial_fields[2] = { &SHAPE_BYTES_VIEW, NULL };
  static const dawn_shape partial_pair_sh = { DAWN_SHAPE_ADT, 2, partial_fields, NULL };
  static const dawn_shape *const partial_cap_sh[1] = { &partial_pair_sh };

  static const dawn_shape arg0_sh = { DAWN_SHAPE_ARG, 0, NULL, NULL };
  static const dawn_shape *const tmpl_fields[2] = { &SHAPE_BYTES_VIEW, &arg0_sh };
  static const dawn_shape tmpl_pair_sh = { DAWN_SHAPE_ADT, 2, tmpl_fields, NULL };
  static const dawn_type_desc td_bv = {
      "std/view", "BytesView", "", "opaque(O:std/view::BytesView)=bytes_view", 1, true
  };
  static const dawn_type_desc td_pair = {
      "prelude", "Tuple2", "O:std/view::BytesView,$N0",
      "tup(opaque(O:std/view::BytesView)=bytes_view,$L0)", 1, false
  };
  static void *const bv_slots[2] = { (void *)&td_bv, (void *)&SHAPE_BYTES_VIEW };
  static dawn_dict dict_bv = { 2, bv_slots, 0, NULL };
  static void *const pair_slots[2] = { (void *)&td_pair, (void *)&tmpl_pair_sh };
  static dawn_dict *const pair_args[1] = { &dict_bv };
  static const dawn_dict dict_pair = { 2, pair_slots, 1, pair_args };

  dawn_clo *clo0 = dawn_clo_new((void *)spawn_mixed_tuple_worker, 1, UINT64_C(1));
  clo0->caps[0].p = dawn_dup(pair);
  clo0->cap_shapes = partial_cap_sh;
  dawn_clo *clo = dawn_clo_set_cap_dict(clo0, 0, &dict_pair);
  dawn_drop(clo0);

  dawn_adt *spawn_res = dawn_io_domain_spawn(clo);
  assert(spawn_res != NULL && spawn_res->tag == 0);
  uint64_t wire_bytes = dawn_dom_last_spawn_wire_bytes();
  assert(wire_bytes > 0 && wire_bytes < 4096u);
  int64_t handle = dawn_unbox_int(spawn_res->fields[0].p);
  dawn_adt *join_res = dawn_io_domain_join(handle);
  assert(join_res != NULL && join_res->tag == 0 &&
         dawn_unbox_int(join_res->fields[0].p) == 909);

  /* Fail-closed: an invalid cap_dict must reject rather than silently falling
   * back to partial/uncompacted packing. */
  static const dawn_dict bad_dict = { 0, NULL, 0, NULL };
  dawn_clo *bad0 = dawn_clo_new((void *)spawn_mixed_tuple_worker, 1, UINT64_C(1));
  bad0->caps[0].p = dawn_dup(pair);
  bad0->cap_shapes = partial_cap_sh;
  dawn_clo *bad = dawn_clo_set_cap_dict(bad0, 0, &bad_dict);
  dawn_drop(bad0);
  dawn_adt *bad_res = dawn_io_domain_spawn(bad);
  assert(bad_res != NULL && bad_res->tag == 1); /* Err(ForeignError) */

  dawn_drop(bad_res);
  dawn_drop(bad);
  dawn_drop(join_res);
  dawn_drop(spawn_res);
  dawn_drop(clo);
  dawn_drop(pair);
  dawn_drop(v0);
  dawn_drop(v1);
  dawn_drop(b0);
  dawn_drop(b1);
  assert_all_zero_live("domain_spawn_mixed_tuple_cap_dict_compaction");
}

int main(int argc, char **argv) {
  dawn_rt_init(argc, argv);
  test_bytes_view_same_backing_diff_offsets();
  test_pair_sharing_max_bytes_parity_and_dag();
  test_array_dual_length_and_hidden_tail();
  test_depth_cycle_and_unsendable_kinds();
  test_slot_generation_exhaustion_retirement();
  test_typed_channel_opaque_mismatch_and_head_preservation();
  test_producer_exits_before_consumer_receives();
  test_8_domains_concurrent_get_and_private_mutations();
  test_domain_spawn_bytes_view_compaction();
  test_domain_spawn_generic_cap_dict_compaction();
  test_domain_spawn_mixed_tuple_cap_dict_compaction();
  assert_all_zero_live("final");
  return 0;
}
