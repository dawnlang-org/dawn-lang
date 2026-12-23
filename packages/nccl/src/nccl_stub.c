/* Keep NCCL outside the compiler and core runtime: libnccl.so.2 is loaded
 * lazily at runtime via dlopen so builds on CPU-only hosts and JVM/WASM targets
 * carry zero link-time dependency on NCCL. One-time library loading uses
 * pthread_once; handle tables and NCCL group depth are thread-local so
 * share-nothing std/domain threads stay isolated with zero single-thread locks.
 * The handle table stores only C resources, never borrowed Dawn values;
 * positive tokens are never reused, and retiring a handle always frees its node
 * so ASan/LSan never sees a leaked root. */
#include "dawn_ffi.h"
DAWN_FFI_REQUIRE(1);

#ifdef __wasi__
static dawn_adt *nccl_unsupported(void) {
  return dawn_ffi_err("nccl.unsupported_backend", "NCCL requires Linux native");
}
#else
#include <dlfcn.h>
#include <limits.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#define DAWN_NCCL_UNIQUE_ID_BYTES 128

typedef struct {
  char internal[DAWN_NCCL_UNIQUE_ID_BYTES];
} dawn_nccl_unique_id;

typedef void *dawn_nccl_comm;
typedef int dawn_nccl_result;

/* Standard NCCL 2.x ABI enum values (nccl.h). */
#define DAWN_NCCL_DTYPE_MAX 9 /* ncclInt8(0) .. ncclBfloat16(9) */
#define DAWN_NCCL_OP_MAX 4    /* ncclSum(0) .. ncclAvg(4) */

struct nccl_api {
  dawn_nccl_result (*get_version)(int *);
  const char *(*get_error_string)(dawn_nccl_result);
  dawn_nccl_result (*get_unique_id)(dawn_nccl_unique_id *);
  dawn_nccl_result (*comm_init_rank)(dawn_nccl_comm *, int, dawn_nccl_unique_id, int);
  dawn_nccl_result (*comm_split)(dawn_nccl_comm, int, int, dawn_nccl_comm *, void *);
  dawn_nccl_result (*comm_count)(dawn_nccl_comm, int *);
  dawn_nccl_result (*comm_user_rank)(dawn_nccl_comm, int *);
  dawn_nccl_result (*comm_destroy)(dawn_nccl_comm);
  dawn_nccl_result (*comm_abort)(dawn_nccl_comm);
  dawn_nccl_result (*all_reduce)(const void *, void *, size_t, int, int, dawn_nccl_comm, void *);
  dawn_nccl_result (*all_gather)(const void *, void *, size_t, int, dawn_nccl_comm, void *);
  dawn_nccl_result (*broadcast)(const void *, void *, size_t, int, int, dawn_nccl_comm, void *);
  dawn_nccl_result (*reduce_scatter)(const void *, void *, size_t, int, int, dawn_nccl_comm, void *);
  dawn_nccl_result (*send)(const void *, size_t, int, int, dawn_nccl_comm, void *);
  dawn_nccl_result (*recv)(void *, size_t, int, int, dawn_nccl_comm, void *);
  dawn_nccl_result (*group_start)(void);
  dawn_nccl_result (*group_end)(void);
};

struct cuda_ev_api {
  int (*event_create)(void **, unsigned int);
  int (*event_destroy)(void *);
  int (*event_record)(void *, void *);
  int (*stream_wait_event)(void *, void *, unsigned int);
};

static struct nccl_api api;
static void *library;
static const char *loader_kind;
static char loader_message[256];
static pthread_once_t load_once = PTHREAD_ONCE_INIT;

static struct cuda_ev_api cu_api;
static void *cu_library;
static const char *cu_loader_kind;
static char cu_loader_message[256];
static pthread_once_t cu_load_once = PTHREAD_ONCE_INIT;

static _Thread_local int group_depth = 0;

static void load_api_once(void) {
  void *lib = dlopen("libnccl.so.2", RTLD_NOW | RTLD_LOCAL);
  if (!lib) {
    const char *why = dlerror();
    loader_kind = "nccl.no_library";
    snprintf(loader_message, sizeof loader_message,
             "cannot load libnccl.so.2: %s", why ? why : "dlopen failed");
    return;
  }
#define RESOLVE(field, sym) do { \
  void *p_ = dlsym(lib, sym); \
  if (!p_) { \
    loader_kind = "nccl.no_symbol"; \
    snprintf(loader_message, sizeof loader_message, "libnccl.so.2 missing symbol %s", sym); \
    dlclose(lib); \
    memset(&api, 0, sizeof api); \
    return; \
  } \
  memcpy(&api.field, &p_, sizeof p_); \
} while (0)
  RESOLVE(get_version, "ncclGetVersion");
  RESOLVE(get_error_string, "ncclGetErrorString");
  RESOLVE(get_unique_id, "ncclGetUniqueId");
  RESOLVE(comm_init_rank, "ncclCommInitRank");
  RESOLVE(comm_split, "ncclCommSplit");
  RESOLVE(comm_count, "ncclCommCount");
  RESOLVE(comm_user_rank, "ncclCommUserRank");
  RESOLVE(comm_destroy, "ncclCommDestroy");
  RESOLVE(comm_abort, "ncclCommAbort");
  RESOLVE(all_reduce, "ncclAllReduce");
  RESOLVE(all_gather, "ncclAllGather");
  RESOLVE(broadcast, "ncclBroadcast");
  RESOLVE(reduce_scatter, "ncclReduceScatter");
  RESOLVE(send, "ncclSend");
  RESOLVE(recv, "ncclRecv");
  RESOLVE(group_start, "ncclGroupStart");
  RESOLVE(group_end, "ncclGroupEnd");
#undef RESOLVE
  __atomic_store_n(&library, lib, __ATOMIC_RELEASE);
}

static dawn_adt *load_api(void) {
  pthread_once(&load_once, load_api_once);
  if (__atomic_load_n(&library, __ATOMIC_ACQUIRE)) return NULL;
  return dawn_ffi_err(loader_kind ? loader_kind : "nccl.no_library",
                      loader_message[0] ? loader_message : "cannot load libnccl.so.2");
}

static void load_cuda_ev_api_once(void) {
  void *lib = dlopen("libcuda.so.1", RTLD_NOW | RTLD_LOCAL);
  if (!lib) {
    const char *why = dlerror();
    cu_loader_kind = "nccl.no_cuda";
    snprintf(cu_loader_message, sizeof cu_loader_message,
             "cannot load libcuda.so.1: %s", why ? why : "dlopen failed");
    return;
  }
#define RESOLVE_CU(field, sym) do { \
  void *p_ = dlsym(lib, sym); \
  if (!p_) { \
    cu_loader_kind = "nccl.no_cuda_symbol"; \
    snprintf(cu_loader_message, sizeof cu_loader_message, "libcuda.so.1 missing symbol %s", sym); \
    dlclose(lib); \
    memset(&cu_api, 0, sizeof cu_api); \
    return; \
  } \
  memcpy(&cu_api.field, &p_, sizeof p_); \
} while (0)
  RESOLVE_CU(event_create, "cuEventCreate");
  RESOLVE_CU(event_destroy, "cuEventDestroy_v2");
  RESOLVE_CU(event_record, "cuEventRecord");
  RESOLVE_CU(stream_wait_event, "cuStreamWaitEvent");
#undef RESOLVE_CU
  __atomic_store_n(&cu_library, lib, __ATOMIC_RELEASE);
}

static dawn_adt *load_cuda_ev_api(void) {
  pthread_once(&cu_load_once, load_cuda_ev_api_once);
  if (__atomic_load_n(&cu_library, __ATOMIC_ACQUIRE)) return NULL;
  return dawn_ffi_err(cu_loader_kind ? cu_loader_kind : "nccl.no_cuda",
                      cu_loader_message[0] ? cu_loader_message : "cannot load libcuda.so.1");
}

struct ev_handle {
  int64_t token;
  void *ev;
  struct ev_handle *next;
};

static _Thread_local struct ev_handle *ev_handles;
static _Thread_local int64_t next_ev_token = 1;

static struct ev_handle *find_ev(int64_t token) {
  for (struct ev_handle *h = ev_handles; h; h = h->next) {
    if (h->token == token) return h;
  }
  return NULL;
}

static struct ev_handle *new_ev(void *ev) {
  if (next_ev_token == INT64_MAX) return NULL;
  struct ev_handle *h = (struct ev_handle *)calloc(1, sizeof *h);
  if (!h) return NULL;
  h->token = next_ev_token++;
  h->ev = ev;
  h->next = ev_handles;
  ev_handles = h;
  return h;
}

static void forget_ev(struct ev_handle *h) {
  struct ev_handle **p = &ev_handles;
  while (*p && *p != h) p = &(*p)->next;
  if (*p == h) *p = h->next;
  free(h);
}

static dawn_adt *cu_ev_fail(const char *call, int r) {
  char msg[160];
  snprintf(msg, sizeof msg, "%s: CUresult %d", call, r);
  return dawn_ffi_err("nccl.cuda_event_error", msg);
}

struct nccl_handle {
  int64_t token;
  dawn_nccl_comm comm;
  int world_size;
  int rank;
  struct nccl_handle *next;
};

static _Thread_local struct nccl_handle *handles;
static _Thread_local int64_t next_token = 1;

static struct nccl_handle *find_handle(int64_t token) {
  for (struct nccl_handle *h = handles; h; h = h->next) {
    if (h->token == token) return h;
  }
  return NULL;
}

static struct nccl_handle *new_handle(dawn_nccl_comm comm, int world_size, int rank) {
  if (next_token == INT64_MAX) return NULL;
  struct nccl_handle *h = (struct nccl_handle *)calloc(1, sizeof *h);
  if (!h) return NULL;
  h->token = next_token++;
  h->comm = comm;
  h->world_size = world_size;
  h->rank = rank;
  h->next = handles;
  handles = h;
  return h;
}

static void forget_handle(struct nccl_handle *h) {
  struct nccl_handle **p = &handles;
  while (*p && *p != h) p = &(*p)->next;
  if (*p == h) *p = h->next;
  free(h);
}

static dawn_adt *nccl_unit(void) { return dawn_ffi_ok(dawn_ffi_box_unit()); }
static dawn_adt *nccl_int(int64_t v) { return dawn_ffi_ok(dawn_ffi_box_int(v)); }

static dawn_adt *nccl_invalid(void) {
  return dawn_ffi_err("nccl.invalid_handle", "expired or unknown NCCL communicator handle");
}

static dawn_adt *nccl_fail(const char *call, dawn_nccl_result r) {
  const char *kind = "nccl.error";
  switch (r) {
    case 1: kind = "nccl.unhandled_cuda_error"; break;
    case 2: kind = "nccl.system_error"; break;
    case 3: kind = "nccl.internal_error"; break;
    case 4: kind = "nccl.invalid_argument"; break;
    case 5: kind = "nccl.invalid_usage"; break;
    case 6: kind = "nccl.remote_error"; break;
    case 7: kind = "nccl.in_progress"; break;
    default: kind = "nccl.error"; break;
  }
  const char *desc = api.get_error_string ? api.get_error_string(r) : "NCCL call failed";
  char msg[256];
  snprintf(msg, sizeof msg, "%s: ncclResult %d (%s)", call, r, desc ? desc : "unknown");
  return dawn_ffi_err(kind, msg);
}

static dawn_adt *destroy_handle(int64_t token, bool quiet) {
  struct nccl_handle *h = find_handle(token);
  if (!h) return quiet ? nccl_unit() : nccl_invalid();
  dawn_nccl_comm comm = h->comm;
  forget_handle(h);
  dawn_nccl_result r = api.comm_destroy(comm);
  if (r != 0) return nccl_fail("ncclCommDestroy", r);
  return nccl_unit();
}
#endif

dawn_adt *DAWN_EXTERN(nccl_version)(void) {
#ifdef __wasi__
  return nccl_unsupported();
#else
  dawn_adt *err = load_api();
  if (err) return err;
  int ver = 0;
  dawn_nccl_result r = api.get_version(&ver);
  if (r != 0) return nccl_fail("ncclGetVersion", r);
  return nccl_int((int64_t)ver);
#endif
}

dawn_adt *DAWN_EXTERN(nccl_get_unique_id)(void) {
#ifdef __wasi__
  return nccl_unsupported();
#else
  dawn_adt *err = load_api();
  if (err) return err;
  dawn_nccl_unique_id uid;
  memset(&uid, 0, sizeof uid);
  dawn_nccl_result r = api.get_unique_id(&uid);
  if (r != 0) return nccl_fail("ncclGetUniqueId", r);
  return dawn_ffi_ok(dawn_ffi_bytes_copy(uid.internal, DAWN_NCCL_UNIQUE_ID_BYTES));
#endif
}

dawn_adt *DAWN_EXTERN(nccl_comm_init_rank)(int64_t world_size, int64_t rank, const dawn_bytes *uid_bytes) {
#ifdef __wasi__
  (void)world_size; (void)rank; (void)uid_bytes;
  return nccl_unsupported();
#else
  if (world_size <= 0 || world_size > INT_MAX) {
    return dawn_ffi_err("nccl.bad_argument", "nccl_comm_init_rank: world_size must be positive");
  }
  if (rank < 0 || rank >= world_size) {
    return dawn_ffi_err("nccl.bad_argument", "nccl_comm_init_rank: rank must be in [0, world_size)");
  }
  if (dawn_ffi_bytes_len(uid_bytes) != DAWN_NCCL_UNIQUE_ID_BYTES) {
    return dawn_ffi_err("nccl.bad_unique_id", "nccl_comm_init_rank: unique id must be exactly 128 bytes");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  dawn_nccl_unique_id uid;
  memcpy(uid.internal, dawn_ffi_bytes_data(uid_bytes), DAWN_NCCL_UNIQUE_ID_BYTES);
  dawn_nccl_comm comm = NULL;
  dawn_nccl_result r = api.comm_init_rank(&comm, (int)world_size, uid, (int)rank);
  if (r != 0) return nccl_fail("ncclCommInitRank", r);
  struct nccl_handle *h = new_handle(comm, (int)world_size, (int)rank);
  if (!h) {
    (void)api.comm_destroy(comm);
    return dawn_ffi_err("nccl.no_memory", "nccl_comm_init_rank: handle allocation failed");
  }
  return nccl_int(h->token);
#endif
}

dawn_adt *DAWN_EXTERN(nccl_comm_destroy)(int64_t token) {
#ifdef __wasi__
  (void)token;
  return nccl_unsupported();
#else
  dawn_adt *err = load_api();
  if (err) return err;
  return destroy_handle(token, false);
#endif
}

dawn_adt *DAWN_EXTERN(nccl_comm_release)(int64_t token) {
#ifdef __wasi__
  (void)token;
  return nccl_unsupported();
#else
  if (!__atomic_load_n(&library, __ATOMIC_ACQUIRE)) return nccl_unit();
  return destroy_handle(token, true);
#endif
}

dawn_adt *DAWN_EXTERN(nccl_comm_abort)(int64_t token) {
#ifdef __wasi__
  (void)token;
  return nccl_unsupported();
#else
  dawn_adt *err = load_api();
  if (err) return err;
  struct nccl_handle *h = find_handle(token);
  if (!h) return nccl_invalid();
  dawn_nccl_comm comm = h->comm;
  forget_handle(h);
  dawn_nccl_result r = api.comm_abort(comm);
  if (r != 0) return nccl_fail("ncclCommAbort", r);
  return nccl_unit();
#endif
}

dawn_adt *DAWN_EXTERN(nccl_group_start)(void) {
#ifdef __wasi__
  return nccl_unsupported();
#else
  dawn_adt *err = load_api();
  if (err) return err;
  dawn_nccl_result r = api.group_start();
  if (r != 0) return nccl_fail("ncclGroupStart", r);
  int prev = group_depth;
  group_depth = prev + 1;
  return nccl_int((int64_t)prev);
#endif
}

dawn_adt *DAWN_EXTERN(nccl_group_end)(void) {
#ifdef __wasi__
  return nccl_unsupported();
#else
  dawn_adt *err = load_api();
  if (err) return err;
  if (group_depth <= 0) {
    return dawn_ffi_err("nccl.bad_group", "ncclGroupEnd: no active group");
  }
  group_depth -= 1;
  dawn_nccl_result r = api.group_end();
  if (r != 0) return nccl_fail("ncclGroupEnd", r);
  return nccl_unit();
#endif
}

dawn_adt *DAWN_EXTERN(nccl_group_release)(int64_t prev_depth) {
#ifdef __wasi__
  (void)prev_depth;
  return nccl_unsupported();
#else
  if (!__atomic_load_n(&library, __ATOMIC_ACQUIRE)) return nccl_unit();
  if ((int64_t)group_depth <= prev_depth) return nccl_unit();
  group_depth -= 1;
  dawn_nccl_result r = api.group_end();
  if (r != 0) return nccl_fail("ncclGroupEnd", r);
  return nccl_unit();
#endif
}

dawn_adt *DAWN_EXTERN(nccl_comm_split)(int64_t token, int64_t color, int64_t key) {
#ifdef __wasi__
  (void)token; (void)color; (void)key;
  return nccl_unsupported();
#else
  if (color < 0 || color > INT_MAX) {
    return dawn_ffi_err("nccl.bad_argument", "ncclCommSplit: color must be non-negative");
  }
  if (key < INT_MIN || key > INT_MAX) {
    return dawn_ffi_err("nccl.bad_argument", "ncclCommSplit: key out of 32-bit range");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  struct nccl_handle *h = find_handle(token);
  if (!h) return nccl_invalid();
  dawn_nccl_comm new_comm = NULL;
  dawn_nccl_result r = api.comm_split(h->comm, (int)color, (int)key, &new_comm, NULL);
  if (r != 0) return nccl_fail("ncclCommSplit", r);
  if (!new_comm) {
    return dawn_ffi_err("nccl.internal_error", "ncclCommSplit returned null communicator");
  }
  int cnt = 0;
  int rk = 0;
  r = api.comm_count(new_comm, &cnt);
  if (r != 0) {
    (void)api.comm_destroy(new_comm);
    return nccl_fail("ncclCommCount", r);
  }
  r = api.comm_user_rank(new_comm, &rk);
  if (r != 0) {
    (void)api.comm_destroy(new_comm);
    return nccl_fail("ncclCommUserRank", r);
  }
  struct nccl_handle *nh = new_handle(new_comm, cnt, rk);
  if (!nh) {
    (void)api.comm_destroy(new_comm);
    return dawn_ffi_err("nccl.no_memory", "ncclCommSplit: handle allocation failed");
  }
  return nccl_int(nh->token);
#endif
}

dawn_adt *DAWN_EXTERN(nccl_comm_world_size)(int64_t token) {
#ifdef __wasi__
  (void)token;
  return nccl_unsupported();
#else
  struct nccl_handle *h = find_handle(token);
  if (!h) return nccl_invalid();
  return nccl_int((int64_t)h->world_size);
#endif
}

dawn_adt *DAWN_EXTERN(nccl_comm_rank)(int64_t token) {
#ifdef __wasi__
  (void)token;
  return nccl_unsupported();
#else
  struct nccl_handle *h = find_handle(token);
  if (!h) return nccl_invalid();
  return nccl_int((int64_t)h->rank);
#endif
}

dawn_adt *DAWN_EXTERN(nccl_all_reduce_raw)(int64_t token, int64_t send_ptr, int64_t recv_ptr,
                                           int64_t count, int64_t dtype_code, int64_t op_code,
                                           int64_t stream_ptr) {
#ifdef __wasi__
  (void)token; (void)send_ptr; (void)recv_ptr; (void)count;
  (void)dtype_code; (void)op_code; (void)stream_ptr;
  return nccl_unsupported();
#else
  if (count < 0) return dawn_ffi_err("nccl.bad_argument", "ncclAllReduce: negative element count");
  if (dtype_code < 0 || dtype_code > DAWN_NCCL_DTYPE_MAX) {
    return dawn_ffi_err("nccl.bad_argument", "ncclAllReduce: invalid dtype code");
  }
  if (op_code < 0 || op_code > DAWN_NCCL_OP_MAX) {
    return dawn_ffi_err("nccl.bad_argument", "ncclAllReduce: invalid reduction op code");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  struct nccl_handle *h = find_handle(token);
  if (!h) return nccl_invalid();
  if (count == 0) return nccl_unit();
  if (send_ptr == 0 || recv_ptr == 0) {
    return dawn_ffi_err("nccl.bad_argument", "ncclAllReduce: null device pointer");
  }
  dawn_nccl_result r = api.all_reduce((const void *)(uintptr_t)(uint64_t)send_ptr,
                                      (void *)(uintptr_t)(uint64_t)recv_ptr,
                                      (size_t)count, (int)dtype_code, (int)op_code,
                                      h->comm, (void *)(intptr_t)stream_ptr);
  if (r != 0) return nccl_fail("ncclAllReduce", r);
  return nccl_unit();
#endif
}

dawn_adt *DAWN_EXTERN(nccl_all_gather_raw)(int64_t token, int64_t send_ptr, int64_t recv_ptr,
                                           int64_t send_count, int64_t dtype_code, int64_t stream_ptr) {
#ifdef __wasi__
  (void)token; (void)send_ptr; (void)recv_ptr; (void)send_count;
  (void)dtype_code; (void)stream_ptr;
  return nccl_unsupported();
#else
  if (send_count < 0) return dawn_ffi_err("nccl.bad_argument", "ncclAllGather: negative send_count");
  if (dtype_code < 0 || dtype_code > DAWN_NCCL_DTYPE_MAX) {
    return dawn_ffi_err("nccl.bad_argument", "ncclAllGather: invalid dtype code");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  struct nccl_handle *h = find_handle(token);
  if (!h) return nccl_invalid();
  if (send_count == 0) return nccl_unit();
  if (send_ptr == 0 || recv_ptr == 0) {
    return dawn_ffi_err("nccl.bad_argument", "ncclAllGather: null device pointer");
  }
  dawn_nccl_result r = api.all_gather((const void *)(uintptr_t)(uint64_t)send_ptr,
                                      (void *)(uintptr_t)(uint64_t)recv_ptr,
                                      (size_t)send_count, (int)dtype_code,
                                      h->comm, (void *)(intptr_t)stream_ptr);
  if (r != 0) return nccl_fail("ncclAllGather", r);
  return nccl_unit();
#endif
}

dawn_adt *DAWN_EXTERN(nccl_broadcast_raw)(int64_t token, int64_t send_ptr, int64_t recv_ptr,
                                          int64_t count, int64_t dtype_code, int64_t root,
                                          int64_t stream_ptr) {
#ifdef __wasi__
  (void)token; (void)send_ptr; (void)recv_ptr; (void)count;
  (void)dtype_code; (void)root; (void)stream_ptr;
  return nccl_unsupported();
#else
  if (count < 0) return dawn_ffi_err("nccl.bad_argument", "ncclBroadcast: negative element count");
  if (dtype_code < 0 || dtype_code > DAWN_NCCL_DTYPE_MAX) {
    return dawn_ffi_err("nccl.bad_argument", "ncclBroadcast: invalid dtype code");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  struct nccl_handle *h = find_handle(token);
  if (!h) return nccl_invalid();
  if (root < 0 || root >= h->world_size) {
    return dawn_ffi_err("nccl.bad_argument", "ncclBroadcast: root rank out of range");
  }
  if (count == 0) return nccl_unit();
  if (send_ptr == 0 || recv_ptr == 0) {
    return dawn_ffi_err("nccl.bad_argument", "ncclBroadcast: null device pointer");
  }
  dawn_nccl_result r = api.broadcast((const void *)(uintptr_t)(uint64_t)send_ptr,
                                     (void *)(uintptr_t)(uint64_t)recv_ptr,
                                     (size_t)count, (int)dtype_code, (int)root,
                                     h->comm, (void *)(intptr_t)stream_ptr);
  if (r != 0) return nccl_fail("ncclBroadcast", r);
  return nccl_unit();
#endif
}

dawn_adt *DAWN_EXTERN(nccl_reduce_scatter_raw)(int64_t token, int64_t send_ptr, int64_t recv_ptr,
                                               int64_t recv_count, int64_t dtype_code, int64_t op_code,
                                               int64_t stream_ptr) {
#ifdef __wasi__
  (void)token; (void)send_ptr; (void)recv_ptr; (void)recv_count;
  (void)dtype_code; (void)op_code; (void)stream_ptr;
  return nccl_unsupported();
#else
  if (recv_count < 0) return dawn_ffi_err("nccl.bad_argument", "ncclReduceScatter: negative recv_count");
  if (dtype_code < 0 || dtype_code > DAWN_NCCL_DTYPE_MAX) {
    return dawn_ffi_err("nccl.bad_argument", "ncclReduceScatter: invalid dtype code");
  }
  if (op_code < 0 || op_code > DAWN_NCCL_OP_MAX) {
    return dawn_ffi_err("nccl.bad_argument", "ncclReduceScatter: invalid reduction op code");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  struct nccl_handle *h = find_handle(token);
  if (!h) return nccl_invalid();
  if (recv_count == 0) return nccl_unit();
  if (send_ptr == 0 || recv_ptr == 0) {
    return dawn_ffi_err("nccl.bad_argument", "ncclReduceScatter: null device pointer");
  }
  dawn_nccl_result r = api.reduce_scatter((const void *)(uintptr_t)(uint64_t)send_ptr,
                                          (void *)(uintptr_t)(uint64_t)recv_ptr,
                                          (size_t)recv_count, (int)dtype_code, (int)op_code,
                                          h->comm, (void *)(intptr_t)stream_ptr);
  if (r != 0) return nccl_fail("ncclReduceScatter", r);
  return nccl_unit();
#endif
}

dawn_adt *DAWN_EXTERN(nccl_send_raw)(int64_t token, int64_t send_ptr, int64_t count,
                                     int64_t dtype_code, int64_t peer, int64_t stream_ptr) {
#ifdef __wasi__
  (void)token; (void)send_ptr; (void)count; (void)dtype_code; (void)peer; (void)stream_ptr;
  return nccl_unsupported();
#else
  if (count < 0) return dawn_ffi_err("nccl.bad_argument", "ncclSend: negative element count");
  if (dtype_code < 0 || dtype_code > DAWN_NCCL_DTYPE_MAX) {
    return dawn_ffi_err("nccl.bad_argument", "ncclSend: invalid dtype code");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  struct nccl_handle *h = find_handle(token);
  if (!h) return nccl_invalid();
  if (peer < 0 || peer >= h->world_size) {
    return dawn_ffi_err("nccl.bad_argument", "ncclSend: peer rank out of range");
  }
  if (count == 0) return nccl_unit();
  if (send_ptr == 0) {
    return dawn_ffi_err("nccl.bad_argument", "ncclSend: null device pointer");
  }
  dawn_nccl_result r = api.send((const void *)(uintptr_t)(uint64_t)send_ptr,
                                (size_t)count, (int)dtype_code, (int)peer,
                                h->comm, (void *)(intptr_t)stream_ptr);
  if (r != 0) return nccl_fail("ncclSend", r);
  return nccl_unit();
#endif
}

dawn_adt *DAWN_EXTERN(nccl_recv_raw)(int64_t token, int64_t recv_ptr, int64_t count,
                                     int64_t dtype_code, int64_t peer, int64_t stream_ptr) {
#ifdef __wasi__
  (void)token; (void)recv_ptr; (void)count; (void)dtype_code; (void)peer; (void)stream_ptr;
  return nccl_unsupported();
#else
  if (count < 0) return dawn_ffi_err("nccl.bad_argument", "ncclRecv: negative element count");
  if (dtype_code < 0 || dtype_code > DAWN_NCCL_DTYPE_MAX) {
    return dawn_ffi_err("nccl.bad_argument", "ncclRecv: invalid dtype code");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  struct nccl_handle *h = find_handle(token);
  if (!h) return nccl_invalid();
  if (peer < 0 || peer >= h->world_size) {
    return dawn_ffi_err("nccl.bad_argument", "ncclRecv: peer rank out of range");
  }
  if (count == 0) return nccl_unit();
  if (recv_ptr == 0) {
    return dawn_ffi_err("nccl.bad_argument", "ncclRecv: null device pointer");
  }
  dawn_nccl_result r = api.recv((void *)(uintptr_t)(uint64_t)recv_ptr,
                                (size_t)count, (int)dtype_code, (int)peer,
                                h->comm, (void *)(intptr_t)stream_ptr);
  if (r != 0) return nccl_fail("ncclRecv", r);
  return nccl_unit();
#endif
}

dawn_adt *DAWN_EXTERN(nccl_event_create)(void) {
#ifdef __wasi__
  return nccl_unsupported();
#else
  dawn_adt *err = load_cuda_ev_api();
  if (err) return err;
  void *ev = NULL;
  /* CU_EVENT_DISABLE_TIMING = 0x2 for low-overhead cross-stream dependency sync. */
  int r = cu_api.event_create(&ev, 2u);
  if (r != 0) return cu_ev_fail("cuEventCreate", r);
  struct ev_handle *h = new_ev(ev);
  if (!h) {
    (void)cu_api.event_destroy(ev);
    return dawn_ffi_err("nccl.no_memory", "nccl_event_create: handle allocation failed");
  }
  return nccl_int(h->token);
#endif
}

dawn_adt *DAWN_EXTERN(nccl_event_destroy)(int64_t token) {
#ifdef __wasi__
  (void)token;
  return nccl_unsupported();
#else
  struct ev_handle *h = find_ev(token);
  if (!h) return dawn_ffi_err("nccl.invalid_event", "expired or unknown CUDA sync event handle");
  dawn_adt *err = load_cuda_ev_api();
  if (err) return err;
  void *ev = h->ev;
  forget_ev(h);
  int r = cu_api.event_destroy(ev);
  if (r != 0) return cu_ev_fail("cuEventDestroy", r);
  return nccl_unit();
#endif
}

dawn_adt *DAWN_EXTERN(nccl_event_release)(int64_t token) {
#ifdef __wasi__
  (void)token;
  return nccl_unsupported();
#else
  if (!__atomic_load_n(&cu_library, __ATOMIC_ACQUIRE)) return nccl_unit();
  struct ev_handle *h = find_ev(token);
  if (!h) return nccl_unit();
  void *ev = h->ev;
  forget_ev(h);
  int r = cu_api.event_destroy(ev);
  if (r != 0) return cu_ev_fail("cuEventDestroy", r);
  return nccl_unit();
#endif
}

dawn_adt *DAWN_EXTERN(nccl_event_record_raw)(int64_t token, int64_t stream_ptr) {
#ifdef __wasi__
  (void)token; (void)stream_ptr;
  return nccl_unsupported();
#else
  struct ev_handle *h = find_ev(token);
  if (!h) return dawn_ffi_err("nccl.invalid_event", "expired or unknown CUDA sync event handle");
  dawn_adt *err = load_cuda_ev_api();
  if (err) return err;
  int r = cu_api.event_record(h->ev, (void *)(intptr_t)stream_ptr);
  if (r != 0) return cu_ev_fail("cuEventRecord", r);
  return nccl_unit();
#endif
}

dawn_adt *DAWN_EXTERN(nccl_stream_wait_event_raw)(int64_t stream_ptr, int64_t token) {
#ifdef __wasi__
  (void)stream_ptr; (void)token;
  return nccl_unsupported();
#else
  struct ev_handle *h = find_ev(token);
  if (!h) return dawn_ffi_err("nccl.invalid_event", "expired or unknown CUDA sync event handle");
  dawn_adt *err = load_cuda_ev_api();
  if (err) return err;
  int r = cu_api.stream_wait_event((void *)(intptr_t)stream_ptr, h->ev, 0u);
  if (r != 0) return cu_ev_fail("cuStreamWaitEvent", r);
  return nccl_unit();
#endif
}
