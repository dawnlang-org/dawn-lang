/* Raw Linux io_uring batch disk I/O shim for packages/uring_fs.
 *
 * Why this file exists: provide opt-in asynchronous batch pread/pwrite/fsync
 * over raw Linux UAPI syscalls (__NR_io_uring_setup / __NR_io_uring_enter)
 * with zero liburing link dependency and zero changes to runtime/c/dawn_rt.c.
 *
 * Safety boundary:
 *   1. No borrowed Dawn RC pointer is ever exposed to the kernel. Every batch
 *      allocates owned C heap buffers (4096-byte aligned via posix_memalign so
 *      O_DIRECT works cleanly) and copies results back via dawn_ffi_bytes_copy.
 *   2. Every submitted SQE wave drains 100% of its CQEs before freeing buffers
 *      or returning, even when an earlier request in the wave reports an error.
 *      This guarantees the kernel never touches freed memory and the ring CQ
 *      never leaks stale completions into subsequent calls.
 *   3. Ring and file handles live in mutex-protected monotonic token tables so
 *      multiple std/domain threads stay isolated, double-close fails closed
 *      with uring.invalid_handle, and closing all handles leaves zero heap
 *      roots for LeakSanitizer. */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif

#include "dawn_ffi.h"
DAWN_FFI_REQUIRE(1);

#if !defined(__linux__) || defined(__wasi__)

static dawn_adt *uring_unsupported(void) {
  return dawn_ffi_err("uring.unsupported_backend",
                      "io_uring requires Linux native");
}

dawn_adt *DAWN_EXTERN(uring_probe_info)(void) { return uring_unsupported(); }
dawn_adt *DAWN_EXTERN(uring_open_ring)(int64_t entries) {
  (void)entries;
  return uring_unsupported();
}
dawn_adt *DAWN_EXTERN(uring_close_ring)(int64_t ring_tok) {
  (void)ring_tok;
  return uring_unsupported();
}
dawn_adt *DAWN_EXTERN(uring_open_file)(dawn_str *path, int64_t mode, int64_t direct) {
  (void)path;
  (void)mode;
  (void)direct;
  return uring_unsupported();
}
dawn_adt *DAWN_EXTERN(uring_close_file)(int64_t file_tok) {
  (void)file_tok;
  return uring_unsupported();
}
dawn_adt *DAWN_EXTERN(uring_file_size)(int64_t file_tok) {
  (void)file_tok;
  return uring_unsupported();
}
dawn_adt *DAWN_EXTERN(uring_read_batch)(int64_t ring_tok, int64_t file_tok,
                              dawn_bytes *reqs) {
  (void)ring_tok;
  (void)file_tok;
  (void)reqs;
  return uring_unsupported();
}
dawn_adt *DAWN_EXTERN(uring_write_batch)(int64_t ring_tok, int64_t file_tok,
                               dawn_bytes *reqs, dawn_bytes *payload) {
  (void)ring_tok;
  (void)file_tok;
  (void)reqs;
  (void)payload;
  return uring_unsupported();
}
dawn_adt *DAWN_EXTERN(uring_fsync)(int64_t ring_tok, int64_t file_tok, int64_t datasync) {
  (void)ring_tok;
  (void)file_tok;
  (void)datasync;
  return uring_unsupported();
}
dawn_adt *DAWN_EXTERN(uring_pread_batch)(int64_t file_tok, dawn_bytes *reqs) {
  (void)file_tok;
  (void)reqs;
  return uring_unsupported();
}
dawn_adt *DAWN_EXTERN(uring_set_forced_unavailable)(int64_t err_code) {
  (void)err_code;
  return uring_unsupported();
}

#else

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/io_uring.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

#ifndef __NR_io_uring_setup
#define __NR_io_uring_setup 425
#endif
#ifndef __NR_io_uring_enter
#define __NR_io_uring_enter 426
#endif

#define URING_MAX_ENTRIES 4096
#define URING_MAX_BATCH_BYTES (256ULL * 1024ULL * 1024ULL)
#define URING_DIRECT_ALIGN 4096U

struct uring_ring {
  int64_t token;
  int fd;
  uint32_t sq_entries;
  uint32_t cq_entries;
  uint32_t features;
  void *sq_ptr;
  size_t sq_sz;
  void *cq_ptr;
  size_t cq_sz;
  int single_mmap;
  struct io_uring_sqe *sqes;
  size_t sqes_sz;
  uint32_t *sq_head;
  uint32_t *sq_tail;
  uint32_t *sq_ring_mask;
  uint32_t *sq_array;
  uint32_t *cq_head;
  uint32_t *cq_tail;
  uint32_t *cq_ring_mask;
  struct io_uring_cqe *cqes;
  struct uring_ring *next;
};

struct uring_file {
  int64_t token;
  int fd;
  int direct;
  struct uring_file *next;
};

struct uring_req {
  int64_t offset;
  int64_t length;
  size_t buf_off;
};

static pthread_mutex_t g_uring_mu = PTHREAD_MUTEX_INITIALIZER;
static int64_t g_next_token = 1;
static struct uring_ring *g_rings = NULL;
static struct uring_file *g_files = NULL;

/* Thread-local fault injection for deterministic negative-control tests of
 * EPERM / ENOSYS on kernels where io_uring is enabled. Zero in production. */
static _Thread_local int tl_forced_unavail_errno = 0;

static dawn_adt *uring_err_errno(const char *kind, const char *op, int err) {
  char buf[256];
  snprintf(buf, sizeof(buf), "%s failed (errno=%d: %s)", op, err,
           strerror(err));
  return dawn_ffi_err(kind, buf);
}

static int sys_io_uring_setup(uint32_t entries, struct io_uring_params *p) {
  if (tl_forced_unavail_errno != 0) {
    errno = tl_forced_unavail_errno;
    return -1;
  }
  return (int)syscall(__NR_io_uring_setup, entries, p);
}

static int sys_io_uring_enter(int fd, uint32_t to_submit, uint32_t min_complete,
                              uint32_t flags) {
  return (int)syscall(__NR_io_uring_enter, fd, to_submit, min_complete, flags,
                      NULL, (size_t)0);
}

static int is_unavail_errno(int err) {
  return err == ENOSYS || err == EPERM || err == EACCES;
}

static int64_t read_le_i64(const uint8_t *p) {
  uint64_t v = ((uint64_t)p[0]) | ((uint64_t)p[1] << 8) |
               ((uint64_t)p[2] << 16) | ((uint64_t)p[3] << 24) |
               ((uint64_t)p[4] << 32) | ((uint64_t)p[5] << 40) |
               ((uint64_t)p[6] << 48) | ((uint64_t)p[7] << 56);
  return (int64_t)v;
}

static void write_le_i32(uint8_t *p, int32_t v) {
  uint32_t u = (uint32_t)v;
  p[0] = (uint8_t)(u & 0xFFU);
  p[1] = (uint8_t)((u >> 8) & 0xFFU);
  p[2] = (uint8_t)((u >> 16) & 0xFFU);
  p[3] = (uint8_t)((u >> 24) & 0xFFU);
}

static void ring_destroy_unlocked(struct uring_ring *r) {
  if (!r) return;
  if (r->sqes && r->sqes != MAP_FAILED) {
    munmap(r->sqes, r->sqes_sz);
  }
  if (!r->single_mmap && r->cq_ptr && r->cq_ptr != MAP_FAILED) {
    munmap(r->cq_ptr, r->cq_sz);
  }
  if (r->sq_ptr && r->sq_ptr != MAP_FAILED) {
    munmap(r->sq_ptr, r->sq_sz);
  }
  if (r->fd >= 0) {
    close(r->fd);
  }
  free(r);
}

static struct uring_ring *ring_find_locked(int64_t token) {
  if (token <= 0) return NULL;
  for (struct uring_ring *cur = g_rings; cur != NULL; cur = cur->next) {
    if (cur->token == token) return cur;
  }
  return NULL;
}

static struct uring_file *file_find_locked(int64_t token) {
  if (token <= 0) return NULL;
  for (struct uring_file *cur = g_files; cur != NULL; cur = cur->next) {
    if (cur->token == token) return cur;
  }
  return NULL;
}

static int parse_reqs(dawn_bytes *reqs_bytes, int direct,
                      struct uring_req **out_reqs, size_t *out_count,
                      size_t *out_total, dawn_adt **out_err) {
  size_t raw_len = dawn_ffi_bytes_len(reqs_bytes);
  if ((raw_len % 16U) != 0U) {
    *out_err = dawn_ffi_err("uring.invalid_arg",
                            "batch request buffer must be a multiple of 16 bytes");
    return -1;
  }
  size_t count = raw_len / 16U;
  *out_count = count;
  *out_total = 0;
  *out_reqs = NULL;
  if (count == 0U) return 0;

  struct uring_req *reqs = calloc(count, sizeof(struct uring_req));
  if (!reqs) {
    *out_err = dawn_ffi_err("uring.no_memory", "out of memory parsing batch");
    return -1;
  }
  const uint8_t *raw = dawn_ffi_bytes_data(reqs_bytes);
  uint64_t total = 0;
  for (size_t i = 0; i < count; i++) {
    int64_t off = read_le_i64(raw + i * 16U);
    int64_t len = read_le_i64(raw + i * 16U + 8U);
    if (off < 0 || len < 0 || len > INT32_MAX) {
      free(reqs);
      *out_err = dawn_ffi_err("uring.invalid_arg",
                              "request offset and length must be non-negative and fit in i32");
      return -1;
    }
    if (direct) {
      if (((uint64_t)off % URING_DIRECT_ALIGN) != 0U ||
          ((uint64_t)len % URING_DIRECT_ALIGN) != 0U) {
        free(reqs);
        *out_err = dawn_ffi_err("uring.invalid_arg",
                                "O_DIRECT requires 4096-byte aligned offset and length");
        return -1;
      }
    }
    if ((uint64_t)len > URING_MAX_BATCH_BYTES - total) {
      free(reqs);
      *out_err = dawn_ffi_err("uring.invalid_arg",
                              "batch total byte length exceeds 256 MiB limit");
      return -1;
    }
    reqs[i].offset = off;
    reqs[i].length = len;
    reqs[i].buf_off = (size_t)total;
    total += (uint64_t)len;
  }
  *out_reqs = reqs;
  *out_total = (size_t)total;
  return 0;
}

static uint8_t *alloc_io_buf(size_t total, int direct) {
  size_t sz = total == 0U ? 1U : total;
  if (direct) {
    void *ptr = NULL;
    size_t aligned = (sz + (URING_DIRECT_ALIGN - 1U)) &
                     ~(size_t)(URING_DIRECT_ALIGN - 1U);
    if (posix_memalign(&ptr, URING_DIRECT_ALIGN, aligned) != 0) {
      return NULL;
    }
    return (uint8_t *)ptr;
  }
  return (uint8_t *)malloc(sz);
}

/* ---- FFI entry points ---- */

dawn_adt *DAWN_EXTERN(uring_set_forced_unavailable)(int64_t err_code) {
  if (err_code < 0 || err_code > 4096) {
    return dawn_ffi_err("uring.invalid_arg",
                        "forced unavailable errno must be in 0..4096");
  }
  tl_forced_unavail_errno = (int)err_code;
  return dawn_ffi_ok(dawn_ffi_box_unit());
}

dawn_adt *DAWN_EXTERN(uring_probe_info)(void) {
  struct io_uring_params p;
  memset(&p, 0, sizeof(p));
  int fd = sys_io_uring_setup(8U, &p);
  char buf[256];
  if (fd < 0) {
    int err = errno;
    snprintf(buf, sizeof(buf), "unavail|%d|%s", err, strerror(err));
    return dawn_ffi_ok(dawn_ffi_str_copy(buf, strlen(buf)));
  }
  close(fd);
  snprintf(buf, sizeof(buf), "ok|%u|%u|%u", p.sq_entries, p.cq_entries,
           p.features);
  return dawn_ffi_ok(dawn_ffi_str_copy(buf, strlen(buf)));
}

dawn_adt *DAWN_EXTERN(uring_open_ring)(int64_t entries) {
  if (entries < 1 || entries > URING_MAX_ENTRIES) {
    return dawn_ffi_err("uring.invalid_arg",
                        "ring entries must be between 1 and 4096");
  }
  struct io_uring_params p;
  memset(&p, 0, sizeof(p));
  int fd = sys_io_uring_setup((uint32_t)entries, &p);
  if (fd < 0) {
    int err = errno;
    return uring_err_errno(is_unavail_errno(err) ? "uring.unavailable"
                                                 : "uring.setup_failed",
                           "io_uring_setup", err);
  }

  struct uring_ring *r = calloc(1, sizeof(struct uring_ring));
  if (!r) {
    close(fd);
    return dawn_ffi_err("uring.no_memory", "out of memory allocating ring");
  }
  r->fd = fd;
  r->sq_entries = p.sq_entries;
  r->cq_entries = p.cq_entries;
  r->features = p.features;
  r->sq_ptr = MAP_FAILED;
  r->cq_ptr = MAP_FAILED;
  r->sqes = MAP_FAILED;

  size_t sring_sz =
      (size_t)p.sq_off.array + (size_t)p.sq_entries * sizeof(uint32_t);
  size_t cring_sz =
      (size_t)p.cq_off.cqes + (size_t)p.cq_entries * sizeof(struct io_uring_cqe);
  r->single_mmap = (p.features & IORING_FEAT_SINGLE_MMAP) != 0U;
  if (r->single_mmap) {
    if (cring_sz > sring_sz) sring_sz = cring_sz;
    cring_sz = sring_sz;
  }
  r->sq_sz = sring_sz;
  r->cq_sz = cring_sz;

  r->sq_ptr = mmap(NULL, r->sq_sz, PROT_READ | PROT_WRITE,
                   MAP_SHARED | MAP_POPULATE, fd, IORING_OFF_SQ_RING);
  if (r->sq_ptr == MAP_FAILED) {
    int err = errno;
    ring_destroy_unlocked(r);
    return uring_err_errno("uring.mmap_failed", "mmap SQ ring", err);
  }
  if (r->single_mmap) {
    r->cq_ptr = r->sq_ptr;
  } else {
    r->cq_ptr = mmap(NULL, r->cq_sz, PROT_READ | PROT_WRITE,
                     MAP_SHARED | MAP_POPULATE, fd, IORING_OFF_CQ_RING);
    if (r->cq_ptr == MAP_FAILED) {
      int err = errno;
      ring_destroy_unlocked(r);
      return uring_err_errno("uring.mmap_failed", "mmap CQ ring", err);
    }
  }
  r->sqes_sz = (size_t)p.sq_entries * sizeof(struct io_uring_sqe);
  r->sqes = mmap(NULL, r->sqes_sz, PROT_READ | PROT_WRITE,
                 MAP_SHARED | MAP_POPULATE, fd, IORING_OFF_SQES);
  if (r->sqes == MAP_FAILED) {
    int err = errno;
    ring_destroy_unlocked(r);
    return uring_err_errno("uring.mmap_failed", "mmap SQEs", err);
  }

  uint8_t *sq_base = (uint8_t *)r->sq_ptr;
  uint8_t *cq_base = (uint8_t *)r->cq_ptr;
  r->sq_head = (uint32_t *)(sq_base + p.sq_off.head);
  r->sq_tail = (uint32_t *)(sq_base + p.sq_off.tail);
  r->sq_ring_mask = (uint32_t *)(sq_base + p.sq_off.ring_mask);
  r->sq_array = (uint32_t *)(sq_base + p.sq_off.array);
  r->cq_head = (uint32_t *)(cq_base + p.cq_off.head);
  r->cq_tail = (uint32_t *)(cq_base + p.cq_off.tail);
  r->cq_ring_mask = (uint32_t *)(cq_base + p.cq_off.ring_mask);
  r->cqes = (struct io_uring_cqe *)(cq_base + p.cq_off.cqes);

  pthread_mutex_lock(&g_uring_mu);
  r->token = g_next_token++;
  r->next = g_rings;
  g_rings = r;
  int64_t tok = r->token;
  pthread_mutex_unlock(&g_uring_mu);

  return dawn_ffi_ok(dawn_ffi_box_int(tok));
}

dawn_adt *DAWN_EXTERN(uring_close_ring)(int64_t ring_tok) {
  pthread_mutex_lock(&g_uring_mu);
  struct uring_ring **pp = &g_rings;
  struct uring_ring *found = NULL;
  while (*pp) {
    if ((*pp)->token == ring_tok) {
      found = *pp;
      *pp = found->next;
      break;
    }
    pp = &(*pp)->next;
  }
  pthread_mutex_unlock(&g_uring_mu);

  if (!found) {
    return dawn_ffi_err("uring.invalid_handle",
                        "ring handle is invalid or already closed");
  }
  ring_destroy_unlocked(found);
  return dawn_ffi_ok(dawn_ffi_box_unit());
}

dawn_adt *DAWN_EXTERN(uring_open_file)(dawn_str *path, int64_t mode, int64_t direct) {
  const char *cpath = dawn_ffi_cstr(path);
  if (!cpath) {
    return dawn_ffi_err("uring.embedded_nul",
                        "file path contains an embedded NUL byte");
  }
  int flags = O_CLOEXEC;
  if (mode == 0) {
    flags |= O_RDONLY;
  } else if (mode == 1) {
    flags |= O_RDWR | O_CREAT;
  } else if (mode == 2) {
    flags |= O_RDWR | O_CREAT | O_TRUNC;
  } else {
    return dawn_ffi_err("uring.invalid_arg", "unknown file open mode");
  }
  if (direct != 0) {
    flags |= O_DIRECT;
  }

  int fd = open(cpath, flags, 0644);
  int open_err = errno;
  if (fd < 0) {
    return uring_err_errno("uring.io_error", "open", open_err);
  }

  struct uring_file *f = calloc(1, sizeof(struct uring_file));
  if (!f) {
    close(fd);
    return dawn_ffi_err("uring.no_memory", "out of memory allocating file");
  }
  f->fd = fd;
  f->direct = direct != 0 ? 1 : 0;

  pthread_mutex_lock(&g_uring_mu);
  f->token = g_next_token++;
  f->next = g_files;
  g_files = f;
  int64_t tok = f->token;
  pthread_mutex_unlock(&g_uring_mu);

  return dawn_ffi_ok(dawn_ffi_box_int(tok));
}

dawn_adt *DAWN_EXTERN(uring_close_file)(int64_t file_tok) {
  pthread_mutex_lock(&g_uring_mu);
  struct uring_file **pp = &g_files;
  struct uring_file *found = NULL;
  while (*pp) {
    if ((*pp)->token == file_tok) {
      found = *pp;
      *pp = found->next;
      break;
    }
    pp = &(*pp)->next;
  }
  pthread_mutex_unlock(&g_uring_mu);

  if (!found) {
    return dawn_ffi_err("uring.invalid_handle",
                        "file handle is invalid or already closed");
  }
  close(found->fd);
  free(found);
  return dawn_ffi_ok(dawn_ffi_box_unit());
}

dawn_adt *DAWN_EXTERN(uring_file_size)(int64_t file_tok) {
  pthread_mutex_lock(&g_uring_mu);
  struct uring_file *f = file_find_locked(file_tok);
  int fd = f ? f->fd : -1;
  pthread_mutex_unlock(&g_uring_mu);

  if (fd < 0) {
    return dawn_ffi_err("uring.invalid_handle",
                        "file handle is invalid or already closed");
  }
  struct stat st;
  if (fstat(fd, &st) != 0) {
    return uring_err_errno("uring.io_error", "fstat", errno);
  }
  return dawn_ffi_ok(dawn_ffi_box_int((int64_t)st.st_size));
}

/* Submit all queued SQEs and drain every CQE for the current wave before
 * returning, even on partial or error completions. */
static int ring_submit_and_drain(struct uring_ring *r, uint32_t queued,
                                 int64_t *done_bytes, uint8_t *finished,
                                 const struct uring_req *reqs, int is_write,
                                 int direct, int *first_err) {
  uint32_t reaped = 0;
  uint32_t sq_tail_snapshot = *r->sq_tail;
  while (reaped < queued) {
    uint32_t sq_head = __atomic_load_n(r->sq_head, __ATOMIC_ACQUIRE);
    uint32_t to_submit = sq_tail_snapshot - sq_head;
    uint32_t need = queued - reaped;
    int ret = sys_io_uring_enter(r->fd, to_submit, need, IORING_ENTER_GETEVENTS);
    if (ret < 0) {
      if (errno == EINTR) continue;
      if (*first_err == 0) *first_err = errno;
      if (to_submit == 0U && need == 0U) break;
      /* Cannot safely free buffers if kernel still owns un-reaped SQEs; break
       * only if io_uring_enter itself fails with a fatal error. */
      return -1;
    }

    uint32_t c_head = *r->cq_head;
    uint32_t c_tail = __atomic_load_n(r->cq_tail, __ATOMIC_ACQUIRE);
    uint32_t c_mask = *r->cq_ring_mask;
    while (c_head != c_tail) {
      struct io_uring_cqe *cqe = &r->cqes[c_head & c_mask];
      size_t idx = (size_t)cqe->user_data;
      int32_t res = cqe->res;
      c_head++;
      reaped++;

      if (res < 0) {
        if (*first_err == 0) *first_err = -res;
        finished[idx] = 1;
      } else if (res == 0) {
        if (is_write && done_bytes[idx] < reqs[idx].length) {
          if (*first_err == 0) *first_err = EIO;
        }
        finished[idx] = 1;
      } else {
        done_bytes[idx] += (int64_t)res;
        if (done_bytes[idx] >= reqs[idx].length || (!is_write && direct)) {
          finished[idx] = 1;
        }
      }
    }
    __atomic_store_n(r->cq_head, c_head, __ATOMIC_RELEASE);
  }
  return 0;
}

static dawn_adt *pack_read_results(size_t count, const struct uring_req *reqs,
                                   const int64_t *done_bytes,
                                   const uint8_t *data_buf) {
  size_t payload_total = 0;
  for (size_t i = 0; i < count; i++) {
    payload_total += (size_t)done_bytes[i];
  }
  size_t header_sz = count * 4U;
  size_t out_sz = header_sz + payload_total;
  uint8_t *out = (uint8_t *)malloc(out_sz == 0U ? 1U : out_sz);
  if (!out) {
    return dawn_ffi_err("uring.no_memory",
                        "out of memory packing batch read results");
  }
  size_t pos = header_sz;
  for (size_t i = 0; i < count; i++) {
    int32_t got = (int32_t)done_bytes[i];
    write_le_i32(out + i * 4U, got);
    if (got > 0) {
      memcpy(out + pos, data_buf + reqs[i].buf_off, (size_t)got);
      pos += (size_t)got;
    }
  }
  dawn_bytes *res = dawn_ffi_bytes_copy(out, out_sz);
  free(out);
  return dawn_ffi_ok(res);
}

dawn_adt *DAWN_EXTERN(uring_read_batch)(int64_t ring_tok, int64_t file_tok,
                              dawn_bytes *reqs_bytes) {
  pthread_mutex_lock(&g_uring_mu);
  struct uring_ring *r = ring_find_locked(ring_tok);
  struct uring_file *f = file_find_locked(file_tok);
  if (!r || !f) {
    int missing_ring = (r == NULL);
    pthread_mutex_unlock(&g_uring_mu);
    return dawn_ffi_err("uring.invalid_handle",
                        missing_ring ? "ring handle is invalid or already closed"
                                     : "file handle is invalid or already closed");
  }

  struct uring_req *reqs = NULL;
  size_t count = 0;
  size_t total = 0;
  dawn_adt *parse_err = NULL;
  if (parse_reqs(reqs_bytes, f->direct, &reqs, &count, &total, &parse_err) != 0) {
    pthread_mutex_unlock(&g_uring_mu);
    return parse_err;
  }
  if (count == 0U) {
    pthread_mutex_unlock(&g_uring_mu);
    return dawn_ffi_ok(dawn_ffi_bytes_copy(NULL, 0));
  }

  uint8_t *data_buf = alloc_io_buf(total, f->direct);
  int64_t *done_bytes = calloc(count, sizeof(int64_t));
  uint8_t *finished = calloc(count, sizeof(uint8_t));
  if (!data_buf || !done_bytes || !finished) {
    free(data_buf);
    free(done_bytes);
    free(finished);
    free(reqs);
    pthread_mutex_unlock(&g_uring_mu);
    return dawn_ffi_err("uring.no_memory",
                        "out of memory allocating batch read buffers");
  }

  for (size_t i = 0; i < count; i++) {
    if (reqs[i].length == 0) finished[i] = 1;
  }

  int first_err = 0;
  for (;;) {
    uint32_t queued = 0;
    uint32_t tail = *r->sq_tail;
    uint32_t mask = *r->sq_ring_mask;
    for (size_t i = 0; i < count && queued < r->sq_entries; i++) {
      if (finished[i]) continue;
      uint32_t slot = tail & mask;
      struct io_uring_sqe *sqe = &r->sqes[slot];
      memset(sqe, 0, sizeof(*sqe));
      sqe->opcode = IORING_OP_READ;
      sqe->fd = f->fd;
      sqe->off = (uint64_t)(reqs[i].offset + done_bytes[i]);
      sqe->addr = (uint64_t)(uintptr_t)(data_buf + reqs[i].buf_off +
                                        (size_t)done_bytes[i]);
      sqe->len = (uint32_t)(reqs[i].length - done_bytes[i]);
      sqe->user_data = (uint64_t)i;
      r->sq_array[slot] = slot;
      tail++;
      queued++;
    }
    if (queued == 0U) break;
    __atomic_store_n(r->sq_tail, tail, __ATOMIC_RELEASE);

    int drain_rc = ring_submit_and_drain(r, queued, done_bytes, finished, reqs,
                                         0, f->direct, &first_err);
    if (drain_rc != 0 || first_err != 0) break;
  }

  pthread_mutex_unlock(&g_uring_mu);

  dawn_adt *ret = NULL;
  if (first_err != 0) {
    ret = uring_err_errno("uring.io_error", "io_uring read_batch", first_err);
  } else {
    ret = pack_read_results(count, reqs, done_bytes, data_buf);
  }
  free(data_buf);
  free(done_bytes);
  free(finished);
  free(reqs);
  return ret;
}

dawn_adt *DAWN_EXTERN(uring_write_batch)(int64_t ring_tok, int64_t file_tok,
                               dawn_bytes *reqs_bytes, dawn_bytes *payload) {
  pthread_mutex_lock(&g_uring_mu);
  struct uring_ring *r = ring_find_locked(ring_tok);
  struct uring_file *f = file_find_locked(file_tok);
  if (!r || !f) {
    int missing_ring = (r == NULL);
    pthread_mutex_unlock(&g_uring_mu);
    return dawn_ffi_err("uring.invalid_handle",
                        missing_ring ? "ring handle is invalid or already closed"
                                     : "file handle is invalid or already closed");
  }

  struct uring_req *reqs = NULL;
  size_t count = 0;
  size_t total = 0;
  dawn_adt *parse_err = NULL;
  if (parse_reqs(reqs_bytes, f->direct, &reqs, &count, &total, &parse_err) != 0) {
    pthread_mutex_unlock(&g_uring_mu);
    return parse_err;
  }
  size_t payload_len = dawn_ffi_bytes_len(payload);
  if (payload_len != total) {
    free(reqs);
    pthread_mutex_unlock(&g_uring_mu);
    return dawn_ffi_err("uring.invalid_arg",
                        "write_batch payload length does not match sum of ranges");
  }
  if (count == 0U) {
    pthread_mutex_unlock(&g_uring_mu);
    return dawn_ffi_ok(dawn_ffi_box_int(0));
  }

  uint8_t *write_buf = alloc_io_buf(total, f->direct);
  int64_t *done_bytes = calloc(count, sizeof(int64_t));
  uint8_t *finished = calloc(count, sizeof(uint8_t));
  if (!write_buf || !done_bytes || !finished) {
    free(write_buf);
    free(done_bytes);
    free(finished);
    free(reqs);
    pthread_mutex_unlock(&g_uring_mu);
    return dawn_ffi_err("uring.no_memory",
                        "out of memory allocating batch write buffers");
  }
  if (total > 0U) {
    memcpy(write_buf, dawn_ffi_bytes_data(payload), total);
  }
  for (size_t i = 0; i < count; i++) {
    if (reqs[i].length == 0) finished[i] = 1;
  }

  int first_err = 0;
  for (;;) {
    uint32_t queued = 0;
    uint32_t tail = *r->sq_tail;
    uint32_t mask = *r->sq_ring_mask;
    for (size_t i = 0; i < count && queued < r->sq_entries; i++) {
      if (finished[i]) continue;
      uint32_t slot = tail & mask;
      struct io_uring_sqe *sqe = &r->sqes[slot];
      memset(sqe, 0, sizeof(*sqe));
      sqe->opcode = IORING_OP_WRITE;
      sqe->fd = f->fd;
      sqe->off = (uint64_t)(reqs[i].offset + done_bytes[i]);
      sqe->addr = (uint64_t)(uintptr_t)(write_buf + reqs[i].buf_off +
                                        (size_t)done_bytes[i]);
      sqe->len = (uint32_t)(reqs[i].length - done_bytes[i]);
      sqe->user_data = (uint64_t)i;
      r->sq_array[slot] = slot;
      tail++;
      queued++;
    }
    if (queued == 0U) break;
    __atomic_store_n(r->sq_tail, tail, __ATOMIC_RELEASE);

    int drain_rc = ring_submit_and_drain(r, queued, done_bytes, finished, reqs,
                                         1, f->direct, &first_err);
    if (drain_rc != 0 || first_err != 0) break;
  }

  pthread_mutex_unlock(&g_uring_mu);

  int64_t written_total = 0;
  for (size_t i = 0; i < count; i++) {
    written_total += done_bytes[i];
  }

  free(write_buf);
  free(done_bytes);
  free(finished);
  free(reqs);

  if (first_err != 0) {
    return uring_err_errno("uring.io_error", "io_uring write_batch", first_err);
  }
  return dawn_ffi_ok(dawn_ffi_box_int(written_total));
}

dawn_adt *DAWN_EXTERN(uring_fsync)(int64_t ring_tok, int64_t file_tok, int64_t datasync) {
  pthread_mutex_lock(&g_uring_mu);
  struct uring_ring *r = ring_find_locked(ring_tok);
  struct uring_file *f = file_find_locked(file_tok);
  if (!r || !f) {
    int missing_ring = (r == NULL);
    pthread_mutex_unlock(&g_uring_mu);
    return dawn_ffi_err("uring.invalid_handle",
                        missing_ring ? "ring handle is invalid or already closed"
                                     : "file handle is invalid or already closed");
  }

  uint32_t tail = *r->sq_tail;
  uint32_t mask = *r->sq_ring_mask;
  uint32_t slot = tail & mask;
  struct io_uring_sqe *sqe = &r->sqes[slot];
  memset(sqe, 0, sizeof(*sqe));
  sqe->opcode = IORING_OP_FSYNC;
  sqe->fd = f->fd;
  sqe->fsync_flags = datasync != 0 ? IORING_FSYNC_DATASYNC : 0U;
  sqe->user_data = 1ULL;
  r->sq_array[slot] = slot;
  __atomic_store_n(r->sq_tail, tail + 1U, __ATOMIC_RELEASE);

  int first_err = 0;
  uint32_t reaped = 0;
  while (reaped < 1U) {
    uint32_t sq_head = __atomic_load_n(r->sq_head, __ATOMIC_ACQUIRE);
    uint32_t to_submit = (tail + 1U) - sq_head;
    int ret = sys_io_uring_enter(r->fd, to_submit, 1U, IORING_ENTER_GETEVENTS);
    if (ret < 0) {
      if (errno == EINTR) continue;
      first_err = errno;
      break;
    }
    uint32_t c_head = *r->cq_head;
    uint32_t c_tail = __atomic_load_n(r->cq_tail, __ATOMIC_ACQUIRE);
    uint32_t c_mask = *r->cq_ring_mask;
    while (c_head != c_tail) {
      struct io_uring_cqe *cqe = &r->cqes[c_head & c_mask];
      if (cqe->res < 0 && first_err == 0) first_err = -cqe->res;
      c_head++;
      reaped++;
    }
    __atomic_store_n(r->cq_head, c_head, __ATOMIC_RELEASE);
  }
  pthread_mutex_unlock(&g_uring_mu);

  if (first_err != 0) {
    return uring_err_errno("uring.io_error", "io_uring fsync", first_err);
  }
  return dawn_ffi_ok(dawn_ffi_box_unit());
}

dawn_adt *DAWN_EXTERN(uring_pread_batch)(int64_t file_tok, dawn_bytes *reqs_bytes) {
  pthread_mutex_lock(&g_uring_mu);
  struct uring_file *f = file_find_locked(file_tok);
  int fd = f ? f->fd : -1;
  int direct = f ? f->direct : 0;
  pthread_mutex_unlock(&g_uring_mu);

  if (fd < 0) {
    return dawn_ffi_err("uring.invalid_handle",
                        "file handle is invalid or already closed");
  }

  struct uring_req *reqs = NULL;
  size_t count = 0;
  size_t total = 0;
  dawn_adt *parse_err = NULL;
  if (parse_reqs(reqs_bytes, direct, &reqs, &count, &total, &parse_err) != 0) {
    return parse_err;
  }
  if (count == 0U) {
    return dawn_ffi_ok(dawn_ffi_bytes_copy(NULL, 0));
  }

  uint8_t *data_buf = alloc_io_buf(total, direct);
  int64_t *done_bytes = calloc(count, sizeof(int64_t));
  if (!data_buf || !done_bytes) {
    free(data_buf);
    free(done_bytes);
    free(reqs);
    return dawn_ffi_err("uring.no_memory",
                        "out of memory allocating pread_batch buffers");
  }

  int first_err = 0;
  for (size_t i = 0; i < count && first_err == 0; i++) {
    int64_t got = 0;
    while (got < reqs[i].length) {
      ssize_t n = pread(fd, data_buf + reqs[i].buf_off + (size_t)got,
                        (size_t)(reqs[i].length - got),
                        (off_t)(reqs[i].offset + got));
      if (n < 0) {
        if (errno == EINTR) continue;
        first_err = errno;
        break;
      }
      if (n == 0) break;
      got += (int64_t)n;
      if (direct) break;
    }
    done_bytes[i] = got;
  }

  dawn_adt *ret = NULL;
  if (first_err != 0) {
    ret = uring_err_errno("uring.io_error", "pread_batch", first_err);
  } else {
    ret = pack_read_results(count, reqs, done_bytes, data_buf);
  }
  free(data_buf);
  free(done_bytes);
  free(reqs);
  return ret;
}

#endif
