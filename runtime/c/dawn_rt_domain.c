/* Share-nothing multi-core domains, off-heap SharedBytes, and MPMC channels
 * runtime translation unit (rt_domain).
 *
 * Split from dawn_rt.c so single-threaded programs and WASI targets do not
 * compile pthread/channel/wire machinery unless needed. Linux eventfd channel
 * watching delegates to dawn_rt_net_alloc_eventfd_hook so rt_domain has zero
 * direct link dependency on rt_net_linux. */

#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE 1

#include "dawn_rt_internal.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#ifndef __wasi__
#include <pthread.h>
#include <signal.h>
#include <time.h>
#endif
#if defined(__linux__) && !defined(__wasi__)
#include <sys/eventfd.h>
#endif

/* ---- share-nothing multi-core domains, SharedBytes, and MPMC channels ---
 *
 * Implements the 21 `io_domain_*` RtIo primitives backing `std/domain`.
 * Normal Perceus RC (`dawn_hdr.rc`) remains strictly non-atomic and private
 * to each domain's Slab. Only explicit off-heap `SharedBytes` buffers and
 * `Channel` records carry `_Atomic int32_t` reference counts across threads. */

int64_t dawn_io_domain_current_id(void) {
  return (int64_t)dawn_dom->domain_id;
}

#ifndef __wasi__

#define DAWN_DOM_TBL_INIT 64u
#define DAWN_DOM_TBL_MAX 65536u
#define DAWN_DOM_WIRE_MAX_DEPTH 256

static dawn_adt *dawn_dom_errno_err(const char *kind, const char *op, int err) {
  char msg[256];
  snprintf(msg, sizeof msg, "%s: %s", op, strerror(err));
  return dawn_io_foreign_err(kind, msg);
}

static dawn_adt *dawn_dom_handle_err(const char *op, const char *noun, int code) {
  char msg[160];
  if (code == 2) {
    snprintf(msg, sizeof msg, "%s: %s handle is already dropped or closed", op, noun);
    return dawn_io_foreign_err("domain.closed", msg);
  }
  snprintf(msg, sizeof msg, "%s: invalid or forged %s handle", op, noun);
  return dawn_io_foreign_err("domain.invalid_handle", msg);
}

/* ---- off-heap atomic refc SharedBytes ---- */

typedef struct {
  int32_t refc; /* accessed exclusively via __atomic_* */
  int64_t len;
  unsigned char data[];
} dawn_sb_buf;

typedef struct {
  dawn_sb_buf *buf;
  uint32_t gen;
  bool active;
} dawn_sb_slot;

static pthread_mutex_t dawn_sb_mu = PTHREAD_MUTEX_INITIALIZER;
static dawn_sb_slot *dawn_sb_table = NULL;
static int32_t *dawn_sb_free_stack = NULL;
static uint32_t dawn_sb_cap = 0;
static uint32_t dawn_sb_high = 0;
static uint32_t dawn_sb_free_top = 0;
static uint32_t dawn_sb_next_gen = 1;

/* ---- MPMC Channel with Linux eventfd integration ---- */

enum {
  DAWN_CHAN_ITEM_INT = 1,
  DAWN_CHAN_ITEM_BYTES = 2,
  DAWN_CHAN_ITEM_SHARED = 3
};

typedef struct {
  uint8_t tag;
  int64_t ival;
  unsigned char *bytes;
  int64_t bytes_len;
  dawn_sb_buf *sb;
} dawn_chan_item;

typedef struct {
  int32_t refc; /* accessed exclusively via __atomic_* */
  pthread_mutex_t mu;
  pthread_cond_t not_empty;
  pthread_cond_t not_full;
  dawn_chan_item *ring;
  int64_t cap;     /* 0 = unbounded, >0 = bounded */
  int64_t buf_cap; /* allocated ring slots */
  int64_t head;
  int64_t count;
  bool closed;
#ifdef __linux__
  int read_efd;
  int write_efd;
  bool read_sig;
  bool write_sig;
#elif defined(__APPLE__)
  int read_pipe[2];
  int write_pipe[2];
  bool watch_pipes_init;
  bool read_sig;
  bool write_sig;
#endif
} dawn_chan;

typedef struct {
  dawn_chan *ch;
  uint32_t gen;
  bool active;
} dawn_chan_slot;

static pthread_mutex_t dawn_chan_mu = PTHREAD_MUTEX_INITIALIZER;
static dawn_chan_slot *dawn_chan_table = NULL;
static int32_t *dawn_chan_free_stack = NULL;
static uint32_t dawn_chan_cap = 0;
static uint32_t dawn_chan_high = 0;
static uint32_t dawn_chan_free_top = 0;
static uint32_t dawn_chan_next_gen = 1;

/* ---- Domain worker task & wire capture tree ---- */

enum {
  DAWN_WIRE_RAW_SLOT = 0,
  DAWN_WIRE_STR = 1,
  DAWN_WIRE_BYTES = 2,
  DAWN_WIRE_BOX = 3,
  DAWN_WIRE_ADT = 4,
  DAWN_WIRE_ARRAY = 5
};

typedef struct dawn_dom_wire dawn_dom_wire;

struct dawn_dom_wire {
  uint8_t kind;
  dawn_slot raw;
  int64_t len;
  unsigned char *data;
  int32_t tag;
  int32_t nfields;
  bool wide;
  dawn_mask ptrmask;
  dawn_dom_wire *children;
};

enum {
  DAWN_DOM_STATE_CREATING = 0,
  DAWN_DOM_STATE_RUNNING = 1,
  DAWN_DOM_STATE_JOINING = 2
};

#ifdef DAWN_DOMAIN_TEST_HOOKS
int dawn_dom_test_fail_alloc_at = 0;
int dawn_dom_test_alloc_count = 0;
int dawn_dom_test_fail_pthread_create = 0;

static void *dawn_dom_wire_malloc(size_t n) {
  int k = ++dawn_dom_test_alloc_count;
  if (dawn_dom_test_fail_alloc_at > 0 && k == dawn_dom_test_fail_alloc_at) {
    return NULL;
  }
  return dawn_sys_malloc(n);
}

static void *dawn_dom_wire_calloc(size_t nmemb, size_t size) {
  int k = ++dawn_dom_test_alloc_count;
  if (dawn_dom_test_fail_alloc_at > 0 && k == dawn_dom_test_fail_alloc_at) {
    return NULL;
  }
  return dawn_sys_calloc(nmemb, size);
}
#else
#define dawn_dom_wire_malloc(n) dawn_sys_malloc(n)
#define dawn_dom_wire_calloc(nmemb, size) dawn_sys_calloc((nmemb), (size))
#endif

typedef struct {
  pthread_t thr;
  pthread_t owner_thr;
  uint32_t owner_domain_id;
  uint32_t state; /* DAWN_DOM_STATE_*, protected by dawn_dom_tbl_mu */
  void *entry_fn;
  int32_t ncap;
  bool wide_mask;
  dawn_mask capmask;
  dawn_dom_wire *caps;
  int64_t ret_val;
  bool failed;
  char *fail_kind;
  char *fail_msg;
  int32_t refc; /* accessed exclusively via __atomic_* */
} dawn_dom_task;

typedef struct {
  dawn_dom_task *task;
  uint32_t gen;
  bool active;
} dawn_dom_slot;

static pthread_mutex_t dawn_dom_tbl_mu = PTHREAD_MUTEX_INITIALIZER;
static dawn_dom_slot *dawn_dom_table = NULL;
static int32_t *dawn_dom_free_stack = NULL;
static uint32_t dawn_dom_cap = 0;
static uint32_t dawn_dom_high = 0;
static uint32_t dawn_dom_free_top = 0;
static uint32_t dawn_dom_next_gen = 1;

static pthread_once_t dawn_dom_atexit_once = PTHREAD_ONCE_INIT;

/* Free the global handle table arrays on process exit without freeing any
 * leaked active payloads, so LeakSanitizer catches un-dropped handles while
 * clean programs exit with zero still-reachable table allocations. */
static void dawn_dom_tables_atexit(void) {
  pthread_mutex_lock(&dawn_sb_mu);
  dawn_sys_free(dawn_sb_table);
  dawn_sys_free(dawn_sb_free_stack);
  dawn_sb_table = NULL;
  dawn_sb_free_stack = NULL;
  dawn_sb_cap = 0;
  dawn_sb_high = 0;
  dawn_sb_free_top = 0;
  pthread_mutex_unlock(&dawn_sb_mu);

  pthread_mutex_lock(&dawn_chan_mu);
  dawn_sys_free(dawn_chan_table);
  dawn_sys_free(dawn_chan_free_stack);
  dawn_chan_table = NULL;
  dawn_chan_free_stack = NULL;
  dawn_chan_cap = 0;
  dawn_chan_high = 0;
  dawn_chan_free_top = 0;
  pthread_mutex_unlock(&dawn_chan_mu);

  pthread_mutex_lock(&dawn_dom_tbl_mu);
  dawn_sys_free(dawn_dom_table);
  dawn_sys_free(dawn_dom_free_stack);
  dawn_dom_table = NULL;
  dawn_dom_free_stack = NULL;
  dawn_dom_cap = 0;
  dawn_dom_high = 0;
  dawn_dom_free_top = 0;
  pthread_mutex_unlock(&dawn_dom_tbl_mu);
}

static void dawn_dom_register_atexit(void) {
  atexit(dawn_dom_tables_atexit);
}

/* ---- SharedBytes helpers & primitives ---- */

static void dawn_sb_release(dawn_sb_buf *b) {
  if (b == NULL) return;
  if (__atomic_fetch_sub(&b->refc, 1, __ATOMIC_ACQ_REL) == 1) {
    dawn_sys_free(b);
  }
}

static bool dawn_sb_grow_locked(void) {
  uint32_t next_cap = (dawn_sb_cap == 0) ? DAWN_DOM_TBL_INIT : dawn_sb_cap * 2u;
  if (next_cap > DAWN_DOM_TBL_MAX) return false;
  dawn_sb_slot *nt = (dawn_sb_slot *)dawn_sys_realloc(
      dawn_sb_table, (size_t)next_cap * sizeof(dawn_sb_slot));
  if (nt == NULL) return false;
  dawn_sb_table = nt;
  int32_t *nf = (int32_t *)dawn_sys_realloc(
      dawn_sb_free_stack, (size_t)next_cap * sizeof(int32_t));
  if (nf == NULL) return false;
  dawn_sb_free_stack = nf;
  for (uint32_t i = dawn_sb_cap; i < next_cap; i++) {
    dawn_sb_table[i].buf = NULL;
    dawn_sb_table[i].gen = 0;
    dawn_sb_table[i].active = false;
  }
  dawn_sb_cap = next_cap;
  pthread_once(&dawn_dom_atexit_once, dawn_dom_register_atexit);
  return true;
}

static int64_t dawn_sb_install_locked(dawn_sb_buf *b) {
  uint32_t idx;
  if (dawn_sb_free_top > 0) {
    idx = (uint32_t)dawn_sb_free_stack[--dawn_sb_free_top];
  } else {
    if (dawn_sb_high >= dawn_sb_cap && !dawn_sb_grow_locked()) return -1;
    idx = dawn_sb_high++;
  }
  uint32_t gen = dawn_sb_next_gen++;
  if (gen == 0) gen = dawn_sb_next_gen++;
  dawn_sb_table[idx].buf = b;
  dawn_sb_table[idx].gen = gen;
  dawn_sb_table[idx].active = true;
  return (int64_t)(((uint64_t)idx << 32) | (uint64_t)gen);
}

static int dawn_sb_lookup_locked(int64_t handle, dawn_sb_slot **out_slot) {
  if (handle <= 0) return 1;
  uint64_t u = (uint64_t)handle;
  uint32_t idx = (uint32_t)(u >> 32);
  uint32_t gen = (uint32_t)(u & 0xFFFFFFFFu);
  if (gen == 0 || gen >= dawn_sb_next_gen || idx >= dawn_sb_high) return 1;
  dawn_sb_slot *s = &dawn_sb_table[idx];
  if (!s->active) return (s->gen == gen) ? 2 : 1;
  if (s->gen != gen) return (gen < s->gen) ? 2 : 1;
  *out_slot = s;
  return 0;
}

static int dawn_sb_acquire(int64_t handle, dawn_sb_buf **out_buf) {
  pthread_mutex_lock(&dawn_sb_mu);
  dawn_sb_slot *s = NULL;
  int rc = dawn_sb_lookup_locked(handle, &s);
  if (rc == 0) {
    dawn_sb_buf *b = s->buf;
    __atomic_fetch_add(&b->refc, 1, __ATOMIC_RELAXED);
    *out_buf = b;
  }
  pthread_mutex_unlock(&dawn_sb_mu);
  return rc;
}

dawn_adt *dawn_io_domain_share_bytes(const dawn_bytes *data) {
  int64_t n = data->len;
  dawn_sb_buf *b = (dawn_sb_buf *)dawn_sys_malloc(sizeof(dawn_sb_buf) + (size_t)n + 1u);
  if (b == NULL) {
    return dawn_io_foreign_err("domain.oom", "domain.share_bytes: out of memory");
  }
  __atomic_store_n(&b->refc, 1, __ATOMIC_RELAXED);
  b->len = n;
  if (n > 0) memcpy(b->data, data->p, (size_t)n);
  b->data[n] = 0;

  pthread_mutex_lock(&dawn_sb_mu);
  int64_t h = dawn_sb_install_locked(b);
  pthread_mutex_unlock(&dawn_sb_mu);
  if (h < 0) {
    dawn_sys_free(b);
    return dawn_io_foreign_err("domain.table_full",
                               "domain.share_bytes: SharedBytes handle table full");
  }
  return dawn_ok(dawn_box_int(h));
}

dawn_adt *dawn_io_domain_shared_clone(int64_t handle) {
  pthread_mutex_lock(&dawn_sb_mu);
  dawn_sb_slot *s = NULL;
  int rc = dawn_sb_lookup_locked(handle, &s);
  if (rc != 0) {
    pthread_mutex_unlock(&dawn_sb_mu);
    return dawn_dom_handle_err("domain.shared_clone", "SharedBytes", rc);
  }
  dawn_sb_buf *b = s->buf;
  __atomic_fetch_add(&b->refc, 1, __ATOMIC_RELAXED);
  int64_t nh = dawn_sb_install_locked(b);
  pthread_mutex_unlock(&dawn_sb_mu);
  if (nh < 0) {
    dawn_sb_release(b);
    return dawn_io_foreign_err("domain.table_full",
                               "domain.shared_clone: SharedBytes handle table full");
  }
  return dawn_ok(dawn_box_int(nh));
}

dawn_adt *dawn_io_domain_shared_len(int64_t handle) {
  dawn_sb_buf *b = NULL;
  int rc = dawn_sb_acquire(handle, &b);
  if (rc != 0) return dawn_dom_handle_err("domain.shared_len", "SharedBytes", rc);
  int64_t n = b->len;
  dawn_sb_release(b);
  return dawn_ok(dawn_box_int(n));
}

dawn_adt *dawn_io_domain_shared_to_bytes(int64_t handle) {
  dawn_sb_buf *b = NULL;
  int rc = dawn_sb_acquire(handle, &b);
  if (rc != 0) return dawn_dom_handle_err("domain.shared_to_bytes", "SharedBytes", rc);
  int64_t n = b->len;
  unsigned char *p = (unsigned char *)dawn_alloc((size_t)n + 1u);
  if (n > 0) memcpy(p, b->data, (size_t)n);
  p[n] = 0;
  dawn_sb_release(b);
  return dawn_ok(dawn_bytes_of(p, n));
}

dawn_adt *dawn_io_domain_shared_slice(int64_t handle, int64_t from, int64_t to) {
  dawn_sb_buf *b = NULL;
  int rc = dawn_sb_acquire(handle, &b);
  if (rc != 0) return dawn_dom_handle_err("domain.shared_slice", "SharedBytes", rc);
  if (from < 0 || to < from || to > b->len) {
    dawn_sb_release(b);
    return dawn_io_foreign_err("domain.invalid_range",
                               "domain.shared_slice: slice bounds out of range");
  }
  int64_t n = to - from;
  unsigned char *p = (unsigned char *)dawn_alloc((size_t)n + 1u);
  if (n > 0) memcpy(p, b->data + from, (size_t)n);
  p[n] = 0;
  dawn_sb_release(b);
  return dawn_ok(dawn_bytes_of(p, n));
}

dawn_adt *dawn_io_domain_shared_drop(int64_t handle) {
  pthread_mutex_lock(&dawn_sb_mu);
  dawn_sb_slot *s = NULL;
  int rc = dawn_sb_lookup_locked(handle, &s);
  if (rc != 0) {
    pthread_mutex_unlock(&dawn_sb_mu);
    return dawn_dom_handle_err("domain.shared_drop", "SharedBytes", rc);
  }
  dawn_sb_buf *b = s->buf;
  uint32_t idx = (uint32_t)((uint64_t)handle >> 32);
  s->active = false;
  s->buf = NULL;
  dawn_sb_free_stack[dawn_sb_free_top++] = (int32_t)idx;
  pthread_mutex_unlock(&dawn_sb_mu);
  dawn_sb_release(b);
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

/* ---- Channel helpers & primitives ---- */

static void dawn_chan_sync_efds_locked(dawn_chan *c) {
#ifdef __linux__
  bool want_read = (c->count > 0 || c->closed);
  bool want_write = (c->closed || c->cap == 0 || c->count < c->cap);
  if (want_read != c->read_sig) {
    if (want_read) {
      uint64_t one = 1;
      ssize_t r;
      do { r = write(c->read_efd, &one, sizeof one); } while (r < 0 && errno == EINTR);
      (void)r;
    } else {
      uint64_t val = 0;
      ssize_t r;
      do { r = read(c->read_efd, &val, sizeof val); } while (r < 0 && errno == EINTR);
      (void)r;
    }
    c->read_sig = want_read;
  }
  if (want_write != c->write_sig) {
    if (want_write) {
      uint64_t one = 1;
      ssize_t r;
      do { r = write(c->write_efd, &one, sizeof one); } while (r < 0 && errno == EINTR);
      (void)r;
    } else {
      uint64_t val = 0;
      ssize_t r;
      do { r = read(c->write_efd, &val, sizeof val); } while (r < 0 && errno == EINTR);
      (void)r;
    }
    c->write_sig = want_write;
  }
#elif defined(__APPLE__)
  if (!c->watch_pipes_init) return;
  bool want_read = (c->count > 0 || c->closed);
  bool want_write = (c->closed || c->cap == 0 || c->count < c->cap);
  if (want_read != c->read_sig) {
    if (want_read) {
      unsigned char b = 1;
      ssize_t r;
      do { r = write(c->read_pipe[1], &b, 1); } while (r < 0 && errno == EINTR);
      (void)r;
    } else {
      unsigned char drain[32];
      for (;;) {
        ssize_t r = read(c->read_pipe[0], drain, sizeof drain);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) break;
      }
    }
    c->read_sig = want_read;
  }
  if (want_write != c->write_sig) {
    if (want_write) {
      unsigned char b = 1;
      ssize_t r;
      do { r = write(c->write_pipe[1], &b, 1); } while (r < 0 && errno == EINTR);
      (void)r;
    } else {
      unsigned char drain[32];
      for (;;) {
        ssize_t r = read(c->write_pipe[0], drain, sizeof drain);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) break;
      }
    }
    c->write_sig = want_write;
  }
#else
  (void)c;
#endif
}

static void dawn_chan_release(dawn_chan *c) {
  if (c == NULL) return;
  if (__atomic_fetch_sub(&c->refc, 1, __ATOMIC_ACQ_REL) == 1) {
    for (int64_t i = 0; i < c->count; i++) {
      int64_t pos = (c->head + i) % c->buf_cap;
      dawn_chan_item *it = &c->ring[pos];
      if (it->tag == DAWN_CHAN_ITEM_BYTES) {
        dawn_sys_free(it->bytes);
      } else if (it->tag == DAWN_CHAN_ITEM_SHARED) {
        dawn_sb_release(it->sb);
      }
    }
    dawn_sys_free(c->ring);
#ifdef __linux__
    if (c->read_efd >= 0) close(c->read_efd);
    if (c->write_efd >= 0) close(c->write_efd);
#elif defined(__APPLE__)
    if (c->watch_pipes_init) {
      if (c->read_pipe[0] >= 0) close(c->read_pipe[0]);
      if (c->read_pipe[1] >= 0) close(c->read_pipe[1]);
      if (c->write_pipe[0] >= 0) close(c->write_pipe[0]);
      if (c->write_pipe[1] >= 0) close(c->write_pipe[1]);
    }
#endif
    pthread_cond_destroy(&c->not_full);
    pthread_cond_destroy(&c->not_empty);
    pthread_mutex_destroy(&c->mu);
    dawn_sys_free(c);
  }
}

static bool dawn_chan_grow_tbl_locked(void) {
  uint32_t next_cap = (dawn_chan_cap == 0) ? DAWN_DOM_TBL_INIT : dawn_chan_cap * 2u;
  if (next_cap > DAWN_DOM_TBL_MAX) return false;
  dawn_chan_slot *nt = (dawn_chan_slot *)dawn_sys_realloc(
      dawn_chan_table, (size_t)next_cap * sizeof(dawn_chan_slot));
  if (nt == NULL) return false;
  dawn_chan_table = nt;
  int32_t *nf = (int32_t *)dawn_sys_realloc(
      dawn_chan_free_stack, (size_t)next_cap * sizeof(int32_t));
  if (nf == NULL) return false;
  dawn_chan_free_stack = nf;
  for (uint32_t i = dawn_chan_cap; i < next_cap; i++) {
    dawn_chan_table[i].ch = NULL;
    dawn_chan_table[i].gen = 0;
    dawn_chan_table[i].active = false;
  }
  dawn_chan_cap = next_cap;
  pthread_once(&dawn_dom_atexit_once, dawn_dom_register_atexit);
  return true;
}

static int64_t dawn_chan_install_locked(dawn_chan *c) {
  uint32_t idx;
  if (dawn_chan_free_top > 0) {
    idx = (uint32_t)dawn_chan_free_stack[--dawn_chan_free_top];
  } else {
    if (dawn_chan_high >= dawn_chan_cap && !dawn_chan_grow_tbl_locked()) return -1;
    idx = dawn_chan_high++;
  }
  uint32_t gen = dawn_chan_next_gen++;
  if (gen == 0) gen = dawn_chan_next_gen++;
  dawn_chan_table[idx].ch = c;
  dawn_chan_table[idx].gen = gen;
  dawn_chan_table[idx].active = true;
  return (int64_t)(((uint64_t)idx << 32) | (uint64_t)gen);
}

static int dawn_chan_lookup_locked(int64_t handle, dawn_chan_slot **out_slot) {
  if (handle <= 0) return 1;
  uint64_t u = (uint64_t)handle;
  uint32_t idx = (uint32_t)(u >> 32);
  uint32_t gen = (uint32_t)(u & 0xFFFFFFFFu);
  if (gen == 0 || gen >= dawn_chan_next_gen || idx >= dawn_chan_high) return 1;
  dawn_chan_slot *s = &dawn_chan_table[idx];
  if (!s->active) return (s->gen == gen) ? 2 : 1;
  if (s->gen != gen) return (gen < s->gen) ? 2 : 1;
  *out_slot = s;
  return 0;
}

static int dawn_chan_acquire(int64_t handle, dawn_chan **out_ch) {
  pthread_mutex_lock(&dawn_chan_mu);
  dawn_chan_slot *s = NULL;
  int rc = dawn_chan_lookup_locked(handle, &s);
  if (rc == 0) {
    dawn_chan *c = s->ch;
    __atomic_fetch_add(&c->refc, 1, __ATOMIC_RELAXED);
    *out_ch = c;
  }
  pthread_mutex_unlock(&dawn_chan_mu);
  return rc;
}

static bool dawn_chan_push_locked(dawn_chan *c, dawn_chan_item item) {
  if (c->count == c->buf_cap) {
    int64_t next_cap = (c->buf_cap == 0) ? 16 : c->buf_cap * 2;
    if (c->cap > 0 && next_cap > c->cap) next_cap = c->cap;
    dawn_chan_item *nr = (dawn_chan_item *)dawn_sys_malloc(
        (size_t)next_cap * sizeof(dawn_chan_item));
    if (nr == NULL) return false;
    for (int64_t i = 0; i < c->count; i++) {
      nr[i] = c->ring[(c->head + i) % c->buf_cap];
    }
    dawn_sys_free(c->ring);
    c->ring = nr;
    c->head = 0;
    c->buf_cap = next_cap;
  }
  int64_t tail = (c->head + c->count) % c->buf_cap;
  c->ring[tail] = item;
  c->count++;
  return true;
}

dawn_adt *dawn_io_domain_chan_new(int64_t cap) {
  if (cap < 0) {
    return dawn_io_foreign_err("domain.invalid_arg",
                               "domain.chan_new: capacity must be >= 0");
  }
  dawn_chan *c = (dawn_chan *)dawn_sys_calloc(1, sizeof(dawn_chan));
  if (c == NULL) {
    return dawn_io_foreign_err("domain.oom", "domain.chan_new: out of memory");
  }
  __atomic_store_n(&c->refc, 1, __ATOMIC_RELAXED);
  if (pthread_mutex_init(&c->mu, NULL) != 0) {
    dawn_sys_free(c);
    return dawn_io_foreign_err("domain.chan_failed", "domain.chan_new: mutex init failed");
  }
  if (pthread_cond_init(&c->not_empty, NULL) != 0) {
    pthread_mutex_destroy(&c->mu);
    dawn_sys_free(c);
    return dawn_io_foreign_err("domain.chan_failed", "domain.chan_new: cond init failed");
  }
  if (pthread_cond_init(&c->not_full, NULL) != 0) {
    pthread_cond_destroy(&c->not_empty);
    pthread_mutex_destroy(&c->mu);
    dawn_sys_free(c);
    return dawn_io_foreign_err("domain.chan_failed", "domain.chan_new: cond init failed");
  }
  c->cap = cap;
  int64_t init_cap = (cap > 0 && cap < 16) ? cap : 16;
  c->ring = (dawn_chan_item *)dawn_sys_malloc((size_t)init_cap * sizeof(dawn_chan_item));
  if (c->ring == NULL) {
    pthread_cond_destroy(&c->not_full);
    pthread_cond_destroy(&c->not_empty);
    pthread_mutex_destroy(&c->mu);
    dawn_sys_free(c);
    return dawn_io_foreign_err("domain.oom", "domain.chan_new: out of memory");
  }
  c->buf_cap = init_cap;
#ifdef __linux__
  c->read_efd = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
  c->write_efd = eventfd(1, EFD_NONBLOCK | EFD_CLOEXEC);
  c->read_sig = false;
  c->write_sig = true;
  if (c->read_efd < 0 || c->write_efd < 0) {
    int err = errno;
    if (c->read_efd >= 0) close(c->read_efd);
    if (c->write_efd >= 0) close(c->write_efd);
    dawn_sys_free(c->ring);
    pthread_cond_destroy(&c->not_full);
    pthread_cond_destroy(&c->not_empty);
    pthread_mutex_destroy(&c->mu);
    dawn_sys_free(c);
    return dawn_dom_errno_err("domain.chan_failed", "domain.chan_new", err);
  }
#elif defined(__APPLE__)
  c->read_pipe[0] = -1;
  c->read_pipe[1] = -1;
  c->write_pipe[0] = -1;
  c->write_pipe[1] = -1;
  c->watch_pipes_init = false;
  c->read_sig = false;
  c->write_sig = false;
#endif

  pthread_mutex_lock(&dawn_chan_mu);
  int64_t h = dawn_chan_install_locked(c);
  pthread_mutex_unlock(&dawn_chan_mu);
  if (h < 0) {
    dawn_chan_release(c);
    return dawn_io_foreign_err("domain.table_full",
                               "domain.chan_new: Channel handle table full");
  }
  return dawn_ok(dawn_box_int(h));
}

dawn_adt *dawn_io_domain_chan_clone(int64_t handle) {
  pthread_mutex_lock(&dawn_chan_mu);
  dawn_chan_slot *s = NULL;
  int rc = dawn_chan_lookup_locked(handle, &s);
  if (rc != 0) {
    pthread_mutex_unlock(&dawn_chan_mu);
    return dawn_dom_handle_err("domain.chan_clone", "Channel", rc);
  }
  dawn_chan *c = s->ch;
  __atomic_fetch_add(&c->refc, 1, __ATOMIC_RELAXED);
  int64_t nh = dawn_chan_install_locked(c);
  pthread_mutex_unlock(&dawn_chan_mu);
  if (nh < 0) {
    dawn_chan_release(c);
    return dawn_io_foreign_err("domain.table_full",
                               "domain.chan_clone: Channel handle table full");
  }
  return dawn_ok(dawn_box_int(nh));
}

dawn_adt *dawn_io_domain_chan_close(int64_t handle) {
  dawn_chan *c = NULL;
  int rc = dawn_chan_acquire(handle, &c);
  if (rc != 0) return dawn_dom_handle_err("domain.chan_close", "Channel", rc);
  pthread_mutex_lock(&c->mu);
  if (!c->closed) {
    c->closed = true;
    dawn_chan_sync_efds_locked(c);
    pthread_cond_broadcast(&c->not_empty);
    pthread_cond_broadcast(&c->not_full);
  }
  pthread_mutex_unlock(&c->mu);
  dawn_chan_release(c);
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

dawn_adt *dawn_io_domain_chan_drop(int64_t handle) {
  pthread_mutex_lock(&dawn_chan_mu);
  dawn_chan_slot *s = NULL;
  int rc = dawn_chan_lookup_locked(handle, &s);
  if (rc != 0) {
    pthread_mutex_unlock(&dawn_chan_mu);
    return dawn_dom_handle_err("domain.chan_drop", "Channel", rc);
  }
  dawn_chan *c = s->ch;
  uint32_t idx = (uint32_t)((uint64_t)handle >> 32);
  s->active = false;
  s->ch = NULL;
  dawn_chan_free_stack[dawn_chan_free_top++] = (int32_t)idx;
  pthread_mutex_unlock(&dawn_chan_mu);
  dawn_chan_release(c);
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

static void dawn_chan_item_free(dawn_chan_item *it) {
  if (it->tag == DAWN_CHAN_ITEM_BYTES) {
    dawn_sys_free(it->bytes);
    it->bytes = NULL;
  } else if (it->tag == DAWN_CHAN_ITEM_SHARED) {
    dawn_sb_release(it->sb);
    it->sb = NULL;
  }
}

static dawn_adt *dawn_chan_send_common(int64_t handle, dawn_chan_item item,
                                       bool block, const char *op) {
  dawn_chan *c = NULL;
  int rc = dawn_chan_acquire(handle, &c);
  if (rc != 0) {
    dawn_chan_item_free(&item);
    return dawn_dom_handle_err(op, "Channel", rc);
  }
  pthread_mutex_lock(&c->mu);
  while (!c->closed && c->cap > 0 && c->count >= c->cap) {
    if (!block) {
      pthread_mutex_unlock(&c->mu);
      dawn_chan_item_free(&item);
      dawn_chan_release(c);
      return dawn_io_foreign_err("domain.would_block",
                                 "domain.chan_send: channel is full");
    }
    dawn_slab_before_block();
    pthread_cond_wait(&c->not_full, &c->mu);
  }
  if (c->closed) {
    pthread_mutex_unlock(&c->mu);
    dawn_chan_item_free(&item);
    dawn_chan_release(c);
    return dawn_ok(dawn_box_bool(false));
  }
  if (!dawn_chan_push_locked(c, item)) {
    pthread_mutex_unlock(&c->mu);
    dawn_chan_item_free(&item);
    dawn_chan_release(c);
    return dawn_io_foreign_err("domain.oom", "domain.chan_send: out of memory");
  }
  dawn_chan_sync_efds_locked(c);
  pthread_cond_signal(&c->not_empty);
  pthread_mutex_unlock(&c->mu);
  dawn_chan_release(c);
  return dawn_ok(dawn_box_bool(true));
}

/* Returns: 0 = popped into *out_item, 1 = closed & empty, 2 = would_block,
 * 3 = type_mismatch, -1 = handle err (*out_hrc set). */
static int dawn_chan_recv_common(int64_t handle, uint8_t expected_tag, bool block,
                                 dawn_chan_item *out_item, int *out_hrc) {
  dawn_chan *c = NULL;
  int hrc = dawn_chan_acquire(handle, &c);
  if (hrc != 0) {
    *out_hrc = hrc;
    return -1;
  }
  pthread_mutex_lock(&c->mu);
  while (c->count == 0 && !c->closed) {
    if (!block) {
      pthread_mutex_unlock(&c->mu);
      dawn_chan_release(c);
      return 2;
    }
    dawn_slab_before_block();
    pthread_cond_wait(&c->not_empty, &c->mu);
  }
  if (c->count == 0) {
    pthread_mutex_unlock(&c->mu);
    dawn_chan_release(c);
    return 1;
  }
  dawn_chan_item *front = &c->ring[c->head];
  if (front->tag != expected_tag) {
    pthread_mutex_unlock(&c->mu);
    dawn_chan_release(c);
    return 3;
  }
  *out_item = *front;
  c->head = (c->head + 1) % c->buf_cap;
  c->count--;
  dawn_chan_sync_efds_locked(c);
  pthread_cond_signal(&c->not_full);
  pthread_mutex_unlock(&c->mu);
  dawn_chan_release(c);
  return 0;
}

dawn_adt *dawn_io_domain_chan_send_int(int64_t handle, int64_t val, bool block) {
  dawn_chan_item it;
  memset(&it, 0, sizeof it);
  it.tag = DAWN_CHAN_ITEM_INT;
  it.ival = val;
  return dawn_chan_send_common(handle, it, block, "domain.chan_send_int");
}

dawn_adt *dawn_io_domain_chan_recv_int(int64_t handle, bool block) {
  dawn_chan_item it;
  int hrc = 0;
  int rc = dawn_chan_recv_common(handle, DAWN_CHAN_ITEM_INT, block, &it, &hrc);
  if (rc == -1) return dawn_dom_handle_err("domain.chan_recv_int", "Channel", hrc);
  if (rc == 1) return dawn_ok(dawn_none());
  if (rc == 2) return dawn_io_foreign_err("domain.would_block", "domain.chan_recv_int: empty");
  if (rc == 3) {
    return dawn_io_foreign_err("domain.channel_type_mismatch",
                               "domain.chan_recv_int: channel item is not an Int");
  }
  return dawn_ok(dawn_some(dawn_box_int(it.ival)));
}

dawn_adt *dawn_io_domain_chan_send_bytes(int64_t handle, const dawn_bytes *data, bool block) {
  int64_t n = data->len;
  unsigned char *copy = (unsigned char *)dawn_sys_malloc((size_t)n + 1u);
  if (copy == NULL) {
    return dawn_io_foreign_err("domain.oom", "domain.chan_send_bytes: out of memory");
  }
  if (n > 0) memcpy(copy, data->p, (size_t)n);
  copy[n] = 0;
  dawn_chan_item it;
  memset(&it, 0, sizeof it);
  it.tag = DAWN_CHAN_ITEM_BYTES;
  it.bytes = copy;
  it.bytes_len = n;
  return dawn_chan_send_common(handle, it, block, "domain.chan_send_bytes");
}

dawn_adt *dawn_io_domain_chan_recv_bytes(int64_t handle, bool block) {
  dawn_chan_item it;
  int hrc = 0;
  int rc = dawn_chan_recv_common(handle, DAWN_CHAN_ITEM_BYTES, block, &it, &hrc);
  if (rc == -1) return dawn_dom_handle_err("domain.chan_recv_bytes", "Channel", hrc);
  if (rc == 1) return dawn_ok(dawn_none());
  if (rc == 2) return dawn_io_foreign_err("domain.would_block", "domain.chan_recv_bytes: empty");
  if (rc == 3) {
    return dawn_io_foreign_err("domain.channel_type_mismatch",
                               "domain.chan_recv_bytes: channel item is not Bytes");
  }
  unsigned char *p = (unsigned char *)dawn_alloc((size_t)it.bytes_len + 1u);
  if (it.bytes_len > 0) memcpy(p, it.bytes, (size_t)it.bytes_len);
  p[it.bytes_len] = 0;
  dawn_sys_free(it.bytes);
  return dawn_ok(dawn_some(dawn_bytes_of(p, it.bytes_len)));
}

dawn_adt *dawn_io_domain_chan_send_shared(int64_t handle, int64_t sb_handle, bool block) {
  dawn_sb_buf *b = NULL;
  int sb_rc = dawn_sb_acquire(sb_handle, &b);
  if (sb_rc != 0) {
    return dawn_dom_handle_err("domain.chan_send_shared", "SharedBytes", sb_rc);
  }
  dawn_chan_item it;
  memset(&it, 0, sizeof it);
  it.tag = DAWN_CHAN_ITEM_SHARED;
  it.sb = b;
  return dawn_chan_send_common(handle, it, block, "domain.chan_send_shared");
}

dawn_adt *dawn_io_domain_chan_recv_shared(int64_t handle, bool block) {
  dawn_chan_item it;
  int hrc = 0;
  int rc = dawn_chan_recv_common(handle, DAWN_CHAN_ITEM_SHARED, block, &it, &hrc);
  if (rc == -1) return dawn_dom_handle_err("domain.chan_recv_shared", "Channel", hrc);
  if (rc == 1) return dawn_ok(dawn_none());
  if (rc == 2) return dawn_io_foreign_err("domain.would_block", "domain.chan_recv_shared: empty");
  if (rc == 3) {
    return dawn_io_foreign_err("domain.channel_type_mismatch",
                               "domain.chan_recv_shared: channel item is not SharedBytes");
  }
  pthread_mutex_lock(&dawn_sb_mu);
  int64_t sh = dawn_sb_install_locked(it.sb);
  pthread_mutex_unlock(&dawn_sb_mu);
  if (sh < 0) {
    dawn_sb_release(it.sb);
    return dawn_io_foreign_err("domain.table_full",
                               "domain.chan_recv_shared: SharedBytes handle table full");
  }
  return dawn_ok(dawn_some(dawn_box_int(sh)));
}

#ifdef __APPLE__
static bool dawn_chan_set_nonblock_cloexec(int fd) {
  int fl = fcntl(fd, F_GETFL, 0);
  if (fl < 0 || fcntl(fd, F_SETFL, fl | O_NONBLOCK) < 0) return false;
  int fdfl = fcntl(fd, F_GETFD, 0);
  if (fdfl < 0 || fcntl(fd, F_SETFD, fdfl | FD_CLOEXEC) < 0) return false;
  return true;
}

static bool dawn_chan_init_watch_pipes_locked(dawn_chan *c) {
  if (c->watch_pipes_init) return true;
  int rp[2] = {-1, -1};
  int wp[2] = {-1, -1};
  if (pipe(rp) != 0) return false;
  if (pipe(wp) != 0) {
    close(rp[0]); close(rp[1]);
    return false;
  }
  if (!dawn_chan_set_nonblock_cloexec(rp[0]) ||
      !dawn_chan_set_nonblock_cloexec(rp[1]) ||
      !dawn_chan_set_nonblock_cloexec(wp[0]) ||
      !dawn_chan_set_nonblock_cloexec(wp[1])) {
    close(rp[0]); close(rp[1]);
    close(wp[0]); close(wp[1]);
    return false;
  }
  c->read_pipe[0] = rp[0];
  c->read_pipe[1] = rp[1];
  c->write_pipe[0] = wp[0];
  c->write_pipe[1] = wp[1];
  c->read_sig = false;
  c->write_sig = false;
  c->watch_pipes_init = true;
  dawn_chan_sync_efds_locked(c);
  return true;
}
#endif

dawn_adt *dawn_io_domain_chan_watch(int64_t handle, bool for_write) {
#if defined(__linux__) || defined(__APPLE__)
  dawn_chan *c = NULL;
  int rc = dawn_chan_acquire(handle, &c);
  if (rc != 0) return dawn_dom_handle_err("domain.chan_watch", "Channel", rc);
#ifdef __linux__
  int src_fd = for_write ? c->write_efd : c->read_efd;
  int dup_fd = fcntl(src_fd, F_DUPFD_CLOEXEC, 0);
  int err = errno;
#else
  pthread_mutex_lock(&c->mu);
  int dup_fd = -1;
  int err = 0;
  if (dawn_chan_init_watch_pipes_locked(c)) {
    int src_fd = for_write ? c->write_pipe[0] : c->read_pipe[0];
    dup_fd = fcntl(src_fd, F_DUPFD_CLOEXEC, 0);
    err = errno;
  } else {
    err = errno;
  }
  pthread_mutex_unlock(&c->mu);
#endif
  dawn_chan_release(c);
  if (dup_fd < 0) {
    return dawn_dom_errno_err("domain.watch_failed", "domain.chan_watch", err);
  }
  if (dawn_rt_net_alloc_eventfd_hook == NULL) {
    close(dup_fd);
    return dawn_io_foreign_err("net.not_linked",
                               "domain.chan_watch: network runtime unit is not registered");
  }
  int64_t wh = dawn_rt_net_alloc_eventfd_hook(dup_fd);
  if (wh < 0) {
    close(dup_fd);
    return dawn_io_foreign_err("net.table_full",
                               "domain.chan_watch: network handle table capacity exceeded");
  }
  return dawn_ok(dawn_box_int(wh));
#else
  (void)handle;
  (void)for_write;
  return dawn_io_foreign_err("io.unsupported_backend",
                             "domain.chan_watch: channel watch requires Linux or macOS");
#endif
}

/* ---- Share-nothing Domain spawn / join & wire capture deep-copy ---- */

static void dawn_dom_wire_free(dawn_dom_wire *w) {
  if (w == NULL) return;
  if (w->kind == DAWN_WIRE_STR || w->kind == DAWN_WIRE_BYTES) {
    dawn_sys_free(w->data);
  } else if (w->kind == DAWN_WIRE_ADT) {
    if (w->children != NULL) {
      for (int32_t i = 0; i < w->nfields; i++) {
        dawn_dom_wire_free(&w->children[i]);
      }
      dawn_sys_free(w->children);
    }
  } else if (w->kind == DAWN_WIRE_ARRAY) {
    if (w->children != NULL) {
      for (int64_t i = 0; i < w->len; i++) {
        dawn_dom_wire_free(&w->children[i]);
      }
      dawn_sys_free(w->children);
    }
  }
  memset(w, 0, sizeof *w);
}

/* Deep-copy one pointer slot into off-heap storage so zero parent Slab
 * addresses ever cross into a child domain. Builds into a staged node and
 * publishes to `out` only on complete success, leaving `*out` zeroed on any
 * error so outer rollback never double-frees or dereferences NULL children.
 * Returns 0 on success, 1 on unsendable kind, 2 on depth limit, 3 on OOM. */
static int dawn_dom_wire_pack_ptr(void *p, int depth, dawn_dom_wire *out) {
  memset(out, 0, sizeof *out);
  if (p == NULL || dawn_is_imm(p)) {
    out->kind = DAWN_WIRE_RAW_SLOT;
    out->raw.p = p;
    return 0;
  }
  if (depth > DAWN_DOM_WIRE_MAX_DEPTH) return 2;
  dawn_hdr *h = (dawn_hdr *)p;
  if (h->kind == DAWN_K_CLO || h->kind == DAWN_K_I64BUF ||
      h->kind == DAWN_K_F64BUF || h->kind == DAWN_K_CTL ||
      h->kind == DAWN_K_ARENA) {
    return 1;
  }
  if (h->rc == DAWN_IMMORTAL) {
    out->kind = DAWN_WIRE_RAW_SLOT;
    out->raw.p = p;
    return 0;
  }
  dawn_dom_wire staged;
  memset(&staged, 0, sizeof staged);
  switch (h->kind) {
    case DAWN_K_STR: {
      dawn_str *s = (dawn_str *)p;
      unsigned char *buf = (unsigned char *)dawn_dom_wire_malloc((size_t)s->len + 1u);
      if (buf == NULL) return 3;
      if (s->len > 0) memcpy(buf, s->p, (size_t)s->len);
      buf[s->len] = 0;
      staged.kind = DAWN_WIRE_STR;
      staged.len = s->len;
      staged.data = buf;
      *out = staged;
      return 0;
    }
    case DAWN_K_BYTES: {
      dawn_bytes *b = (dawn_bytes *)p;
      unsigned char *buf = (unsigned char *)dawn_dom_wire_malloc((size_t)b->len + 1u);
      if (buf == NULL) return 3;
      if (b->len > 0) memcpy(buf, b->p, (size_t)b->len);
      buf[b->len] = 0;
      staged.kind = DAWN_WIRE_BYTES;
      staged.len = b->len;
      staged.data = buf;
      *out = staged;
      return 0;
    }
    case DAWN_K_BOX: {
      dawn_box *bx = (dawn_box *)p;
      staged.kind = DAWN_WIRE_BOX;
      staged.raw = bx->val;
      *out = staged;
      return 0;
    }
    case DAWN_K_ADT: {
      dawn_adt *a = (dawn_adt *)p;
      dawn_dom_wire *kids = NULL;
      if (a->nfields > 0) {
        kids = (dawn_dom_wire *)dawn_dom_wire_calloc(
            (size_t)a->nfields, sizeof(dawn_dom_wire));
        if (kids == NULL) return 3;
        for (int32_t i = 0; i < a->nfields; i++) {
          if (dawn_mask_bit(&a->ptrmask, a->nfields, i)) {
            int rc = dawn_dom_wire_pack_ptr(a->fields[i].p, depth + 1, &kids[i]);
            if (rc != 0) {
              for (int32_t j = 0; j < i; j++) dawn_dom_wire_free(&kids[j]);
              dawn_sys_free(kids);
              return rc;
            }
          } else {
            kids[i].kind = DAWN_WIRE_RAW_SLOT;
            kids[i].raw = a->fields[i];
          }
        }
      }
      staged.kind = DAWN_WIRE_ADT;
      staged.tag = a->tag;
      staged.nfields = a->nfields;
      staged.wide = (a->nfields > 64);
      staged.ptrmask = a->ptrmask;
      staged.children = kids;
      *out = staged;
      return 0;
    }
    case DAWN_K_ARRAY: {
      dawn_array *a = (dawn_array *)p;
      dawn_dom_wire *kids = NULL;
      if (a->len > 0) {
        kids = (dawn_dom_wire *)dawn_dom_wire_calloc(
            (size_t)a->len, sizeof(dawn_dom_wire));
        if (kids == NULL) return 3;
        for (int64_t i = 0; i < a->len; i++) {
          int rc = dawn_dom_wire_pack_ptr(a->buf->data[i], depth + 1, &kids[i]);
          if (rc != 0) {
            for (int64_t j = 0; j < i; j++) dawn_dom_wire_free(&kids[j]);
            dawn_sys_free(kids);
            return rc;
          }
        }
      }
      staged.kind = DAWN_WIRE_ARRAY;
      staged.len = a->len;
      staged.children = kids;
      *out = staged;
      return 0;
    }
    default:
      return 1;
  }
}

static void *dawn_dom_wire_materialize(const dawn_dom_wire *w) {
  switch (w->kind) {
    case DAWN_WIRE_RAW_SLOT:
      return w->raw.p;
    case DAWN_WIRE_STR:
      return dawn_str_copy((const char *)w->data, w->len);
    case DAWN_WIRE_BYTES: {
      unsigned char *p = (unsigned char *)dawn_alloc((size_t)w->len + 1u);
      if (w->len > 0) memcpy(p, w->data, (size_t)w->len);
      p[w->len] = 0;
      return dawn_bytes_of(p, w->len);
    }
    case DAWN_WIRE_BOX:
      return dawn_box_int_heap(w->raw.i);
    case DAWN_WIRE_ADT: {
      dawn_adt *a = w->wide
          ? dawn_adt_new_wide(w->tag, w->nfields, w->ptrmask.wide)
          : dawn_adt_new(w->tag, w->nfields, w->ptrmask.narrow);
      for (int32_t i = 0; i < w->nfields; i++) {
        if (dawn_mask_bit(&w->ptrmask, w->nfields, i)) {
          a->fields[i].p = dawn_dom_wire_materialize(&w->children[i]);
        } else {
          a->fields[i] = w->children[i].raw;
        }
      }
      return a;
    }
    case DAWN_WIRE_ARRAY: {
      dawn_array *a = dawn_array_new();
      for (int64_t i = 0; i < w->len; i++) {
        void *el = dawn_dom_wire_materialize(&w->children[i]);
        a = dawn_array_push_own(a, el);
      }
      return a;
    }
    default:
      return NULL;
  }
}

static void dawn_dom_task_free_caps_n(dawn_dom_task *t, int32_t count) {
  if (t->caps != NULL) {
    for (int32_t i = 0; i < count; i++) {
      dawn_dom_wire_free(&t->caps[i]);
    }
    dawn_sys_free(t->caps);
    t->caps = NULL;
  }
  t->ncap = 0;
}

static void dawn_dom_task_free_caps(dawn_dom_task *t) {
  dawn_dom_task_free_caps_n(t, t->ncap);
}

static void dawn_dom_task_release(dawn_dom_task *t) {
  if (t == NULL) return;
  if (__atomic_fetch_sub(&t->refc, 1, __ATOMIC_ACQ_REL) == 1) {
    dawn_dom_task_free_caps(t);
    dawn_sys_free(t->fail_kind);
    dawn_sys_free(t->fail_msg);
    dawn_sys_free(t);
  }
}

static bool dawn_dom_grow_tbl_locked(void) {
  uint32_t next_cap = (dawn_dom_cap == 0) ? DAWN_DOM_TBL_INIT : dawn_dom_cap * 2u;
  if (next_cap > DAWN_DOM_TBL_MAX) return false;
  dawn_dom_slot *nt = (dawn_dom_slot *)dawn_sys_realloc(
      dawn_dom_table, (size_t)next_cap * sizeof(dawn_dom_slot));
  if (nt == NULL) return false;
  dawn_dom_table = nt;
  int32_t *nf = (int32_t *)dawn_sys_realloc(
      dawn_dom_free_stack, (size_t)next_cap * sizeof(int32_t));
  if (nf == NULL) return false;
  dawn_dom_free_stack = nf;
  for (uint32_t i = dawn_dom_cap; i < next_cap; i++) {
    dawn_dom_table[i].task = NULL;
    dawn_dom_table[i].gen = 0;
    dawn_dom_table[i].active = false;
  }
  dawn_dom_cap = next_cap;
  pthread_once(&dawn_dom_atexit_once, dawn_dom_register_atexit);
  return true;
}

static int64_t dawn_dom_install_locked(dawn_dom_task *task) {
  uint32_t idx;
  if (dawn_dom_free_top > 0) {
    idx = (uint32_t)dawn_dom_free_stack[--dawn_dom_free_top];
  } else {
    if (dawn_dom_high >= dawn_dom_cap && !dawn_dom_grow_tbl_locked()) return -1;
    idx = dawn_dom_high++;
  }
  uint32_t gen = dawn_dom_next_gen++;
  if (gen == 0) gen = dawn_dom_next_gen++;
  dawn_dom_table[idx].task = task;
  dawn_dom_table[idx].gen = gen;
  dawn_dom_table[idx].active = true;
  return (int64_t)(((uint64_t)idx << 32) | (uint64_t)gen);
}

static int dawn_dom_lookup_locked(int64_t handle, dawn_dom_slot **out_slot) {
  if (handle <= 0) return 1;
  uint64_t u = (uint64_t)handle;
  uint32_t idx = (uint32_t)(u >> 32);
  uint32_t gen = (uint32_t)(u & 0xFFFFFFFFu);
  if (gen == 0 || gen >= dawn_dom_next_gen || idx >= dawn_dom_high) return 1;
  dawn_dom_slot *s = &dawn_dom_table[idx];
  if (!s->active) return (s->gen == gen) ? 2 : 1;
  if (s->gen != gen) return (gen < s->gen) ? 2 : 1;
  *out_slot = s;
  return 0;
}

static char *dawn_sys_strdup_n(const char *s, size_t n) {
  char *copy = (char *)dawn_sys_malloc(n + 1u);
  if (copy == NULL) return NULL;
  if (n > 0) memcpy(copy, s, n);
  copy[n] = '\0';
  return copy;
}

static void __attribute__((noinline)) dawn_dom_worker_exec(
    dawn_dom_task *task, dawn_domain *d, dawn_clo *clo) {
  dawn_handler h DAWN_CLEANUP(dawn_handler_landing) = {
    .prev = dawn_handlers, .catches_panic = true
  };
  dawn_handlers = &h;
  if (setjmp(h.jb) != 0) {
    dawn_failure mine = dawn_inflight;
    dawn_inflight.msg = NULL;
    dawn_handlers = h.prev;
    task->failed = true;
    const char *k = mine.is_panic ? "domain.panic" : "domain.fault";
    task->fail_kind = dawn_sys_strdup_n(k, strlen(k));
    if (mine.msg != NULL) {
      task->fail_msg = dawn_sys_strdup_n(mine.msg->p, (size_t)mine.msg->len);
      dawn_drop(mine.msg);
    } else {
      task->fail_msg = dawn_sys_strdup_n("domain failed", 13);
    }
    d->ctl_dying = true;
    return;
  }
  void *res = ((void *(*)(dawn_clo *, void *))clo->fn)(clo, dawn_dup(dawn_unit_box));
  dawn_handlers = h.prev;
  task->ret_val = dawn_unbox_int(res);
}

static void *dawn_dom_worker_main(void *arg) {
  dawn_dom_task *task = (dawn_dom_task *)arg;
  dawn_domain *d = dawn_domain_init();

  dawn_clo *clo = task->wide_mask
      ? dawn_clo_new_wide(task->entry_fn, task->ncap, task->capmask.wide)
      : dawn_clo_new(task->entry_fn, task->ncap, task->capmask.narrow);
  for (int32_t i = 0; i < task->ncap; i++) {
    if (dawn_mask_bit(&task->capmask, task->ncap, i)) {
      clo->caps[i].p = dawn_dom_wire_materialize(&task->caps[i]);
    } else {
      clo->caps[i] = task->caps[i].raw;
    }
  }
  dawn_dom_task_free_caps(task);

  dawn_dom_worker_exec(task, d, clo);

  dawn_drop(clo);
  dawn_domain_destroy(d);
  dawn_dom_task_release(task);
  return NULL;
}

int64_t dawn_io_domain_cpu_count(void) {
  long n = sysconf(_SC_NPROCESSORS_ONLN);
  return (n > 0) ? (int64_t)n : 1;
}

dawn_adt *dawn_io_domain_spawn(dawn_clo *entry) {
  if (entry == NULL || entry->h.kind != DAWN_K_CLO) {
    return dawn_io_foreign_err("domain.invalid_arg",
                               "domain.spawn: entry must be a closure");
  }
  dawn_dom_task *task = (dawn_dom_task *)dawn_dom_wire_calloc(1, sizeof(dawn_dom_task));
  if (task == NULL) {
    return dawn_io_foreign_err("domain.oom", "domain.spawn: out of memory");
  }
  task->owner_domain_id = dawn_dom->domain_id;
  task->owner_thr = pthread_self();
  task->state = DAWN_DOM_STATE_CREATING;
  __atomic_store_n(&task->refc, 2, __ATOMIC_RELAXED);
  task->entry_fn = entry->fn;
  task->ncap = entry->ncap;
  task->wide_mask = (entry->ncap > 64);
  task->capmask = entry->capmask;

  if (entry->ncap > 0) {
    task->caps = (dawn_dom_wire *)dawn_dom_wire_calloc(
        (size_t)entry->ncap, sizeof(dawn_dom_wire));
    if (task->caps == NULL) {
      dawn_sys_free(task);
      return dawn_io_foreign_err("domain.oom", "domain.spawn: out of memory");
    }
    int32_t packed = 0;
    for (int32_t i = 0; i < entry->ncap; i++) {
      if (dawn_mask_bit(&entry->capmask, entry->ncap, i)) {
        int rc = dawn_dom_wire_pack_ptr(entry->caps[i].p, 0, &task->caps[i]);
        if (rc != 0) {
          dawn_dom_task_free_caps_n(task, packed);
          dawn_sys_free(task);
          if (rc == 2) {
            return dawn_io_foreign_err(
                "domain.capture_too_deep",
                "domain.spawn: captured value exceeds nesting depth limit");
          }
          if (rc == 3) {
            return dawn_io_foreign_err("domain.oom", "domain.spawn: out of memory");
          }
          return dawn_io_foreign_err(
              "domain.unsendable_capture",
              "domain.spawn: closure captures an unsendable value (closure, mutable buffer, or continuation)");
        }
      } else {
        task->caps[i].kind = DAWN_WIRE_RAW_SLOT;
        task->caps[i].raw = entry->caps[i];
      }
      packed = i + 1;
    }
  }

  /* Reserve handle slot in CREATING state so table_full is caught before
   * creating an OS thread, while concurrent joiners cannot observe or join
   * the handle until pthread_create succeeds and transitions to RUNNING. */
  pthread_mutex_lock(&dawn_dom_tbl_mu);
  int64_t h = dawn_dom_install_locked(task);
  pthread_mutex_unlock(&dawn_dom_tbl_mu);
  if (h < 0) {
    dawn_dom_task_free_caps(task);
    dawn_sys_free(task);
    return dawn_io_foreign_err("domain.table_full",
                               "domain.spawn: Domain handle table full");
  }

  pthread_attr_t attr;
  int err = pthread_attr_init(&attr);
  if (err == 0) {
    size_t want_stack = (DAWN_ASAN || DAWN_TSAN) ? ((size_t)8 << 20) : ((size_t)16 << 20);
    (void)pthread_attr_setstacksize(&attr, want_stack);
    /* Block SIGINT/SIGTERM on the newly created domain thread from creation
     * (zero race window) while restoring the caller's mask immediately,
     * symmetric with the idle joiner thread in dawn_rt_main. Programs that
     * never install net_wait_shutdown_signal keep default Ctrl-C / SIGTERM
     * termination on the main domain, while programs that do install
     * net_wait_shutdown_signal receive process-directed SIGINT/SIGTERM
     * deterministically on signalfd regardless of how many background
     * std/domain workers were spawned beforehand. */
    sigset_t blk, prev;
    sigemptyset(&blk);
    sigaddset(&blk, SIGINT);
    sigaddset(&blk, SIGTERM);
    bool masked = (pthread_sigmask(SIG_BLOCK, &blk, &prev) == 0);
#ifdef DAWN_DOMAIN_TEST_HOOKS
    if (dawn_dom_test_fail_pthread_create != 0) {
      err = dawn_dom_test_fail_pthread_create;
    } else {
      err = pthread_create(&task->thr, &attr, dawn_dom_worker_main, task);
    }
#else
    err = pthread_create(&task->thr, &attr, dawn_dom_worker_main, task);
#endif
    if (masked) {
      (void)pthread_sigmask(SIG_SETMASK, &prev, NULL);
    }
    pthread_attr_destroy(&attr);
  }
  uint32_t idx = (uint32_t)((uint64_t)h >> 32);
  pthread_mutex_lock(&dawn_dom_tbl_mu);
  if (err != 0) {
    dawn_dom_table[idx].active = false;
    dawn_dom_table[idx].task = NULL;
    dawn_dom_free_stack[dawn_dom_free_top++] = (int32_t)idx;
    pthread_mutex_unlock(&dawn_dom_tbl_mu);
    dawn_dom_task_free_caps(task);
    dawn_sys_free(task);
    return dawn_dom_errno_err("domain.spawn_failed", "domain.spawn", err);
  }
  /* Publish RUNNING state under mutex so task->thr happens-before any joiner. */
  task->state = DAWN_DOM_STATE_RUNNING;
  pthread_mutex_unlock(&dawn_dom_tbl_mu);
  return dawn_ok(dawn_box_int(h));
}

dawn_adt *dawn_io_domain_join(int64_t handle) {
  pthread_mutex_lock(&dawn_dom_tbl_mu);
  dawn_dom_slot *s = NULL;
  int rc = dawn_dom_lookup_locked(handle, &s);
  if (rc != 0) {
    pthread_mutex_unlock(&dawn_dom_tbl_mu);
    return dawn_dom_handle_err("domain.join", "Domain", rc);
  }
  dawn_dom_task *task = s->task;
  if (task == NULL || task->state == DAWN_DOM_STATE_CREATING) {
    pthread_mutex_unlock(&dawn_dom_tbl_mu);
    return dawn_dom_handle_err("domain.join", "Domain", 1);
  }
  if (pthread_equal(task->thr, pthread_self())) {
    pthread_mutex_unlock(&dawn_dom_tbl_mu);
    return dawn_io_foreign_err("domain.self_join",
                               "domain.join: a domain cannot join itself");
  }
  if (task->owner_domain_id != dawn_dom->domain_id ||
      !pthread_equal(task->owner_thr, pthread_self())) {
    pthread_mutex_unlock(&dawn_dom_tbl_mu);
    return dawn_io_foreign_err("domain.not_owner",
                               "domain.join: only the spawning domain may join a DomainHandle");
  }
  if (task->state == DAWN_DOM_STATE_JOINING) {
    pthread_mutex_unlock(&dawn_dom_tbl_mu);
    return dawn_io_foreign_err("domain.already_joining",
                               "domain.join: domain is already being joined");
  }
  /* Keep the slot active in JOINING state until pthread_join succeeds so
   * failed joins never revoke the slot or free a still-running worker's task. */
  task->state = DAWN_DOM_STATE_JOINING;
  pthread_t thr = task->thr;
  uint32_t idx = (uint32_t)((uint64_t)handle >> 32);
  pthread_mutex_unlock(&dawn_dom_tbl_mu);

  dawn_slab_before_block();
  int jerr = pthread_join(thr, NULL);
  if (jerr != 0) {
    pthread_mutex_lock(&dawn_dom_tbl_mu);
    if (dawn_dom_table != NULL && idx < dawn_dom_high &&
        dawn_dom_table[idx].active && dawn_dom_table[idx].task == task) {
      task->state = DAWN_DOM_STATE_RUNNING;
    }
    pthread_mutex_unlock(&dawn_dom_tbl_mu);
    return dawn_dom_errno_err("domain.join_failed", "domain.join", jerr);
  }

  pthread_mutex_lock(&dawn_dom_tbl_mu);
  if (dawn_dom_table != NULL && idx < dawn_dom_high &&
      dawn_dom_table[idx].active && dawn_dom_table[idx].task == task) {
    dawn_dom_table[idx].active = false;
    dawn_dom_table[idx].task = NULL;
    dawn_dom_free_stack[dawn_dom_free_top++] = (int32_t)idx;
  }
  pthread_mutex_unlock(&dawn_dom_tbl_mu);

  dawn_adt *result;
  if (task->failed) {
    const char *fk = task->fail_kind != NULL ? task->fail_kind : "domain.panic";
    const char *fm = task->fail_msg != NULL ? task->fail_msg : "domain failed";
    result = dawn_io_foreign_err(fk, fm);
  } else {
    result = dawn_ok(dawn_box_int(task->ret_val));
  }
  dawn_dom_task_release(task);
  return result;
}

#else /* __wasi__ */

static dawn_adt *dawn_domain_unsupported(const char *call) {
  char msg[160];
  snprintf(msg, sizeof msg, "%s: multi-core domains are not supported on wasm32-wasi", call);
  return dawn_io_foreign_err("io.unsupported_backend", msg);
}

int64_t dawn_io_domain_cpu_count(void) { return 1; }
dawn_adt *dawn_io_domain_spawn(dawn_clo *entry) {
  (void)entry;
  return dawn_domain_unsupported("domain.spawn");
}
dawn_adt *dawn_io_domain_join(int64_t handle) {
  (void)handle;
  return dawn_domain_unsupported("domain.join");
}
dawn_adt *dawn_io_domain_share_bytes(const dawn_bytes *data) {
  (void)data;
  return dawn_domain_unsupported("domain.share_bytes");
}
dawn_adt *dawn_io_domain_shared_clone(int64_t handle) {
  (void)handle;
  return dawn_domain_unsupported("domain.shared_clone");
}
dawn_adt *dawn_io_domain_shared_len(int64_t handle) {
  (void)handle;
  return dawn_domain_unsupported("domain.shared_len");
}
dawn_adt *dawn_io_domain_shared_to_bytes(int64_t handle) {
  (void)handle;
  return dawn_domain_unsupported("domain.shared_to_bytes");
}
dawn_adt *dawn_io_domain_shared_slice(int64_t handle, int64_t from, int64_t to) {
  (void)handle; (void)from; (void)to;
  return dawn_domain_unsupported("domain.shared_slice");
}
dawn_adt *dawn_io_domain_shared_drop(int64_t handle) {
  (void)handle;
  return dawn_domain_unsupported("domain.shared_drop");
}
dawn_adt *dawn_io_domain_chan_new(int64_t cap) {
  (void)cap;
  return dawn_domain_unsupported("domain.chan_new");
}
dawn_adt *dawn_io_domain_chan_clone(int64_t handle) {
  (void)handle;
  return dawn_domain_unsupported("domain.chan_clone");
}
dawn_adt *dawn_io_domain_chan_close(int64_t handle) {
  (void)handle;
  return dawn_domain_unsupported("domain.chan_close");
}
dawn_adt *dawn_io_domain_chan_drop(int64_t handle) {
  (void)handle;
  return dawn_domain_unsupported("domain.chan_drop");
}
dawn_adt *dawn_io_domain_chan_send_int(int64_t handle, int64_t val, bool block) {
  (void)handle; (void)val; (void)block;
  return dawn_domain_unsupported("domain.chan_send_int");
}
dawn_adt *dawn_io_domain_chan_recv_int(int64_t handle, bool block) {
  (void)handle; (void)block;
  return dawn_domain_unsupported("domain.chan_recv_int");
}
dawn_adt *dawn_io_domain_chan_send_bytes(int64_t handle, const dawn_bytes *data, bool block) {
  (void)handle; (void)data; (void)block;
  return dawn_domain_unsupported("domain.chan_send_bytes");
}
dawn_adt *dawn_io_domain_chan_recv_bytes(int64_t handle, bool block) {
  (void)handle; (void)block;
  return dawn_domain_unsupported("domain.chan_recv_bytes");
}
dawn_adt *dawn_io_domain_chan_send_shared(int64_t handle, int64_t sb_handle, bool block) {
  (void)handle; (void)sb_handle; (void)block;
  return dawn_domain_unsupported("domain.chan_send_shared");
}
dawn_adt *dawn_io_domain_chan_recv_shared(int64_t handle, bool block) {
  (void)handle; (void)block;
  return dawn_domain_unsupported("domain.chan_recv_shared");
}
dawn_adt *dawn_io_domain_chan_watch(int64_t handle, bool for_write) {
  (void)handle; (void)for_write;
  return dawn_domain_unsupported("domain.chan_watch");
}

#endif /* __wasi__ */
