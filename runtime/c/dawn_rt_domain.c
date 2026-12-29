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

/* ---- Shared lazy cross-platform readiness notification pair ---- */

typedef struct dawn_notify_pair {
  bool initialized;
#ifdef __linux__
  int read_fd;
  int write_fd;
#elif defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__)
  int read_pipe[2];
  int write_pipe[2];
#endif
  bool read_signaled;
  bool write_signaled;
} dawn_notify_pair;

static void dawn_notify_pair_reset(dawn_notify_pair *np) {
  np->initialized = false;
#ifdef __linux__
  np->read_fd = -1;
  np->write_fd = -1;
#elif defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__)
  np->read_pipe[0] = -1;
  np->read_pipe[1] = -1;
  np->write_pipe[0] = -1;
  np->write_pipe[1] = -1;
#endif
  np->read_signaled = false;
  np->write_signaled = false;
}

#if !defined(__linux__) && (defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__))
static bool dawn_notify_set_nonblock_cloexec(int fd) {
  int fl = fcntl(fd, F_GETFL, 0);
  if (fl < 0 || fcntl(fd, F_SETFL, fl | O_NONBLOCK) < 0) return false;
  int fdfl = fcntl(fd, F_GETFD, 0);
  if (fdfl < 0 || fcntl(fd, F_SETFD, fdfl | FD_CLOEXEC) < 0) return false;
  return true;
}
#endif

static void dawn_notify_pair_sync_locked(dawn_notify_pair *np,
                                         bool want_read,
                                         bool want_write) {
  if (!np->initialized) return;
#ifdef __linux__
  if (want_read != np->read_signaled) {
    if (want_read) {
      uint64_t one = 1;
      ssize_t r;
      do { r = write(np->read_fd, &one, sizeof one); } while (r < 0 && errno == EINTR);
      (void)r;
    } else {
      uint64_t val = 0;
      ssize_t r;
      do { r = read(np->read_fd, &val, sizeof val); } while (r < 0 && errno == EINTR);
      (void)r;
    }
    np->read_signaled = want_read;
  }
  if (want_write != np->write_signaled) {
    if (want_write) {
      uint64_t one = 1;
      ssize_t r;
      do { r = write(np->write_fd, &one, sizeof one); } while (r < 0 && errno == EINTR);
      (void)r;
    } else {
      uint64_t val = 0;
      ssize_t r;
      do { r = read(np->write_fd, &val, sizeof val); } while (r < 0 && errno == EINTR);
      (void)r;
    }
    np->write_signaled = want_write;
  }
#elif defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__)
  if (want_read != np->read_signaled) {
    if (want_read) {
      unsigned char b = 1;
      ssize_t r;
      do { r = write(np->read_pipe[1], &b, 1); } while (r < 0 && errno == EINTR);
      (void)r;
    } else {
      unsigned char drain[32];
      for (;;) {
        ssize_t r = read(np->read_pipe[0], drain, sizeof drain);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) break;
      }
    }
    np->read_signaled = want_read;
  }
  if (want_write != np->write_signaled) {
    if (want_write) {
      unsigned char b = 1;
      ssize_t r;
      do { r = write(np->write_pipe[1], &b, 1); } while (r < 0 && errno == EINTR);
      (void)r;
    } else {
      unsigned char drain[32];
      for (;;) {
        ssize_t r = read(np->write_pipe[0], drain, sizeof drain);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) break;
      }
    }
    np->write_signaled = want_write;
  }
#else
  (void)want_read;
  (void)want_write;
#endif
}

static bool dawn_notify_pair_init_locked(dawn_notify_pair *np,
                                         bool want_read,
                                         bool want_write,
                                         int *out_errno) {
  if (np->initialized) {
    dawn_notify_pair_sync_locked(np, want_read, want_write);
    return true;
  }
#ifdef __linux__
  int rfd = eventfd(want_read ? 1u : 0u, EFD_NONBLOCK | EFD_CLOEXEC);
  if (rfd < 0) {
    if (out_errno != NULL) *out_errno = errno;
    return false;
  }
  int wfd = eventfd(want_write ? 1u : 0u, EFD_NONBLOCK | EFD_CLOEXEC);
  if (wfd < 0) {
    int err = errno;
    close(rfd);
    if (out_errno != NULL) *out_errno = err;
    return false;
  }
  np->read_fd = rfd;
  np->write_fd = wfd;
  np->read_signaled = want_read;
  np->write_signaled = want_write;
  np->initialized = true;
  return true;
#elif defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__)
  int rp[2] = {-1, -1};
  int wp[2] = {-1, -1};
  if (pipe(rp) != 0) {
    if (out_errno != NULL) *out_errno = errno;
    return false;
  }
  if (pipe(wp) != 0) {
    int err = errno;
    close(rp[0]); close(rp[1]);
    if (out_errno != NULL) *out_errno = err;
    return false;
  }
  if (!dawn_notify_set_nonblock_cloexec(rp[0]) ||
      !dawn_notify_set_nonblock_cloexec(rp[1]) ||
      !dawn_notify_set_nonblock_cloexec(wp[0]) ||
      !dawn_notify_set_nonblock_cloexec(wp[1])) {
    int err = errno;
    close(rp[0]); close(rp[1]);
    close(wp[0]); close(wp[1]);
    if (out_errno != NULL) *out_errno = err;
    return false;
  }
  np->read_pipe[0] = rp[0];
  np->read_pipe[1] = rp[1];
  np->write_pipe[0] = wp[0];
  np->write_pipe[1] = wp[1];
  np->read_signaled = false;
  np->write_signaled = false;
  np->initialized = true;
  dawn_notify_pair_sync_locked(np, want_read, want_write);
  return true;
#else
  (void)want_read;
  (void)want_write;
  if (out_errno != NULL) *out_errno = ENOSYS;
  return false;
#endif
}

static int dawn_notify_pair_dup_locked(dawn_notify_pair *np,
                                       bool for_write,
                                       bool want_read,
                                       bool want_write,
                                       int *out_errno) {
  if (!dawn_notify_pair_init_locked(np, want_read, want_write, out_errno)) {
    return -1;
  }
#ifdef __linux__
  int src_fd = for_write ? np->write_fd : np->read_fd;
  int dup_fd = fcntl(src_fd, F_DUPFD_CLOEXEC, 0);
  if (dup_fd < 0 && out_errno != NULL) *out_errno = errno;
  return dup_fd;
#elif defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__)
  int src_fd = for_write ? np->write_pipe[0] : np->read_pipe[0];
  int dup_fd = fcntl(src_fd, F_DUPFD_CLOEXEC, 0);
  if (dup_fd < 0 && out_errno != NULL) *out_errno = errno;
  return dup_fd;
#else
  (void)for_write;
  if (out_errno != NULL) *out_errno = ENOSYS;
  return -1;
#endif
}

static void dawn_notify_pair_destroy(dawn_notify_pair *np) {
  if (!np->initialized) return;
#ifdef __linux__
  if (np->read_fd >= 0) close(np->read_fd);
  if (np->write_fd >= 0) close(np->write_fd);
#elif defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__)
  if (np->read_pipe[0] >= 0) close(np->read_pipe[0]);
  if (np->read_pipe[1] >= 0) close(np->read_pipe[1]);
  if (np->write_pipe[0] >= 0) close(np->write_pipe[0]);
  if (np->write_pipe[1] >= 0) close(np->write_pipe[1]);
#endif
  dawn_notify_pair_reset(np);
}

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
  dawn_notify_pair notify;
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
  DAWN_WIRE_ARRAY = 5,
  DAWN_WIRE_SHARED = 6,
  DAWN_WIRE_TCHAN = 7,
  DAWN_WIRE_BYTES_VIEW = 8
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
static void dawn_shared_tables_cleanup(void);
static void dawn_shared_box_acquire(dawn_shared_box *box);
static void dawn_shared_box_release(dawn_shared_box *box);
static dawn_shared_handle *dawn_shared_wrap_owned_box(dawn_shared_box *box);
static void dawn_tchan_acquire(dawn_tchan *tc);
static void dawn_tchan_release(dawn_tchan *tc);
static dawn_tchan_handle *dawn_tchan_wrap_owned(dawn_tchan *tc);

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

  dawn_shared_tables_cleanup();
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
  bool want_read = (c->count > 0 || c->closed);
  bool want_write = (c->closed || c->cap == 0 || c->count < c->cap);
  dawn_notify_pair_sync_locked(&c->notify, want_read, want_write);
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
    dawn_notify_pair_destroy(&c->notify);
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
  dawn_notify_pair_reset(&c->notify);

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

dawn_adt *dawn_io_domain_chan_watch(int64_t handle, bool for_write) {
#if defined(__linux__) || defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__)
  dawn_chan *c = NULL;
  int rc = dawn_chan_acquire(handle, &c);
  if (rc != 0) return dawn_dom_handle_err("domain.chan_watch", "Channel", rc);
  pthread_mutex_lock(&c->mu);
  bool want_read = (c->count > 0 || c->closed);
  bool want_write = (c->closed || c->cap == 0 || c->count < c->cap);
  int err = 0;
  int dup_fd = dawn_notify_pair_dup_locked(&c->notify, for_write, want_read, want_write, &err);
  pthread_mutex_unlock(&c->mu);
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
                             "domain.chan_watch: channel watch requires Linux, macOS, or BSD");
#endif
}

/* ---- Share-nothing Domain spawn / join & wire capture deep-copy ---- */

static void dawn_shared_box_acquire(dawn_shared_box *box);
static void dawn_shared_box_release(dawn_shared_box *box);
static dawn_shared_handle *dawn_shared_wrap_owned_box(dawn_shared_box *box);
static void dawn_tchan_acquire(dawn_tchan *tc);
static void dawn_tchan_release(dawn_tchan *tc);
static dawn_tchan_handle *dawn_tchan_wrap_owned(dawn_tchan *tc);

static void dawn_dom_wire_free(dawn_dom_wire *w) {
  if (w == NULL) return;
  if (w->kind == DAWN_WIRE_STR || w->kind == DAWN_WIRE_BYTES ||
      w->kind == DAWN_WIRE_BYTES_VIEW) {
    dawn_sys_free(w->data);
  } else if (w->kind == DAWN_WIRE_SHARED) {
    dawn_shared_box_release((dawn_shared_box *)w->raw.p);
  } else if (w->kind == DAWN_WIRE_TCHAN) {
    dawn_tchan_release((dawn_tchan *)w->raw.p);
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
static int dawn_dom_wire_pack_ptr_shaped(void *p, const dawn_shape *shape,
                                         int depth, dawn_dom_wire *out) {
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
  if (h->kind == DAWN_K_SHARED) {
    dawn_shared_handle *sh = (dawn_shared_handle *)p;
    if (sh->box == NULL) return 1;
    dawn_shared_box_acquire(sh->box);
    out->kind = DAWN_WIRE_SHARED;
    out->raw.p = sh->box;
    return 0;
  }
  if (h->kind == DAWN_K_TCHAN) {
    dawn_tchan_handle *tc = (dawn_tchan_handle *)p;
    if (tc->ch == NULL) return 1;
    dawn_tchan_acquire(tc->ch);
    out->kind = DAWN_WIRE_TCHAN;
    out->raw.p = tc->ch;
    return 0;
  }
  if (h->rc == DAWN_IMMORTAL) {
    out->kind = DAWN_WIRE_RAW_SLOT;
    out->raw.p = p;
    return 0;
  }
  if (shape != NULL && shape->kind == DAWN_SHAPE_BYTES_VIEW && h->kind == DAWN_K_ADT) {
    dawn_adt *a = (dawn_adt *)p;
    if (a->nfields != 3 || !dawn_mask_bit(&a->ptrmask, 3, 0)) return 1;
    void *bp = a->fields[0].p;
    if (bp == NULL || dawn_is_imm(bp) || ((dawn_hdr *)bp)->kind != DAWN_K_BYTES) return 1;
    dawn_bytes *bs = (dawn_bytes *)bp;
    int64_t lo = a->fields[1].i;
    int64_t hi = a->fields[2].i;
    if (lo < 0 || hi < lo || hi > bs->len) return 1;
    int64_t vlen = hi - lo;
    unsigned char *buf = (unsigned char *)dawn_dom_wire_malloc((size_t)vlen + 1u);
    if (buf == NULL) return 3;
    if (vlen > 0) memcpy(buf, bs->p + lo, (size_t)vlen);
    buf[vlen] = 0;
    out->kind = DAWN_WIRE_BYTES_VIEW;
    out->tag = a->tag;
    out->len = vlen;
    out->data = buf;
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
          const dawn_shape *fsh = NULL;
          if (shape != NULL) {
            if (shape->kind == DAWN_SHAPE_ADT && shape->fields != NULL &&
                i < shape->nfields) {
              fsh = shape->fields[i];
            } else if (shape->kind == DAWN_SHAPE_ENUM && shape->fields != NULL &&
                       a->tag >= 0 && a->tag < shape->nfields) {
              const dawn_shape *csh = shape->fields[a->tag];
              if (csh != NULL && csh->kind == DAWN_SHAPE_ADT &&
                  csh->fields != NULL && i < csh->nfields) {
                fsh = csh->fields[i];
              }
            }
          }
          if (dawn_mask_bit(&a->ptrmask, a->nfields, i)) {
            int rc = dawn_dom_wire_pack_ptr_shaped(a->fields[i].p, fsh, depth + 1, &kids[i]);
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
      const dawn_shape *esh = (shape != NULL && shape->kind == DAWN_SHAPE_ARRAY)
                                  ? shape->elem
                                  : NULL;
      if (a->len > 0) {
        kids = (dawn_dom_wire *)dawn_dom_wire_calloc(
            (size_t)a->len, sizeof(dawn_dom_wire));
        if (kids == NULL) return 3;
        for (int64_t i = 0; i < a->len; i++) {
          int rc = dawn_dom_wire_pack_ptr_shaped(a->buf->data[i], esh, depth + 1, &kids[i]);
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

static int dawn_dom_wire_pack_ptr(void *p, int depth, dawn_dom_wire *out) {
  return dawn_dom_wire_pack_ptr_shaped(p, NULL, depth, out);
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
    case DAWN_WIRE_BYTES_VIEW: {
      unsigned char *p = (unsigned char *)dawn_alloc((size_t)w->len + 1u);
      if (w->len > 0) memcpy(p, w->data, (size_t)w->len);
      p[w->len] = 0;
      dawn_bytes *bs = dawn_bytes_of(p, w->len);
      dawn_adt *v = dawn_adt_new(w->tag, 3, UINT64_C(1));
      v->fields[0].p = bs;
      v->fields[1].i = 0;
      v->fields[2].i = w->len;
      return v;
    }
    case DAWN_WIRE_SHARED: {
      dawn_shared_box *box = (dawn_shared_box *)w->raw.p;
      dawn_shared_box_acquire(box);
      return dawn_shared_wrap_owned_box(box);
    }
    case DAWN_WIRE_TCHAN: {
      dawn_tchan *tc = (dawn_tchan *)w->raw.p;
      dawn_tchan_acquire(tc);
      return dawn_tchan_wrap_owned(tc);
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
  dawn_rt_mark_multithreaded();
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

static uint64_t dawn_dom_last_spawn_wire_bytes_val = 0;

static uint64_t dawn_dom_wire_byte_size(const dawn_dom_wire *w) {
  if (w == NULL) return 0;
  uint64_t total = (uint64_t)sizeof(dawn_dom_wire);
  switch (w->kind) {
    case DAWN_WIRE_STR:
    case DAWN_WIRE_BYTES:
    case DAWN_WIRE_BYTES_VIEW:
      if (w->len > 0) total += (uint64_t)w->len;
      return total;
    case DAWN_WIRE_ADT:
      for (int32_t i = 0; i < w->nfields; i++) {
        if (dawn_mask_bit(&w->ptrmask, w->nfields, i)) {
          total += dawn_dom_wire_byte_size(&w->children[i]);
        }
      }
      return total;
    case DAWN_WIRE_ARRAY:
      for (int64_t i = 0; i < w->len; i++) {
        total += dawn_dom_wire_byte_size(&w->children[i]);
      }
      return total;
    default:
      return total;
  }
}

uint64_t dawn_dom_last_spawn_wire_bytes(void) {
  return __atomic_load_n(&dawn_dom_last_spawn_wire_bytes_val, __ATOMIC_ACQUIRE);
}

int64_t dawn_io_domain_cpu_count(void) {
  long n = sysconf(_SC_NPROCESSORS_ONLN);
  return (n > 0) ? (int64_t)n : 1;
}

static int dawn_dom_wire_pack_ptr_with_dict(void *p, const dawn_shape *csh,
                                            const dawn_dict *dict,
                                            dawn_dom_wire *out);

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

  uint64_t spawn_wire_bytes = 0;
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
        const dawn_shape *csh =
            (entry->cap_shapes != NULL) ? entry->cap_shapes[i] : NULL;
        const dawn_dict *cdict =
            (entry->cap_dicts != NULL) ? entry->cap_dicts[i] : NULL;
        int rc = dawn_dom_wire_pack_ptr_with_dict(entry->caps[i].p, csh, cdict,
                                                  &task->caps[i]);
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
          if (rc == 4) {
            return dawn_io_foreign_err(
                "domain.rtti_resolve_failed",
                "domain.spawn: failed to resolve dynamic RTTI shape for generic capture");
          }
          return dawn_io_foreign_err(
              "domain.unsendable_capture",
              "domain.spawn: closure captures an unsendable value (closure, mutable buffer, or continuation)");
        }
        spawn_wire_bytes += dawn_dom_wire_byte_size(&task->caps[i]);
      } else {
        task->caps[i].kind = DAWN_WIRE_RAW_SLOT;
        task->caps[i].raw = entry->caps[i];
      }
      packed = i + 1;
    }
  }
  __atomic_store_n(&dawn_dom_last_spawn_wire_bytes_val, spawn_wire_bytes,
                   __ATOMIC_RELEASE);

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
  dawn_rt_mark_multithreaded();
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

/* ---- Wave 2 R4: std/shared compact snapshot image & typed channel -------
 *
 * Implements:
 * 1. Unforgeable full structural type-fingerprint descriptors (never hash-only;
 *    distinguishes distinct opaque nominal types sharing identical layouts).
 * 2. 64-bit checked atomic reference ledger for `dawn_shared_box` and
 *    `dawn_tchan` (forbids 0->1 resurrection, overflow, and underflow; final
 *    release deallocates exactly once with ACQ_REL).
 * 3. Bounded iterative worklist + visited-table compact copier:
 *    - Zero C stack recursion and O(V+E) time/space (zero exponential DAG blowup).
 *    - Gray-node cycle detection (`DAWN_SHARED_ERR_CYCLE`).
 *    - Ordinary visited keys: `(ptr, logical_len, 0, repr)`; `BytesView` keys:
 *      strictly `(backing_ptr, lo, hi, REPR_BYTES_VIEW)` copying only `[lo, hi)`.
 *    - Deterministic logical `max_bytes`/`max_nodes`/`max_edges`/`max_depth`
 *      budgeting independent of physical pointer sharing via post-order
 *      memoized logical subtree costs.
 *    - `dawn_array` copies only valid prefix `[0, len)`, ignoring `[len, high)`.
 * 4. Linear post-order pure-private materialization (`dawn_shared_get`) with
 *    zero pointer sharing to `dawn_shared_box`.
 * 5. Checked slot registry with permanent slot retirement on generation
 *    exhaustion (never wraps `gen` back through 0 or 1).
 * 6. Typed MPMC channel (`dawn_tchan`) with per-slot type fingerprints and
 *    head-preserving `TypeMismatch` refusal. */

typedef struct {
  char *module_id;
  char *type_name;
  char *type_args_sig;
  char *layout_sig;
  uint32_t version;
  bool is_opaque;
} dawn_type_desc_owned;

static const char *dawn_td_nz(const char *s) { return s != NULL ? s : ""; }

bool dawn_type_desc_eq(const dawn_type_desc *a, const dawn_type_desc *b) {
  if (a == NULL || b == NULL) return false;
  if (a->version != b->version || a->is_opaque != b->is_opaque) return false;
  return strcmp(dawn_td_nz(a->module_id), dawn_td_nz(b->module_id)) == 0 &&
         strcmp(dawn_td_nz(a->type_name), dawn_td_nz(b->type_name)) == 0 &&
         strcmp(dawn_td_nz(a->type_args_sig), dawn_td_nz(b->type_args_sig)) == 0 &&
         strcmp(dawn_td_nz(a->layout_sig), dawn_td_nz(b->layout_sig)) == 0;
}

static bool dawn_type_desc_owned_eq(const dawn_type_desc_owned *o,
                                    const dawn_type_desc *d) {
  if (o == NULL || d == NULL) return false;
  dawn_type_desc view = {
    .module_id = o->module_id,
    .type_name = o->type_name,
    .type_args_sig = o->type_args_sig,
    .layout_sig = o->layout_sig,
    .version = o->version,
    .is_opaque = o->is_opaque
  };
  return dawn_type_desc_eq(&view, d);
}

static bool dawn_type_desc_owned_eq_owned(const dawn_type_desc_owned *a,
                                          const dawn_type_desc_owned *b) {
  if (a == NULL || b == NULL) return false;
  dawn_type_desc va = {
    a->module_id, a->type_name, a->type_args_sig, a->layout_sig,
    a->version, a->is_opaque
  };
  dawn_type_desc vb = {
    b->module_id, b->type_name, b->type_args_sig, b->layout_sig,
    b->version, b->is_opaque
  };
  return dawn_type_desc_eq(&va, &vb);
}

static void dawn_type_desc_owned_destroy(dawn_type_desc_owned *o) {
  dawn_sys_free(o->module_id);
  dawn_sys_free(o->type_name);
  dawn_sys_free(o->type_args_sig);
  dawn_sys_free(o->layout_sig);
  memset(o, 0, sizeof *o);
}

static bool dawn_type_desc_owned_copy(dawn_type_desc_owned *dst,
                                      const dawn_type_desc *src) {
  memset(dst, 0, sizeof *dst);
  if (src == NULL || src->module_id == NULL || src->type_name == NULL) {
    return false;
  }
  const char *ta = dawn_td_nz(src->type_args_sig);
  const char *ls = dawn_td_nz(src->layout_sig);
  dst->module_id = dawn_sys_strdup_n(src->module_id, strlen(src->module_id));
  dst->type_name = dawn_sys_strdup_n(src->type_name, strlen(src->type_name));
  dst->type_args_sig = dawn_sys_strdup_n(ta, strlen(ta));
  dst->layout_sig = dawn_sys_strdup_n(ls, strlen(ls));
  dst->version = src->version;
  dst->is_opaque = src->is_opaque;
  if (dst->module_id == NULL || dst->type_name == NULL ||
      dst->type_args_sig == NULL || dst->layout_sig == NULL) {
    dawn_type_desc_owned_destroy(dst);
    return false;
  }
  return true;
}

static bool dawn_type_desc_owned_clone(dawn_type_desc_owned *dst,
                                       const dawn_type_desc_owned *src) {
  dawn_type_desc view = {
    src->module_id, src->type_name, src->type_args_sig, src->layout_sig,
    src->version, src->is_opaque
  };
  return dawn_type_desc_owned_copy(dst, &view);
}

dawn_shared_limits dawn_shared_default_limits(void) {
  dawn_shared_limits lim = {
    .max_bytes = DAWN_SHARED_DEFAULT_MAX_BYTES,
    .max_depth = DAWN_SHARED_DEFAULT_MAX_DEPTH,
    .max_nodes = DAWN_SHARED_DEFAULT_MAX_NODES,
    .max_edges = DAWN_SHARED_DEFAULT_MAX_EDGES,
    .max_phys_bytes = 0
  };
  return lim;
}

/* ---- Compact relative-offset image format ---- */

#define DAWN_IMG_MAGIC 0x44575348u /* "DWSH" */
#define DAWN_IMG_VERSION 1u

enum {
  DAWN_IMG_STR = 1,
  DAWN_IMG_BYTES = 2,
  DAWN_IMG_BOX = 3,
  DAWN_IMG_ADT = 4,
  DAWN_IMG_ARRAY = 5,
  DAWN_IMG_BYTES_VIEW = 6
};

typedef struct {
  uint8_t is_node;
  uint8_t _pad[3];
  uint32_t node_idx;
  uint64_t raw;
} dawn_img_slot;

typedef struct {
  uint32_t magic;
  uint32_t version;
  uint32_t node_count;
  uint32_t root_ref;
  uint64_t root_raw;
  uint32_t node_table_off;
  uint8_t root_is_raw;
  uint8_t _pad[3];
} dawn_img_hdr;

typedef struct {
  uint8_t kind;
  uint8_t _pad[7];
  int64_t len;
  /* Followed by (len + 1) bytes including trailing NUL. */
} dawn_img_str_hdr;

typedef struct {
  uint8_t kind;
  uint8_t _pad[3];
  int32_t tag;
  int64_t len;
  /* Followed by (len + 1) visible slice bytes including trailing NUL. */
} dawn_img_view_hdr;

typedef struct {
  uint8_t kind;
  uint8_t _pad[7];
  int64_t raw_i;
} dawn_img_box_hdr;

typedef struct {
  uint8_t kind;
  uint8_t wide;
  uint8_t _pad[2];
  int32_t tag;
  int32_t nfields;
  uint32_t mask_words;
  uint64_t narrow_mask;
  const uint64_t *wide_mask_rodata;
  /* Followed by dawn_img_slot[nfields]. */
} dawn_img_adt_hdr;

typedef struct {
  uint8_t kind;
  uint8_t _pad[3];
  int32_t len;
  /* Followed by dawn_img_slot[len]. */
} dawn_img_arr_hdr;

struct dawn_shared_box {
  uint64_t refc; /* accessed exclusively via __atomic_* */
  dawn_type_desc_owned desc;
  uint8_t *img;
  size_t img_size;
  uint64_t logical_bytes;
  uint32_t logical_nodes;
  uint32_t logical_edges;
  uint32_t node_count;
};

enum {
  DAWN_TCHAN_PAYLOAD_BOX = 1,
  DAWN_TCHAN_PAYLOAD_TCHAN = 2,
  DAWN_TCHAN_PAYLOAD_WIRE = 3
};

typedef struct {
  uint8_t payload_kind;
  dawn_type_desc_owned desc;
  dawn_shared_box *box;
  dawn_tchan *sub_chan;
  dawn_dom_wire *wire;
} dawn_tchan_item;

struct dawn_tchan {
  uint64_t refc; /* accessed exclusively via __atomic_* */
  dawn_type_desc_owned elem_desc;
  pthread_mutex_t mu;
  pthread_cond_t not_empty;
  pthread_cond_t not_full;
  dawn_tchan_item *ring;
  int64_t cap;
  int64_t buf_cap;
  int64_t head;
  int64_t count;
  bool closed;
  dawn_notify_pair notify;
};

/* Global atomic counters for runtime safety assertions. */
static uint64_t dawn_shared_live_boxes = 0;
static uint64_t dawn_shared_freed_boxes = 0;
static uint64_t dawn_shared_live_chans = 0;
static uint64_t dawn_shared_freed_chans = 0;
static uint64_t dawn_shared_live_slots = 0;
static uint64_t dawn_shared_retired_slots = 0;

/* Checked 64-bit atomic refcount operations: forbid 0->1 resurrection,
 * overflow, and underflow; final release uses ACQ_REL. */
static void dawn_shared_refc_acquire(uint64_t *refc, const char *noun) {
  uint64_t cur = __atomic_load_n(refc, __ATOMIC_RELAXED);
  for (;;) {
    if (cur == 0) {
      fprintf(stderr, "dawn: %s resurrection from refc=0\n", noun);
      abort();
    }
    if (cur == UINT64_MAX) {
      fprintf(stderr, "dawn: %s refc overflow\n", noun);
      abort();
    }
    if (__atomic_compare_exchange_n(refc, &cur, cur + 1u, false,
                                    __ATOMIC_RELAXED, __ATOMIC_RELAXED)) {
      return;
    }
  }
}

static bool dawn_shared_refc_release_is_last(uint64_t *refc, const char *noun) {
  uint64_t cur = __atomic_load_n(refc, __ATOMIC_RELAXED);
  for (;;) {
    if (cur == 0) {
      fprintf(stderr, "dawn: %s refc underflow\n", noun);
      abort();
    }
    if (__atomic_compare_exchange_n(refc, &cur, cur - 1u, false,
                                    __ATOMIC_ACQ_REL, __ATOMIC_RELAXED)) {
      return cur == 1u;
    }
  }
}

static void dawn_shared_box_acquire(dawn_shared_box *box) {
  dawn_shared_refc_acquire(&box->refc, "shared_box");
}

static void dawn_shared_box_release(dawn_shared_box *box) {
  if (box == NULL) return;
  if (dawn_shared_refc_release_is_last(&box->refc, "shared_box")) {
    dawn_sys_free(box->img);
    dawn_type_desc_owned_destroy(&box->desc);
    dawn_sys_free(box);
    __atomic_sub_fetch(&dawn_shared_live_boxes, 1u, __ATOMIC_RELAXED);
    __atomic_add_fetch(&dawn_shared_freed_boxes, 1u, __ATOMIC_RELAXED);
  }
}

static void dawn_tchan_acquire(dawn_tchan *tc) {
  dawn_shared_refc_acquire(&tc->refc, "typed_chan");
}

static void dawn_tchan_release(dawn_tchan *tc);

static void dawn_tchan_item_release(dawn_tchan_item *it) {
  if (it->payload_kind == DAWN_TCHAN_PAYLOAD_BOX && it->box != NULL) {
    dawn_shared_box_release(it->box);
    it->box = NULL;
  } else if (it->payload_kind == DAWN_TCHAN_PAYLOAD_TCHAN && it->sub_chan != NULL) {
    dawn_tchan_release(it->sub_chan);
    it->sub_chan = NULL;
  } else if (it->payload_kind == DAWN_TCHAN_PAYLOAD_WIRE && it->wire != NULL) {
    dawn_dom_wire_free(it->wire);
    dawn_sys_free(it->wire);
    it->wire = NULL;
  }
  dawn_type_desc_owned_destroy(&it->desc);
  it->payload_kind = 0;
}

static void dawn_tchan_release(dawn_tchan *tc) {
  if (tc == NULL) return;
  if (dawn_shared_refc_release_is_last(&tc->refc, "typed_chan")) {
    if (tc->ring != NULL) {
      for (int64_t i = 0; i < tc->count; i++) {
        int64_t idx = (tc->head + i) % tc->buf_cap;
        dawn_tchan_item_release(&tc->ring[idx]);
      }
      dawn_sys_free(tc->ring);
    }
    dawn_type_desc_owned_destroy(&tc->elem_desc);
    dawn_notify_pair_destroy(&tc->notify);
    pthread_mutex_destroy(&tc->mu);
    pthread_cond_destroy(&tc->not_empty);
    pthread_cond_destroy(&tc->not_full);
    dawn_sys_free(tc);
    __atomic_sub_fetch(&dawn_shared_live_chans, 1u, __ATOMIC_RELAXED);
    __atomic_add_fetch(&dawn_shared_freed_chans, 1u, __ATOMIC_RELAXED);
  }
}

static void dawn_shared_handle_dispose(void *p) {
  dawn_shared_handle *h = (dawn_shared_handle *)p;
  dawn_shared_box_release(h->box);
  h->box = NULL;
}

static void dawn_tchan_handle_dispose(void *p) {
  dawn_tchan_handle *h = (dawn_tchan_handle *)p;
  dawn_tchan_release(h->ch);
  h->ch = NULL;
}

static pthread_once_t dawn_shared_hooks_once = PTHREAD_ONCE_INIT;
static void dawn_shared_register_hooks_impl(void) {
  dawn_rt_shared_dispose_hook = dawn_shared_handle_dispose;
  dawn_rt_tchan_dispose_hook = dawn_tchan_handle_dispose;
}
static void dawn_shared_ensure_hooks(void) {
  pthread_once(&dawn_shared_hooks_once, dawn_shared_register_hooks_impl);
}

static dawn_shared_handle *dawn_shared_wrap_owned_box(dawn_shared_box *box) {
  dawn_shared_ensure_hooks();
  dawn_shared_handle *h = (dawn_shared_handle *)dawn_alloc(sizeof(dawn_shared_handle));
  dawn_hdr_init_ext(&h->h, DAWN_K_SHARED);
  h->box = box;
  return h;
}

static dawn_tchan_handle *dawn_tchan_wrap_owned(dawn_tchan *tc) {
  dawn_shared_ensure_hooks();
  dawn_tchan_handle *h = (dawn_tchan_handle *)dawn_alloc(sizeof(dawn_tchan_handle));
  dawn_hdr_init_ext(&h->h, DAWN_K_TCHAN);
  h->ch = tc;
  return h;
}

/* ---- Checked overflow-safe arithmetic & compact image builder ---- */

static bool dawn_u64_add_checked(uint64_t a, uint64_t b, uint64_t *out) {
  if (a > UINT64_MAX - b) return false;
  *out = a + b;
  return true;
}

static size_t dawn_align8(size_t n) {
  return (n + 7u) & ~(size_t)7u;
}

typedef struct {
  uintptr_t key_ptr;
  int64_t key_a;
  int64_t key_b;
  uint32_t key_repr;
  uint8_t state; /* 1=GRAY, 2=BLACK */
  uint32_t node_idx;
  uint64_t logical_bytes;
  uint64_t logical_nodes;
  uint64_t logical_edges;
  uint32_t subtree_height;
} dawn_visit_entry;

typedef struct {
  void *obj;
  const dawn_shape *shape;
  uint32_t visit_idx;
  uint32_t depth;
  uint8_t kind;
  int32_t parent_slot; /* -1 for root */
  int32_t total_children;
  int32_t next_child;
  dawn_img_slot *slots;
  uint64_t acc_bytes;
  uint64_t acc_nodes;
  uint64_t acc_edges;
  uint32_t max_child_h;
} dawn_copy_frame;

typedef struct {
  dawn_shared_limits lim;
  uint64_t phys_cap_limit;
  uint8_t *img;
  size_t img_len;
  size_t img_cap;
  uint32_t *node_offs;
  uint32_t node_count;
  uint32_t node_cap;

  /* Open-addressing hash table mapping visit key -> index into `pool` (+1). */
  uint32_t *ht_buckets;
  size_t ht_cap;
  dawn_visit_entry *pool;
  uint32_t pool_len;
  uint32_t pool_cap;

  /* Explicit iterative worklist stack. */
  dawn_copy_frame *stack;
  size_t stack_len;
  size_t stack_cap;

  /* Running deterministic logical totals across the whole graph. */
  uint64_t total_bytes;
  uint64_t total_nodes;
  uint64_t total_edges;
} dawn_freeze_ctx;

static uint64_t dawn_visit_hash(uintptr_t ptr, int64_t a, int64_t b, uint32_t repr) {
  uint64_t h = (uint64_t)ptr * UINT64_C(0x9e3779b97f4a7c15);
  h ^= (uint64_t)a * UINT64_C(0xbf58476d1ce4e5b9);
  h ^= (uint64_t)b * UINT64_C(0x94d049bb133111eb);
  h ^= (uint64_t)repr * UINT64_C(0x517cc1b727220a95);
  h ^= h >> 30;
  h *= UINT64_C(0xbf58476d1ce4e5b9);
  h ^= h >> 27;
  return h;
}

static void dawn_freeze_ctx_destroy(dawn_freeze_ctx *ctx) {
  if (ctx->stack != NULL) {
    for (size_t i = 0; i < ctx->stack_len; i++) {
      dawn_sys_free(ctx->stack[i].slots);
    }
    dawn_sys_free(ctx->stack);
  }
  dawn_sys_free(ctx->ht_buckets);
  dawn_sys_free(ctx->pool);
  dawn_sys_free(ctx->node_offs);
  dawn_sys_free(ctx->img);
  memset(ctx, 0, sizeof *ctx);
}

static dawn_shared_err dawn_freeze_reserve_img(dawn_freeze_ctx *ctx, size_t add_bytes,
                                               size_t *out_off) {
  size_t off = dawn_align8(ctx->img_len);
  if (add_bytes > SIZE_MAX - off) return DAWN_SHARED_ERR_LIMIT_EXCEEDED;
  size_t need = off + add_bytes;
  if ((uint64_t)need > ctx->phys_cap_limit) {
    return DAWN_SHARED_ERR_LIMIT_EXCEEDED;
  }
  if (need > ctx->img_cap) {
    size_t ncap = ctx->img_cap == 0 ? 256u : ctx->img_cap;
    while (ncap < need) {
      if (ncap > SIZE_MAX / 2u) {
        ncap = need;
        break;
      }
      ncap *= 2u;
    }
    if ((uint64_t)ncap > ctx->phys_cap_limit) {
      ncap = (size_t)ctx->phys_cap_limit;
    }
    uint8_t *ni = (uint8_t *)dawn_sys_realloc(ctx->img, ncap);
    if (ni == NULL) return DAWN_SHARED_ERR_OOM;
    ctx->img = ni;
    ctx->img_cap = ncap;
  }
  if (off > ctx->img_len) {
    memset(ctx->img + ctx->img_len, 0, off - ctx->img_len);
  }
  *out_off = off;
  ctx->img_len = need;
  return DAWN_SHARED_OK;
}

static dawn_shared_err dawn_freeze_record_node_off(dawn_freeze_ctx *ctx, size_t off,
                                                   uint32_t *out_idx) {
  if (off > UINT32_MAX) return DAWN_SHARED_ERR_LIMIT_EXCEEDED;
  if (ctx->node_count == ctx->node_cap) {
    uint32_t ncap = ctx->node_cap == 0 ? 32u : ctx->node_cap * 2u;
    uint32_t *no = (uint32_t *)dawn_sys_realloc(ctx->node_offs, (size_t)ncap * sizeof(uint32_t));
    if (no == NULL) return DAWN_SHARED_ERR_OOM;
    ctx->node_offs = no;
    ctx->node_cap = ncap;
  }
  uint32_t idx = ctx->node_count++;
  ctx->node_offs[idx] = (uint32_t)off;
  *out_idx = idx;
  return DAWN_SHARED_OK;
}

static bool dawn_visit_grow_ht(dawn_freeze_ctx *ctx) {
  size_t ncap = ctx->ht_cap == 0 ? 64u : ctx->ht_cap * 2u;
  uint32_t *nb = (uint32_t *)dawn_sys_calloc(ncap, sizeof(uint32_t));
  if (nb == NULL) return false;
  size_t mask = ncap - 1u;
  for (uint32_t i = 0; i < ctx->pool_len; i++) {
    dawn_visit_entry *e = &ctx->pool[i];
    size_t pos = (size_t)dawn_visit_hash(e->key_ptr, e->key_a, e->key_b, e->key_repr) & mask;
    while (nb[pos] != 0) pos = (pos + 1u) & mask;
    nb[pos] = i + 1u;
  }
  dawn_sys_free(ctx->ht_buckets);
  ctx->ht_buckets = nb;
  ctx->ht_cap = ncap;
  return true;
}

static int32_t dawn_visit_find(const dawn_freeze_ctx *ctx, uintptr_t ptr,
                               int64_t a, int64_t b, uint32_t repr) {
  if (ctx->ht_cap == 0) return -1;
  size_t mask = ctx->ht_cap - 1u;
  size_t pos = (size_t)dawn_visit_hash(ptr, a, b, repr) & mask;
  while (ctx->ht_buckets[pos] != 0) {
    uint32_t idx = ctx->ht_buckets[pos] - 1u;
    const dawn_visit_entry *e = &ctx->pool[idx];
    if (e->key_ptr == ptr && e->key_a == a && e->key_b == b && e->key_repr == repr) {
      return (int32_t)idx;
    }
    pos = (pos + 1u) & mask;
  }
  return -1;
}

static dawn_shared_err dawn_visit_insert(dawn_freeze_ctx *ctx, uintptr_t ptr,
                                         int64_t a, int64_t b, uint32_t repr,
                                         uint8_t state, uint32_t *out_idx) {
  if (ctx->ht_cap == 0 || (size_t)(ctx->pool_len + 1u) * 10u >= ctx->ht_cap * 7u) {
    if (!dawn_visit_grow_ht(ctx)) return DAWN_SHARED_ERR_OOM;
  }
  if (ctx->pool_len == ctx->pool_cap) {
    uint32_t ncap = ctx->pool_cap == 0 ? 32u : ctx->pool_cap * 2u;
    dawn_visit_entry *np = (dawn_visit_entry *)dawn_sys_realloc(
        ctx->pool, (size_t)ncap * sizeof(dawn_visit_entry));
    if (np == NULL) return DAWN_SHARED_ERR_OOM;
    ctx->pool = np;
    ctx->pool_cap = ncap;
  }
  uint32_t idx = ctx->pool_len++;
  dawn_visit_entry *e = &ctx->pool[idx];
  memset(e, 0, sizeof *e);
  e->key_ptr = ptr;
  e->key_a = a;
  e->key_b = b;
  e->key_repr = repr;
  e->state = state;
  size_t mask = ctx->ht_cap - 1u;
  size_t pos = (size_t)dawn_visit_hash(ptr, a, b, repr) & mask;
  while (ctx->ht_buckets[pos] != 0) pos = (pos + 1u) & mask;
  ctx->ht_buckets[pos] = idx + 1u;
  *out_idx = idx;
  return DAWN_SHARED_OK;
}

static dawn_shared_err dawn_freeze_charge(dawn_freeze_ctx *ctx,
                                          uint64_t add_bytes,
                                          uint64_t add_nodes,
                                          uint64_t add_edges) {
  uint64_t nb, nn, ne;
  if (!dawn_u64_add_checked(ctx->total_bytes, add_bytes, &nb) ||
      nb > ctx->lim.max_bytes) {
    return DAWN_SHARED_ERR_LIMIT_EXCEEDED;
  }
  if (!dawn_u64_add_checked(ctx->total_nodes, add_nodes, &nn) ||
      nn > (uint64_t)ctx->lim.max_nodes) {
    return DAWN_SHARED_ERR_LIMIT_EXCEEDED;
  }
  if (!dawn_u64_add_checked(ctx->total_edges, add_edges, &ne) ||
      ne > (uint64_t)ctx->lim.max_edges) {
    return DAWN_SHARED_ERR_LIMIT_EXCEEDED;
  }
  ctx->total_bytes = nb;
  ctx->total_nodes = nn;
  ctx->total_edges = ne;
  return DAWN_SHARED_OK;
}

static dawn_shared_err dawn_freeze_push_frame(dawn_freeze_ctx *ctx,
                                              const dawn_copy_frame *f) {
  if (ctx->stack_len == ctx->stack_cap) {
    size_t ncap = ctx->stack_cap == 0 ? 32u : ctx->stack_cap * 2u;
    dawn_copy_frame *ns = (dawn_copy_frame *)dawn_sys_realloc(
        ctx->stack, ncap * sizeof(dawn_copy_frame));
    if (ns == NULL) return DAWN_SHARED_ERR_OOM;
    ctx->stack = ns;
    ctx->stack_cap = ncap;
  }
  ctx->stack[ctx->stack_len++] = *f;
  return DAWN_SHARED_OK;
}

/* Visit one non-NULL, non-immediate heap pointer.
 * Returns:
 *   DAWN_SHARED_OK with *out_pushed == true  -> compound frame pushed onto stack
 *   DAWN_SHARED_OK with *out_pushed == false -> resolved immediately in *out_node_idx
 *                                               and *out_visit_idx
 *   error code on cycle / limit / unsendable / invalid view / OOM. */
static dawn_shared_err dawn_freeze_enter_obj(dawn_freeze_ctx *ctx,
                                             void *obj,
                                             const dawn_shape *shape,
                                             uint32_t depth,
                                             int32_t parent_slot,
                                             bool *out_pushed,
                                             uint32_t *out_node_idx,
                                             uint32_t *out_visit_idx) {
  *out_pushed = false;
  if (depth > ctx->lim.max_depth) {
    return DAWN_SHARED_ERR_LIMIT_EXCEEDED;
  }
  dawn_hdr *h = (dawn_hdr *)obj;
  if (h->kind == DAWN_K_CLO || h->kind == DAWN_K_I64BUF ||
      h->kind == DAWN_K_F64BUF || h->kind == DAWN_K_CTL ||
      h->kind == DAWN_K_ARENA || h->kind == DAWN_K_SHARED ||
      h->kind == DAWN_K_TCHAN) {
    return DAWN_SHARED_ERR_UNSENDABLE;
  }

  /* Specialize BytesView when directed by static type shape. */
  if (shape != NULL && shape->kind == DAWN_SHAPE_BYTES_VIEW) {
    if (h->kind != DAWN_K_ADT) return DAWN_SHARED_ERR_INVALID_VIEW;
    dawn_adt *a = (dawn_adt *)obj;
    if (a->nfields != 3 || a->ptrmask.narrow != UINT64_C(1)) {
      return DAWN_SHARED_ERR_INVALID_VIEW;
    }
    void *bp = a->fields[0].p;
    int64_t lo = a->fields[1].i;
    int64_t hi = a->fields[2].i;
    if (bp == NULL || dawn_is_imm(bp) || ((dawn_hdr *)bp)->kind != DAWN_K_BYTES) {
      return DAWN_SHARED_ERR_INVALID_VIEW;
    }
    dawn_bytes *bs = (dawn_bytes *)bp;
    if (lo < 0 || hi < lo || hi > bs->len) {
      return DAWN_SHARED_ERR_INVALID_VIEW;
    }
    int64_t vlen = hi - lo;
    int32_t found = dawn_visit_find(ctx, (uintptr_t)bs, lo, hi, DAWN_IMG_BYTES_VIEW);
    if (found >= 0) {
      dawn_visit_entry *e = &ctx->pool[found];
      dawn_shared_err ce = dawn_freeze_charge(ctx, e->logical_bytes, e->logical_nodes,
                                              e->logical_edges);
      if (ce != DAWN_SHARED_OK) return ce;
      *out_node_idx = e->node_idx;
      *out_visit_idx = (uint32_t)found;
      return DAWN_SHARED_OK;
    }
    uint64_t self_bytes = 24u + (uint64_t)vlen + 1u;
    dawn_shared_err ce = dawn_freeze_charge(ctx, self_bytes, 1u, 0u);
    if (ce != DAWN_SHARED_OK) return ce;
    size_t need = sizeof(dawn_img_view_hdr) + (size_t)vlen + 1u;
    size_t off = 0;
    ce = dawn_freeze_reserve_img(ctx, need, &off);
    if (ce != DAWN_SHARED_OK) return ce;
    dawn_img_view_hdr hdr = {
      .kind = DAWN_IMG_BYTES_VIEW, ._pad = {0, 0, 0}, .tag = a->tag, .len = vlen
    };
    memcpy(ctx->img + off, &hdr, sizeof hdr);
    if (vlen > 0) {
      memcpy(ctx->img + off + sizeof hdr, bs->p + lo, (size_t)vlen);
    }
    ctx->img[off + sizeof hdr + (size_t)vlen] = 0;
    uint32_t nidx = 0;
    ce = dawn_freeze_record_node_off(ctx, off, &nidx);
    if (ce != DAWN_SHARED_OK) return ce;
    uint32_t vidx = 0;
    ce = dawn_visit_insert(ctx, (uintptr_t)bs, lo, hi, DAWN_IMG_BYTES_VIEW, 2u, &vidx);
    if (ce != DAWN_SHARED_OK) return ce;
    ctx->pool[vidx].node_idx = nidx;
    ctx->pool[vidx].logical_bytes = self_bytes;
    ctx->pool[vidx].logical_nodes = 1u;
    ctx->pool[vidx].logical_edges = 0u;
    ctx->pool[vidx].subtree_height = 0u;
    *out_node_idx = nidx;
    *out_visit_idx = vidx;
    return DAWN_SHARED_OK;
  }

  switch (h->kind) {
    case DAWN_K_STR: {
      dawn_str *s = (dawn_str *)obj;
      if (s->len < 0) return DAWN_SHARED_ERR_LIMIT_EXCEEDED;
      int32_t found = dawn_visit_find(ctx, (uintptr_t)obj, 0, 0, DAWN_IMG_STR);
      if (found >= 0) {
        dawn_visit_entry *e = &ctx->pool[found];
        dawn_shared_err ce = dawn_freeze_charge(ctx, e->logical_bytes, e->logical_nodes,
                                                e->logical_edges);
        if (ce != DAWN_SHARED_OK) return ce;
        *out_node_idx = e->node_idx;
        *out_visit_idx = (uint32_t)found;
        return DAWN_SHARED_OK;
      }
      uint64_t self_bytes = 16u + (uint64_t)s->len + 1u;
      dawn_shared_err ce = dawn_freeze_charge(ctx, self_bytes, 1u, 0u);
      if (ce != DAWN_SHARED_OK) return ce;
      size_t need = sizeof(dawn_img_str_hdr) + (size_t)s->len + 1u;
      size_t off = 0;
      ce = dawn_freeze_reserve_img(ctx, need, &off);
      if (ce != DAWN_SHARED_OK) return ce;
      dawn_img_str_hdr hdr = { .kind = DAWN_IMG_STR, ._pad = {0}, .len = s->len };
      memcpy(ctx->img + off, &hdr, sizeof hdr);
      if (s->len > 0) memcpy(ctx->img + off + sizeof hdr, s->p, (size_t)s->len);
      ctx->img[off + sizeof hdr + (size_t)s->len] = 0;
      uint32_t nidx = 0;
      ce = dawn_freeze_record_node_off(ctx, off, &nidx);
      if (ce != DAWN_SHARED_OK) return ce;
      uint32_t vidx = 0;
      ce = dawn_visit_insert(ctx, (uintptr_t)obj, 0, 0, DAWN_IMG_STR, 2u, &vidx);
      if (ce != DAWN_SHARED_OK) return ce;
      ctx->pool[vidx].node_idx = nidx;
      ctx->pool[vidx].logical_bytes = self_bytes;
      ctx->pool[vidx].logical_nodes = 1u;
      ctx->pool[vidx].logical_edges = 0u;
      ctx->pool[vidx].subtree_height = 0u;
      *out_node_idx = nidx;
      *out_visit_idx = vidx;
      return DAWN_SHARED_OK;
    }
    case DAWN_K_BYTES: {
      dawn_bytes *b = (dawn_bytes *)obj;
      if (b->len < 0) return DAWN_SHARED_ERR_LIMIT_EXCEEDED;
      int32_t found = dawn_visit_find(ctx, (uintptr_t)obj, 0, 0, DAWN_IMG_BYTES);
      if (found >= 0) {
        dawn_visit_entry *e = &ctx->pool[found];
        dawn_shared_err ce = dawn_freeze_charge(ctx, e->logical_bytes, e->logical_nodes,
                                                e->logical_edges);
        if (ce != DAWN_SHARED_OK) return ce;
        *out_node_idx = e->node_idx;
        *out_visit_idx = (uint32_t)found;
        return DAWN_SHARED_OK;
      }
      uint64_t self_bytes = 16u + (uint64_t)b->len + 1u;
      dawn_shared_err ce = dawn_freeze_charge(ctx, self_bytes, 1u, 0u);
      if (ce != DAWN_SHARED_OK) return ce;
      size_t need = sizeof(dawn_img_str_hdr) + (size_t)b->len + 1u;
      size_t off = 0;
      ce = dawn_freeze_reserve_img(ctx, need, &off);
      if (ce != DAWN_SHARED_OK) return ce;
      dawn_img_str_hdr hdr = { .kind = DAWN_IMG_BYTES, ._pad = {0}, .len = b->len };
      memcpy(ctx->img + off, &hdr, sizeof hdr);
      if (b->len > 0) memcpy(ctx->img + off + sizeof hdr, b->p, (size_t)b->len);
      ctx->img[off + sizeof hdr + (size_t)b->len] = 0;
      uint32_t nidx = 0;
      ce = dawn_freeze_record_node_off(ctx, off, &nidx);
      if (ce != DAWN_SHARED_OK) return ce;
      uint32_t vidx = 0;
      ce = dawn_visit_insert(ctx, (uintptr_t)obj, 0, 0, DAWN_IMG_BYTES, 2u, &vidx);
      if (ce != DAWN_SHARED_OK) return ce;
      ctx->pool[vidx].node_idx = nidx;
      ctx->pool[vidx].logical_bytes = self_bytes;
      ctx->pool[vidx].logical_nodes = 1u;
      ctx->pool[vidx].logical_edges = 0u;
      ctx->pool[vidx].subtree_height = 0u;
      *out_node_idx = nidx;
      *out_visit_idx = vidx;
      return DAWN_SHARED_OK;
    }
    case DAWN_K_BOX: {
      dawn_box *bx = (dawn_box *)obj;
      int32_t found = dawn_visit_find(ctx, (uintptr_t)obj, 0, 0, DAWN_IMG_BOX);
      if (found >= 0) {
        dawn_visit_entry *e = &ctx->pool[found];
        dawn_shared_err ce = dawn_freeze_charge(ctx, e->logical_bytes, e->logical_nodes,
                                                e->logical_edges);
        if (ce != DAWN_SHARED_OK) return ce;
        *out_node_idx = e->node_idx;
        *out_visit_idx = (uint32_t)found;
        return DAWN_SHARED_OK;
      }
      uint64_t self_bytes = 16u;
      dawn_shared_err ce = dawn_freeze_charge(ctx, self_bytes, 1u, 0u);
      if (ce != DAWN_SHARED_OK) return ce;
      size_t off = 0;
      ce = dawn_freeze_reserve_img(ctx, sizeof(dawn_img_box_hdr), &off);
      if (ce != DAWN_SHARED_OK) return ce;
      dawn_img_box_hdr hdr = { .kind = DAWN_IMG_BOX, ._pad = {0}, .raw_i = bx->val.i };
      memcpy(ctx->img + off, &hdr, sizeof hdr);
      uint32_t nidx = 0;
      ce = dawn_freeze_record_node_off(ctx, off, &nidx);
      if (ce != DAWN_SHARED_OK) return ce;
      uint32_t vidx = 0;
      ce = dawn_visit_insert(ctx, (uintptr_t)obj, 0, 0, DAWN_IMG_BOX, 2u, &vidx);
      if (ce != DAWN_SHARED_OK) return ce;
      ctx->pool[vidx].node_idx = nidx;
      ctx->pool[vidx].logical_bytes = self_bytes;
      ctx->pool[vidx].logical_nodes = 1u;
      ctx->pool[vidx].logical_edges = 0u;
      ctx->pool[vidx].subtree_height = 0u;
      *out_node_idx = nidx;
      *out_visit_idx = vidx;
      return DAWN_SHARED_OK;
    }
    case DAWN_K_ADT: {
      dawn_adt *a = (dawn_adt *)obj;
      if (a->nfields < 0) return DAWN_SHARED_ERR_LIMIT_EXCEEDED;
      if (a->nfields > 64 && a->ptrmask.wide == NULL) {
        return DAWN_SHARED_ERR_UNSENDABLE;
      }
      int32_t found = dawn_visit_find(ctx, (uintptr_t)obj, 0, 0, DAWN_IMG_ADT);
      if (found >= 0) {
        dawn_visit_entry *e = &ctx->pool[found];
        if (e->state == 1u) return DAWN_SHARED_ERR_CYCLE;
        if (depth + e->subtree_height > ctx->lim.max_depth) {
          return DAWN_SHARED_ERR_LIMIT_EXCEEDED;
        }
        dawn_shared_err ce = dawn_freeze_charge(ctx, e->logical_bytes, e->logical_nodes,
                                                e->logical_edges);
        if (ce != DAWN_SHARED_OK) return ce;
        *out_node_idx = e->node_idx;
        *out_visit_idx = (uint32_t)found;
        return DAWN_SHARED_OK;
      }
      uint64_t self_bytes = 16u + (uint64_t)a->nfields * 8u;
      dawn_shared_err ce = dawn_freeze_charge(ctx, self_bytes, 1u, 0u);
      if (ce != DAWN_SHARED_OK) return ce;
      uint32_t vidx = 0;
      ce = dawn_visit_insert(ctx, (uintptr_t)obj, 0, 0, DAWN_IMG_ADT, 1u, &vidx);
      if (ce != DAWN_SHARED_OK) return ce;
      dawn_img_slot *slots = NULL;
      if (a->nfields > 0) {
        slots = (dawn_img_slot *)dawn_sys_calloc((size_t)a->nfields, sizeof(dawn_img_slot));
        if (slots == NULL) return DAWN_SHARED_ERR_OOM;
      }
      dawn_copy_frame f = {
        .obj = obj, .shape = shape, .visit_idx = vidx, .depth = depth,
        .kind = DAWN_IMG_ADT, .parent_slot = parent_slot,
        .total_children = a->nfields, .next_child = 0, .slots = slots,
        .acc_bytes = self_bytes, .acc_nodes = 1u, .acc_edges = 0u, .max_child_h = 0u
      };
      ce = dawn_freeze_push_frame(ctx, &f);
      if (ce != DAWN_SHARED_OK) {
        dawn_sys_free(slots);
        return ce;
      }
      *out_pushed = true;
      return DAWN_SHARED_OK;
    }
    case DAWN_K_ARRAY: {
      dawn_array *a = (dawn_array *)obj;
      if (a->len < 0 || a->len > INT32_MAX) return DAWN_SHARED_ERR_LIMIT_EXCEEDED;
      if (a->len > 0 && (a->buf == NULL || a->len > a->buf->high)) {
        return DAWN_SHARED_ERR_UNSENDABLE;
      }
      /* Key strictly by (buf_ptr, logical_len) when backed so two versions
       * sharing a buffer with different logical lengths never collide and
       * hidden tail slots [len, high) are never visited. */
      uintptr_t key_ptr = (a->buf != NULL) ? (uintptr_t)a->buf : (uintptr_t)obj;
      int32_t found = dawn_visit_find(ctx, key_ptr, a->len, 0, DAWN_IMG_ARRAY);
      if (found >= 0) {
        dawn_visit_entry *e = &ctx->pool[found];
        if (e->state == 1u) return DAWN_SHARED_ERR_CYCLE;
        if (depth + e->subtree_height > ctx->lim.max_depth) {
          return DAWN_SHARED_ERR_LIMIT_EXCEEDED;
        }
        dawn_shared_err ce = dawn_freeze_charge(ctx, e->logical_bytes, e->logical_nodes,
                                                e->logical_edges);
        if (ce != DAWN_SHARED_OK) return ce;
        *out_node_idx = e->node_idx;
        *out_visit_idx = (uint32_t)found;
        return DAWN_SHARED_OK;
      }
      uint64_t self_bytes = 16u + (uint64_t)a->len * 8u;
      dawn_shared_err ce = dawn_freeze_charge(ctx, self_bytes, 1u, 0u);
      if (ce != DAWN_SHARED_OK) return ce;
      uint32_t vidx = 0;
      ce = dawn_visit_insert(ctx, key_ptr, a->len, 0, DAWN_IMG_ARRAY, 1u, &vidx);
      if (ce != DAWN_SHARED_OK) return ce;
      dawn_img_slot *slots = NULL;
      if (a->len > 0) {
        slots = (dawn_img_slot *)dawn_sys_calloc((size_t)a->len, sizeof(dawn_img_slot));
        if (slots == NULL) return DAWN_SHARED_ERR_OOM;
      }
      dawn_copy_frame f = {
        .obj = obj, .shape = shape, .visit_idx = vidx, .depth = depth,
        .kind = DAWN_IMG_ARRAY, .parent_slot = parent_slot,
        .total_children = (int32_t)a->len, .next_child = 0, .slots = slots,
        .acc_bytes = self_bytes, .acc_nodes = 1u, .acc_edges = 0u, .max_child_h = 0u
      };
      ce = dawn_freeze_push_frame(ctx, &f);
      if (ce != DAWN_SHARED_OK) {
        dawn_sys_free(slots);
        return ce;
      }
      *out_pushed = true;
      return DAWN_SHARED_OK;
    }
    default:
      return DAWN_SHARED_ERR_UNSENDABLE;
  }
}

static dawn_shared_err dawn_freeze_emit_compound(dawn_freeze_ctx *ctx,
                                                 const dawn_copy_frame *f,
                                                 uint32_t *out_nidx) {
  if (f->kind == DAWN_IMG_ADT) {
    dawn_adt *a = (dawn_adt *)f->obj;
    bool wide = (a->nfields > 64);
    uint32_t mask_words = wide ? (uint32_t)((a->nfields + 63) / 64) : 1u;
    size_t slots_bytes = (size_t)a->nfields * sizeof(dawn_img_slot);
    size_t need = sizeof(dawn_img_adt_hdr) + slots_bytes;
    size_t off = 0;
    dawn_shared_err ce = dawn_freeze_reserve_img(ctx, need, &off);
    if (ce != DAWN_SHARED_OK) return ce;
    dawn_img_adt_hdr hdr = {
      .kind = DAWN_IMG_ADT,
      .wide = wide ? 1u : 0u,
      ._pad = {0, 0},
      .tag = a->tag,
      .nfields = a->nfields,
      .mask_words = mask_words,
      .narrow_mask = wide ? 0u : a->ptrmask.narrow,
      .wide_mask_rodata = wide ? a->ptrmask.wide : NULL
    };
    memcpy(ctx->img + off, &hdr, sizeof hdr);
    if (slots_bytes > 0) {
      memcpy(ctx->img + off + sizeof hdr, f->slots, slots_bytes);
    }
    return dawn_freeze_record_node_off(ctx, off, out_nidx);
  } else {
    size_t slots_bytes = (size_t)f->total_children * sizeof(dawn_img_slot);
    size_t need = sizeof(dawn_img_arr_hdr) + slots_bytes;
    size_t off = 0;
    dawn_shared_err ce = dawn_freeze_reserve_img(ctx, need, &off);
    if (ce != DAWN_SHARED_OK) return ce;
    dawn_img_arr_hdr hdr = {
      .kind = DAWN_IMG_ARRAY,
      ._pad = {0, 0, 0},
      .len = f->total_children
    };
    memcpy(ctx->img + off, &hdr, sizeof hdr);
    if (slots_bytes > 0) {
      memcpy(ctx->img + off + sizeof hdr, f->slots, slots_bytes);
    }
    return dawn_freeze_record_node_off(ctx, off, out_nidx);
  }
}

dawn_shared_err dawn_shared_freeze(void *value, const dawn_shape *shape,
                                   const dawn_type_desc *desc,
                                   const dawn_shared_limits *limits,
                                   dawn_shared_handle **out_handle) {
  if (out_handle == NULL || desc == NULL) return DAWN_SHARED_ERR_TYPE_MISMATCH;
  *out_handle = NULL;
  dawn_shared_limits lim = limits != NULL ? *limits : dawn_shared_default_limits();
  if (lim.max_bytes == 0) lim.max_bytes = DAWN_SHARED_DEFAULT_MAX_BYTES;
  if (lim.max_depth == 0) lim.max_depth = DAWN_SHARED_DEFAULT_MAX_DEPTH;
  if (lim.max_nodes == 0) lim.max_nodes = DAWN_SHARED_DEFAULT_MAX_NODES;
  if (lim.max_edges == 0) lim.max_edges = DAWN_SHARED_DEFAULT_MAX_EDGES;

  dawn_freeze_ctx ctx;
  memset(&ctx, 0, sizeof ctx);
  ctx.lim = lim;
  /* Physical image safety cap allows header/slot metadata overhead while
   * bounding physical RAM strictly even on adversarial inputs. */
  if (lim.max_phys_bytes > 0) {
    ctx.phys_cap_limit = lim.max_phys_bytes;
  } else {
    uint64_t mult = lim.max_bytes <= (UINT64_MAX / 4u) ? lim.max_bytes * 4u : UINT64_MAX;
    uint64_t pad = mult <= (UINT64_MAX - 65536u) ? mult + 65536u : UINT64_MAX;
    ctx.phys_cap_limit = pad;
  }

  size_t hdr_off = 0;
  dawn_shared_err err = dawn_freeze_reserve_img(&ctx, sizeof(dawn_img_hdr), &hdr_off);
  if (err != DAWN_SHARED_OK) {
    dawn_freeze_ctx_destroy(&ctx);
    return err;
  }

  bool root_is_raw = false;
  uint64_t root_raw = 0;
  uint32_t root_ref = UINT32_MAX;

  if (value == NULL || dawn_is_imm(value)) {
    root_is_raw = true;
    root_raw = (uint64_t)(uintptr_t)value;
  } else {
    bool pushed = false;
    uint32_t nidx = 0, vidx = 0;
    err = dawn_freeze_enter_obj(&ctx, value, shape, 0u, -1, &pushed, &nidx, &vidx);
    if (err != DAWN_SHARED_OK) {
      dawn_freeze_ctx_destroy(&ctx);
      return err;
    }
    if (!pushed) {
      root_ref = nidx;
    } else {
      while (ctx.stack_len > 0) {
        dawn_copy_frame *top = &ctx.stack[ctx.stack_len - 1u];
        if (top->next_child < top->total_children) {
          int32_t ci = top->next_child++;
          void *child_ptr = NULL;
          bool is_ptr = false;
          const dawn_shape *cshape = NULL;
          if (top->kind == DAWN_IMG_ADT) {
            dawn_adt *a = (dawn_adt *)top->obj;
            if (dawn_mask_bit(&a->ptrmask, a->nfields, ci)) {
              is_ptr = true;
              child_ptr = a->fields[ci].p;
              if (top->shape != NULL) {
                if (top->shape->kind == DAWN_SHAPE_ADT &&
                    top->shape->fields != NULL && ci < top->shape->nfields) {
                  cshape = top->shape->fields[ci];
                } else if (top->shape->kind == DAWN_SHAPE_ENUM &&
                           top->shape->fields != NULL &&
                           a->tag >= 0 && a->tag < top->shape->nfields) {
                  const dawn_shape *csh = top->shape->fields[a->tag];
                  if (csh != NULL && csh->kind == DAWN_SHAPE_ADT &&
                      csh->fields != NULL && ci < csh->nfields) {
                    cshape = csh->fields[ci];
                  }
                }
              }
            } else {
              top->slots[ci].is_node = 0;
              top->slots[ci].raw = (uint64_t)a->fields[ci].i;
              continue;
            }
          } else {
            dawn_array *a = (dawn_array *)top->obj;
            is_ptr = true;
            child_ptr = a->buf->data[ci];
            if (top->shape != NULL && top->shape->kind == DAWN_SHAPE_ARRAY) {
              cshape = top->shape->elem;
            }
          }
          if (!is_ptr) continue;

          /* Charge edge count (1 edge per pointer child slot). */
          err = dawn_freeze_charge(&ctx, 0u, 0u, 1u);
          if (err != DAWN_SHARED_OK) {
            dawn_freeze_ctx_destroy(&ctx);
            return err;
          }
          if (!dawn_u64_add_checked(top->acc_edges, 1u, &top->acc_edges)) {
            dawn_freeze_ctx_destroy(&ctx);
            return DAWN_SHARED_ERR_LIMIT_EXCEEDED;
          }
          if (child_ptr == NULL || dawn_is_imm(child_ptr)) {
            top->slots[ci].is_node = 0;
            top->slots[ci].raw = (uint64_t)(uintptr_t)child_ptr;
            continue;
          }
          bool cpushed = false;
          uint32_t cnidx = 0, cvidx = 0;
          uint32_t cdepth = top->depth + 1u;
          err = dawn_freeze_enter_obj(&ctx, child_ptr, cshape, cdepth, ci,
                                      &cpushed, &cnidx, &cvidx);
          if (err != DAWN_SHARED_OK) {
            dawn_freeze_ctx_destroy(&ctx);
            return err;
          }
          if (cpushed) {
            /* `top` may have been invalidated by stack realloc; resume loop on child. */
            continue;
          }
          /* Leaf or already-BLACK shared node: merge memoized subtree costs. */
          top = &ctx.stack[ctx.stack_len - 1u];
          const dawn_visit_entry *ce = &ctx.pool[cvidx];
          top->slots[ci].is_node = 1;
          top->slots[ci].node_idx = cnidx;
          if (!dawn_u64_add_checked(top->acc_bytes, ce->logical_bytes, &top->acc_bytes) ||
              !dawn_u64_add_checked(top->acc_nodes, ce->logical_nodes, &top->acc_nodes) ||
              !dawn_u64_add_checked(top->acc_edges, ce->logical_edges, &top->acc_edges)) {
            dawn_freeze_ctx_destroy(&ctx);
            return DAWN_SHARED_ERR_LIMIT_EXCEEDED;
          }
          uint32_t ch = ce->subtree_height + 1u;
          if (ch > top->max_child_h) top->max_child_h = ch;
        } else {
          /* All children done: finalize node into image and mark BLACK. */
          uint32_t my_nidx = 0;
          err = dawn_freeze_emit_compound(&ctx, top, &my_nidx);
          if (err != DAWN_SHARED_OK) {
            dawn_freeze_ctx_destroy(&ctx);
            return err;
          }
          dawn_visit_entry *me = &ctx.pool[top->visit_idx];
          me->state = 2u;
          me->node_idx = my_nidx;
          me->logical_bytes = top->acc_bytes;
          me->logical_nodes = top->acc_nodes;
          me->logical_edges = top->acc_edges;
          me->subtree_height = top->max_child_h;

          int32_t pslot = top->parent_slot;
          uint64_t my_b = top->acc_bytes;
          uint64_t my_n = top->acc_nodes;
          uint64_t my_e = top->acc_edges;
          uint32_t my_h = top->max_child_h;

          dawn_sys_free(top->slots);
          ctx.stack_len--;

          if (ctx.stack_len == 0) {
            root_ref = my_nidx;
          } else {
            dawn_copy_frame *par = &ctx.stack[ctx.stack_len - 1u];
            par->slots[pslot].is_node = 1;
            par->slots[pslot].node_idx = my_nidx;
            if (!dawn_u64_add_checked(par->acc_bytes, my_b, &par->acc_bytes) ||
                !dawn_u64_add_checked(par->acc_nodes, my_n, &par->acc_nodes) ||
                !dawn_u64_add_checked(par->acc_edges, my_e, &par->acc_edges)) {
              dawn_freeze_ctx_destroy(&ctx);
              return DAWN_SHARED_ERR_LIMIT_EXCEEDED;
            }
            uint32_t ch = my_h + 1u;
            if (ch > par->max_child_h) par->max_child_h = ch;
          }
        }
      }
    }
  }

  /* Append node offset table at end of image and write header. */
  size_t tbl_off = 0;
  size_t tbl_bytes = (size_t)ctx.node_count * sizeof(uint32_t);
  err = dawn_freeze_reserve_img(&ctx, tbl_bytes, &tbl_off);
  if (err != DAWN_SHARED_OK || tbl_off > UINT32_MAX) {
    dawn_freeze_ctx_destroy(&ctx);
    return (err != DAWN_SHARED_OK) ? err : DAWN_SHARED_ERR_LIMIT_EXCEEDED;
  }
  if (tbl_bytes > 0) {
    memcpy(ctx.img + tbl_off, ctx.node_offs, tbl_bytes);
  }
  dawn_img_hdr ihdr = {
    .magic = DAWN_IMG_MAGIC,
    .version = DAWN_IMG_VERSION,
    .node_count = ctx.node_count,
    .root_ref = root_ref,
    .root_raw = root_raw,
    .node_table_off = (uint32_t)tbl_off,
    .root_is_raw = root_is_raw ? 1u : 0u,
    ._pad = {0, 0, 0}
  };
  memcpy(ctx.img, &ihdr, sizeof ihdr);

  /* Shrink image buffer to exact final size for compact off-heap storage. */
  uint8_t *final_img = (uint8_t *)dawn_sys_malloc(ctx.img_len);
  if (final_img == NULL) {
    dawn_freeze_ctx_destroy(&ctx);
    return DAWN_SHARED_ERR_OOM;
  }
  memcpy(final_img, ctx.img, ctx.img_len);

  dawn_shared_box *box = (dawn_shared_box *)dawn_sys_calloc(1u, sizeof(dawn_shared_box));
  if (box == NULL) {
    dawn_sys_free(final_img);
    dawn_freeze_ctx_destroy(&ctx);
    return DAWN_SHARED_ERR_OOM;
  }
  if (!dawn_type_desc_owned_copy(&box->desc, desc)) {
    dawn_sys_free(box);
    dawn_sys_free(final_img);
    dawn_freeze_ctx_destroy(&ctx);
    return DAWN_SHARED_ERR_OOM;
  }
  __atomic_store_n(&box->refc, 1u, __ATOMIC_RELEASE);
  box->img = final_img;
  box->img_size = ctx.img_len;
  box->logical_bytes = ctx.total_bytes;
  box->logical_nodes = (uint32_t)ctx.total_nodes;
  box->logical_edges = (uint32_t)ctx.total_edges;
  box->node_count = ctx.node_count;

  dawn_freeze_ctx_destroy(&ctx);
  __atomic_add_fetch(&dawn_shared_live_boxes, 1u, __ATOMIC_RELAXED);
  *out_handle = dawn_shared_wrap_owned_box(box);
  return DAWN_SHARED_OK;
}

/* Linear post-order pure-private materialization into caller domain's private
 * heap. Shares ZERO pointers with `dawn_shared_box`. */
dawn_shared_err dawn_shared_get(const dawn_shared_handle *handle,
                                const dawn_type_desc *expect_desc,
                                void **out_value) {
  if (out_value == NULL) return DAWN_SHARED_ERR_TYPE_MISMATCH;
  *out_value = NULL;
  if (handle == NULL || handle->h.kind != DAWN_K_SHARED || handle->box == NULL) {
    return DAWN_SHARED_ERR_TYPE_MISMATCH;
  }
  dawn_shared_box *box = handle->box;
  dawn_shared_box_acquire(box);

  if (expect_desc != NULL && !dawn_type_desc_owned_eq(&box->desc, expect_desc)) {
    dawn_shared_box_release(box);
    return DAWN_SHARED_ERR_TYPE_MISMATCH;
  }

  dawn_img_hdr ihdr;
  memcpy(&ihdr, box->img, sizeof ihdr);
  if (ihdr.magic != DAWN_IMG_MAGIC || ihdr.version != DAWN_IMG_VERSION) {
    dawn_shared_box_release(box);
    return DAWN_SHARED_ERR_TYPE_MISMATCH;
  }
  if (ihdr.root_is_raw) {
    *out_value = (void *)(uintptr_t)ihdr.root_raw;
    dawn_shared_box_release(box);
    return DAWN_SHARED_OK;
  }

  uint32_t n = ihdr.node_count;
  const uint32_t *offs = (const uint32_t *)(box->img + ihdr.node_table_off);
  void **mat = (void **)dawn_sys_calloc(n, sizeof(void *));
  if (mat == NULL) {
    dawn_shared_box_release(box);
    return DAWN_SHARED_ERR_OOM;
  }

  for (uint32_t idx = 0; idx < n; idx++) {
    const uint8_t *np = box->img + offs[idx];
    uint8_t kind = np[0];
    switch (kind) {
      case DAWN_IMG_STR: {
        dawn_img_str_hdr sh;
        memcpy(&sh, np, sizeof sh);
        /* Always allocate a fresh private string (even for len == 0) so zero
         * pointers ever refer into the shared box. */
        dawn_str *s = dawn_str_new(sh.len);
        if (sh.len > 0) memcpy(dawn_str_data(s), np + sizeof sh, (size_t)sh.len);
        dawn_str_data(s)[sh.len] = '\0';
        mat[idx] = s;
        break;
      }
      case DAWN_IMG_BYTES: {
        dawn_img_str_hdr bh;
        memcpy(&bh, np, sizeof bh);
        unsigned char *buf = (unsigned char *)dawn_alloc((size_t)bh.len + 1u);
        if (bh.len > 0) memcpy(buf, np + sizeof bh, (size_t)bh.len);
        buf[bh.len] = 0;
        mat[idx] = dawn_bytes_of(buf, bh.len);
        break;
      }
      case DAWN_IMG_BYTES_VIEW: {
        dawn_img_view_hdr vh;
        memcpy(&vh, np, sizeof vh);
        unsigned char *buf = (unsigned char *)dawn_alloc((size_t)vh.len + 1u);
        if (vh.len > 0) memcpy(buf, np + sizeof vh, (size_t)vh.len);
        buf[vh.len] = 0;
        dawn_bytes *bs = dawn_bytes_of(buf, vh.len);
        dawn_adt *v = dawn_adt_new(vh.tag, 3, UINT64_C(1));
        v->fields[0].p = bs;
        v->fields[1].i = 0;      /* lo reset to 0 */
        v->fields[2].i = vh.len; /* hi = visible slice length */
        mat[idx] = v;
        break;
      }
      case DAWN_IMG_BOX: {
        dawn_img_box_hdr bxh;
        memcpy(&bxh, np, sizeof bxh);
        mat[idx] = dawn_box_int_heap(bxh.raw_i);
        break;
      }
      case DAWN_IMG_ADT: {
        dawn_img_adt_hdr ah;
        memcpy(&ah, np, sizeof ah);
        const dawn_img_slot *slots = (const dawn_img_slot *)(np + sizeof ah);
        dawn_adt *a = ah.wide
            ? dawn_adt_new_wide(ah.tag, ah.nfields, ah.wide_mask_rodata)
            : dawn_adt_new(ah.tag, ah.nfields, ah.narrow_mask);
        for (int32_t i = 0; i < ah.nfields; i++) {
          if (slots[i].is_node) {
            a->fields[i].p = dawn_dup(mat[slots[i].node_idx]);
          } else {
            a->fields[i].i = (int64_t)slots[i].raw;
          }
        }
        mat[idx] = a;
        break;
      }
      case DAWN_IMG_ARRAY: {
        dawn_img_arr_hdr arh;
        memcpy(&arh, np, sizeof arh);
        const dawn_img_slot *slots = (const dawn_img_slot *)(np + sizeof arh);
        dawn_array *a = dawn_array_new();
        for (int32_t i = 0; i < arh.len; i++) {
          void *el = slots[i].is_node ? dawn_dup(mat[slots[i].node_idx])
                                      : (void *)(uintptr_t)slots[i].raw;
          a = dawn_array_push_own(a, el);
        }
        mat[idx] = a;
        break;
      }
      default:
        for (uint32_t j = 0; j < idx; j++) dawn_drop(mat[j]);
        dawn_sys_free(mat);
        dawn_shared_box_release(box);
        return DAWN_SHARED_ERR_TYPE_MISMATCH;
    }
  }

  void *root = dawn_dup(mat[ihdr.root_ref]);
  for (uint32_t i = 0; i < n; i++) {
    dawn_drop(mat[i]);
  }
  dawn_sys_free(mat);
  dawn_shared_box_release(box);
  *out_value = root;
  return DAWN_SHARED_OK;
}

uint64_t dawn_shared_logical_bytes(const dawn_shared_handle *handle) {
  if (handle == NULL || handle->h.kind != DAWN_K_SHARED || handle->box == NULL) {
    return 0;
  }
  return handle->box->logical_bytes;
}

size_t dawn_shared_image_bytes(const dawn_shared_handle *handle) {
  if (handle == NULL || handle->h.kind != DAWN_K_SHARED || handle->box == NULL) {
    return 0;
  }
  return handle->box->img_size;
}

uint64_t dawn_shared_box_refc(const dawn_shared_handle *handle) {
  if (handle == NULL || handle->h.kind != DAWN_K_SHARED || handle->box == NULL) {
    return 0;
  }
  return __atomic_load_n(&handle->box->refc, __ATOMIC_ACQUIRE);
}

/* ---- Checked Slot Registry with Permanent Generation-Exhaustion Retirement ---- */

typedef struct {
  dawn_shared_box *box;
  uint32_t gen;
  bool active;
  bool retired;
} dawn_shared_slot;

static pthread_mutex_t dawn_shared_slot_mu = PTHREAD_MUTEX_INITIALIZER;
static dawn_shared_slot *dawn_shared_slot_table = NULL;
static uint32_t *dawn_shared_slot_free_stack = NULL;
static uint32_t dawn_shared_slot_cap = 0;
static uint32_t dawn_shared_slot_high = 0;
static uint32_t dawn_shared_slot_free_top = 0;
static uint32_t dawn_shared_slot_max = DAWN_DOM_TBL_MAX;

static void dawn_shared_tables_cleanup(void) {
  pthread_mutex_lock(&dawn_shared_slot_mu);
  if (dawn_shared_slot_table != NULL) {
    for (uint32_t i = 0; i < dawn_shared_slot_high; i++) {
      if (dawn_shared_slot_table[i].active && dawn_shared_slot_table[i].box != NULL) {
        dawn_shared_box_release(dawn_shared_slot_table[i].box);
        dawn_shared_slot_table[i].box = NULL;
        dawn_shared_slot_table[i].active = false;
        __atomic_sub_fetch(&dawn_shared_live_slots, 1u, __ATOMIC_RELAXED);
      }
    }
    dawn_sys_free(dawn_shared_slot_table);
    dawn_sys_free(dawn_shared_slot_free_stack);
    dawn_shared_slot_table = NULL;
    dawn_shared_slot_free_stack = NULL;
    dawn_shared_slot_cap = 0;
    dawn_shared_slot_high = 0;
    dawn_shared_slot_free_top = 0;
  }
  pthread_mutex_unlock(&dawn_shared_slot_mu);
}

#ifdef DAWN_DOMAIN_TEST_HOOKS
void dawn_shared_test_set_slot_gen(uint32_t idx, uint32_t gen) {
  pthread_mutex_lock(&dawn_shared_slot_mu);
  if (dawn_shared_slot_table != NULL && idx < dawn_shared_slot_high) {
    dawn_shared_slot_table[idx].gen = gen;
  }
  pthread_mutex_unlock(&dawn_shared_slot_mu);
}

void dawn_shared_test_set_max_slots(uint32_t max_slots) {
  pthread_mutex_lock(&dawn_shared_slot_mu);
  dawn_shared_slot_max = (max_slots == 0) ? DAWN_DOM_TBL_MAX : max_slots;
  pthread_mutex_unlock(&dawn_shared_slot_mu);
}

void dawn_shared_test_reset_slots(void) {
  dawn_shared_tables_cleanup();
  pthread_mutex_lock(&dawn_shared_slot_mu);
  dawn_shared_slot_max = DAWN_DOM_TBL_MAX;
  __atomic_store_n(&dawn_shared_retired_slots, 0u, __ATOMIC_RELAXED);
  pthread_mutex_unlock(&dawn_shared_slot_mu);
}
#endif

static bool dawn_shared_slot_grow_locked(void) {
  if (dawn_shared_slot_cap >= dawn_shared_slot_max) return false;
  uint32_t next_cap = (dawn_shared_slot_cap == 0) ? 16u : dawn_shared_slot_cap * 2u;
  if (next_cap > dawn_shared_slot_max) next_cap = dawn_shared_slot_max;
  dawn_shared_slot *nt = (dawn_shared_slot *)dawn_sys_realloc(
      dawn_shared_slot_table, (size_t)next_cap * sizeof(dawn_shared_slot));
  if (nt == NULL) return false;
  dawn_shared_slot_table = nt;
  uint32_t *nf = (uint32_t *)dawn_sys_realloc(
      dawn_shared_slot_free_stack, (size_t)next_cap * sizeof(uint32_t));
  if (nf == NULL) return false;
  dawn_shared_slot_free_stack = nf;
  for (uint32_t i = dawn_shared_slot_cap; i < next_cap; i++) {
    dawn_shared_slot_table[i].box = NULL;
    dawn_shared_slot_table[i].gen = 0;
    dawn_shared_slot_table[i].active = false;
    dawn_shared_slot_table[i].retired = false;
  }
  dawn_shared_slot_cap = next_cap;
  pthread_once(&dawn_dom_atexit_once, dawn_dom_register_atexit);
  return true;
}

dawn_shared_err dawn_shared_slot_register(const dawn_shared_handle *handle,
                                          int64_t *out_slot_handle) {
  if (out_slot_handle == NULL || handle == NULL ||
      handle->h.kind != DAWN_K_SHARED || handle->box == NULL) {
    return DAWN_SHARED_ERR_TYPE_MISMATCH;
  }
  *out_slot_handle = 0;
  pthread_mutex_lock(&dawn_shared_slot_mu);
  uint32_t idx = UINT32_MAX;
  while (dawn_shared_slot_free_top > 0) {
    uint32_t cand = dawn_shared_slot_free_stack[--dawn_shared_slot_free_top];
    if (!dawn_shared_slot_table[cand].retired &&
        dawn_shared_slot_table[cand].gen < UINT32_MAX) {
      idx = cand;
      break;
    }
  }
  if (idx == UINT32_MAX) {
    if (dawn_shared_slot_high >= dawn_shared_slot_cap && !dawn_shared_slot_grow_locked()) {
      pthread_mutex_unlock(&dawn_shared_slot_mu);
      return DAWN_SHARED_ERR_SLOT_EXHAUSTED;
    }
    if (dawn_shared_slot_high >= dawn_shared_slot_max) {
      pthread_mutex_unlock(&dawn_shared_slot_mu);
      return DAWN_SHARED_ERR_SLOT_EXHAUSTED;
    }
    idx = dawn_shared_slot_high++;
  }
  dawn_shared_slot *s = &dawn_shared_slot_table[idx];
  /* Checked per-slot generation increment: never wraps past UINT32_MAX. */
  if (s->retired || s->gen == UINT32_MAX) {
    s->retired = true;
    pthread_mutex_unlock(&dawn_shared_slot_mu);
    return DAWN_SHARED_ERR_SLOT_EXHAUSTED;
  }
  s->gen++;
  dawn_shared_box_acquire(handle->box);
  s->box = handle->box;
  s->active = true;
  uint32_t gen = s->gen;
  __atomic_add_fetch(&dawn_shared_live_slots, 1u, __ATOMIC_RELAXED);
  pthread_mutex_unlock(&dawn_shared_slot_mu);
  *out_slot_handle = (int64_t)(((uint64_t)idx << 32) | (uint64_t)gen);
  return DAWN_SHARED_OK;
}

dawn_shared_err dawn_shared_slot_acquire(int64_t slot_handle,
                                         const dawn_type_desc *expect_desc,
                                         dawn_shared_handle **out_handle) {
  if (out_handle == NULL || slot_handle <= 0) return DAWN_SHARED_ERR_TYPE_MISMATCH;
  *out_handle = NULL;
  uint64_t u = (uint64_t)slot_handle;
  uint32_t idx = (uint32_t)(u >> 32);
  uint32_t gen = (uint32_t)(u & 0xFFFFFFFFu);
  if (gen == 0) return DAWN_SHARED_ERR_CLOSED;

  /* Verify generation & type AND acquire stable box pointer strictly inside
   * the table lock; never retain a slot address across unlock. */
  pthread_mutex_lock(&dawn_shared_slot_mu);
  if (dawn_shared_slot_table == NULL || idx >= dawn_shared_slot_high) {
    pthread_mutex_unlock(&dawn_shared_slot_mu);
    return DAWN_SHARED_ERR_CLOSED;
  }
  dawn_shared_slot *s = &dawn_shared_slot_table[idx];
  if (!s->active || s->gen != gen || s->box == NULL) {
    pthread_mutex_unlock(&dawn_shared_slot_mu);
    return DAWN_SHARED_ERR_CLOSED;
  }
  if (expect_desc != NULL && !dawn_type_desc_owned_eq(&s->box->desc, expect_desc)) {
    pthread_mutex_unlock(&dawn_shared_slot_mu);
    return DAWN_SHARED_ERR_TYPE_MISMATCH;
  }
  dawn_shared_box *box = s->box;
  dawn_shared_box_acquire(box);
  pthread_mutex_unlock(&dawn_shared_slot_mu);

  *out_handle = dawn_shared_wrap_owned_box(box);
  return DAWN_SHARED_OK;
}

dawn_shared_err dawn_shared_slot_release(int64_t slot_handle) {
  if (slot_handle <= 0) return DAWN_SHARED_ERR_CLOSED;
  uint64_t u = (uint64_t)slot_handle;
  uint32_t idx = (uint32_t)(u >> 32);
  uint32_t gen = (uint32_t)(u & 0xFFFFFFFFu);
  if (gen == 0) return DAWN_SHARED_ERR_CLOSED;

  dawn_shared_box *box = NULL;
  pthread_mutex_lock(&dawn_shared_slot_mu);
  if (dawn_shared_slot_table == NULL || idx >= dawn_shared_slot_high) {
    pthread_mutex_unlock(&dawn_shared_slot_mu);
    return DAWN_SHARED_ERR_CLOSED;
  }
  dawn_shared_slot *s = &dawn_shared_slot_table[idx];
  if (!s->active || s->gen != gen || s->box == NULL) {
    pthread_mutex_unlock(&dawn_shared_slot_mu);
    return DAWN_SHARED_ERR_CLOSED;
  }
  box = s->box;
  s->box = NULL;
  s->active = false;
  __atomic_sub_fetch(&dawn_shared_live_slots, 1u, __ATOMIC_RELAXED);
  if (s->gen == UINT32_MAX) {
    /* Permanently retire slot on generation exhaustion; never reuse or wrap. */
    s->retired = true;
    __atomic_add_fetch(&dawn_shared_retired_slots, 1u, __ATOMIC_RELAXED);
  } else {
    dawn_shared_slot_free_stack[dawn_shared_slot_free_top++] = idx;
  }
  pthread_mutex_unlock(&dawn_shared_slot_mu);

  dawn_shared_box_release(box);
  return DAWN_SHARED_OK;
}

static void dawn_tchan_sync_notify_locked(dawn_tchan *tc) {
  bool want_read = (tc->count > 0 || tc->closed);
  bool want_write = (tc->closed || tc->cap == 0 || tc->count < tc->cap);
  dawn_notify_pair_sync_locked(&tc->notify, want_read, want_write);
}

/* ---- Typed MPMC Channel (`dawn_tchan`) ---- */

dawn_shared_err dawn_tchan_new(const dawn_type_desc *elem_desc, int64_t cap,
                               dawn_tchan_handle **out_chan) {
  if (out_chan == NULL || elem_desc == NULL || cap < 0) {
    return DAWN_SHARED_ERR_TYPE_MISMATCH;
  }
  *out_chan = NULL;
  dawn_tchan *tc = (dawn_tchan *)dawn_sys_calloc(1u, sizeof(dawn_tchan));
  if (tc == NULL) return DAWN_SHARED_ERR_OOM;
  if (!dawn_type_desc_owned_copy(&tc->elem_desc, elem_desc)) {
    dawn_sys_free(tc);
    return DAWN_SHARED_ERR_OOM;
  }
  int64_t init_cap = (cap > 0) ? cap : 16;
  tc->ring = (dawn_tchan_item *)dawn_sys_calloc((size_t)init_cap, sizeof(dawn_tchan_item));
  if (tc->ring == NULL) {
    dawn_type_desc_owned_destroy(&tc->elem_desc);
    dawn_sys_free(tc);
    return DAWN_SHARED_ERR_OOM;
  }
  __atomic_store_n(&tc->refc, 1u, __ATOMIC_RELEASE);
  pthread_mutex_init(&tc->mu, NULL);
  pthread_cond_init(&tc->not_empty, NULL);
  pthread_cond_init(&tc->not_full, NULL);
  tc->cap = cap;
  tc->buf_cap = init_cap;
  tc->head = 0;
  tc->count = 0;
  tc->closed = false;
  dawn_notify_pair_reset(&tc->notify);
  __atomic_add_fetch(&dawn_shared_live_chans, 1u, __ATOMIC_RELAXED);
  *out_chan = dawn_tchan_wrap_owned(tc);
  return DAWN_SHARED_OK;
}

dawn_tchan_handle *dawn_tchan_clone(const dawn_tchan_handle *ch) {
  if (ch == NULL || ch->h.kind != DAWN_K_TCHAN || ch->ch == NULL) return NULL;
  dawn_tchan_acquire(ch->ch);
  return dawn_tchan_wrap_owned(ch->ch);
}

dawn_shared_err dawn_tchan_close(const dawn_tchan_handle *ch) {
  if (ch == NULL || ch->h.kind != DAWN_K_TCHAN || ch->ch == NULL) {
    return DAWN_SHARED_ERR_CLOSED;
  }
  dawn_tchan *tc = ch->ch;
  dawn_tchan_acquire(tc);
  pthread_mutex_lock(&tc->mu);
  tc->closed = true;
  dawn_tchan_sync_notify_locked(tc);
  pthread_cond_broadcast(&tc->not_empty);
  pthread_cond_broadcast(&tc->not_full);
  pthread_mutex_unlock(&tc->mu);
  dawn_tchan_release(tc);
  return DAWN_SHARED_OK;
}

static bool dawn_tchan_grow_ring_locked(dawn_tchan *tc) {
  int64_t ncap = tc->buf_cap * 2;
  dawn_tchan_item *nr =
      (dawn_tchan_item *)dawn_sys_calloc((size_t)ncap, sizeof(dawn_tchan_item));
  if (nr == NULL) return false;
  for (int64_t i = 0; i < tc->count; i++) {
    nr[i] = tc->ring[(tc->head + i) % tc->buf_cap];
  }
  dawn_sys_free(tc->ring);
  tc->ring = nr;
  tc->buf_cap = ncap;
  tc->head = 0;
  return true;
}

dawn_shared_err dawn_tchan_send_shared(const dawn_tchan_handle *ch,
                                       const dawn_shared_handle *val,
                                       bool block) {
  if (ch == NULL || ch->h.kind != DAWN_K_TCHAN || ch->ch == NULL ||
      val == NULL || val->h.kind != DAWN_K_SHARED || val->box == NULL) {
    return DAWN_SHARED_ERR_TYPE_MISMATCH;
  }
  dawn_tchan *tc = ch->ch;
  dawn_shared_box *box = val->box;
  dawn_tchan_acquire(tc);
  dawn_shared_box_acquire(box);

  if (!dawn_type_desc_owned_eq_owned(&tc->elem_desc, &box->desc)) {
    dawn_shared_box_release(box);
    dawn_tchan_release(tc);
    return DAWN_SHARED_ERR_TYPE_MISMATCH;
  }

  dawn_type_desc_owned slot_desc;
  if (!dawn_type_desc_owned_clone(&slot_desc, &box->desc)) {
    dawn_shared_box_release(box);
    dawn_tchan_release(tc);
    return DAWN_SHARED_ERR_OOM;
  }

  pthread_mutex_lock(&tc->mu);
  while (!tc->closed && tc->cap > 0 && tc->count >= tc->cap) {
    if (!block) {
      pthread_mutex_unlock(&tc->mu);
      dawn_type_desc_owned_destroy(&slot_desc);
      dawn_shared_box_release(box);
      dawn_tchan_release(tc);
      return DAWN_SHARED_ERR_FULL;
    }
    dawn_slab_before_block();
    pthread_cond_wait(&tc->not_full, &tc->mu);
  }
  if (tc->closed) {
    pthread_mutex_unlock(&tc->mu);
    dawn_type_desc_owned_destroy(&slot_desc);
    dawn_shared_box_release(box);
    dawn_tchan_release(tc);
    return DAWN_SHARED_ERR_CLOSED;
  }
  if (tc->count == tc->buf_cap && !dawn_tchan_grow_ring_locked(tc)) {
    pthread_mutex_unlock(&tc->mu);
    dawn_type_desc_owned_destroy(&slot_desc);
    dawn_shared_box_release(box);
    dawn_tchan_release(tc);
    return DAWN_SHARED_ERR_OOM;
  }
  /* Transfer our acquired `box` ref directly into the queue slot so the
   * queued message keeps `box` alive even if the producer exits first. */
  int64_t tail = (tc->head + tc->count) % tc->buf_cap;
  tc->ring[tail].payload_kind = DAWN_TCHAN_PAYLOAD_BOX;
  tc->ring[tail].desc = slot_desc;
  tc->ring[tail].box = box;
  tc->ring[tail].sub_chan = NULL;
  tc->count++;
  dawn_tchan_sync_notify_locked(tc);
  pthread_cond_signal(&tc->not_empty);
  pthread_mutex_unlock(&tc->mu);

  dawn_tchan_release(tc);
  return DAWN_SHARED_OK;
}

dawn_shared_err dawn_tchan_recv_shared(const dawn_tchan_handle *ch,
                                       const dawn_type_desc *expect_desc,
                                       bool block,
                                       dawn_shared_handle **out_handle) {
  if (out_handle == NULL || expect_desc == NULL ||
      ch == NULL || ch->h.kind != DAWN_K_TCHAN || ch->ch == NULL) {
    return DAWN_SHARED_ERR_TYPE_MISMATCH;
  }
  *out_handle = NULL;
  dawn_tchan *tc = ch->ch;
  dawn_tchan_acquire(tc);

  pthread_mutex_lock(&tc->mu);
  while (tc->count == 0 && !tc->closed) {
    if (!block) {
      pthread_mutex_unlock(&tc->mu);
      dawn_tchan_release(tc);
      return DAWN_SHARED_ERR_EMPTY;
    }
    dawn_slab_before_block();
    pthread_cond_wait(&tc->not_empty, &tc->mu);
  }
  if (tc->count == 0) {
    pthread_mutex_unlock(&tc->mu);
    dawn_tchan_release(tc);
    return DAWN_SHARED_ERR_CLOSED;
  }

  /* Peek queue head and verify full structural type fingerprint BEFORE
   * popping: on TypeMismatch, preserve queue head intact and steal 0 refs. */
  dawn_tchan_item *head_item = &tc->ring[tc->head];
  if (head_item->payload_kind != DAWN_TCHAN_PAYLOAD_BOX ||
      !dawn_type_desc_owned_eq(&head_item->desc, expect_desc)) {
    pthread_mutex_unlock(&tc->mu);
    dawn_tchan_release(tc);
    return DAWN_SHARED_ERR_TYPE_MISMATCH;
  }

  dawn_shared_box *box = head_item->box;
  dawn_type_desc_owned_destroy(&head_item->desc);
  head_item->box = NULL;
  head_item->payload_kind = 0;
  tc->head = (tc->head + 1) % tc->buf_cap;
  tc->count--;
  dawn_tchan_sync_notify_locked(tc);
  pthread_cond_signal(&tc->not_full);
  pthread_mutex_unlock(&tc->mu);

  dawn_tchan_release(tc);
  /* Transfer queue slot's owned box ref directly into caller's RC wrapper. */
  *out_handle = dawn_shared_wrap_owned_box(box);
  return DAWN_SHARED_OK;
}

dawn_shared_err dawn_tchan_send_chan(const dawn_tchan_handle *ch,
                                     const dawn_tchan_handle *val,
                                     bool block) {
  if (ch == NULL || ch->h.kind != DAWN_K_TCHAN || ch->ch == NULL ||
      val == NULL || val->h.kind != DAWN_K_TCHAN || val->ch == NULL) {
    return DAWN_SHARED_ERR_TYPE_MISMATCH;
  }
  dawn_tchan *tc = ch->ch;
  dawn_tchan *sub = val->ch;
  dawn_tchan_acquire(tc);
  dawn_tchan_acquire(sub);

  if (!dawn_type_desc_owned_eq_owned(&tc->elem_desc, &sub->elem_desc)) {
    dawn_tchan_release(sub);
    dawn_tchan_release(tc);
    return DAWN_SHARED_ERR_TYPE_MISMATCH;
  }
  dawn_type_desc_owned slot_desc;
  if (!dawn_type_desc_owned_clone(&slot_desc, &sub->elem_desc)) {
    dawn_tchan_release(sub);
    dawn_tchan_release(tc);
    return DAWN_SHARED_ERR_OOM;
  }

  pthread_mutex_lock(&tc->mu);
  while (!tc->closed && tc->cap > 0 && tc->count >= tc->cap) {
    if (!block) {
      pthread_mutex_unlock(&tc->mu);
      dawn_type_desc_owned_destroy(&slot_desc);
      dawn_tchan_release(sub);
      dawn_tchan_release(tc);
      return DAWN_SHARED_ERR_FULL;
    }
    dawn_slab_before_block();
    pthread_cond_wait(&tc->not_full, &tc->mu);
  }
  if (tc->closed) {
    pthread_mutex_unlock(&tc->mu);
    dawn_type_desc_owned_destroy(&slot_desc);
    dawn_tchan_release(sub);
    dawn_tchan_release(tc);
    return DAWN_SHARED_ERR_CLOSED;
  }
  if (tc->count == tc->buf_cap && !dawn_tchan_grow_ring_locked(tc)) {
    pthread_mutex_unlock(&tc->mu);
    dawn_type_desc_owned_destroy(&slot_desc);
    dawn_tchan_release(sub);
    dawn_tchan_release(tc);
    return DAWN_SHARED_ERR_OOM;
  }
  int64_t tail = (tc->head + tc->count) % tc->buf_cap;
  tc->ring[tail].payload_kind = DAWN_TCHAN_PAYLOAD_TCHAN;
  tc->ring[tail].desc = slot_desc;
  tc->ring[tail].box = NULL;
  tc->ring[tail].sub_chan = sub;
  tc->count++;
  dawn_tchan_sync_notify_locked(tc);
  pthread_cond_signal(&tc->not_empty);
  pthread_mutex_unlock(&tc->mu);

  dawn_tchan_release(tc);
  return DAWN_SHARED_OK;
}

dawn_shared_err dawn_tchan_recv_chan(const dawn_tchan_handle *ch,
                                     const dawn_type_desc *expect_desc,
                                     bool block,
                                     dawn_tchan_handle **out_chan) {
  if (out_chan == NULL || expect_desc == NULL ||
      ch == NULL || ch->h.kind != DAWN_K_TCHAN || ch->ch == NULL) {
    return DAWN_SHARED_ERR_TYPE_MISMATCH;
  }
  *out_chan = NULL;
  dawn_tchan *tc = ch->ch;
  dawn_tchan_acquire(tc);

  pthread_mutex_lock(&tc->mu);
  while (tc->count == 0 && !tc->closed) {
    if (!block) {
      pthread_mutex_unlock(&tc->mu);
      dawn_tchan_release(tc);
      return DAWN_SHARED_ERR_EMPTY;
    }
    dawn_slab_before_block();
    pthread_cond_wait(&tc->not_empty, &tc->mu);
  }
  if (tc->count == 0) {
    pthread_mutex_unlock(&tc->mu);
    dawn_tchan_release(tc);
    return DAWN_SHARED_ERR_CLOSED;
  }
  dawn_tchan_item *head_item = &tc->ring[tc->head];
  if (head_item->payload_kind != DAWN_TCHAN_PAYLOAD_TCHAN ||
      !dawn_type_desc_owned_eq(&head_item->desc, expect_desc)) {
    pthread_mutex_unlock(&tc->mu);
    dawn_tchan_release(tc);
    return DAWN_SHARED_ERR_TYPE_MISMATCH;
  }
  dawn_tchan *sub = head_item->sub_chan;
  dawn_type_desc_owned_destroy(&head_item->desc);
  head_item->sub_chan = NULL;
  head_item->payload_kind = 0;
  tc->head = (tc->head + 1) % tc->buf_cap;
  tc->count--;
  dawn_tchan_sync_notify_locked(tc);
  pthread_cond_signal(&tc->not_full);
  pthread_mutex_unlock(&tc->mu);

  dawn_tchan_release(tc);
  *out_chan = dawn_tchan_wrap_owned(sub);
  return DAWN_SHARED_OK;
}

void dawn_shared_stats(uint64_t *live_boxes, uint64_t *freed_boxes,
                       uint64_t *live_chans, uint64_t *freed_chans,
                       uint64_t *live_slots, uint64_t *retired_slots) {
  if (live_boxes != NULL) {
    *live_boxes = __atomic_load_n(&dawn_shared_live_boxes, __ATOMIC_ACQUIRE);
  }
  if (freed_boxes != NULL) {
    *freed_boxes = __atomic_load_n(&dawn_shared_freed_boxes, __ATOMIC_ACQUIRE);
  }
  if (live_chans != NULL) {
    *live_chans = __atomic_load_n(&dawn_shared_live_chans, __ATOMIC_ACQUIRE);
  }
  if (freed_chans != NULL) {
    *freed_chans = __atomic_load_n(&dawn_shared_freed_chans, __ATOMIC_ACQUIRE);
  }
  if (live_slots != NULL) {
    *live_slots = __atomic_load_n(&dawn_shared_live_slots, __ATOMIC_ACQUIRE);
  }
  if (retired_slots != NULL) {
    *retired_slots = __atomic_load_n(&dawn_shared_retired_slots, __ATOMIC_ACQUIRE);
  }
}

/* ---- Dictionary-carried RTTI resolution & compiler-facing entry points --
 *
 * `Snapshotable` and `Sendable` trait dictionaries carry:
 *   slots[0] = const dawn_type_desc *  (template descriptor; uses $0/$1 when nargs > 0)
 *   slots[1] = const dawn_shape *      (template shape, NULL == DAWN_SHAPE_ANY)
 * Ground dictionaries (`nargs == 0`) resolve in O(1) with zero allocation.
 * Parameterized dictionaries substitute `$i` in `type_args_sig`/`layout_sig`
 * and `DAWN_SHAPE_ARG` in `dawn_shape` (supporting recursive generic shapes). */

typedef struct {
  char *buf;
  size_t len;
  size_t cap;
} dawn_sbuf;

static bool dawn_sbuf_append_n(dawn_sbuf *sb, const char *s, size_t n) {
  if (n == 0) return true;
  if (sb->len + n + 1u > sb->cap) {
    size_t ncap = sb->cap == 0 ? 64u : sb->cap * 2u;
    while (ncap < sb->len + n + 1u) {
      if (ncap > ((size_t)1 << 28)) return false;
      ncap *= 2u;
    }
    char *nb = (char *)dawn_sys_realloc(sb->buf, ncap);
    if (nb == NULL) return false;
    sb->buf = nb;
    sb->cap = ncap;
  }
  memcpy(sb->buf + sb->len, s, n);
  sb->len += n;
  sb->buf[sb->len] = '\0';
  return true;
}

static bool dawn_sbuf_append_cstr(dawn_sbuf *sb, const char *s) {
  if (s == NULL) return true;
  return dawn_sbuf_append_n(sb, s, strlen(s));
}

static bool dawn_sbuf_append_td_nominal(dawn_sbuf *sb, const dawn_type_desc *d) {
  const char *asig = dawn_td_nz(d->type_args_sig);
  if (!dawn_sbuf_append_cstr(sb, d->is_opaque ? "O:" : "T:") ||
      !dawn_sbuf_append_cstr(sb, dawn_td_nz(d->module_id)) ||
      !dawn_sbuf_append_cstr(sb, "::") ||
      !dawn_sbuf_append_cstr(sb, dawn_td_nz(d->type_name))) {
    return false;
  }
  if (asig[0] != '\0') {
    if (!dawn_sbuf_append_cstr(sb, "<") ||
        !dawn_sbuf_append_cstr(sb, asig) ||
        !dawn_sbuf_append_cstr(sb, ">")) {
      return false;
    }
  }
  return true;
}

static char *dawn_td_subst_str(const char *tmpl, int32_t nargs,
                               const dawn_type_desc *args) {
  const char *src = dawn_td_nz(tmpl);
  dawn_sbuf sb = {NULL, 0, 0};
  if (!dawn_sbuf_append_n(&sb, "", 0)) return NULL;
  if (sb.buf == NULL) {
    sb.buf = (char *)dawn_sys_malloc(1u);
    if (sb.buf == NULL) return NULL;
    sb.buf[0] = '\0';
    sb.cap = 1u;
  }
  const char *p = src;
  while (*p != '\0') {
    if (*p == '$') {
      if (p[1] == '$') {
        if (!dawn_sbuf_append_n(&sb, "$", 1u)) { dawn_sys_free(sb.buf); return NULL; }
        p += 2;
        continue;
      }
      bool is_layout = false;
      const char *q = NULL;
      if (p[1] == 'N' && p[2] >= '0' && p[2] <= '9') {
        is_layout = false;
        q = p + 2;
      } else if (p[1] == 'L' && p[2] >= '0' && p[2] <= '9') {
        is_layout = true;
        q = p + 2;
      } else if (p[1] >= '0' && p[1] <= '9') {
        is_layout = false;
        q = p + 1;
      }
      if (q != NULL) {
        int32_t idx = 0;
        while (*q >= '0' && *q <= '9') {
          if (idx < 100000) idx = idx * 10 + (*q - '0');
          q++;
        }
        if (idx >= 0 && idx < nargs) {
          bool ok = is_layout
              ? dawn_sbuf_append_cstr(&sb, dawn_td_nz(args[idx].layout_sig))
              : dawn_sbuf_append_td_nominal(&sb, &args[idx]);
          if (!ok) {
            dawn_sys_free(sb.buf);
            return NULL;
          }
          p = q;
          continue;
        }
      }
    }
    if (!dawn_sbuf_append_n(&sb, p, 1u)) { dawn_sys_free(sb.buf); return NULL; }
    p++;
  }
  return sb.buf;
}

typedef struct {
  const dawn_shape *src;
  dawn_shape *dst;
} dawn_shape_memo_entry;

typedef struct {
  dawn_shape **shapes;
  size_t shapes_len;
  size_t shapes_cap;
  const dawn_shape ***field_arrs;
  size_t field_arrs_len;
  size_t field_arrs_cap;
} dawn_rtti_arena;

static void dawn_rtti_arena_destroy(dawn_rtti_arena *a) {
  if (a->shapes != NULL) {
    for (size_t i = 0; i < a->shapes_len; i++) dawn_sys_free(a->shapes[i]);
    dawn_sys_free(a->shapes);
  }
  if (a->field_arrs != NULL) {
    for (size_t i = 0; i < a->field_arrs_len; i++) dawn_sys_free(a->field_arrs[i]);
    dawn_sys_free(a->field_arrs);
  }
  memset(a, 0, sizeof *a);
}

static dawn_shape *dawn_rtti_arena_alloc_shape(dawn_rtti_arena *a) {
  if (a->shapes_len == a->shapes_cap) {
    size_t ncap = a->shapes_cap == 0 ? 16u : a->shapes_cap * 2u;
    dawn_shape **na = (dawn_shape **)dawn_sys_realloc(a->shapes, ncap * sizeof *na);
    if (na == NULL) return NULL;
    a->shapes = na;
    a->shapes_cap = ncap;
  }
  dawn_shape *s = (dawn_shape *)dawn_sys_calloc(1u, sizeof(dawn_shape));
  if (s == NULL) return NULL;
  a->shapes[a->shapes_len++] = s;
  return s;
}

static const dawn_shape **dawn_rtti_arena_alloc_fields(dawn_rtti_arena *a, int32_t n) {
  if (n <= 0) return NULL;
  if (a->field_arrs_len == a->field_arrs_cap) {
    size_t ncap = a->field_arrs_cap == 0 ? 16u : a->field_arrs_cap * 2u;
    const dawn_shape ***na =
        (const dawn_shape ***)dawn_sys_realloc(a->field_arrs, ncap * sizeof *na);
    if (na == NULL) return NULL;
    a->field_arrs = na;
    a->field_arrs_cap = ncap;
  }
  const dawn_shape **arr =
      (const dawn_shape **)dawn_sys_calloc((size_t)n, sizeof(const dawn_shape *));
  if (arr == NULL) return NULL;
  a->field_arrs[a->field_arrs_len++] = arr;
  return arr;
}

typedef struct {
  dawn_shape_memo_entry *entries;
  size_t len;
  size_t cap;
} dawn_shape_memo;

static dawn_shape *dawn_shape_memo_find(const dawn_shape_memo *m, const dawn_shape *src) {
  for (size_t i = 0; i < m->len; i++) {
    if (m->entries[i].src == src) return m->entries[i].dst;
  }
  return NULL;
}

static bool dawn_shape_memo_put(dawn_shape_memo *m, const dawn_shape *src, dawn_shape *dst) {
  if (m->len == m->cap) {
    size_t ncap = m->cap == 0 ? 16u : m->cap * 2u;
    dawn_shape_memo_entry *ne =
        (dawn_shape_memo_entry *)dawn_sys_realloc(m->entries, ncap * sizeof *ne);
    if (ne == NULL) return false;
    m->entries = ne;
    m->cap = ncap;
  }
  m->entries[m->len].src = src;
  m->entries[m->len].dst = dst;
  m->len++;
  return true;
}

static bool dawn_rtti_shape_subst(const dawn_shape *sh, int32_t nargs,
                                  const dawn_shape *const *arg_shapes,
                                  dawn_rtti_arena *arena, dawn_shape_memo *memo,
                                  int depth, const dawn_shape **out) {
  *out = NULL;
  if (sh == NULL || sh->kind == DAWN_SHAPE_ANY) return true;
  if (sh->kind == DAWN_SHAPE_BYTES_VIEW) {
    *out = sh;
    return true;
  }
  if (sh->kind == DAWN_SHAPE_ARG) {
    if (sh->nfields >= 0 && sh->nfields < nargs) {
      *out = arg_shapes[sh->nfields];
    }
    return true;
  }
  if (depth > 256) return false;
  dawn_shape *existing = dawn_shape_memo_find(memo, sh);
  if (existing != NULL) {
    *out = existing;
    return true;
  }
  dawn_shape *dst = dawn_rtti_arena_alloc_shape(arena);
  if (dst == NULL) return false;
  dst->kind = sh->kind;
  dst->nfields = sh->nfields;
  if (!dawn_shape_memo_put(memo, sh, dst)) return false;

  if (sh->kind == DAWN_SHAPE_ARRAY) {
    const dawn_shape *el = NULL;
    if (!dawn_rtti_shape_subst(sh->elem, nargs, arg_shapes, arena, memo,
                               depth + 1, &el)) {
      return false;
    }
    dst->elem = el;
    *out = dst;
    return true;
  }
  if (sh->kind == DAWN_SHAPE_ADT || sh->kind == DAWN_SHAPE_ENUM) {
    if (sh->nfields > 0 && sh->fields != NULL) {
      const dawn_shape **farr = dawn_rtti_arena_alloc_fields(arena, sh->nfields);
      if (farr == NULL) return false;
      for (int32_t i = 0; i < sh->nfields; i++) {
        const dawn_shape *fsh = NULL;
        if (!dawn_rtti_shape_subst(sh->fields[i], nargs, arg_shapes, arena, memo,
                                   depth + 1, &fsh)) {
          return false;
        }
        farr[i] = fsh;
      }
      dst->fields = farr;
    }
    *out = dst;
    return true;
  }
  *out = NULL;
  return true;
}

typedef struct {
  dawn_type_desc desc;
  dawn_type_desc_owned owned;
  bool has_owned;
  const dawn_shape *shape;
  dawn_rtti_arena arena;
} dawn_rtti_resolved;

static void dawn_rtti_resolved_destroy(dawn_rtti_resolved *r) {
  if (r->has_owned) {
    dawn_type_desc_owned_destroy(&r->owned);
  }
  dawn_rtti_arena_destroy(&r->arena);
  memset(r, 0, sizeof *r);
}

static bool dawn_rtti_resolve_inner(const dawn_dict *dict, int depth,
                                    dawn_rtti_arena *arena,
                                    dawn_type_desc_owned *out_owned,
                                    bool *out_has_owned,
                                    dawn_type_desc *out_desc,
                                    const dawn_shape **out_shape) {
  memset(out_owned, 0, sizeof *out_owned);
  *out_has_owned = false;
  memset(out_desc, 0, sizeof *out_desc);
  *out_shape = NULL;
  if (dict == NULL || dict->nslots < 2 || dict->slots == NULL ||
      dict->slots[0] == NULL || depth > 256) {
    return false;
  }
  const dawn_type_desc *tmpl = (const dawn_type_desc *)dict->slots[0];
  const dawn_shape *sh_tmpl = (const dawn_shape *)dict->slots[1];
  if (dict->nargs <= 0) {
    *out_desc = *tmpl;
    *out_shape = sh_tmpl;
    return true;
  }
  if (dict->args == NULL || dict->nargs > 64) return false;
  int32_t n = dict->nargs;
  dawn_type_desc_owned *child_owned =
      (dawn_type_desc_owned *)dawn_sys_calloc((size_t)n, sizeof *child_owned);
  bool *child_has_owned = (bool *)dawn_sys_calloc((size_t)n, sizeof *child_has_owned);
  dawn_type_desc *child_descs =
      (dawn_type_desc *)dawn_sys_calloc((size_t)n, sizeof *child_descs);
  const dawn_shape **child_shapes =
      (const dawn_shape **)dawn_sys_calloc((size_t)n, sizeof *child_shapes);
  if (child_owned == NULL || child_has_owned == NULL ||
      child_descs == NULL || child_shapes == NULL) {
    dawn_sys_free(child_owned);
    dawn_sys_free(child_has_owned);
    dawn_sys_free(child_descs);
    dawn_sys_free(child_shapes);
    return false;
  }
  bool ok = true;
  for (int32_t i = 0; i < n; i++) {
    if (!dawn_rtti_resolve_inner(dict->args[i], depth + 1, arena,
                                 &child_owned[i], &child_has_owned[i],
                                 &child_descs[i], &child_shapes[i])) {
      ok = false;
      break;
    }
  }
  if (ok) {
    const char *mod = dawn_td_nz(tmpl->module_id);
    const char *name = dawn_td_nz(tmpl->type_name);
    out_owned->module_id = dawn_sys_strdup_n(mod, strlen(mod));
    out_owned->type_name = dawn_sys_strdup_n(name, strlen(name));
    out_owned->type_args_sig = dawn_td_subst_str(tmpl->type_args_sig, n, child_descs);
    out_owned->layout_sig = dawn_td_subst_str(tmpl->layout_sig, n, child_descs);
    out_owned->version = tmpl->version;
    out_owned->is_opaque = tmpl->is_opaque;
    if (out_owned->module_id == NULL || out_owned->type_name == NULL ||
        out_owned->type_args_sig == NULL || out_owned->layout_sig == NULL) {
      dawn_type_desc_owned_destroy(out_owned);
      ok = false;
    } else {
      *out_has_owned = true;
      out_desc->module_id = out_owned->module_id;
      out_desc->type_name = out_owned->type_name;
      out_desc->type_args_sig = out_owned->type_args_sig;
      out_desc->layout_sig = out_owned->layout_sig;
      out_desc->version = out_owned->version;
      out_desc->is_opaque = out_owned->is_opaque;
    }
  }
  if (ok && sh_tmpl != NULL) {
    dawn_shape_memo memo = {NULL, 0, 0};
    ok = dawn_rtti_shape_subst(sh_tmpl, n, child_shapes, arena, &memo, 0, out_shape);
    dawn_sys_free(memo.entries);
  }
  for (int32_t i = 0; i < n; i++) {
    if (child_has_owned[i]) dawn_type_desc_owned_destroy(&child_owned[i]);
  }
  dawn_sys_free(child_owned);
  dawn_sys_free(child_has_owned);
  dawn_sys_free(child_descs);
  dawn_sys_free(child_shapes);
  if (!ok && *out_has_owned) {
    dawn_type_desc_owned_destroy(out_owned);
    *out_has_owned = false;
  }
  return ok;
}

static bool dawn_rtti_resolve(const dawn_dict *dict, dawn_rtti_resolved *out) {
  memset(out, 0, sizeof *out);
  if (!dawn_rtti_resolve_inner(dict, 0, &out->arena, &out->owned,
                               &out->has_owned, &out->desc, &out->shape)) {
    dawn_rtti_resolved_destroy(out);
    return false;
  }
  return true;
}

static int dawn_dom_wire_pack_ptr_with_dict(void *p, const dawn_shape *csh,
                                            const dawn_dict *dict,
                                            dawn_dom_wire *out) {
  /* Whenever a runtime Sendable dictionary is attached to this capture slot,
   * always resolve the full dynamic shape from it (ignoring any partial static
   * `csh` such as `(BytesView, T)`) and fail closed if resolution fails. */
  if (dict != NULL) {
    dawn_rtti_resolved dyn;
    if (!dawn_rtti_resolve(dict, &dyn)) {
      return 4;
    }
    int rc = dawn_dom_wire_pack_ptr_shaped(p, dyn.shape, 0, out);
    dawn_rtti_resolved_destroy(&dyn);
    return rc;
  }
  return dawn_dom_wire_pack_ptr_shaped(p, csh, 0, out);
}

static dawn_shared_err dawn_tchan_send_wire(const dawn_tchan_handle *ch,
                                            void *val,
                                            const dawn_shape *shape,
                                            const dawn_type_desc *val_desc,
                                            bool block) {
  if (ch == NULL || ch->h.kind != DAWN_K_TCHAN || ch->ch == NULL ||
      val_desc == NULL) {
    return DAWN_SHARED_ERR_TYPE_MISMATCH;
  }
  dawn_tchan *tc = ch->ch;
  if (!dawn_type_desc_owned_eq(&tc->elem_desc, val_desc)) {
    return DAWN_SHARED_ERR_TYPE_MISMATCH;
  }
  dawn_dom_wire *wire = (dawn_dom_wire *)dawn_sys_calloc(1u, sizeof(dawn_dom_wire));
  if (wire == NULL) return DAWN_SHARED_ERR_OOM;
  int prc = dawn_dom_wire_pack_ptr_shaped(val, shape, 0, wire);
  if (prc != 0) {
    dawn_dom_wire_free(wire);
    dawn_sys_free(wire);
    if (prc == 2) return DAWN_SHARED_ERR_LIMIT_EXCEEDED;
    if (prc == 3) return DAWN_SHARED_ERR_OOM;
    return DAWN_SHARED_ERR_UNSENDABLE;
  }
  dawn_type_desc_owned slot_desc;
  if (!dawn_type_desc_owned_copy(&slot_desc, val_desc)) {
    dawn_dom_wire_free(wire);
    dawn_sys_free(wire);
    return DAWN_SHARED_ERR_OOM;
  }
  dawn_tchan_acquire(tc);
  pthread_mutex_lock(&tc->mu);
  while (!tc->closed && tc->cap > 0 && tc->count >= tc->cap) {
    if (!block) {
      pthread_mutex_unlock(&tc->mu);
      dawn_type_desc_owned_destroy(&slot_desc);
      dawn_dom_wire_free(wire);
      dawn_sys_free(wire);
      dawn_tchan_release(tc);
      return DAWN_SHARED_ERR_FULL;
    }
    dawn_slab_before_block();
    pthread_cond_wait(&tc->not_full, &tc->mu);
  }
  if (tc->closed) {
    pthread_mutex_unlock(&tc->mu);
    dawn_type_desc_owned_destroy(&slot_desc);
    dawn_dom_wire_free(wire);
    dawn_sys_free(wire);
    dawn_tchan_release(tc);
    return DAWN_SHARED_ERR_CLOSED;
  }
  if (tc->count == tc->buf_cap && !dawn_tchan_grow_ring_locked(tc)) {
    pthread_mutex_unlock(&tc->mu);
    dawn_type_desc_owned_destroy(&slot_desc);
    dawn_dom_wire_free(wire);
    dawn_sys_free(wire);
    dawn_tchan_release(tc);
    return DAWN_SHARED_ERR_OOM;
  }
  int64_t tail = (tc->head + tc->count) % tc->buf_cap;
  tc->ring[tail].payload_kind = DAWN_TCHAN_PAYLOAD_WIRE;
  tc->ring[tail].desc = slot_desc;
  tc->ring[tail].box = NULL;
  tc->ring[tail].sub_chan = NULL;
  tc->ring[tail].wire = wire;
  tc->count++;
  dawn_tchan_sync_notify_locked(tc);
  pthread_cond_signal(&tc->not_empty);
  pthread_mutex_unlock(&tc->mu);
  dawn_tchan_release(tc);
  return DAWN_SHARED_OK;
}

static dawn_shared_err dawn_tchan_recv_wire(const dawn_tchan_handle *ch,
                                            const dawn_type_desc *expect_desc,
                                            bool block,
                                            void **out_val) {
  if (out_val == NULL || expect_desc == NULL ||
      ch == NULL || ch->h.kind != DAWN_K_TCHAN || ch->ch == NULL) {
    return DAWN_SHARED_ERR_TYPE_MISMATCH;
  }
  *out_val = NULL;
  dawn_tchan *tc = ch->ch;
  dawn_tchan_acquire(tc);
  pthread_mutex_lock(&tc->mu);
  while (tc->count == 0 && !tc->closed) {
    if (!block) {
      pthread_mutex_unlock(&tc->mu);
      dawn_tchan_release(tc);
      return DAWN_SHARED_ERR_EMPTY;
    }
    dawn_slab_before_block();
    pthread_cond_wait(&tc->not_empty, &tc->mu);
  }
  if (tc->count == 0) {
    pthread_mutex_unlock(&tc->mu);
    dawn_tchan_release(tc);
    return DAWN_SHARED_ERR_CLOSED;
  }
  dawn_tchan_item *head_item = &tc->ring[tc->head];
  if (head_item->payload_kind != DAWN_TCHAN_PAYLOAD_WIRE ||
      !dawn_type_desc_owned_eq(&head_item->desc, expect_desc)) {
    pthread_mutex_unlock(&tc->mu);
    dawn_tchan_release(tc);
    return DAWN_SHARED_ERR_TYPE_MISMATCH;
  }
  dawn_dom_wire *wire = head_item->wire;
  dawn_type_desc_owned_destroy(&head_item->desc);
  head_item->wire = NULL;
  head_item->payload_kind = 0;
  tc->head = (tc->head + 1) % tc->buf_cap;
  tc->count--;
  dawn_tchan_sync_notify_locked(tc);
  pthread_cond_signal(&tc->not_full);
  pthread_mutex_unlock(&tc->mu);
  dawn_tchan_release(tc);

  *out_val = dawn_dom_wire_materialize(wire);
  dawn_dom_wire_free(wire);
  dawn_sys_free(wire);
  return DAWN_SHARED_OK;
}

dawn_adt *dawn_io_shared_freeze(void *val, int64_t max_bytes, const dawn_dict *dict) {
  if (max_bytes <= 0) {
    return dawn_err(dawn_box_int((int64_t)DAWN_SHARED_ERR_LIMIT_EXCEEDED));
  }
  dawn_rtti_resolved rtti;
  if (!dawn_rtti_resolve(dict, &rtti)) {
    return dawn_err(dawn_box_int((int64_t)DAWN_SHARED_ERR_TYPE_MISMATCH));
  }
  dawn_shared_limits lim = dawn_shared_default_limits();
  lim.max_bytes = (uint64_t)max_bytes;
  dawn_shared_handle *h = NULL;
  dawn_shared_err err = dawn_shared_freeze(val, rtti.shape, &rtti.desc, &lim, &h);
  dawn_rtti_resolved_destroy(&rtti);
  if (err != DAWN_SHARED_OK) {
    return dawn_err(dawn_box_int((int64_t)err));
  }
  return dawn_ok(h);
}

void *dawn_io_shared_get(const void *handle, const dawn_dict *dict) {
  dawn_rtti_resolved rtti;
  if (!dawn_rtti_resolve(dict, &rtti)) {
    dawn_panic(DAWN_LIT("shared.get: invalid type descriptor"));
  }
  void *out = NULL;
  dawn_shared_err err = dawn_shared_get((const dawn_shared_handle *)handle, &rtti.desc, &out);
  dawn_rtti_resolved_destroy(&rtti);
  if (err == DAWN_SHARED_ERR_TYPE_MISMATCH) {
    dawn_panic(DAWN_LIT("shared.get: type descriptor mismatch"));
  }
  if (err != DAWN_SHARED_OK) {
    dawn_panic(DAWN_LIT("shared.get: failed to materialize shared snapshot"));
  }
  return out;
}

dawn_adt *dawn_io_tchan_new(int64_t cap, const dawn_dict *dict) {
  if (cap < 0) {
    return dawn_io_foreign_err("domain.invalid_cap",
                               "domain.tchan_new: capacity must be >= 0");
  }
  dawn_rtti_resolved rtti;
  if (!dawn_rtti_resolve(dict, &rtti)) {
    return dawn_io_foreign_err("domain.type_mismatch",
                               "domain.tchan_new: invalid element type descriptor");
  }
  dawn_tchan_handle *h = NULL;
  dawn_shared_err err = dawn_tchan_new(&rtti.desc, cap, &h);
  dawn_rtti_resolved_destroy(&rtti);
  if (err != DAWN_SHARED_OK) {
    return dawn_io_foreign_err("domain.oom", "domain.tchan_new: out of memory");
  }
  return dawn_ok(h);
}

dawn_adt *dawn_io_tchan_close(const void *ch) {
  dawn_shared_err err = dawn_tchan_close((const dawn_tchan_handle *)ch);
  if (err != DAWN_SHARED_OK) {
    return dawn_io_foreign_err("domain.invalid_handle",
                               "domain.tchan_close: invalid channel handle");
  }
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

dawn_adt *dawn_io_tchan_watch(const void *ch, bool for_write) {
#if defined(__linux__) || defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__)
  const dawn_tchan_handle *h = (const dawn_tchan_handle *)ch;
  if (h == NULL || h->h.kind != DAWN_K_TCHAN || h->ch == NULL) {
    return dawn_io_foreign_err("domain.invalid_handle",
                               "domain.tchan_watch: invalid channel handle");
  }
  dawn_tchan *tc = h->ch;
  dawn_tchan_acquire(tc);
  pthread_mutex_lock(&tc->mu);
  bool want_read = (tc->count > 0 || tc->closed);
  bool want_write = (tc->closed || tc->cap == 0 || tc->count < tc->cap);
  int err = 0;
  int dup_fd = dawn_notify_pair_dup_locked(&tc->notify, for_write, want_read, want_write, &err);
  pthread_mutex_unlock(&tc->mu);
  dawn_tchan_release(tc);
  if (dup_fd < 0) {
    return dawn_dom_errno_err("domain.watch_failed", "domain.tchan_watch", err);
  }
  if (dawn_rt_net_alloc_eventfd_hook == NULL) {
    close(dup_fd);
    return dawn_io_foreign_err("net.not_linked",
                               "domain.tchan_watch: network runtime unit is not registered");
  }
  int64_t wh = dawn_rt_net_alloc_eventfd_hook(dup_fd);
  if (wh < 0) {
    close(dup_fd);
    return dawn_io_foreign_err("net.table_full",
                               "domain.tchan_watch: network handle table capacity exceeded");
  }
  return dawn_ok(dawn_box_int(wh));
#else
  (void)ch;
  (void)for_write;
  return dawn_io_foreign_err("io.unsupported_backend",
                             "domain.tchan_watch: channel watch requires Linux, macOS, or BSD");
#endif
}

dawn_adt *dawn_io_tchan_send(const void *ch, void *val, bool block,
                             const dawn_dict *dict) {
  dawn_rtti_resolved rtti;
  if (!dawn_rtti_resolve(dict, &rtti)) {
    return dawn_io_foreign_err("domain.channel_type_mismatch",
                               "domain.tchan_send: invalid element type descriptor");
  }
  dawn_shared_err err = dawn_tchan_send_wire((const dawn_tchan_handle *)ch, val, rtti.shape, &rtti.desc, block);
  dawn_rtti_resolved_destroy(&rtti);
  if (err == DAWN_SHARED_OK) return dawn_ok(dawn_box_bool(true));
  if (err == DAWN_SHARED_ERR_CLOSED) return dawn_ok(dawn_box_bool(false));
  if (err == DAWN_SHARED_ERR_FULL) {
    return dawn_io_foreign_err("domain.would_block",
                               "domain.tchan_send: channel is full");
  }
  if (err == DAWN_SHARED_ERR_TYPE_MISMATCH) {
    return dawn_io_foreign_err("domain.channel_type_mismatch",
                               "domain.tchan_send: element type mismatch");
  }
  if (err == DAWN_SHARED_ERR_UNSENDABLE) {
    return dawn_io_foreign_err("domain.unsendable",
                               "domain.tchan_send: value is not Sendable");
  }
  if (err == DAWN_SHARED_ERR_LIMIT_EXCEEDED) {
    return dawn_io_foreign_err("domain.depth_exceeded",
                               "domain.tchan_send: value nesting depth exceeded");
  }
  return dawn_io_foreign_err("domain.oom", "domain.tchan_send: out of memory");
}

dawn_adt *dawn_io_tchan_recv(const void *ch, bool block,
                             const dawn_dict *dict) {
  dawn_rtti_resolved rtti;
  if (!dawn_rtti_resolve(dict, &rtti)) {
    return dawn_io_foreign_err("domain.channel_type_mismatch",
                               "domain.tchan_recv: invalid element type descriptor");
  }
  void *val = NULL;
  dawn_shared_err err = dawn_tchan_recv_wire((const dawn_tchan_handle *)ch, &rtti.desc, block, &val);
  dawn_rtti_resolved_destroy(&rtti);
  if (err == DAWN_SHARED_OK) return dawn_ok(dawn_some(val));
  if (err == DAWN_SHARED_ERR_CLOSED) return dawn_ok(dawn_none());
  if (err == DAWN_SHARED_ERR_EMPTY) {
    return dawn_io_foreign_err("domain.would_block",
                               "domain.tchan_recv: empty");
  }
  return dawn_io_foreign_err("domain.channel_type_mismatch",
                             "domain.tchan_recv: element type mismatch");
}

#else /* __wasi__ */

static dawn_adt *dawn_domain_unsupported(const char *call) {
  char msg[160];
  snprintf(msg, sizeof msg, "%s: multi-core domains are not supported on wasm32-wasi", call);
  return dawn_io_foreign_err("io.unsupported_backend", msg);
}

uint64_t dawn_dom_last_spawn_wire_bytes(void) { return 0; }
int64_t dawn_io_domain_cpu_count(void) { return 1; }
static int dawn_dom_wire_pack_ptr_with_dict(void *p, const dawn_shape *csh,
                                            const dawn_dict *dict,
                                            dawn_dom_wire *out);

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

bool dawn_type_desc_eq(const dawn_type_desc *a, const dawn_type_desc *b) {
  if (a == NULL || b == NULL) return false;
  if (a->version != b->version || a->is_opaque != b->is_opaque) return false;
  const char *am = a->module_id ? a->module_id : "";
  const char *bm = b->module_id ? b->module_id : "";
  const char *an = a->type_name ? a->type_name : "";
  const char *bn = b->type_name ? b->type_name : "";
  const char *aa = a->type_args_sig ? a->type_args_sig : "";
  const char *ba = b->type_args_sig ? b->type_args_sig : "";
  const char *al = a->layout_sig ? a->layout_sig : "";
  const char *bl = b->layout_sig ? b->layout_sig : "";
  return strcmp(am, bm) == 0 && strcmp(an, bn) == 0 &&
         strcmp(aa, ba) == 0 && strcmp(al, bl) == 0;
}

dawn_shared_limits dawn_shared_default_limits(void) {
  dawn_shared_limits lim = {
    .max_bytes = DAWN_SHARED_DEFAULT_MAX_BYTES,
    .max_depth = DAWN_SHARED_DEFAULT_MAX_DEPTH,
    .max_nodes = DAWN_SHARED_DEFAULT_MAX_NODES,
    .max_edges = DAWN_SHARED_DEFAULT_MAX_EDGES,
    .max_phys_bytes = 0
  };
  return lim;
}

dawn_shared_err dawn_shared_freeze(void *value, const dawn_shape *shape,
                                   const dawn_type_desc *desc,
                                   const dawn_shared_limits *limits,
                                   dawn_shared_handle **out_handle) {
  (void)value; (void)shape; (void)desc; (void)limits;
  if (out_handle != NULL) *out_handle = NULL;
  return DAWN_SHARED_ERR_UNSUPPORTED;
}

dawn_shared_err dawn_shared_get(const dawn_shared_handle *handle,
                                const dawn_type_desc *expect_desc,
                                void **out_value) {
  (void)handle; (void)expect_desc;
  if (out_value != NULL) *out_value = NULL;
  return DAWN_SHARED_ERR_UNSUPPORTED;
}

uint64_t dawn_shared_logical_bytes(const dawn_shared_handle *handle) {
  (void)handle;
  return 0;
}

size_t dawn_shared_image_bytes(const dawn_shared_handle *handle) {
  (void)handle;
  return 0;
}

uint64_t dawn_shared_box_refc(const dawn_shared_handle *handle) {
  (void)handle;
  return 0;
}

dawn_shared_err dawn_shared_slot_register(const dawn_shared_handle *handle,
                                          int64_t *out_slot_handle) {
  (void)handle;
  if (out_slot_handle != NULL) *out_slot_handle = 0;
  return DAWN_SHARED_ERR_UNSUPPORTED;
}

dawn_shared_err dawn_shared_slot_acquire(int64_t slot_handle,
                                         const dawn_type_desc *expect_desc,
                                         dawn_shared_handle **out_handle) {
  (void)slot_handle; (void)expect_desc;
  if (out_handle != NULL) *out_handle = NULL;
  return DAWN_SHARED_ERR_UNSUPPORTED;
}

dawn_shared_err dawn_shared_slot_release(int64_t slot_handle) {
  (void)slot_handle;
  return DAWN_SHARED_ERR_UNSUPPORTED;
}

dawn_shared_err dawn_tchan_new(const dawn_type_desc *elem_desc, int64_t cap,
                               dawn_tchan_handle **out_chan) {
  (void)elem_desc; (void)cap;
  if (out_chan != NULL) *out_chan = NULL;
  return DAWN_SHARED_ERR_UNSUPPORTED;
}

dawn_tchan_handle *dawn_tchan_clone(const dawn_tchan_handle *ch) {
  (void)ch;
  return NULL;
}

dawn_shared_err dawn_tchan_close(const dawn_tchan_handle *ch) {
  (void)ch;
  return DAWN_SHARED_ERR_UNSUPPORTED;
}

dawn_shared_err dawn_tchan_send_shared(const dawn_tchan_handle *ch,
                                       const dawn_shared_handle *val,
                                       bool block) {
  (void)ch; (void)val; (void)block;
  return DAWN_SHARED_ERR_UNSUPPORTED;
}

dawn_shared_err dawn_tchan_recv_shared(const dawn_tchan_handle *ch,
                                       const dawn_type_desc *expect_desc,
                                       bool block,
                                       dawn_shared_handle **out_handle) {
  (void)ch; (void)expect_desc; (void)block;
  if (out_handle != NULL) *out_handle = NULL;
  return DAWN_SHARED_ERR_UNSUPPORTED;
}

dawn_shared_err dawn_tchan_send_chan(const dawn_tchan_handle *ch,
                                     const dawn_tchan_handle *val,
                                     bool block) {
  (void)ch; (void)val; (void)block;
  return DAWN_SHARED_ERR_UNSUPPORTED;
}

dawn_shared_err dawn_tchan_recv_chan(const dawn_tchan_handle *ch,
                                     const dawn_type_desc *expect_desc,
                                     bool block,
                                     dawn_tchan_handle **out_chan) {
  (void)ch; (void)expect_desc; (void)block;
  if (out_chan != NULL) *out_chan = NULL;
  return DAWN_SHARED_ERR_UNSUPPORTED;
}

void dawn_shared_stats(uint64_t *live_boxes, uint64_t *freed_boxes,
                       uint64_t *live_chans, uint64_t *freed_chans,
                       uint64_t *live_slots, uint64_t *retired_slots) {
  if (live_boxes != NULL) *live_boxes = 0;
  if (freed_boxes != NULL) *freed_boxes = 0;
  if (live_chans != NULL) *live_chans = 0;
  if (freed_chans != NULL) *freed_chans = 0;
  if (live_slots != NULL) *live_slots = 0;
  if (retired_slots != NULL) *retired_slots = 0;
}

dawn_adt *dawn_io_shared_freeze(void *val, int64_t max_bytes, const dawn_dict *dict) {
  (void)val; (void)max_bytes; (void)dict;
  return dawn_err(dawn_box_int((int64_t)DAWN_SHARED_ERR_UNSUPPORTED));
}

void *dawn_io_shared_get(const void *handle, const dawn_dict *dict) {
  (void)handle; (void)dict;
  dawn_panic(DAWN_LIT("shared.get: shared snapshots are not supported on wasm32-wasi"));
  return NULL;
}

dawn_adt *dawn_io_tchan_new(int64_t cap, const dawn_dict *dict) {
  (void)cap; (void)dict;
  return dawn_domain_unsupported("domain.tchan_new");
}

dawn_adt *dawn_io_tchan_close(const void *ch) {
  (void)ch;
  return dawn_domain_unsupported("domain.tchan_close");
}

dawn_adt *dawn_io_tchan_watch(const void *ch, bool for_write) {
  (void)ch; (void)for_write;
  return dawn_domain_unsupported("domain.tchan_watch");
}

dawn_adt *dawn_io_tchan_send(const void *ch, void *val, bool block,
                             const dawn_dict *dict) {
  (void)ch; (void)val; (void)block; (void)dict;
  return dawn_domain_unsupported("domain.tchan_send");
}

dawn_adt *dawn_io_tchan_recv(const void *ch, bool block,
                             const dawn_dict *dict) {
  (void)ch; (void)block; (void)dict;
  return dawn_domain_unsupported("domain.tchan_recv");
}

#endif /* __wasi__ */
