/* Extended CUDA Driver API FFI stub for packages/cudax.
 *
 * Why a standalone package stub instead of editing runtime/c/dawn_rt_gpu_cuda.c:
 *   1. Zero compile-time or link-time CUDA dependency: libcuda.so.1 is loaded
 *      lazily via dlopen(..., RTLD_NOW | RTLD_LOCAL) so CPU-only hosts, JVM,
 *      and WASM builds carry zero DT_NEEDED entry for libcuda.
 *   2. Zero invalidation of the three-card tile-gpu-diff shared ledger digest:
 *      std/gpu.dawn and runtime/c/dawn_rt_gpu_cuda.c stay byte-identical while
 *      cudax shares the exact same CUDA Primary Context and CUstream via
 *      std/gpu.device_ptr_raw and std/gpu.stream_ptr_raw (including inside
 *      std/gpu.capture_graph).
 *   3. Unlocks cuLaunchKernelEx attributes (Programmatic Dependent Launch ID 6,
 *      Cluster Dimension ID 4), arbitrary thread-block dimensions, dynamic
 *      shared memory (> 48 KiB opt-in), and 128-byte 128-byte-aligned
 *      CUtensorMap descriptors (cuTensorMapEncodeTiled) passed by value. */
#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif
#include "dawn_ffi.h"
DAWN_FFI_REQUIRE(1);

#ifdef __wasi__
static dawn_adt *cudax_unsupported(void) {
  return dawn_ffi_err("cudax.unsupported_backend", "cudax requires Linux native");
}
#else
#include <dlfcn.h>
#include <limits.h>
#include <pthread.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

/* Frozen CUDA Driver API 12/13 ABI constants verified against cuda.h. */
#define DAWN_CU_LAUNCH_ATTR_CLUSTER_DIMENSION 4
#define DAWN_CU_LAUNCH_ATTR_PROGRAMMATIC_STREAM_SERIALIZATION 6

#define DAWN_CU_FUNC_ATTR_MAX_THREADS_PER_BLOCK 0
#define DAWN_CU_FUNC_ATTR_SHARED_SIZE_BYTES 1
#define DAWN_CU_FUNC_ATTR_LOCAL_SIZE_BYTES 3
#define DAWN_CU_FUNC_ATTR_NUM_REGS 4
#define DAWN_CU_FUNC_ATTR_MAX_DYNAMIC_SHARED_SIZE_BYTES 8
#define DAWN_CU_FUNC_ATTR_NON_PORTABLE_CLUSTER_SIZE_ALLOWED 14

#define DAWN_CU_TMA_DTYPE_MAX 15
#define DAWN_CU_TMA_INTERLEAVE_MAX 2
#define DAWN_CU_TMA_SWIZZLE_MAX 3
#define DAWN_CU_TMA_L2_MAX 3
#define DAWN_CU_TMA_OOB_MAX 1

#define DAWN_CU_IPC_HANDLE_SIZE 64
#define DAWN_CU_IPC_MEM_LAZY_ENABLE_PEER_ACCESS 0x1u

#define DAWN_CUDAX_ARG_PTR 1
#define DAWN_CUDAX_ARG_I32 2
#define DAWN_CUDAX_ARG_I64 3
#define DAWN_CUDAX_ARG_F32 4
#define DAWN_CUDAX_ARG_F64 5
#define DAWN_CUDAX_ARG_TMA 6

typedef int dawn_cu_res;
typedef void *dawn_cu_mod;
typedef void *dawn_cu_fn;
typedef void *dawn_cu_stream;

typedef union {
  char pad[64];
  struct {
    unsigned int x;
    unsigned int y;
    unsigned int z;
  } cluster_dim;
  int pdl_allowed;
} dawn_cu_launch_attr_val;

typedef struct {
  int id;
  char pad[4];
  dawn_cu_launch_attr_val value;
} dawn_cu_launch_attr;

typedef struct {
  unsigned int grid_x;
  unsigned int grid_y;
  unsigned int grid_z;
  unsigned int block_x;
  unsigned int block_y;
  unsigned int block_z;
  unsigned int shared_mem_bytes;
  dawn_cu_stream stream;
  dawn_cu_launch_attr *attrs;
  unsigned int num_attrs;
} dawn_cu_launch_config;

typedef struct {
  _Alignas(128) uint64_t opaque[16];
} dawn_cu_tensor_map;

typedef struct {
  char reserved[DAWN_CU_IPC_HANDLE_SIZE];
} dawn_cu_ipc_mem_handle;

_Static_assert(sizeof(dawn_cu_ipc_mem_handle) == 64, "CUipcMemHandle must be 64 bytes");

_Static_assert(sizeof(dawn_cu_launch_attr_val) == 64, "CUlaunchAttributeValue must be 64 bytes");
_Static_assert(sizeof(dawn_cu_launch_attr) == 72, "CUlaunchAttribute must be 72 bytes");
_Static_assert(offsetof(dawn_cu_launch_attr, value) == 8, "CUlaunchAttribute.value offset must be 8");
_Static_assert(sizeof(dawn_cu_launch_config) == 56, "CUlaunchConfig must be 56 bytes");
_Static_assert(offsetof(dawn_cu_launch_config, block_x) == 12, "CUlaunchConfig.blockDimX offset must be 12");
_Static_assert(offsetof(dawn_cu_launch_config, shared_mem_bytes) == 24, "CUlaunchConfig.sharedMemBytes offset must be 24");
_Static_assert(offsetof(dawn_cu_launch_config, stream) == 32, "CUlaunchConfig.hStream offset must be 32");
_Static_assert(offsetof(dawn_cu_launch_config, attrs) == 40, "CUlaunchConfig.attrs offset must be 40");
_Static_assert(offsetof(dawn_cu_launch_config, num_attrs) == 48, "CUlaunchConfig.numAttrs offset must be 48");
_Static_assert(sizeof(dawn_cu_tensor_map) == 128, "CUtensorMap must be 128 bytes");
_Static_assert(_Alignof(dawn_cu_tensor_map) == 128, "CUtensorMap must be 128-byte aligned");

struct cudax_api {
  dawn_cu_res (*get_error_name)(dawn_cu_res, const char **);
  dawn_cu_res (*init)(unsigned int);
  dawn_cu_res (*driver_get_version)(int *);
  dawn_cu_res (*module_load_data)(dawn_cu_mod *, const void *);
  dawn_cu_res (*module_unload)(dawn_cu_mod);
  dawn_cu_res (*module_get_function)(dawn_cu_fn *, dawn_cu_mod, const char *);
  dawn_cu_res (*func_get_attribute)(int *, int, dawn_cu_fn);
  dawn_cu_res (*func_set_attribute)(dawn_cu_fn, int, int);
  dawn_cu_res (*launch_kernel_ex)(const dawn_cu_launch_config *, dawn_cu_fn, void **, void **);
  dawn_cu_res (*tma_encode_tiled)(dawn_cu_tensor_map *, int, uint32_t, void *, const uint64_t *,
                                  const uint64_t *, const uint32_t *, const uint32_t *, int, int,
                                  int, int);
  dawn_cu_res (*device_get)(int *, int);
  dawn_cu_res (*device_can_access_peer)(int *, int, int);
  dawn_cu_res (*ipc_get_mem_handle)(dawn_cu_ipc_mem_handle *, uint64_t);
  dawn_cu_res (*ipc_open_mem_handle)(uint64_t *, dawn_cu_ipc_mem_handle, unsigned int);
  dawn_cu_res (*ipc_close_mem_handle)(uint64_t);
};

static struct cudax_api api;
static void *cu_lib;
static int cu_driver_ver;
static const char *loader_kind;
static char loader_message[256];
static pthread_once_t load_once = PTHREAD_ONCE_INIT;

static void load_api_once(void) {
  void *lib = dlopen("libcuda.so.1", RTLD_NOW | RTLD_LOCAL);
  if (!lib) {
    const char *why = dlerror();
    loader_kind = "cudax.no_driver";
    snprintf(loader_message, sizeof loader_message,
             "cannot load libcuda.so.1: %s", why ? why : "dlopen failed");
    return;
  }
#define RESOLVE(field, sym) do { \
  void *p_ = dlsym(lib, sym); \
  if (!p_) { \
    loader_kind = "cudax.driver_too_old"; \
    snprintf(loader_message, sizeof loader_message, "libcuda.so.1 missing symbol %s", sym); \
    dlclose(lib); \
    memset(&api, 0, sizeof api); \
    return; \
  } \
  memcpy(&api.field, &p_, sizeof p_); \
} while (0)
  RESOLVE(get_error_name, "cuGetErrorName");
  RESOLVE(init, "cuInit");
  RESOLVE(driver_get_version, "cuDriverGetVersion");
  RESOLVE(module_load_data, "cuModuleLoadData");
  RESOLVE(module_unload, "cuModuleUnload");
  RESOLVE(module_get_function, "cuModuleGetFunction");
  RESOLVE(func_get_attribute, "cuFuncGetAttribute");
  RESOLVE(func_set_attribute, "cuFuncSetAttribute");
  RESOLVE(launch_kernel_ex, "cuLaunchKernelEx");
#undef RESOLVE
  /* Optional on pre-12.0 drivers; validated when encode_tma_tiled_2d is called. */
  {
    void *p_ = dlsym(lib, "cuTensorMapEncodeTiled");
    if (p_) memcpy(&api.tma_encode_tiled, &p_, sizeof p_);
  }
  /* Optional CUDA IPC / P2P Driver API symbols (64-bit cuIpcOpenMemHandle_v2). */
  {
    void *p_ = dlsym(lib, "cuDeviceGet");
    if (p_) memcpy(&api.device_get, &p_, sizeof p_);
    p_ = dlsym(lib, "cuDeviceCanAccessPeer");
    if (p_) memcpy(&api.device_can_access_peer, &p_, sizeof p_);
    p_ = dlsym(lib, "cuIpcGetMemHandle");
    if (p_) memcpy(&api.ipc_get_mem_handle, &p_, sizeof p_);
    p_ = dlsym(lib, "cuIpcOpenMemHandle_v2");
    if (p_) memcpy(&api.ipc_open_mem_handle, &p_, sizeof p_);
    p_ = dlsym(lib, "cuIpcCloseMemHandle");
    if (p_) memcpy(&api.ipc_close_mem_handle, &p_, sizeof p_);
  }
  dawn_cu_res r = api.init(0);
  if (r != 0) {
    const char *ename = NULL;
    if (api.get_error_name(r, &ename) != 0 || !ename) ename = "CUDA_ERROR_UNKNOWN";
    loader_kind = "cudax.no_driver";
    snprintf(loader_message, sizeof loader_message, "cuInit failed: CUresult %d (%s)", r, ename);
    dlclose(lib);
    memset(&api, 0, sizeof api);
    return;
  }
  int ver = 0;
  if (api.driver_get_version(&ver) == 0) cu_driver_ver = ver;
  __atomic_store_n(&cu_lib, lib, __ATOMIC_RELEASE);
}

static dawn_adt *load_api(void) {
  pthread_once(&load_once, load_api_once);
  if (__atomic_load_n(&cu_lib, __ATOMIC_ACQUIRE)) return NULL;
  return dawn_ffi_err(loader_kind ? loader_kind : "cudax.no_driver",
                      loader_message[0] ? loader_message : "cannot load libcuda.so.1");
}

static dawn_adt *cudax_cu_fail(const char *call, dawn_cu_res r) {
  const char *name = NULL;
  if (!api.get_error_name || api.get_error_name(r, &name) != 0 || !name) {
    name = "CUDA_ERROR_UNKNOWN";
  }
  char kind[128];
  char msg[256];
  snprintf(kind, sizeof kind, "cuda.%s", name);
  snprintf(msg, sizeof msg, "%s: CUresult %d (%s)", call, r, name);
  return dawn_ffi_err(kind, msg);
}

static dawn_adt *cudax_ok_unit(void) { return dawn_ffi_ok(dawn_ffi_box_unit()); }
static dawn_adt *cudax_ok_int(int64_t v) { return dawn_ffi_ok(dawn_ffi_box_int(v)); }

/* ---- monotonic handle tables (thread-local, zero Dawn value retention) ---- */

struct mod_handle {
  int64_t token;
  dawn_cu_mod mod;
  struct mod_handle *next;
};

struct kern_handle {
  int64_t token;
  int64_t mod_token;
  dawn_cu_fn fn;
  int max_dyn_smem;
  bool nonport_cluster_set;
  struct kern_handle *next;
};

static _Thread_local struct mod_handle *mod_handles;
static _Thread_local struct kern_handle *kern_handles;
static _Thread_local int64_t next_mod_token = 1;
static _Thread_local int64_t next_kern_token = 1;

static struct mod_handle *find_mod(int64_t tok) {
  for (struct mod_handle *h = mod_handles; h; h = h->next) {
    if (h->token == tok) return h;
  }
  return NULL;
}

static struct kern_handle *find_kern(int64_t tok) {
  for (struct kern_handle *h = kern_handles; h; h = h->next) {
    if (h->token == tok) return h;
  }
  return NULL;
}

static struct mod_handle *new_mod(dawn_cu_mod mod) {
  if (next_mod_token == INT64_MAX) return NULL;
  struct mod_handle *h = (struct mod_handle *)calloc(1, sizeof *h);
  if (!h) return NULL;
  h->token = next_mod_token++;
  h->mod = mod;
  h->next = mod_handles;
  mod_handles = h;
  return h;
}

static struct kern_handle *new_kern(int64_t mod_tok, dawn_cu_fn fn) {
  if (next_kern_token == INT64_MAX) return NULL;
  struct kern_handle *h = (struct kern_handle *)calloc(1, sizeof *h);
  if (!h) return NULL;
  h->token = next_kern_token++;
  h->mod_token = mod_tok;
  h->fn = fn;
  h->max_dyn_smem = 49152;
  h->nonport_cluster_set = false;
  h->next = kern_handles;
  kern_handles = h;
  return h;
}

/* Remove and free all kernel handles belonging to mod_tok before unloading. */
static void forget_kerns_for_mod(int64_t mod_tok) {
  struct kern_handle **p = &kern_handles;
  while (*p) {
    if ((*p)->mod_token == mod_tok) {
      struct kern_handle *dead = *p;
      *p = dead->next;
      free(dead);
    } else {
      p = &(*p)->next;
    }
  }
}

static void forget_mod(struct mod_handle *h) {
  forget_kerns_for_mod(h->token);
  struct mod_handle **p = &mod_handles;
  while (*p && *p != h) p = &(*p)->next;
  if (*p == h) *p = h->next;
  free(h);
}

static dawn_adt *unload_mod_impl(int64_t tok, bool quiet) {
  struct mod_handle *h = find_mod(tok);
  if (!h) {
    return quiet ? cudax_ok_unit()
                 : dawn_ffi_err("cudax.invalid_module", "unknown or unloaded CUDA module handle");
  }
  dawn_cu_mod mod = h->mod;
  forget_mod(h);
  dawn_cu_res r = api.module_unload(mod);
  if (r != 0) return cudax_cu_fail("cuModuleUnload", r);
  return cudax_ok_unit();
}

static dawn_adt *check_cubin_abi(const unsigned char *p, int64_t len) {
  if (len >= 16 && memcmp(p, "\x7f" "ELF", 4) == 0) {
    int abi = (int)p[8];
    int need = abi >= 8 ? 13000 : 0;
    if (cu_driver_ver < need) {
      char msg[256];
      snprintf(msg, sizeof msg,
               "cuModuleLoadData: cubin ELF ABI %d requires driver API %d (host driver is %d)",
               abi, need, cu_driver_ver);
      return dawn_ffi_err("cudax.driver_too_old", msg);
    }
  }
  return NULL;
}

static uint32_t rd_u32_le(const unsigned char *p) {
  return ((uint32_t)p[0]) | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t rd_u64_le(const unsigned char *p) {
  uint64_t lo = (uint64_t)rd_u32_le(p);
  uint64_t hi = (uint64_t)rd_u32_le(p + 4);
  return lo | (hi << 32);
}

static void wr_i64_le(unsigned char *p, int64_t v) {
  uint64_t u = (uint64_t)v;
  for (int i = 0; i < 8; i++) p[i] = (unsigned char)((u >> (8 * i)) & 0xFFu);
}

static size_t align_up(size_t off, size_t a) {
  return (off + a - 1u) & ~(a - 1u);
}

/* Measure decoded parameter storage size and validate packed_args framing. */
static dawn_adt *measure_packed_args(const unsigned char *raw, int64_t raw_len,
                                     uint32_t *out_argc, size_t *out_bytes) {
  if (raw_len < 4) {
    return dawn_ffi_err("cudax.bad_args", "packed_args truncated before argc header");
  }
  uint32_t argc = rd_u32_le(raw);
  if (argc > 256u) {
    return dawn_ffi_err("cudax.bad_args", "packed_args exceeds maximum of 256 arguments");
  }
  size_t pos = 4u;
  size_t total = 0u;
  for (uint32_t i = 0; i < argc; i++) {
    if (pos >= (size_t)raw_len) {
      return dawn_ffi_err("cudax.bad_args", "packed_args truncated before argument tag");
    }
    unsigned char tag = raw[pos++];
    size_t sz = 0u;
    size_t al = 1u;
    switch (tag) {
      case DAWN_CUDAX_ARG_PTR:
      case DAWN_CUDAX_ARG_I64:
      case DAWN_CUDAX_ARG_F64:
        sz = 8u; al = 8u; break;
      case DAWN_CUDAX_ARG_I32:
      case DAWN_CUDAX_ARG_F32:
        sz = 4u; al = 4u; break;
      case DAWN_CUDAX_ARG_TMA:
        sz = 128u; al = 128u; break;
      default:
        return dawn_ffi_err("cudax.bad_args", "packed_args contains unknown argument tag");
    }
    if (pos + sz > (size_t)raw_len) {
      return dawn_ffi_err("cudax.bad_args", "packed_args truncated inside argument payload");
    }
    pos += sz;
    total = align_up(total, al) + sz;
  }
  if (pos != (size_t)raw_len) {
    return dawn_ffi_err("cudax.bad_args", "packed_args contains trailing bytes");
  }
  *out_argc = argc;
  *out_bytes = total;
  return NULL;
}

static void unpack_args_into(const unsigned char *raw, uint32_t argc,
                             unsigned char *buf, void **params) {
  size_t pos = 4u;
  size_t off = 0u;
  for (uint32_t i = 0; i < argc; i++) {
    unsigned char tag = raw[pos++];
    size_t sz = 0u;
    size_t al = 1u;
    switch (tag) {
      case DAWN_CUDAX_ARG_PTR:
      case DAWN_CUDAX_ARG_I64:
      case DAWN_CUDAX_ARG_F64:
        sz = 8u; al = 8u; break;
      case DAWN_CUDAX_ARG_I32:
      case DAWN_CUDAX_ARG_F32:
        sz = 4u; al = 4u; break;
      case DAWN_CUDAX_ARG_TMA:
        sz = 128u; al = 128u; break;
      default:
        break;
    }
    off = align_up(off, al);
    memcpy(buf + off, raw + pos, sz);
    params[i] = buf + off;
    pos += sz;
    off += sz;
  }
}
#endif

dawn_adt *DAWN_EXTERN(cudax_available)(void) {
#ifdef __wasi__
  return dawn_ffi_ok(dawn_ffi_box_bool(false));
#else
  pthread_once(&load_once, load_api_once);
  bool ok = (__atomic_load_n(&cu_lib, __ATOMIC_ACQUIRE) != NULL);
  return dawn_ffi_ok(dawn_ffi_box_bool(ok));
#endif
}

dawn_adt *DAWN_EXTERN(cudax_driver_version)(void) {
#ifdef __wasi__
  return cudax_unsupported();
#else
  dawn_adt *err = load_api();
  if (err) return err;
  return cudax_ok_int((int64_t)cu_driver_ver);
#endif
}

dawn_adt *DAWN_EXTERN(cudax_load_cubin)(const dawn_bytes *cubin) {
#ifdef __wasi__
  (void)cubin;
  return cudax_unsupported();
#else
  int64_t n = dawn_ffi_bytes_len(cubin);
  if (n <= 0) {
    return dawn_ffi_err("cudax.bad_image", "cudax_load_cubin: empty cubin");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  const unsigned char *p = dawn_ffi_bytes_data(cubin);
  err = check_cubin_abi(p, n);
  if (err) return err;
  dawn_cu_mod mod = NULL;
  dawn_cu_res r = api.module_load_data(&mod, p);
  if (r != 0) return cudax_cu_fail("cuModuleLoadData", r);
  struct mod_handle *h = new_mod(mod);
  if (!h) {
    (void)api.module_unload(mod);
    return dawn_ffi_err("cudax.no_memory", "cudax_load_cubin: handle allocation failed");
  }
  return cudax_ok_int(h->token);
#endif
}

dawn_adt *DAWN_EXTERN(cudax_unload_module)(int64_t mod_tok) {
#ifdef __wasi__
  (void)mod_tok;
  return cudax_unsupported();
#else
  dawn_adt *err = load_api();
  if (err) return err;
  return unload_mod_impl(mod_tok, false);
#endif
}

dawn_adt *DAWN_EXTERN(cudax_release_module)(int64_t mod_tok) {
#ifdef __wasi__
  (void)mod_tok;
  return cudax_unsupported();
#else
  if (!__atomic_load_n(&cu_lib, __ATOMIC_ACQUIRE)) return cudax_ok_unit();
  return unload_mod_impl(mod_tok, true);
#endif
}

dawn_adt *DAWN_EXTERN(cudax_get_function)(int64_t mod_tok, const dawn_str *fn_name) {
#ifdef __wasi__
  (void)mod_tok; (void)fn_name;
  return cudax_unsupported();
#else
  const char *cname = dawn_ffi_cstr(fn_name);
  if (!cname || dawn_ffi_str_len(fn_name) == 0) {
    return dawn_ffi_err("cudax.bad_kernel_name", "cudax_get_function: empty or NUL-containing kernel name");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  struct mod_handle *mh = find_mod(mod_tok);
  if (!mh) {
    return dawn_ffi_err("cudax.invalid_module", "unknown or unloaded CUDA module handle");
  }
  dawn_cu_fn fn = NULL;
  dawn_cu_res r = api.module_get_function(&fn, mh->mod, cname);
  if (r != 0) return cudax_cu_fail("cuModuleGetFunction", r);
  struct kern_handle *kh = new_kern(mod_tok, fn);
  if (!kh) {
    return dawn_ffi_err("cudax.no_memory", "cudax_get_function: handle allocation failed");
  }
  return cudax_ok_int(kh->token);
#endif
}

dawn_adt *DAWN_EXTERN(cudax_func_attrs)(int64_t kern_tok) {
#ifdef __wasi__
  (void)kern_tok;
  return cudax_unsupported();
#else
  dawn_adt *err = load_api();
  if (err) return err;
  struct kern_handle *kh = find_kern(kern_tok);
  if (!kh) {
    return dawn_ffi_err("cudax.invalid_kernel", "unknown or unloaded CUDA kernel handle");
  }
  int local_b = 0, regs = 0, smem_b = 0, max_th = 0;
  dawn_cu_res r = api.func_get_attribute(&local_b, DAWN_CU_FUNC_ATTR_LOCAL_SIZE_BYTES, kh->fn);
  if (r == 0) r = api.func_get_attribute(&regs, DAWN_CU_FUNC_ATTR_NUM_REGS, kh->fn);
  if (r == 0) r = api.func_get_attribute(&smem_b, DAWN_CU_FUNC_ATTR_SHARED_SIZE_BYTES, kh->fn);
  if (r == 0) r = api.func_get_attribute(&max_th, DAWN_CU_FUNC_ATTR_MAX_THREADS_PER_BLOCK, kh->fn);
  if (r != 0) return cudax_cu_fail("cuFuncGetAttribute", r);
  unsigned char out[32];
  wr_i64_le(out + 0, (int64_t)local_b);
  wr_i64_le(out + 8, (int64_t)regs);
  wr_i64_le(out + 16, (int64_t)smem_b);
  wr_i64_le(out + 24, (int64_t)max_th);
  return dawn_ffi_ok(dawn_ffi_bytes_copy(out, 32));
#endif
}

dawn_adt *DAWN_EXTERN(cudax_set_max_dynamic_smem)(int64_t kern_tok, int64_t smem_bytes) {
#ifdef __wasi__
  (void)kern_tok; (void)smem_bytes;
  return cudax_unsupported();
#else
  if (smem_bytes < 0 || smem_bytes > INT_MAX) {
    return dawn_ffi_err("cudax.bad_config", "cudax_set_max_dynamic_smem: smem_bytes out of range");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  struct kern_handle *kh = find_kern(kern_tok);
  if (!kh) {
    return dawn_ffi_err("cudax.invalid_kernel", "unknown or unloaded CUDA kernel handle");
  }
  dawn_cu_res r = api.func_set_attribute(kh->fn, DAWN_CU_FUNC_ATTR_MAX_DYNAMIC_SHARED_SIZE_BYTES,
                                         (int)smem_bytes);
  if (r != 0) return cudax_cu_fail("cuFuncSetAttribute(MAX_DYNAMIC_SHARED_SIZE_BYTES)", r);
  if ((int)smem_bytes > kh->max_dyn_smem) kh->max_dyn_smem = (int)smem_bytes;
  return cudax_ok_unit();
#endif
}

dawn_adt *DAWN_EXTERN(cudax_launch_ex)(int64_t kern_tok, int64_t stream_ptr,
                                       int64_t gx, int64_t gy, int64_t gz,
                                       int64_t bx, int64_t by, int64_t bz,
                                       int64_t smem_bytes,
                                       int64_t cx, int64_t cy, int64_t cz,
                                       bool pdl, const dawn_bytes *packed_args) {
#ifdef __wasi__
  (void)kern_tok; (void)stream_ptr; (void)gx; (void)gy; (void)gz;
  (void)bx; (void)by; (void)bz; (void)smem_bytes;
  (void)cx; (void)cy; (void)cz; (void)pdl; (void)packed_args;
  return cudax_unsupported();
#else
  if (gx < 1 || gx > 0x7fffffff || gy < 1 || gy > 65535 || gz < 1 || gz > 65535) {
    return dawn_ffi_err("cudax.bad_config", "cudax_launch_ex: grid dimensions out of CUDA limits");
  }
  if (bx < 1 || bx > 1024 || by < 1 || by > 1024 || bz < 1 || bz > 64 || (bx * by * bz) > 1024) {
    return dawn_ffi_err("cudax.bad_config", "cudax_launch_ex: block dimensions out of CUDA limits");
  }
  if (smem_bytes < 0 || smem_bytes > INT_MAX) {
    return dawn_ffi_err("cudax.bad_config", "cudax_launch_ex: smem_bytes out of range");
  }
  bool has_cluster = (cx > 0 || cy > 0 || cz > 0);
  if (has_cluster) {
    if (cx < 1 || cy < 1 || cz < 1 || cx > 16 || cy > 16 || cz > 16 || (cx * cy * cz) > 16) {
      return dawn_ffi_err("cudax.bad_config", "cudax_launch_ex: cluster dimensions out of range");
    }
    if ((gx % cx) != 0 || (gy % cy) != 0 || (gz % cz) != 0) {
      return dawn_ffi_err("cudax.bad_config", "cudax_launch_ex: grid must be divisible by cluster dimensions");
    }
  }
  const unsigned char *raw = dawn_ffi_bytes_data(packed_args);
  int64_t raw_len = dawn_ffi_bytes_len(packed_args);
  uint32_t argc = 0;
  size_t payload_bytes = 0;
  dawn_adt *err = measure_packed_args(raw, raw_len, &argc, &payload_bytes);
  if (err) return err;

  err = load_api();
  if (err) return err;
  struct kern_handle *kh = find_kern(kern_tok);
  if (!kh) {
    return dawn_ffi_err("cudax.invalid_kernel", "unknown or unloaded CUDA kernel handle");
  }
  if (smem_bytes > (int64_t)kh->max_dyn_smem) {
    dawn_cu_res sr = api.func_set_attribute(kh->fn, DAWN_CU_FUNC_ATTR_MAX_DYNAMIC_SHARED_SIZE_BYTES,
                                            (int)smem_bytes);
    if (sr != 0) return cudax_cu_fail("cuFuncSetAttribute(MAX_DYNAMIC_SHARED_SIZE_BYTES)", sr);
    kh->max_dyn_smem = (int)smem_bytes;
  }
  if (has_cluster && (cx * cy * cz) > 8 && !kh->nonport_cluster_set) {
    dawn_cu_res cr = api.func_set_attribute(kh->fn, DAWN_CU_FUNC_ATTR_NON_PORTABLE_CLUSTER_SIZE_ALLOWED, 1);
    if (cr != 0) return cudax_cu_fail("cuFuncSetAttribute(NON_PORTABLE_CLUSTER_SIZE_ALLOWED)", cr);
    kh->nonport_cluster_set = true;
  }

  _Alignas(128) unsigned char stack_buf[1024];
  void *stack_params[32];
  unsigned char *arg_buf = stack_buf;
  void **params = stack_params;
  bool heap_buf = false;
  bool heap_params = false;

  if (payload_bytes > sizeof stack_buf) {
    size_t alloc_sz = align_up(payload_bytes, 128u);
    void *mem = NULL;
    if (posix_memalign(&mem, 128u, alloc_sz) != 0 || !mem) {
      return dawn_ffi_err("cudax.no_memory", "cudax_launch_ex: aligned arg buffer allocation failed");
    }
    arg_buf = (unsigned char *)mem;
    heap_buf = true;
  }
  if (argc > 32u) {
    params = (void **)malloc((size_t)argc * sizeof(void *));
    if (!params) {
      if (heap_buf) free(arg_buf);
      return dawn_ffi_err("cudax.no_memory", "cudax_launch_ex: param pointer array allocation failed");
    }
    heap_params = true;
  }
  if (argc > 0u) {
    unpack_args_into(raw, argc, arg_buf, params);
  }

  dawn_cu_launch_attr attrs[2];
  memset(attrs, 0, sizeof attrs);
  unsigned int num_attrs = 0;
  if (has_cluster) {
    attrs[num_attrs].id = DAWN_CU_LAUNCH_ATTR_CLUSTER_DIMENSION;
    attrs[num_attrs].value.cluster_dim.x = (unsigned int)cx;
    attrs[num_attrs].value.cluster_dim.y = (unsigned int)cy;
    attrs[num_attrs].value.cluster_dim.z = (unsigned int)cz;
    num_attrs++;
  }
  if (pdl) {
    attrs[num_attrs].id = DAWN_CU_LAUNCH_ATTR_PROGRAMMATIC_STREAM_SERIALIZATION;
    attrs[num_attrs].value.pdl_allowed = 1;
    num_attrs++;
  }

  dawn_cu_launch_config cfg;
  memset(&cfg, 0, sizeof cfg);
  cfg.grid_x = (unsigned int)gx;
  cfg.grid_y = (unsigned int)gy;
  cfg.grid_z = (unsigned int)gz;
  cfg.block_x = (unsigned int)bx;
  cfg.block_y = (unsigned int)by;
  cfg.block_z = (unsigned int)bz;
  cfg.shared_mem_bytes = (unsigned int)smem_bytes;
  cfg.stream = (dawn_cu_stream)(intptr_t)stream_ptr;
  cfg.attrs = num_attrs > 0u ? attrs : NULL;
  cfg.num_attrs = num_attrs;

  dawn_cu_res r = api.launch_kernel_ex(&cfg, kh->fn, argc > 0u ? params : NULL, NULL);
  if (heap_params) free(params);
  if (heap_buf) free(arg_buf);
  if (r != 0) return cudax_cu_fail("cuLaunchKernelEx", r);
  return cudax_ok_unit();
#endif
}

dawn_adt *DAWN_EXTERN(cudax_encode_tma_tiled_2d)(int64_t devptr, int64_t dtype_code,
                                                 int64_t dim0, int64_t dim1,
                                                 int64_t stride1_bytes,
                                                 int64_t box0, int64_t box1,
                                                 int64_t interleave, int64_t swizzle,
                                                 int64_t l2_promo, int64_t oob_fill) {
#ifdef __wasi__
  (void)devptr; (void)dtype_code; (void)dim0; (void)dim1; (void)stride1_bytes;
  (void)box0; (void)box1; (void)interleave; (void)swizzle; (void)l2_promo; (void)oob_fill;
  return cudax_unsupported();
#else
  if (devptr == 0) {
    return dawn_ffi_err("cudax.bad_tma", "cudax_encode_tma_tiled_2d: null device pointer");
  }
  if (dtype_code < 0 || dtype_code > DAWN_CU_TMA_DTYPE_MAX) {
    return dawn_ffi_err("cudax.bad_tma", "cudax_encode_tma_tiled_2d: invalid TMA dtype code");
  }
  if (dim0 < 1 || dim1 < 1 || box0 < 1 || box1 < 1 || box0 > 256 || box1 > 256) {
    return dawn_ffi_err("cudax.bad_tma", "cudax_encode_tma_tiled_2d: invalid tensor or box dimensions");
  }
  if (stride1_bytes < 16 || (stride1_bytes & 15) != 0) {
    return dawn_ffi_err("cudax.bad_tma", "cudax_encode_tma_tiled_2d: stride1_bytes must be a positive multiple of 16");
  }
  if (interleave < 0 || interleave > DAWN_CU_TMA_INTERLEAVE_MAX ||
      swizzle < 0 || swizzle > DAWN_CU_TMA_SWIZZLE_MAX ||
      l2_promo < 0 || l2_promo > DAWN_CU_TMA_L2_MAX ||
      oob_fill < 0 || oob_fill > DAWN_CU_TMA_OOB_MAX) {
    return dawn_ffi_err("cudax.bad_tma", "cudax_encode_tma_tiled_2d: invalid TMA attribute enum");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  if (!api.tma_encode_tiled) {
    return dawn_ffi_err("cudax.driver_too_old", "libcuda.so.1 missing cuTensorMapEncodeTiled");
  }
  dawn_cu_tensor_map tmap;
  memset(&tmap, 0, sizeof tmap);
  uint64_t gdim[2] = { (uint64_t)dim0, (uint64_t)dim1 };
  uint64_t gstride[1] = { (uint64_t)stride1_bytes };
  uint32_t bdim[2] = { (uint32_t)box0, (uint32_t)box1 };
  uint32_t estride[2] = { 1u, 1u };
  dawn_cu_res r = api.tma_encode_tiled(&tmap, (int)dtype_code, 2u,
                                       (void *)(uintptr_t)(uint64_t)devptr,
                                       gdim, gstride, bdim, estride,
                                       (int)interleave, (int)swizzle,
                                       (int)l2_promo, (int)oob_fill);
  if (r != 0) return cudax_cu_fail("cuTensorMapEncodeTiled", r);
  return dawn_ffi_ok(dawn_ffi_bytes_copy(&tmap, (int64_t)sizeof tmap));
#endif
}

dawn_adt *DAWN_EXTERN(cudax_device_can_access_peer)(int64_t dev_ord, int64_t peer_ord) {
#ifdef __wasi__
  (void)dev_ord; (void)peer_ord;
  return cudax_unsupported();
#else
  if (dev_ord < 0 || dev_ord > INT_MAX || peer_ord < 0 || peer_ord > INT_MAX) {
    return dawn_ffi_err("cudax.bad_device", "cudax_device_can_access_peer: invalid device ordinal");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  if (!api.device_get || !api.device_can_access_peer) {
    return dawn_ffi_err("cudax.driver_too_old", "libcuda.so.1 missing cuDeviceCanAccessPeer");
  }
  int dev = 0;
  int peer = 0;
  dawn_cu_res r = api.device_get(&dev, (int)dev_ord);
  if (r != 0) return cudax_cu_fail("cuDeviceGet", r);
  r = api.device_get(&peer, (int)peer_ord);
  if (r != 0) return cudax_cu_fail("cuDeviceGet", r);
  int can = 0;
  r = api.device_can_access_peer(&can, dev, peer);
  if (r != 0) return cudax_cu_fail("cuDeviceCanAccessPeer", r);
  return cudax_ok_int(can != 0 ? 1 : 0);
#endif
}

dawn_adt *DAWN_EXTERN(cudax_ipc_get_mem_handle)(int64_t devptr) {
#ifdef __wasi__
  (void)devptr;
  return cudax_unsupported();
#else
  if (devptr == 0) {
    return dawn_ffi_err("cudax.bad_ipc", "cudax_ipc_get_mem_handle: null device pointer");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  if (!api.ipc_get_mem_handle) {
    return dawn_ffi_err("cudax.driver_too_old", "libcuda.so.1 missing cuIpcGetMemHandle");
  }
  dawn_cu_ipc_mem_handle h;
  memset(&h, 0, sizeof h);
  dawn_cu_res r = api.ipc_get_mem_handle(&h, (uint64_t)devptr);
  if (r != 0) return cudax_cu_fail("cuIpcGetMemHandle", r);
  return dawn_ffi_ok(dawn_ffi_bytes_copy(&h, (int64_t)sizeof h));
#endif
}

dawn_adt *DAWN_EXTERN(cudax_ipc_open_mem_handle)(const dawn_bytes *handle_bytes) {
#ifdef __wasi__
  (void)handle_bytes;
  return cudax_unsupported();
#else
  int64_t n = dawn_ffi_bytes_len(handle_bytes);
  if (n != DAWN_CU_IPC_HANDLE_SIZE) {
    return dawn_ffi_err("cudax.bad_ipc", "cudax_ipc_open_mem_handle: handle must be exactly 64 bytes");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  if (!api.ipc_open_mem_handle) {
    return dawn_ffi_err("cudax.driver_too_old", "libcuda.so.1 missing cuIpcOpenMemHandle_v2");
  }
  const unsigned char *p = dawn_ffi_bytes_data(handle_bytes);
  dawn_cu_ipc_mem_handle h;
  memcpy(&h, p, sizeof h);
  uint64_t peer_ptr = 0;
  dawn_cu_res r = api.ipc_open_mem_handle(&peer_ptr, h, DAWN_CU_IPC_MEM_LAZY_ENABLE_PEER_ACCESS);
  if (r != 0) return cudax_cu_fail("cuIpcOpenMemHandle_v2", r);
  return cudax_ok_int((int64_t)peer_ptr);
#endif
}

dawn_adt *DAWN_EXTERN(cudax_ipc_close_mem_handle)(int64_t peer_devptr) {
#ifdef __wasi__
  (void)peer_devptr;
  return cudax_unsupported();
#else
  if (peer_devptr == 0) {
    return dawn_ffi_err("cudax.bad_ipc", "cudax_ipc_close_mem_handle: null peer device pointer");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  if (!api.ipc_close_mem_handle) {
    return dawn_ffi_err("cudax.driver_too_old", "libcuda.so.1 missing cuIpcCloseMemHandle");
  }
  dawn_cu_res r = api.ipc_close_mem_handle((uint64_t)peer_devptr);
  if (r != 0) return cudax_cu_fail("cuIpcCloseMemHandle", r);
  return cudax_ok_unit();
#endif
}
