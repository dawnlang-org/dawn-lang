/* BSD / macOS kqueue non-blocking reactor, TCP/Unix sockets, DNS, and
 * EVFILT_SIGNAL runtime translation unit (rt_net_kqueue).
 *
 * Symmetric counterpart to dawn_rt_net_linux.c exporting the exact same 17
 * dawn_io_net_* primitives and dawn_rt_net_register() hook registration.
 * Differences against Linux epoll are contained here:
 *   - kqueue splits read and write readiness into separate EVFILT_READ and
 *     EVFILT_WRITE filters, so each slot tracks its registered interest mask
 *     and poll_ctl submits delta EV_ADD/EV_DELETE updates while poll_wait
 *     merges duplicate handle events back into one (handle, bits) pair.
 *   - SIGINT/SIGTERM delivery uses a nested kqueue fd (kq_sig) watching
 *     EVFILT_SIGNAL, which outer kqueue monitors as an ordinary readable fd
 *     with zero async signal-handler races.
 *   - Sockets set O_NONBLOCK, FD_CLOEXEC, and SO_NOSIGPIPE explicitly because
 *     Darwin omits SOCK_NONBLOCK, SOCK_CLOEXEC, and MSG_NOSIGNAL. */

#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE 1

#include "dawn_rt_internal.h"

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#if (defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || \
     defined(__NetBSD__) || defined(__DragonFly__)) && !defined(__wasi__)
#include <arpa/inet.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <signal.h>
#include <sys/event.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/un.h>

#define DAWN_NET_INITIAL_CAP 256
#define DAWN_NET_MAX_CAP 65536
#define DAWN_NET_READ_MAX (16 * 1024 * 1024)
#define DAWN_NET_POLL_MAX 4096

enum {
  DAWN_NET_KIND_NONE = 0,
  DAWN_NET_KIND_POLL = 1,
  DAWN_NET_KIND_TCP_LISTENER = 2,
  DAWN_NET_KIND_TCP_STREAM = 3,
  DAWN_NET_KIND_UNIX_LISTENER = 4,
  DAWN_NET_KIND_UNIX_STREAM = 5,
  DAWN_NET_KIND_EVENTFD = 6,
  DAWN_NET_KIND_SIGNALFD = 7
};

struct dawn_net_slot {
  int fd;
  uint32_t gen;
  uint8_t kind;
  uint8_t kqueue_mask;
  bool active;
  bool has_saved_sigmask;
  sigset_t saved_sigmask;
};

static bool dawn_net_grow(void) {
  uint32_t next_cap = dawn_net_cap == 0 ? DAWN_NET_INITIAL_CAP : dawn_net_cap * 2;
  if (next_cap > DAWN_NET_MAX_CAP) return false;
  dawn_net_slot *nt = (dawn_net_slot *)dawn_sys_realloc(
      dawn_net_table, (size_t)next_cap * sizeof(dawn_net_slot));
  if (nt == NULL) return false;
  dawn_net_table = nt;
  int32_t *nf = (int32_t *)dawn_sys_realloc(
      dawn_net_free_stack, (size_t)next_cap * sizeof(int32_t));
  if (nf == NULL) return false;
  dawn_net_free_stack = nf;
  for (uint32_t i = dawn_net_cap; i < next_cap; i++) {
    dawn_net_table[i].fd = -1;
    dawn_net_table[i].gen = 0;
    dawn_net_table[i].kind = DAWN_NET_KIND_NONE;
    dawn_net_table[i].kqueue_mask = 0;
    dawn_net_table[i].active = false;
    dawn_net_table[i].has_saved_sigmask = false;
  }
  dawn_net_cap = next_cap;
  return true;
}

static int64_t dawn_net_alloc_slot(int fd, uint8_t kind) {
  if (dawn_rt_net_cleanup_hook == NULL) {
    dawn_rt_net_register();
  }
  uint32_t idx;
  if (dawn_net_free_top > 0) {
    idx = (uint32_t)dawn_net_free_stack[--dawn_net_free_top];
  } else {
    if (dawn_net_high >= dawn_net_cap && !dawn_net_grow()) return -1;
    idx = dawn_net_high++;
  }
  uint32_t gen = dawn_net_next_gen++;
  if (gen == 0) gen = dawn_net_next_gen++;
  dawn_net_table[idx].fd = fd;
  dawn_net_table[idx].gen = gen;
  dawn_net_table[idx].kind = kind;
  dawn_net_table[idx].kqueue_mask = 0;
  dawn_net_table[idx].active = true;
  dawn_net_table[idx].has_saved_sigmask = false;
  return (int64_t)(((uint64_t)idx << 32) | (uint64_t)gen);
}

/* Lookup result: 0 = ok, 1 = invalid/forged handle, 2 = closed/stale, 3 = wrong kind */
static int dawn_net_lookup(int64_t handle, uint8_t expected_mask, dawn_net_slot **out_slot) {
  if (handle <= 0) return 1;
  uint64_t u = (uint64_t)handle;
  uint32_t idx = (uint32_t)(u >> 32);
  uint32_t gen = (uint32_t)(u & 0xFFFFFFFFu);
  if (gen == 0 || gen >= dawn_net_next_gen || idx >= dawn_net_high) return 1;
  dawn_net_slot *s = &dawn_net_table[idx];
  if (!s->active) {
    return (s->gen == gen) ? 2 : 1;
  }
  if (s->gen != gen) return (gen < s->gen) ? 2 : 1;
  if ((expected_mask & (uint8_t)(1u << s->kind)) == 0) return 3;
  *out_slot = s;
  return 0;
}

static dawn_adt *dawn_net_handle_err(const char *op, int code) {
  char msg[160];
  if (code == 2) {
    snprintf(msg, sizeof msg, "%s: network handle is already closed", op);
    return dawn_io_foreign_err("net.closed", msg);
  }
  if (code == 3) {
    snprintf(msg, sizeof msg, "%s: network handle has the wrong resource kind", op);
    return dawn_io_foreign_err("net.invalid_handle", msg);
  }
  snprintf(msg, sizeof msg, "%s: invalid or forged network handle", op);
  return dawn_io_foreign_err("net.invalid_handle", msg);
}

static dawn_adt *dawn_net_errno_err(const char *kind, const char *op, int err) {
  char msg[256];
  snprintf(msg, sizeof msg, "%s: %s", op, strerror(err));
  return dawn_io_foreign_err(kind, msg);
}

static bool dawn_net_parse_ip(dawn_str *host, int64_t port, struct sockaddr_storage *ss,
                              socklen_t *out_len, int *out_af) {
  if (dawn_has_nul(host) || port < 0 || port > 65535) return false;
  char buf[128];
  if (host->len >= (int64_t)sizeof(buf)) return false;
  if (host->len > 0) memcpy(buf, host->p, (size_t)host->len);
  buf[host->len] = '\0';
  const char *ip = buf;
  if (buf[0] == '\0') ip = "0.0.0.0";
  else if (strcmp(buf, "localhost") == 0) ip = "127.0.0.1";

  memset(ss, 0, sizeof(*ss));
  struct in_addr v4;
  if (inet_pton(AF_INET, ip, &v4) == 1) {
    struct sockaddr_in *a = (struct sockaddr_in *)ss;
    a->sin_family = AF_INET;
    a->sin_port = htons((uint16_t)port);
    a->sin_addr = v4;
    *out_len = (socklen_t)sizeof(*a);
    *out_af = AF_INET;
    return true;
  }
  struct in6_addr v6;
  if (inet_pton(AF_INET6, ip, &v6) == 1) {
    struct sockaddr_in6 *a = (struct sockaddr_in6 *)ss;
    a->sin6_family = AF_INET6;
    a->sin6_port = htons((uint16_t)port);
    a->sin6_addr = v6;
    *out_len = (socklen_t)sizeof(*a);
    *out_af = AF_INET6;
    return true;
  }
  return false;
}

static bool dawn_net_set_nonblock_cloexec(int fd) {
  int fl = fcntl(fd, F_GETFL, 0);
  if (fl < 0 || fcntl(fd, F_SETFL, fl | O_NONBLOCK) < 0) return false;
  int fdfl = fcntl(fd, F_GETFD, 0);
  if (fdfl < 0 || fcntl(fd, F_SETFD, fdfl | FD_CLOEXEC) < 0) return false;
  return true;
}

static void dawn_net_set_nosigpipe(int fd) {
#ifdef SO_NOSIGPIPE
  int one = 1;
  (void)setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#else
  (void)fd;
#endif
}

dawn_adt *dawn_io_net_poll_create(void) {
  int fd = kqueue();
  if (fd < 0) return dawn_net_errno_err("net.poll_failed", "net.poll_create", errno);
  int fdfl = fcntl(fd, F_GETFD, 0);
  if (fdfl < 0 || fcntl(fd, F_SETFD, fdfl | FD_CLOEXEC) < 0) {
    int err = errno;
    close(fd);
    return dawn_net_errno_err("net.poll_failed", "net.poll_create", err);
  }
  int64_t h = dawn_net_alloc_slot(fd, DAWN_NET_KIND_POLL);
  if (h < 0) {
    close(fd);
    return dawn_io_foreign_err("net.table_full", "net.poll_create: handle table capacity exceeded");
  }
  return dawn_ok(dawn_box_int(h));
}

static int dawn_kqueue_apply_one(int kq, int fd, int16_t filter, uint16_t flags,
                                 int64_t target_h, bool ignore_enoent) {
  struct kevent ch;
  EV_SET(&ch, (uintptr_t)fd, filter, flags, 0, 0, (void *)(uintptr_t)target_h);
  for (;;) {
    int r = kevent(kq, &ch, 1, NULL, 0, NULL);
    if (r < 0 && errno == EINTR) continue;
    if (r < 0 && ignore_enoent && errno == ENOENT) return 0;
    return r;
  }
}

dawn_adt *dawn_io_net_poll_ctl(int64_t poll_h, int64_t op, int64_t target_h, int64_t events) {
  dawn_net_slot *ps = NULL;
  int rc = dawn_net_lookup(poll_h, (uint8_t)(1u << DAWN_NET_KIND_POLL), &ps);
  if (rc != 0) return dawn_net_handle_err("net.poll_ctl", rc);
  uint8_t target_mask = (uint8_t)((1u << DAWN_NET_KIND_TCP_LISTENER) |
                                  (1u << DAWN_NET_KIND_TCP_STREAM) |
                                  (1u << DAWN_NET_KIND_UNIX_LISTENER) |
                                  (1u << DAWN_NET_KIND_UNIX_STREAM) |
                                  (1u << DAWN_NET_KIND_EVENTFD) |
                                  (1u << DAWN_NET_KIND_SIGNALFD));
  dawn_net_slot *ts = NULL;
  rc = dawn_net_lookup(target_h, target_mask, &ts);
  if (rc != 0) return dawn_net_handle_err("net.poll_ctl", rc);

  if (op != 1 && op != 2 && op != 3) {
    return dawn_io_foreign_err("net.invalid_op", "net.poll_ctl: op must be 1 (add), 2 (mod), or 3 (del)");
  }

  uint8_t prev = ts->kqueue_mask;
  uint8_t want = (op == 3) ? 0u : (uint8_t)(events & 3);

  /* Apply read filter delta. */
  if ((want & 1u) != 0) {
    if (op == 1 || (prev & 1u) == 0) {
      if (dawn_kqueue_apply_one(ps->fd, ts->fd, EVFILT_READ,
                                (uint16_t)(EV_ADD | EV_ENABLE), target_h, false) < 0) {
        return dawn_net_errno_err("net.poll_failed", "net.poll_ctl", errno);
      }
    }
  } else if (op == 3 || (prev & 1u) != 0) {
    if (dawn_kqueue_apply_one(ps->fd, ts->fd, EVFILT_READ, EV_DELETE, target_h, true) < 0) {
      return dawn_net_errno_err("net.poll_failed", "net.poll_ctl", errno);
    }
  }

  /* Apply write filter delta. */
  if ((want & 2u) != 0) {
    if (op == 1 || (prev & 2u) == 0) {
      if (dawn_kqueue_apply_one(ps->fd, ts->fd, EVFILT_WRITE,
                                (uint16_t)(EV_ADD | EV_ENABLE), target_h, false) < 0) {
        return dawn_net_errno_err("net.poll_failed", "net.poll_ctl", errno);
      }
    }
  } else if (op == 3 || (prev & 2u) != 0) {
    if (dawn_kqueue_apply_one(ps->fd, ts->fd, EVFILT_WRITE, EV_DELETE, target_h, true) < 0) {
      return dawn_net_errno_err("net.poll_failed", "net.poll_ctl", errno);
    }
  }

  ts->kqueue_mask = want;
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

dawn_adt *dawn_io_net_poll_wait(int64_t poll_h, int64_t max_events, int64_t timeout_ms) {
  dawn_net_slot *ps = NULL;
  int rc = dawn_net_lookup(poll_h, (uint8_t)(1u << DAWN_NET_KIND_POLL), &ps);
  if (rc != 0) return dawn_net_handle_err("net.poll_wait", rc);

  int cap = 64;
  if (max_events > 0) {
    cap = (max_events > DAWN_NET_POLL_MAX) ? DAWN_NET_POLL_MAX : (int)max_events;
  }
  struct kevent stack_evs[128];
  struct kevent *evs = (cap <= 128)
      ? stack_evs
      : (struct kevent *)dawn_alloc((size_t)cap * sizeof(struct kevent));

  bool infinite = (timeout_ms < 0);
  int64_t tmo_ms = infinite ? -1 : (timeout_ms > 2147483647LL ? 2147483647LL : timeout_ms);
  int64_t deadline_ns = 0;
  if (!infinite && tmo_ms > 0) {
    deadline_ns = dawn_io_clock_mono_ns() + tmo_ms * 1000000LL;
  }

  dawn_slab_before_block();
  int n;
  for (;;) {
    struct timespec ts;
    const struct timespec *ts_ptr = NULL;
    if (!infinite) {
      ts.tv_sec = (time_t)(tmo_ms / 1000LL);
      ts.tv_nsec = (long)((tmo_ms % 1000LL) * 1000000LL);
      ts_ptr = &ts;
    }
    n = kevent(ps->fd, NULL, 0, evs, cap, ts_ptr);
    if (n < 0 && errno == EINTR) {
      if (!infinite && tmo_ms > 0) {
        int64_t rem_ns = deadline_ns - dawn_io_clock_mono_ns();
        if (rem_ns <= 0) {
          n = 0;
          break;
        }
        tmo_ms = (rem_ns + 999999LL) / 1000000LL;
      }
      continue;
    }
    break;
  }
  if (n < 0) {
    int err = errno;
    if (evs != stack_evs) dawn_free(evs);
    return dawn_net_errno_err("net.poll_failed", "net.poll_wait", err);
  }

  /* Merge separate EVFILT_READ and EVFILT_WRITE entries for the same handle
   * into one (handle, bits) pair to match Linux epoll_wait semantics. */
  int64_t stack_h[128];
  int64_t stack_b[128];
  int64_t *mh = (n <= 128) ? stack_h : (int64_t *)dawn_alloc((size_t)n * sizeof(int64_t));
  int64_t *mb = (n <= 128) ? stack_b : (int64_t *)dawn_alloc((size_t)n * sizeof(int64_t));
  int mlen = 0;

  for (int i = 0; i < n; i++) {
    int64_t th = (int64_t)(uintptr_t)evs[i].udata;
    int64_t bits = 0;
    if (evs[i].filter == EVFILT_READ) {
      bits |= 1;
      if ((evs[i].flags & EV_EOF) != 0) bits |= 8 | 1;
    } else if (evs[i].filter == EVFILT_WRITE) {
      bits |= 2;
      if ((evs[i].flags & EV_EOF) != 0) bits |= 8 | 2;
    }
    if ((evs[i].flags & EV_ERROR) != 0) {
      bits |= 4 | 1 | 2;
    }
    int found = -1;
    for (int j = 0; j < mlen; j++) {
      if (mh[j] == th) {
        found = j;
        break;
      }
    }
    if (found >= 0) {
      mb[found] |= bits;
    } else {
      mh[mlen] = th;
      mb[mlen] = bits;
      mlen++;
    }
  }

  dawn_array *out = dawn_array_new();
  for (int j = 0; j < mlen; j++) {
    out = dawn_array_push_own(out, dawn_box_int(mh[j]));
    out = dawn_array_push_own(out, dawn_box_int(mb[j]));
  }
  if (mh != stack_h) dawn_free(mh);
  if (mb != stack_b) dawn_free(mb);
  if (evs != stack_evs) dawn_free(evs);
  return dawn_ok(out);
}

dawn_adt *dawn_io_net_tcp_listen(dawn_str *host, int64_t port, bool reuse_port) {
  struct sockaddr_storage ss;
  socklen_t slen = 0;
  int af = AF_INET;
  if (!dawn_net_parse_ip(host, port, &ss, &slen, &af)) {
    return dawn_io_foreign_err("net.invalid_addr", "net.tcp_listen: invalid IP address or port");
  }
  int fd = socket(af, SOCK_STREAM, 0);
  if (fd < 0) return dawn_net_errno_err("net.listen_failed", "net.tcp_listen", errno);
  if (!dawn_net_set_nonblock_cloexec(fd)) {
    int err = errno;
    close(fd);
    return dawn_net_errno_err("net.listen_failed", "net.tcp_listen", err);
  }
  dawn_net_set_nosigpipe(fd);
  int one = 1;
  (void)setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
#ifdef SO_REUSEPORT
  if (reuse_port) (void)setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, sizeof(one));
#else
  (void)reuse_port;
#endif
  if (bind(fd, (struct sockaddr *)&ss, slen) < 0) {
    int err = errno;
    close(fd);
    return dawn_net_errno_err("net.bind_failed", "net.tcp_listen", err);
  }
  if (listen(fd, 4096) < 0) {
    int err = errno;
    close(fd);
    return dawn_net_errno_err("net.listen_failed", "net.tcp_listen", err);
  }
  int64_t h = dawn_net_alloc_slot(fd, DAWN_NET_KIND_TCP_LISTENER);
  if (h < 0) {
    close(fd);
    return dawn_io_foreign_err("net.table_full", "net.tcp_listen: handle table capacity exceeded");
  }
  return dawn_ok(dawn_box_int(h));
}

dawn_adt *dawn_io_net_tcp_local_port(int64_t listener_h) {
  dawn_net_slot *s = NULL;
  int rc = dawn_net_lookup(listener_h, (uint8_t)(1u << DAWN_NET_KIND_TCP_LISTENER), &s);
  if (rc != 0) return dawn_net_handle_err("net.tcp_local_port", rc);
  struct sockaddr_storage ss;
  socklen_t slen = sizeof(ss);
  if (getsockname(s->fd, (struct sockaddr *)&ss, &slen) < 0) {
    return dawn_net_errno_err("net.addr_failed", "net.tcp_local_port", errno);
  }
  int64_t port = 0;
  if (ss.ss_family == AF_INET) {
    port = (int64_t)ntohs(((struct sockaddr_in *)&ss)->sin_port);
  } else if (ss.ss_family == AF_INET6) {
    port = (int64_t)ntohs(((struct sockaddr_in6 *)&ss)->sin6_port);
  }
  return dawn_ok(dawn_box_int(port));
}

dawn_adt *dawn_io_net_tcp_connect(dawn_str *host, int64_t port) {
  if (port <= 0 || port > 65535) {
    return dawn_io_foreign_err("net.invalid_addr", "net.tcp_connect: port must be in 1..65535");
  }
  struct sockaddr_storage ss;
  socklen_t slen = 0;
  int af = AF_INET;
  if (!dawn_net_parse_ip(host, port, &ss, &slen, &af)) {
    return dawn_io_foreign_err("net.invalid_addr", "net.tcp_connect: invalid IP address");
  }
  int fd = socket(af, SOCK_STREAM, 0);
  if (fd < 0) return dawn_net_errno_err("net.connect_failed", "net.tcp_connect", errno);
  if (!dawn_net_set_nonblock_cloexec(fd)) {
    int err = errno;
    close(fd);
    return dawn_net_errno_err("net.connect_failed", "net.tcp_connect", err);
  }
  dawn_net_set_nosigpipe(fd);
  int one = 1;
  (void)setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
  int r;
  for (;;) {
    r = connect(fd, (struct sockaddr *)&ss, slen);
    if (r < 0 && errno == EINTR) continue;
    break;
  }
  bool pending = false;
  if (r < 0) {
    if (errno == EINPROGRESS) {
      pending = true;
    } else {
      int err = errno;
      close(fd);
      return dawn_net_errno_err("net.connect_failed", "net.tcp_connect", err);
    }
  }
  int64_t h = dawn_net_alloc_slot(fd, DAWN_NET_KIND_TCP_STREAM);
  if (h < 0) {
    close(fd);
    return dawn_io_foreign_err("net.table_full", "net.tcp_connect: handle table capacity exceeded");
  }
  return dawn_ok(dawn_box_int(pending ? -h : h));
}

dawn_adt *dawn_io_net_unix_listen(dawn_str *path) {
  struct sockaddr_un addr;
  if (dawn_has_nul(path) || path->len <= 0 || path->len >= (int64_t)sizeof(addr.sun_path)) {
    return dawn_io_foreign_err("net.invalid_addr", "net.unix_listen: invalid unix socket path");
  }
  memset(&addr, 0, sizeof(addr));
  addr.sun_family = AF_UNIX;
  memcpy(addr.sun_path, path->p, (size_t)path->len);
  addr.sun_path[path->len] = '\0';

  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd < 0) return dawn_net_errno_err("net.listen_failed", "net.unix_listen", errno);
  if (!dawn_net_set_nonblock_cloexec(fd)) {
    int err = errno;
    close(fd);
    return dawn_net_errno_err("net.listen_failed", "net.unix_listen", err);
  }
  dawn_net_set_nosigpipe(fd);
  if (bind(fd, (struct sockaddr *)&addr, (socklen_t)sizeof(addr)) < 0) {
    int err = errno;
    close(fd);
    return dawn_net_errno_err("net.bind_failed", "net.unix_listen", err);
  }
  if (listen(fd, 4096) < 0) {
    int err = errno;
    close(fd);
    return dawn_net_errno_err("net.listen_failed", "net.unix_listen", err);
  }
  int64_t h = dawn_net_alloc_slot(fd, DAWN_NET_KIND_UNIX_LISTENER);
  if (h < 0) {
    close(fd);
    return dawn_io_foreign_err("net.table_full", "net.unix_listen: handle table capacity exceeded");
  }
  return dawn_ok(dawn_box_int(h));
}

dawn_adt *dawn_io_net_unix_connect(dawn_str *path) {
  struct sockaddr_un addr;
  if (dawn_has_nul(path) || path->len <= 0 || path->len >= (int64_t)sizeof(addr.sun_path)) {
    return dawn_io_foreign_err("net.invalid_addr", "net.unix_connect: invalid unix socket path");
  }
  memset(&addr, 0, sizeof(addr));
  addr.sun_family = AF_UNIX;
  memcpy(addr.sun_path, path->p, (size_t)path->len);
  addr.sun_path[path->len] = '\0';

  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd < 0) return dawn_net_errno_err("net.connect_failed", "net.unix_connect", errno);
  if (!dawn_net_set_nonblock_cloexec(fd)) {
    int err = errno;
    close(fd);
    return dawn_net_errno_err("net.connect_failed", "net.unix_connect", err);
  }
  dawn_net_set_nosigpipe(fd);
  int r;
  for (;;) {
    r = connect(fd, (struct sockaddr *)&addr, (socklen_t)sizeof(addr));
    if (r < 0 && errno == EINTR) continue;
    break;
  }
  bool pending = false;
  if (r < 0) {
    if (errno == EINPROGRESS || errno == EAGAIN) {
      pending = true;
    } else {
      int err = errno;
      close(fd);
      return dawn_net_errno_err("net.connect_failed", "net.unix_connect", err);
    }
  }
  int64_t h = dawn_net_alloc_slot(fd, DAWN_NET_KIND_UNIX_STREAM);
  if (h < 0) {
    close(fd);
    return dawn_io_foreign_err("net.table_full", "net.unix_connect: handle table capacity exceeded");
  }
  return dawn_ok(dawn_box_int(pending ? -h : h));
}

dawn_adt *dawn_io_net_connect_finish(int64_t handle) {
  uint8_t mask = (uint8_t)((1u << DAWN_NET_KIND_TCP_STREAM) | (1u << DAWN_NET_KIND_UNIX_STREAM));
  dawn_net_slot *s = NULL;
  int rc = dawn_net_lookup(handle, mask, &s);
  if (rc != 0) return dawn_net_handle_err("net.connect_finish", rc);
  int err = 0;
  socklen_t elen = sizeof(err);
  if (getsockopt(s->fd, SOL_SOCKET, SO_ERROR, &err, &elen) < 0) {
    return dawn_net_errno_err("net.connect_failed", "net.connect_finish", errno);
  }
  if (err != 0) return dawn_net_errno_err("net.connect_failed", "net.connect_finish", err);
  return dawn_ok(dawn_box_int(1));
}

dawn_adt *dawn_io_net_accept(int64_t listener_h) {
  uint8_t mask = (uint8_t)((1u << DAWN_NET_KIND_TCP_LISTENER) | (1u << DAWN_NET_KIND_UNIX_LISTENER));
  dawn_net_slot *ls = NULL;
  int rc = dawn_net_lookup(listener_h, mask, &ls);
  if (rc != 0) return dawn_net_handle_err("net.accept", rc);
  uint8_t stream_kind = (ls->kind == DAWN_NET_KIND_TCP_LISTENER)
      ? DAWN_NET_KIND_TCP_STREAM
      : DAWN_NET_KIND_UNIX_STREAM;
  int cfd;
  for (;;) {
    cfd = accept(ls->fd, NULL, NULL);
    if (cfd < 0 && errno == EINTR) continue;
    break;
  }
  if (cfd < 0) {
    if (errno == EAGAIN || errno == EWOULDBLOCK) return dawn_ok(dawn_box_int(0));
    return dawn_net_errno_err("net.accept_failed", "net.accept", errno);
  }
  if (!dawn_net_set_nonblock_cloexec(cfd)) {
    int err = errno;
    close(cfd);
    return dawn_net_errno_err("net.accept_failed", "net.accept", err);
  }
  dawn_net_set_nosigpipe(cfd);
  if (stream_kind == DAWN_NET_KIND_TCP_STREAM) {
    int one = 1;
    (void)setsockopt(cfd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
  }
  int64_t sh = dawn_net_alloc_slot(cfd, stream_kind);
  if (sh < 0) {
    close(cfd);
    return dawn_io_foreign_err("net.table_full", "net.accept: handle table capacity exceeded");
  }
  return dawn_ok(dawn_box_int(sh));
}

dawn_adt *dawn_io_net_read(int64_t stream_h, int64_t max_bytes) {
  uint8_t mask = (uint8_t)((1u << DAWN_NET_KIND_TCP_STREAM) |
                           (1u << DAWN_NET_KIND_UNIX_STREAM));
  dawn_net_slot *s = NULL;
  int rc = dawn_net_lookup(stream_h, mask, &s);
  if (rc != 0) return dawn_net_handle_err("net.read", rc);
  if (max_bytes < 0) {
    return dawn_io_foreign_err("net.invalid_arg", "net.read: max_bytes must not be negative");
  }
  if (max_bytes == 0) {
    unsigned char *z = (unsigned char *)dawn_alloc(1);
    z[0] = 0;
    return dawn_ok(dawn_some(dawn_bytes_of(z, 0)));
  }
  int64_t want = (max_bytes > DAWN_NET_READ_MAX) ? DAWN_NET_READ_MAX : max_bytes;
  unsigned char stack_buf[16384];
  unsigned char *buf = (want <= (int64_t)sizeof(stack_buf))
      ? stack_buf
      : (unsigned char *)dawn_alloc((size_t)want);
  ssize_t r;
  for (;;) {
    r = recv(s->fd, buf, (size_t)want, MSG_DONTWAIT);
    if (r < 0 && errno == EINTR) continue;
    break;
  }
  if (r < 0) {
    int err = errno;
    if (buf != stack_buf) dawn_free(buf);
    if (err == EAGAIN || err == EWOULDBLOCK) return dawn_ok(dawn_none());
    return dawn_net_errno_err("net.read_failed", "net.read", err);
  }
  unsigned char *owned = (unsigned char *)dawn_alloc((size_t)r + 1);
  if (r > 0) memcpy(owned, buf, (size_t)r);
  owned[r] = 0;
  if (buf != stack_buf) dawn_free(buf);
  return dawn_ok(dawn_some(dawn_bytes_of(owned, (int64_t)r)));
}

dawn_adt *dawn_io_net_watch_poll(int64_t watch_h) {
  uint8_t mask = (uint8_t)(1u << DAWN_NET_KIND_EVENTFD);
  dawn_net_slot *s = NULL;
  int rc = dawn_net_lookup(watch_h, mask, &s);
  if (rc != 0) return dawn_net_handle_err("net.watch_poll", rc);
  struct pollfd pfd;
  pfd.fd = s->fd;
  pfd.events = POLLIN;
  pfd.revents = 0;
  int pr;
  for (;;) {
    pr = poll(&pfd, 1, 0);
    if (pr < 0 && errno == EINTR) continue;
    break;
  }
  if (pr < 0) return dawn_net_errno_err("net.watch_failed", "net.watch_poll", errno);
  if (pr == 0 || (pfd.revents & (POLLIN | POLLERR | POLLHUP)) == 0) {
    return dawn_ok(dawn_box_bool(false));
  }
  return dawn_ok(dawn_box_bool(true));
}

dawn_adt *dawn_io_net_write(int64_t stream_h, const dawn_bytes *data, int64_t offset) {
  uint8_t mask = (uint8_t)((1u << DAWN_NET_KIND_TCP_STREAM) | (1u << DAWN_NET_KIND_UNIX_STREAM));
  dawn_net_slot *s = NULL;
  int rc = dawn_net_lookup(stream_h, mask, &s);
  if (rc != 0) return dawn_net_handle_err("net.write", rc);
  if (offset < 0 || offset > data->len) {
    return dawn_io_foreign_err("net.invalid_arg", "net.write: offset out of range");
  }
  int64_t rem = data->len - offset;
  if (rem == 0) return dawn_ok(dawn_box_int(0));
  ssize_t w;
  for (;;) {
    w = send(s->fd, data->p + offset, (size_t)rem, MSG_DONTWAIT);
    if (w < 0 && errno == EINTR) continue;
    break;
  }
  if (w < 0) {
    if (errno == EAGAIN || errno == EWOULDBLOCK) return dawn_ok(dawn_box_int(-1));
    return dawn_net_errno_err("net.write_failed", "net.write", errno);
  }
  return dawn_ok(dawn_box_int((int64_t)w));
}

dawn_adt *dawn_io_net_shutdown_write(int64_t stream_h) {
  uint8_t mask = (uint8_t)((1u << DAWN_NET_KIND_TCP_STREAM) | (1u << DAWN_NET_KIND_UNIX_STREAM));
  dawn_net_slot *s = NULL;
  int rc = dawn_net_lookup(stream_h, mask, &s);
  if (rc != 0) return dawn_net_handle_err("net.shutdown_write", rc);
  if (shutdown(s->fd, SHUT_WR) < 0 && errno != ENOTCONN) {
    return dawn_net_errno_err("net.shutdown_failed", "net.shutdown_write", errno);
  }
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

dawn_adt *dawn_io_net_close(int64_t handle) {
  uint8_t all_mask = (uint8_t)((1u << DAWN_NET_KIND_POLL) |
                               (1u << DAWN_NET_KIND_TCP_LISTENER) |
                               (1u << DAWN_NET_KIND_TCP_STREAM) |
                               (1u << DAWN_NET_KIND_UNIX_LISTENER) |
                               (1u << DAWN_NET_KIND_UNIX_STREAM) |
                               (1u << DAWN_NET_KIND_EVENTFD) |
                               (1u << DAWN_NET_KIND_SIGNALFD));
  dawn_net_slot *s = NULL;
  int rc = dawn_net_lookup(handle, all_mask, &s);
  if (rc != 0) return dawn_net_handle_err("net.close", rc);
  int fd = s->fd;
  bool restore_mask = (s->kind == DAWN_NET_KIND_SIGNALFD && s->has_saved_sigmask);
  sigset_t old_mask = s->saved_sigmask;
  uint32_t idx = (uint32_t)((uint64_t)handle >> 32);
  s->active = false;
  s->fd = -1;
  s->kind = DAWN_NET_KIND_NONE;
  s->kqueue_mask = 0;
  s->has_saved_sigmask = false;
  dawn_net_free_stack[dawn_net_free_top++] = (int32_t)idx;
  if (fd >= 0) (void)close(fd);
  if (restore_mask) (void)pthread_sigmask(SIG_SETMASK, &old_mask, NULL);
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

dawn_adt *dawn_io_net_resolve(dawn_str *host) {
  if (host == NULL || host->len <= 0 || dawn_has_nul(host)) {
    return dawn_io_foreign_err("net.invalid_addr", "net.resolve: host must be non-empty and free of NUL bytes");
  }
  char stack_host[256];
  char *hbuf = stack_host;
  if (host->len >= (int64_t)sizeof(stack_host)) {
    hbuf = (char *)dawn_sys_malloc((size_t)host->len + 1);
    if (hbuf == NULL) {
      return dawn_io_foreign_err("net.resolve_failed", "net.resolve: out of memory");
    }
  }
  memcpy(hbuf, host->p, (size_t)host->len);
  hbuf[host->len] = '\0';

  struct addrinfo hints;
  memset(&hints, 0, sizeof(hints));
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;

  struct addrinfo *res = NULL;
  int gai = getaddrinfo(hbuf, NULL, &hints, &res);
  if (hbuf != stack_host) dawn_sys_free(hbuf);
  if (gai != 0) {
    if (gai == EAI_SYSTEM) {
      return dawn_net_errno_err("net.resolve_failed", "net.resolve", errno);
    }
    char msg[256];
    snprintf(msg, sizeof msg, "net.resolve: %s", gai_strerror(gai));
    return dawn_io_foreign_err("net.resolve_failed", msg);
  }

  dawn_array *out = dawn_array_new();
  for (struct addrinfo *p = res; p != NULL; p = p->ai_next) {
    char ip[INET6_ADDRSTRLEN];
    const char *ok = NULL;
    if (p->ai_family == AF_INET) {
      ok = inet_ntop(AF_INET, &((struct sockaddr_in *)p->ai_addr)->sin_addr, ip, sizeof(ip));
    } else if (p->ai_family == AF_INET6) {
      ok = inet_ntop(AF_INET6, &((struct sockaddr_in6 *)p->ai_addr)->sin6_addr, ip, sizeof(ip));
    }
    if (ok == NULL) continue;
    int64_t ip_len = (int64_t)strlen(ip);
    bool dup = false;
    for (int32_t i = 0; i < out->len; i++) {
      const dawn_str *prev = (const dawn_str *)out->buf->data[i];
      if (prev->len == ip_len && memcmp(prev->p, ip, (size_t)ip_len) == 0) {
        dup = true;
        break;
      }
    }
    if (!dup) {
      out = dawn_array_push_own(out, dawn_str_from_os(ip, ip_len));
    }
  }
  freeaddrinfo(res);
  if (out->len == 0) {
    dawn_drop((dawn_hdr *)out);
    return dawn_io_foreign_err("net.resolve_failed", "net.resolve: no IPv4 or IPv6 addresses found");
  }
  return dawn_ok(out);
}

/* Nested kqueue fd watching EVFILT_SIGNAL for SIGINT and SIGTERM so outer
 * poll_ctl/poll_wait treat the signal handle identically to Linux signalfd. */
dawn_adt *dawn_io_net_signal_watch(void) {
  sigset_t mask;
  sigset_t old_mask;
  sigemptyset(&mask);
  sigaddset(&mask, SIGINT);
  sigaddset(&mask, SIGTERM);
  int prc = pthread_sigmask(SIG_BLOCK, &mask, &old_mask);
  if (prc != 0) {
    return dawn_net_errno_err("net.signal_failed", "net.signal_watch", prc);
  }
  int kq_sig = kqueue();
  if (kq_sig < 0) {
    int err = errno;
    (void)pthread_sigmask(SIG_SETMASK, &old_mask, NULL);
    return dawn_net_errno_err("net.signal_failed", "net.signal_watch", err);
  }
  int fdfl = fcntl(kq_sig, F_GETFD, 0);
  if (fdfl < 0 || fcntl(kq_sig, F_SETFD, fdfl | FD_CLOEXEC) < 0) {
    int err = errno;
    close(kq_sig);
    (void)pthread_sigmask(SIG_SETMASK, &old_mask, NULL);
    return dawn_net_errno_err("net.signal_failed", "net.signal_watch", err);
  }
  struct kevent ch[2];
  EV_SET(&ch[0], (uintptr_t)SIGINT, EVFILT_SIGNAL, (uint16_t)(EV_ADD | EV_ENABLE), 0, 0, NULL);
  EV_SET(&ch[1], (uintptr_t)SIGTERM, EVFILT_SIGNAL, (uint16_t)(EV_ADD | EV_ENABLE), 0, 0, NULL);
  int kr;
  for (;;) {
    kr = kevent(kq_sig, ch, 2, NULL, 0, NULL);
    if (kr < 0 && errno == EINTR) continue;
    break;
  }
  if (kr < 0) {
    int err = errno;
    close(kq_sig);
    (void)pthread_sigmask(SIG_SETMASK, &old_mask, NULL);
    return dawn_net_errno_err("net.signal_failed", "net.signal_watch", err);
  }
  int64_t h = dawn_net_alloc_slot(kq_sig, DAWN_NET_KIND_SIGNALFD);
  if (h < 0) {
    close(kq_sig);
    (void)pthread_sigmask(SIG_SETMASK, &old_mask, NULL);
    return dawn_io_foreign_err("net.table_full", "net.signal_watch: handle table capacity exceeded");
  }
  uint32_t idx = (uint32_t)((uint64_t)h >> 32);
  dawn_net_table[idx].saved_sigmask = old_mask;
  dawn_net_table[idx].has_saved_sigmask = true;
  return dawn_ok(dawn_box_int(h));
}

dawn_adt *dawn_io_net_signal_read(int64_t handle) {
  dawn_net_slot *s = NULL;
  int rc = dawn_net_lookup(handle, (uint8_t)(1u << DAWN_NET_KIND_SIGNALFD), &s);
  if (rc != 0) return dawn_net_handle_err("net.signal_read", rc);
  struct kevent ev;
  struct timespec zero;
  zero.tv_sec = 0;
  zero.tv_nsec = 0;
  int n;
  for (;;) {
    n = kevent(s->fd, NULL, 0, &ev, 1, &zero);
    if (n < 0 && errno == EINTR) continue;
    break;
  }
  if (n < 0) return dawn_net_errno_err("net.signal_failed", "net.signal_read", errno);
  if (n == 0) return dawn_ok(dawn_box_int(0));
  return dawn_ok(dawn_box_int((int64_t)ev.ident));
}

static void dawn_net_cleanup_domain(dawn_domain *d) {
  if (d->net_table != NULL) {
    for (uint32_t i = 0; i < d->net_high; i++) {
      if (d->net_table[i].active && d->net_table[i].fd >= 0) {
        close(d->net_table[i].fd);
      }
    }
    dawn_sys_free(d->net_table);
    d->net_table = NULL;
  }
  if (d->net_free_stack != NULL) {
    dawn_sys_free(d->net_free_stack);
    d->net_free_stack = NULL;
  }
  d->net_cap = 0;
  d->net_high = 0;
  d->net_free_top = 0;
}

static int64_t dawn_net_alloc_eventfd(int dup_fd) {
  return dawn_net_alloc_slot(dup_fd, DAWN_NET_KIND_EVENTFD);
}

void dawn_rt_net_register(void) {
  dawn_rt_net_cleanup_hook = dawn_net_cleanup_domain;
  dawn_rt_net_alloc_eventfd_hook = dawn_net_alloc_eventfd;
}

#else

void dawn_rt_net_register(void) {}

static dawn_adt *dawn_net_unsupported(const char *call) {
  char msg[160];
  snprintf(msg, sizeof msg, "%s: kqueue networking is only supported on BSD/macOS native targets", call);
  return dawn_io_foreign_err("io.unsupported_backend", msg);
}

dawn_adt *dawn_io_net_poll_create(void) { return dawn_net_unsupported("net.poll_create"); }
dawn_adt *dawn_io_net_poll_ctl(int64_t p, int64_t o, int64_t t, int64_t e) {
  (void)p; (void)o; (void)t; (void)e;
  return dawn_net_unsupported("net.poll_ctl");
}
dawn_adt *dawn_io_net_poll_wait(int64_t p, int64_t m, int64_t t) {
  (void)p; (void)m; (void)t;
  return dawn_net_unsupported("net.poll_wait");
}
dawn_adt *dawn_io_net_tcp_listen(dawn_str *h, int64_t p, bool r) {
  (void)h; (void)p; (void)r;
  return dawn_net_unsupported("net.tcp_listen");
}
dawn_adt *dawn_io_net_tcp_local_port(int64_t l) {
  (void)l;
  return dawn_net_unsupported("net.tcp_local_port");
}
dawn_adt *dawn_io_net_tcp_connect(dawn_str *h, int64_t p) {
  (void)h; (void)p;
  return dawn_net_unsupported("net.tcp_connect");
}
dawn_adt *dawn_io_net_unix_listen(dawn_str *p) {
  (void)p;
  return dawn_net_unsupported("net.unix_listen");
}
dawn_adt *dawn_io_net_unix_connect(dawn_str *p) {
  (void)p;
  return dawn_net_unsupported("net.unix_connect");
}
dawn_adt *dawn_io_net_connect_finish(int64_t h) {
  (void)h;
  return dawn_net_unsupported("net.connect_finish");
}
dawn_adt *dawn_io_net_accept(int64_t l) {
  (void)l;
  return dawn_net_unsupported("net.accept");
}
dawn_adt *dawn_io_net_read(int64_t s, int64_t m) {
  (void)s; (void)m;
  return dawn_net_unsupported("net.read");
}
dawn_adt *dawn_io_net_watch_poll(int64_t h) {
  (void)h;
  return dawn_net_unsupported("net.watch_poll");
}
dawn_adt *dawn_io_net_write(int64_t s, const dawn_bytes *d, int64_t o) {
  (void)s; (void)d; (void)o;
  return dawn_net_unsupported("net.write");
}
dawn_adt *dawn_io_net_shutdown_write(int64_t s) {
  (void)s;
  return dawn_net_unsupported("net.shutdown_write");
}
dawn_adt *dawn_io_net_close(int64_t h) {
  (void)h;
  return dawn_net_unsupported("net.close");
}
dawn_adt *dawn_io_net_resolve(dawn_str *h) {
  (void)h;
  return dawn_net_unsupported("net.resolve");
}
dawn_adt *dawn_io_net_signal_watch(void) {
  return dawn_net_unsupported("net.signal_watch");
}
dawn_adt *dawn_io_net_signal_read(int64_t h) {
  (void)h;
  return dawn_net_unsupported("net.signal_read");
}

#endif
