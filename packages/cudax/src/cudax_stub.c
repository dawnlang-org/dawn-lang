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
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

/* Frozen CUDA Driver API 12/13 ABI constants verified against cuda.h. */
#define DAWN_CU_LAUNCH_ATTR_COOPERATIVE 2
#define DAWN_CU_LAUNCH_ATTR_CLUSTER_DIMENSION 4
#define DAWN_CU_LAUNCH_ATTR_PROGRAMMATIC_STREAM_SERIALIZATION 6

#define DAWN_CU_DEV_ATTR_MULTIPROCESSOR_COUNT 16
#define DAWN_CU_DEV_ATTR_COOPERATIVE_LAUNCH 95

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

#define DAWN_CU_DEV_ATTR_MULTICAST_SUPPORTED 132
#define DAWN_CU_MEM_ALLOC_TYPE_PINNED 1
#define DAWN_CU_MEM_LOC_TYPE_DEVICE 1
#define DAWN_CU_MEM_HANDLE_POSIX_FD 1ULL
#define DAWN_CU_MEM_ACCESS_RW 3
#define DAWN_CU_MC_GRAN_MIN 0

typedef struct {
  unsigned int num_devices;
  size_t size;
  unsigned long long handle_types;
  unsigned long long flags;
} dawn_cu_mc_prop;

typedef struct {
  int type;
  int id;
} dawn_cu_mem_loc;

typedef struct {
  int type;
  int req_handle_types;
  dawn_cu_mem_loc location;
  void *win32_meta;
  unsigned char comp_type;
  unsigned char gpu_direct;
  unsigned short usage;
  unsigned char reserved[4];
} dawn_cu_mem_alloc_prop;

typedef struct {
  dawn_cu_mem_loc location;
  int flags;
} dawn_cu_mem_access_desc;

_Static_assert(sizeof(dawn_cu_mc_prop) == 32, "CUmulticastObjectProp must be 32 bytes");
_Static_assert(sizeof(dawn_cu_mem_alloc_prop) == 32, "CUmemAllocationProp must be 32 bytes");
_Static_assert(sizeof(dawn_cu_mem_access_desc) == 12, "CUmemAccessDesc must be 12 bytes");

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
  int cooperative;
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
  dawn_cu_res (*device_get_attr)(int *, int, int);
  dawn_cu_res (*ctx_get_device)(int *);
  dawn_cu_res (*occ_max_active_blocks)(int *, dawn_cu_fn, int, size_t);
  dawn_cu_res (*memcpy_htod)(uint64_t, const void *, size_t);
  dawn_cu_res (*memset_d8)(uint64_t, unsigned char, size_t);
  dawn_cu_res (*mc_get_granularity)(size_t *, const dawn_cu_mc_prop *, int);
  dawn_cu_res (*mc_create)(uint64_t *, const dawn_cu_mc_prop *);
  dawn_cu_res (*mc_add_device)(uint64_t, int);
  dawn_cu_res (*mc_bind_mem)(uint64_t, size_t, uint64_t, size_t, size_t, unsigned long long);
  dawn_cu_res (*mc_unbind)(uint64_t, int, size_t, size_t);
  dawn_cu_res (*mem_create)(uint64_t *, size_t, const dawn_cu_mem_alloc_prop *, unsigned long long);
  dawn_cu_res (*mem_release)(uint64_t);
  dawn_cu_res (*mem_export_handle)(void *, uint64_t, int, unsigned long long);
  dawn_cu_res (*mem_import_handle)(uint64_t *, void *, int);
  dawn_cu_res (*mem_addr_reserve)(uint64_t *, size_t, size_t, uint64_t, unsigned long long);
  dawn_cu_res (*mem_addr_free)(uint64_t, size_t);
  dawn_cu_res (*mem_map)(uint64_t, size_t, size_t, uint64_t, unsigned long long);
  dawn_cu_res (*mem_unmap)(uint64_t, size_t);
  dawn_cu_res (*mem_set_access)(uint64_t, size_t, const dawn_cu_mem_access_desc *, size_t);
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
    p_ = dlsym(lib, "cuDeviceGetAttribute");
    if (p_) memcpy(&api.device_get_attr, &p_, sizeof p_);
    p_ = dlsym(lib, "cuCtxGetDevice");
    if (p_) memcpy(&api.ctx_get_device, &p_, sizeof p_);
    p_ = dlsym(lib, "cuOccupancyMaxActiveBlocksPerMultiprocessor");
    if (p_) memcpy(&api.occ_max_active_blocks, &p_, sizeof p_);
    p_ = dlsym(lib, "cuMemcpyHtoD_v2");
    if (p_) memcpy(&api.memcpy_htod, &p_, sizeof p_);
    p_ = dlsym(lib, "cuMemsetD8_v2");
    if (p_) memcpy(&api.memset_d8, &p_, sizeof p_);
    p_ = dlsym(lib, "cuMulticastGetGranularity");
    if (p_) memcpy(&api.mc_get_granularity, &p_, sizeof p_);
    p_ = dlsym(lib, "cuMulticastCreate");
    if (p_) memcpy(&api.mc_create, &p_, sizeof p_);
    p_ = dlsym(lib, "cuMulticastAddDevice");
    if (p_) memcpy(&api.mc_add_device, &p_, sizeof p_);
    p_ = dlsym(lib, "cuMulticastBindMem");
    if (p_) memcpy(&api.mc_bind_mem, &p_, sizeof p_);
    p_ = dlsym(lib, "cuMulticastUnbind");
    if (p_) memcpy(&api.mc_unbind, &p_, sizeof p_);
    p_ = dlsym(lib, "cuMemCreate");
    if (p_) memcpy(&api.mem_create, &p_, sizeof p_);
    p_ = dlsym(lib, "cuMemRelease");
    if (p_) memcpy(&api.mem_release, &p_, sizeof p_);
    p_ = dlsym(lib, "cuMemExportToShareableHandle");
    if (p_) memcpy(&api.mem_export_handle, &p_, sizeof p_);
    p_ = dlsym(lib, "cuMemImportFromShareableHandle");
    if (p_) memcpy(&api.mem_import_handle, &p_, sizeof p_);
    p_ = dlsym(lib, "cuMemAddressReserve");
    if (p_) memcpy(&api.mem_addr_reserve, &p_, sizeof p_);
    p_ = dlsym(lib, "cuMemAddressFree");
    if (p_) memcpy(&api.mem_addr_free, &p_, sizeof p_);
    p_ = dlsym(lib, "cuMemMap");
    if (p_) memcpy(&api.mem_map, &p_, sizeof p_);
    p_ = dlsym(lib, "cuMemUnmap");
    if (p_) memcpy(&api.mem_unmap, &p_, sizeof p_);
    p_ = dlsym(lib, "cuMemSetAccess");
    if (p_) memcpy(&api.mem_set_access, &p_, sizeof p_);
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

dawn_adt *DAWN_EXTERN(cudax_max_coop_grid_blocks)(int64_t kern_tok, int64_t block_size,
                                                  int64_t smem_bytes) {
#ifdef __wasi__
  (void)kern_tok; (void)block_size; (void)smem_bytes;
  return cudax_unsupported();
#else
  if (block_size < 1 || block_size > 1024) {
    return dawn_ffi_err("cudax.bad_config", "cudax_max_coop_grid_blocks: block_size out of range");
  }
  if (smem_bytes < 0 || smem_bytes > INT_MAX) {
    return dawn_ffi_err("cudax.bad_config", "cudax_max_coop_grid_blocks: smem_bytes out of range");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  if (!api.ctx_get_device || !api.device_get_attr || !api.occ_max_active_blocks) {
    return cudax_ok_int(0);
  }
  struct kern_handle *kh = find_kern(kern_tok);
  if (!kh) {
    return dawn_ffi_err("cudax.invalid_kernel", "unknown or unloaded CUDA kernel handle");
  }
  int dev = 0;
  dawn_cu_res r = api.ctx_get_device(&dev);
  if (r != 0) return cudax_cu_fail("cuCtxGetDevice", r);
  int coop_ok = 0;
  r = api.device_get_attr(&coop_ok, DAWN_CU_DEV_ATTR_COOPERATIVE_LAUNCH, dev);
  if (r != 0) return cudax_cu_fail("cuDeviceGetAttribute(COOPERATIVE_LAUNCH)", r);
  if (!coop_ok) return cudax_ok_int(0);
  int sm_count = 0;
  r = api.device_get_attr(&sm_count, DAWN_CU_DEV_ATTR_MULTIPROCESSOR_COUNT, dev);
  if (r != 0) return cudax_cu_fail("cuDeviceGetAttribute(MULTIPROCESSOR_COUNT)", r);
  if (smem_bytes > (int64_t)kh->max_dyn_smem) {
    dawn_cu_res sr = api.func_set_attribute(kh->fn, DAWN_CU_FUNC_ATTR_MAX_DYNAMIC_SHARED_SIZE_BYTES,
                                            (int)smem_bytes);
    if (sr != 0) return cudax_ok_int(0);
    kh->max_dyn_smem = (int)smem_bytes;
  }
  int bpm = 0;
  r = api.occ_max_active_blocks(&bpm, kh->fn, (int)block_size, (size_t)smem_bytes);
  if (r != 0 || bpm <= 0 || sm_count <= 0) return cudax_ok_int(0);
  return cudax_ok_int((int64_t)bpm * (int64_t)sm_count);
#endif
}

dawn_adt *DAWN_EXTERN(cudax_launch_ex)(int64_t kern_tok, int64_t stream_ptr,
                                       int64_t gx, int64_t gy, int64_t gz,
                                       int64_t bx, int64_t by, int64_t bz,
                                       int64_t smem_bytes,
                                       int64_t cx, int64_t cy, int64_t cz,
                                       bool pdl, bool cooperative, const dawn_bytes *packed_args) {
#ifdef __wasi__
  (void)kern_tok; (void)stream_ptr; (void)gx; (void)gy; (void)gz;
  (void)bx; (void)by; (void)bz; (void)smem_bytes;
  (void)cx; (void)cy; (void)cz; (void)pdl; (void)cooperative; (void)packed_args;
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
  if (cooperative && pdl) {
    return dawn_ffi_err("cudax.bad_config", "cudax_launch_ex: cooperative launch cannot be combined with PDL");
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

  dawn_cu_launch_attr attrs[3];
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
  if (cooperative) {
    attrs[num_attrs].id = DAWN_CU_LAUNCH_ATTR_COOPERATIVE;
    attrs[num_attrs].value.cooperative = 1;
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

/* ---- Read-only POSIX mmap table for zero-syscall Engram RAM / VRAM load ---- */

#ifndef __wasi__
struct mmap_handle {
  int64_t token;
  void *addr;
  size_t size;
  int fd;
  struct mmap_handle *next;
};

static pthread_mutex_t mmap_mu = PTHREAD_MUTEX_INITIALIZER;
static struct mmap_handle *mmap_handles;
static int64_t next_mmap_token = 1;

static struct mmap_handle *find_mmap_locked(int64_t tok) {
  for (struct mmap_handle *h = mmap_handles; h; h = h->next) {
    if (h->token == tok) return h;
  }
  return NULL;
}
struct pagecache_warm_arg {
  int fd;
  size_t start;
  size_t end;
};

static void *pagecache_warm_worker(void *arg) {
  struct pagecache_warm_arg *a = (struct pagecache_warm_arg *)arg;
  const size_t blk = 8u << 20;
  unsigned char *buf = (unsigned char *)malloc(blk);
  if (!buf) return NULL;
  size_t off = a->start;
  while (off < a->end) {
    size_t want = a->end - off;
    if (want > blk) want = blk;
    ssize_t n = pread(a->fd, buf, want, (off_t)off);
    if (n <= 0) {
      if (n < 0 && errno == EINTR) continue;
      break;
    }
    off += (size_t)n;
  }
  free(buf);
  return NULL;
}
#endif

dawn_adt *DAWN_EXTERN(cudax_mmap_open)(const dawn_str *path, bool prefault) {
#ifdef __wasi__
  (void)path; (void)prefault;
  return cudax_unsupported();
#else
  const char *cpath = dawn_ffi_cstr(path);
  if (!cpath || dawn_ffi_str_len(path) == 0) {
    return dawn_ffi_err("cudax.bad_mmap", "cudax_mmap_open: empty or NUL-containing path");
  }
  int fd = open(cpath, O_RDONLY);
  if (fd < 0) {
    char msg[256];
    snprintf(msg, sizeof msg, "cudax_mmap_open(%s): open failed (errno=%d)", cpath, errno);
    return dawn_ffi_err("cudax.mmap_io", msg);
  }
  struct stat st;
  if (fstat(fd, &st) != 0 || st.st_size <= 0) {
    int e = errno;
    close(fd);
    char msg[256];
    snprintf(msg, sizeof msg, "cudax_mmap_open(%s): empty or invalid file (errno=%d)", cpath, e);
    return dawn_ffi_err("cudax.mmap_io", msg);
  }
  size_t sz = (size_t)st.st_size;
  if (prefault) {
    (void)posix_fadvise(fd, 0, (off_t)sz, POSIX_FADV_SEQUENTIAL);
    int n_thr = 16;
    pthread_t thrs[16];
    struct pagecache_warm_arg args[16];
    size_t chunk = (sz + (size_t)n_thr - 1) / (size_t)n_thr;
    int launched = 0;
    for (int i = 0; i < n_thr; i++) {
      size_t s0 = (size_t)i * chunk;
      if (s0 >= sz) break;
      size_t s1 = s0 + chunk;
      if (s1 > sz) s1 = sz;
      args[i].fd = fd;
      args[i].start = s0;
      args[i].end = s1;
      if (pthread_create(&thrs[i], NULL, pagecache_warm_worker, &args[i]) == 0) {
        launched++;
      } else {
        (void)pagecache_warm_worker(&args[i]);
      }
    }
    for (int i = 0; i < launched; i++) {
      (void)pthread_join(thrs[i], NULL);
    }
    (void)posix_fadvise(fd, 0, (off_t)sz, POSIX_FADV_RANDOM);
  }
  void *addr = mmap(NULL, sz, PROT_READ, MAP_SHARED, fd, 0);
  if (addr == MAP_FAILED) {
    int e = errno;
    close(fd);
    char msg[256];
    snprintf(msg, sizeof msg, "cudax_mmap_open(%s): mmap failed (errno=%d)", cpath, e);
    return dawn_ffi_err("cudax.mmap_io", msg);
  }
  (void)posix_madvise(addr, sz, POSIX_MADV_RANDOM);
  struct mmap_handle *h = (struct mmap_handle *)calloc(1, sizeof *h);
  if (!h) {
    munmap(addr, sz);
    close(fd);
    return dawn_ffi_err("cudax.no_memory", "cudax_mmap_open: handle allocation failed");
  }
  pthread_mutex_lock(&mmap_mu);
  h->token = next_mmap_token++;
  h->addr = addr;
  h->size = sz;
  h->fd = fd;
  h->next = mmap_handles;
  mmap_handles = h;
  int64_t tok = h->token;
  pthread_mutex_unlock(&mmap_mu);
  return cudax_ok_int(tok);
#endif
}

dawn_adt *DAWN_EXTERN(cudax_mmap_close)(int64_t tok) {
#ifdef __wasi__
  (void)tok;
  return cudax_unsupported();
#else
  pthread_mutex_lock(&mmap_mu);
  struct mmap_handle **pp = &mmap_handles;
  struct mmap_handle *found = NULL;
  while (*pp) {
    if ((*pp)->token == tok) {
      found = *pp;
      *pp = found->next;
      break;
    }
    pp = &(*pp)->next;
  }
  pthread_mutex_unlock(&mmap_mu);
  if (!found) {
    return dawn_ffi_err("cudax.bad_mmap", "cudax_mmap_close: unknown mmap handle");
  }
  munmap(found->addr, found->size);
  close(found->fd);
  free(found);
  return cudax_ok_unit();
#endif
}

dawn_adt *DAWN_EXTERN(cudax_mmap_gather_engram)(int64_t w_tok, int64_t w_base,
                                                int64_t s_tok, int64_t s_base,
                                                const dawn_bytes *ids_bytes) {
#ifdef __wasi__
  (void)w_tok; (void)w_base; (void)s_tok; (void)s_base; (void)ids_bytes;
  return cudax_unsupported();
#else
  int64_t id_len = dawn_ffi_bytes_len(ids_bytes);
  if (id_len < 4 || (id_len % 4) != 0 || w_base < 0 || s_base < 0) {
    return dawn_ffi_err("cudax.bad_mmap", "cudax_mmap_gather_engram: invalid ids length or base offset");
  }
  int64_t n = id_len / 4;
  pthread_mutex_lock(&mmap_mu);
  struct mmap_handle *wh = find_mmap_locked(w_tok);
  struct mmap_handle *sh = find_mmap_locked(s_tok);
  const unsigned char *wp = wh ? (const unsigned char *)wh->addr : NULL;
  size_t wsz = wh ? wh->size : 0;
  const unsigned char *sp = sh ? (const unsigned char *)sh->addr : NULL;
  size_t ssz = sh ? sh->size : 0;
  pthread_mutex_unlock(&mmap_mu);
  if (!wp || !sp) {
    return dawn_ffi_err("cudax.bad_mmap", "cudax_mmap_gather_engram: unknown mmap handle");
  }
  size_t out_bytes = (size_t)n * 264u;
  unsigned char *out = (unsigned char *)malloc(out_bytes);
  if (!out) {
    return dawn_ffi_err("cudax.no_memory", "cudax_mmap_gather_engram: output alloc failed");
  }
  const unsigned char *id_raw = dawn_ffi_bytes_data(ids_bytes);
  unsigned char *dst_w = out;
  unsigned char *dst_s = out + (size_t)n * 256u;
  for (int64_t i = 0; i < n; i++) {
    uint32_t u = (uint32_t)id_raw[i * 4 + 0]
               | ((uint32_t)id_raw[i * 4 + 1] << 8)
               | ((uint32_t)id_raw[i * 4 + 2] << 16)
               | ((uint32_t)id_raw[i * 4 + 3] << 24);
    uint64_t row = (uint64_t)u;
    uint64_t w_off = (uint64_t)w_base + row * 256ULL;
    uint64_t s_off = (uint64_t)s_base + row * 8ULL;
    if (w_off + 256ULL > (uint64_t)wsz || s_off + 8ULL > (uint64_t)ssz) {
      free(out);
      return dawn_ffi_err("cudax.bad_mmap", "cudax_mmap_gather_engram: row index out of mmap bounds");
    }
    memcpy(dst_w + (size_t)i * 256u, wp + w_off, 256u);
    memcpy(dst_s + (size_t)i * 8u, sp + s_off, 8u);
  }
  dawn_bytes *res_b = dawn_ffi_bytes_copy(out, (int64_t)out_bytes);
  free(out);
  return dawn_ffi_ok(res_b);
#endif
}

dawn_adt *DAWN_EXTERN(cudax_mmap_copy_to_gpu)(int64_t tok, int64_t file_off,
                                              int64_t len_bytes, int64_t dst_devptr) {
#ifdef __wasi__
  (void)tok; (void)file_off; (void)len_bytes; (void)dst_devptr;
  return cudax_unsupported();
#else
  if (file_off < 0 || len_bytes < 0 || dst_devptr == 0) {
    return dawn_ffi_err("cudax.bad_mmap", "cudax_mmap_copy_to_gpu: invalid offset, length, or dst pointer");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  if (!api.memcpy_htod) {
    return dawn_ffi_err("cudax.driver_too_old", "libcuda.so.1 missing cuMemcpyHtoD_v2");
  }
  pthread_mutex_lock(&mmap_mu);
  struct mmap_handle *mh = find_mmap_locked(tok);
  int fd = mh ? mh->fd : -1;
  size_t sz = mh ? mh->size : 0;
  pthread_mutex_unlock(&mmap_mu);
  if (fd < 0) {
    return dawn_ffi_err("cudax.bad_mmap", "cudax_mmap_copy_to_gpu: unknown mmap handle");
  }
  if ((uint64_t)file_off + (uint64_t)len_bytes > (uint64_t)sz) {
    return dawn_ffi_err("cudax.bad_mmap", "cudax_mmap_copy_to_gpu: range exceeds mmap size");
  }
  (void)posix_fadvise(fd, (off_t)file_off, (off_t)len_bytes, POSIX_FADV_SEQUENTIAL);
  const size_t step = 32u * 1024u * 1024u;
  unsigned char *buf = (unsigned char *)malloc(step);
  if (!buf) {
    return dawn_ffi_err("cudax.no_memory", "cudax_mmap_copy_to_gpu: staging buffer alloc failed");
  }
  size_t rem = (size_t)len_bytes;
  size_t off = (size_t)file_off;
  uint64_t dst = (uint64_t)dst_devptr;
  while (rem > 0) {
    size_t chunk = rem < step ? rem : step;
    size_t got = 0;
    while (got < chunk) {
      size_t want = chunk - got;
      if (want > step - got) want = step - got;
      ssize_t n = pread(fd, buf + got, want, (off_t)(off + got));
      if (n <= 0) {
        if (n < 0 && errno == EINTR) continue;
        int e = errno;
        free(buf);
        char msg[160];
        snprintf(msg, sizeof msg, "cudax_mmap_copy_to_gpu: pread failed at off=%zu (errno=%d)", off + got, e);
        return dawn_ffi_err("cudax.mmap_io", msg);
      }
      got += (size_t)n;
    }
    dawn_cu_res r = api.memcpy_htod(dst, buf, chunk);
    if (r != 0) {
      free(buf);
      return cudax_cu_fail("cuMemcpyHtoD_v2", r);
    }
    off += chunk;
    dst += chunk;
    rem -= chunk;
  }
  free(buf);
  return cudax_ok_unit();
#endif
}

/* ---- Hardware NVLS Multicast (Hopper sm_90a / Blackwell sm_100a) ---- */

#ifndef __wasi__
struct nvls_handle {
  int64_t token;
  int dev;
  uint64_t mc_h;
  uint64_t phys_h;
  uint64_t uc_ptr;
  uint64_t mc_ptr;
  size_t size;
  struct nvls_handle *next;
};

static pthread_mutex_t nvls_mu = PTHREAD_MUTEX_INITIALIZER;
static struct nvls_handle *nvls_handles;
static int64_t next_nvls_token = 1;

static int unix_send_fd_u64(int sock, int fd_to_send, uint64_t val) {
  struct msghdr msg;
  memset(&msg, 0, sizeof msg);
  struct iovec iov;
  iov.iov_base = &val;
  iov.iov_len = sizeof val;
  msg.msg_iov = &iov;
  msg.msg_iovlen = 1;
  char cbuf[CMSG_SPACE(sizeof(int))];
  memset(cbuf, 0, sizeof cbuf);
  msg.msg_control = cbuf;
  msg.msg_controllen = sizeof cbuf;
  struct cmsghdr *cmsg = CMSG_FIRSTHDR(&msg);
  cmsg->cmsg_level = SOL_SOCKET;
  cmsg->cmsg_type = SCM_RIGHTS;
  cmsg->cmsg_len = CMSG_LEN(sizeof(int));
  memcpy(CMSG_DATA(cmsg), &fd_to_send, sizeof(int));
  return sendmsg(sock, &msg, 0) == (ssize_t)sizeof(val) ? 0 : -1;
}

static int unix_recv_fd_u64(int sock, int *out_fd, uint64_t *out_val) {
  struct msghdr msg;
  memset(&msg, 0, sizeof msg);
  struct iovec iov;
  iov.iov_base = out_val;
  iov.iov_len = sizeof(*out_val);
  msg.msg_iov = &iov;
  msg.msg_iovlen = 1;
  char cbuf[CMSG_SPACE(sizeof(int))];
  memset(cbuf, 0, sizeof cbuf);
  msg.msg_control = cbuf;
  msg.msg_controllen = sizeof cbuf;
  ssize_t n = recvmsg(sock, &msg, 0);
  if (n != (ssize_t)sizeof(*out_val)) return -1;
  struct cmsghdr *cmsg = CMSG_FIRSTHDR(&msg);
  if (!cmsg || cmsg->cmsg_level != SOL_SOCKET || cmsg->cmsg_type != SCM_RIGHTS) return -1;
  memcpy(out_fd, CMSG_DATA(cmsg), sizeof(int));
  return 0;
}

static int unix_write_all(int fd, const void *buf, size_t n) {
  const unsigned char *p = (const unsigned char *)buf;
  while (n > 0) {
    ssize_t w = write(fd, p, n);
    if (w <= 0) return -1;
    p += (size_t)w;
    n -= (size_t)w;
  }
  return 0;
}

static int unix_read_all(int fd, void *buf, size_t n) {
  unsigned char *p = (unsigned char *)buf;
  while (n > 0) {
    ssize_t r = read(fd, p, n);
    if (r <= 0) return -1;
    p += (size_t)r;
    n -= (size_t)r;
  }
  return 0;
}
#endif

dawn_adt *DAWN_EXTERN(cudax_nvls_supported)(int64_t dev_ord) {
#ifdef __wasi__
  (void)dev_ord;
  return cudax_unsupported();
#else
  if (dev_ord < 0 || dev_ord > INT_MAX) {
    return dawn_ffi_err("cudax.bad_device", "cudax_nvls_supported: invalid device ordinal");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  if (!api.device_get || !api.device_get_attr || !api.mc_create || !api.mc_get_granularity ||
      !api.mc_add_device || !api.mc_bind_mem || !api.mem_create || !api.mem_export_handle ||
      !api.mem_import_handle || !api.mem_addr_reserve || !api.mem_map || !api.mem_set_access) {
    return cudax_ok_int(0);
  }
  int dev = 0;
  if (api.device_get(&dev, (int)dev_ord) != 0) return cudax_ok_int(0);
  int val = 0;
  if (api.device_get_attr(&val, DAWN_CU_DEV_ATTR_MULTICAST_SUPPORTED, dev) != 0) return cudax_ok_int(0);
  return cudax_ok_int(val != 0 ? 1 : 0);
#endif
}

dawn_adt *DAWN_EXTERN(cudax_nvls_join)(const dawn_str *sock_path, int64_t world_size,
                                       int64_t rank, int64_t dev_ord, int64_t req_bytes) {
#ifdef __wasi__
  (void)sock_path; (void)world_size; (void)rank; (void)dev_ord; (void)req_bytes;
  return cudax_unsupported();
#else
  const char *spath = dawn_ffi_cstr(sock_path);
  if (!spath || dawn_ffi_str_len(sock_path) == 0 || dawn_ffi_str_len(sock_path) >= 100) {
    return dawn_ffi_err("cudax.bad_nvls", "cudax_nvls_join: invalid socket path");
  }
  if (world_size < 2 || world_size > 16 || rank < 0 || rank >= world_size || dev_ord < 0 || req_bytes <= 0) {
    return dawn_ffi_err("cudax.bad_nvls", "cudax_nvls_join: invalid world_size, rank, dev_ord, or req_bytes");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  if (!api.mc_create || !api.mc_get_granularity || !api.mc_add_device || !api.mc_bind_mem ||
      !api.mem_create || !api.mem_release || !api.mem_export_handle || !api.mem_import_handle ||
      !api.mem_addr_reserve || !api.mem_addr_free || !api.mem_map || !api.mem_unmap ||
      !api.mem_set_access || !api.device_get || !api.memset_d8) {
    return dawn_ffi_err("cudax.nvls_unsupported", "libcuda.so.1 missing NVLS multicast VMM symbols");
  }

  int dev = 0;
  dawn_cu_res r = api.device_get(&dev, (int)dev_ord);
  if (r != 0) return cudax_cu_fail("cuDeviceGet", r);

  int srv_fd = -1;
  int peer_fds[16];
  for (int i = 0; i < 16; i++) peer_fds[i] = -1;
  int cli_fd = -1;
  uint64_t mc_h = 0, phys_h = 0, uc_ptr = 0, mc_ptr = 0;
  int mc_bound = 0;
  size_t alloc_sz = 0;
  int share_fd = -1;
  dawn_adt *fail = NULL;

  struct sockaddr_un addr;
  memset(&addr, 0, sizeof addr);
  addr.sun_family = AF_UNIX;
  snprintf(addr.sun_path, sizeof addr.sun_path, "%s", spath);

  if (rank == 0) {
    dawn_cu_mc_prop prop;
    memset(&prop, 0, sizeof prop);
    prop.num_devices = (unsigned int)world_size;
    prop.size = (size_t)req_bytes;
    prop.handle_types = DAWN_CU_MEM_HANDLE_POSIX_FD;
    size_t gran = 0;
    r = api.mc_get_granularity(&gran, &prop, DAWN_CU_MC_GRAN_MIN);
    if (r != 0 || gran == 0) { fail = cudax_cu_fail("cuMulticastGetGranularity", r); goto cleanup; }
    alloc_sz = (((size_t)req_bytes + gran - 1) / gran) * gran;
    prop.size = alloc_sz;
    r = api.mc_create(&mc_h, &prop);
    if (r != 0) { fail = cudax_cu_fail("cuMulticastCreate", r); goto cleanup; }
    r = api.mem_export_handle(&share_fd, mc_h, (int)DAWN_CU_MEM_HANDLE_POSIX_FD, 0);
    if (r != 0) { fail = cudax_cu_fail("cuMemExportToShareableHandle", r); goto cleanup; }

    (void)unlink(spath);
    srv_fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (srv_fd < 0 || bind(srv_fd, (struct sockaddr *)&addr, sizeof addr) != 0 || listen(srv_fd, 16) != 0) {
      fail = dawn_ffi_err("cudax.nvls_ipc", "cudax_nvls_join: rank 0 unix socket listen failed");
      goto cleanup;
    }
    for (int i = 0; i < (int)world_size - 1; i++) {
      peer_fds[i] = accept(srv_fd, NULL, NULL);
      if (peer_fds[i] < 0) {
        fail = dawn_ffi_err("cudax.nvls_ipc", "cudax_nvls_join: rank 0 accept failed");
        goto cleanup;
      }
      if (unix_send_fd_u64(peer_fds[i], share_fd, (uint64_t)alloc_sz) != 0) {
        fail = dawn_ffi_err("cudax.nvls_ipc", "cudax_nvls_join: rank 0 sendmsg(SCM_RIGHTS) failed");
        goto cleanup;
      }
    }
    close(share_fd);
    share_fd = -1;
  } else {
    cli_fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (cli_fd < 0) {
      fail = dawn_ffi_err("cudax.nvls_ipc", "cudax_nvls_join: worker socket creation failed");
      goto cleanup;
    }
    int connected = 0;
    for (int tries = 0; tries < 500; tries++) {
      if (connect(cli_fd, (struct sockaddr *)&addr, sizeof addr) == 0) { connected = 1; break; }
      struct timespec ts = { 0, 20000000L };
      (void)nanosleep(&ts, NULL);
    }
    if (!connected) {
      fail = dawn_ffi_err("cudax.nvls_ipc", "cudax_nvls_join: worker connect to rank 0 timed out");
      goto cleanup;
    }
    uint64_t sz64 = 0;
    if (unix_recv_fd_u64(cli_fd, &share_fd, &sz64) != 0 || sz64 == 0) {
      fail = dawn_ffi_err("cudax.nvls_ipc", "cudax_nvls_join: worker recvmsg(SCM_RIGHTS) failed");
      goto cleanup;
    }
    alloc_sz = (size_t)sz64;
    r = api.mem_import_handle(&mc_h, (void *)(uintptr_t)share_fd, (int)DAWN_CU_MEM_HANDLE_POSIX_FD);
    close(share_fd);
    share_fd = -1;
    if (r != 0) { fail = cudax_cu_fail("cuMemImportFromShareableHandle", r); goto cleanup; }
  }

  /* Step 1: Every rank adds its device to the multicast object before any bind. */
  r = api.mc_add_device(mc_h, dev);
  if (r != 0) { fail = cudax_cu_fail("cuMulticastAddDevice", r); goto cleanup; }

  /* Barrier 1: all devices added. */
  char tok_b = 1;
  if (rank == 0) {
    for (int i = 0; i < (int)world_size - 1; i++) {
      if (unix_read_all(peer_fds[i], &tok_b, 1) != 0) { fail = dawn_ffi_err("cudax.nvls_ipc", "barrier 1 recv failed"); goto cleanup; }
    }
    tok_b = 2;
    for (int i = 0; i < (int)world_size - 1; i++) {
      if (unix_write_all(peer_fds[i], &tok_b, 1) != 0) { fail = dawn_ffi_err("cudax.nvls_ipc", "barrier 1 send failed"); goto cleanup; }
    }
  } else {
    if (unix_write_all(cli_fd, &tok_b, 1) != 0 || unix_read_all(cli_fd, &tok_b, 1) != 0) {
      fail = dawn_ffi_err("cudax.nvls_ipc", "worker barrier 1 failed");
      goto cleanup;
    }
  }

  /* Step 2: Allocate local VMM physical memory and bind to multicast object. */
  dawn_cu_mem_alloc_prop aprop;
  memset(&aprop, 0, sizeof aprop);
  aprop.type = DAWN_CU_MEM_ALLOC_TYPE_PINNED;
  aprop.req_handle_types = (int)DAWN_CU_MEM_HANDLE_POSIX_FD;
  aprop.location.type = DAWN_CU_MEM_LOC_TYPE_DEVICE;
  aprop.location.id = dev;
  r = api.mem_create(&phys_h, alloc_sz, &aprop, 0);
  if (r != 0) { fail = cudax_cu_fail("cuMemCreate", r); goto cleanup; }
  r = api.mc_bind_mem(mc_h, 0, phys_h, 0, alloc_sz, 0);
  if (r != 0) { fail = cudax_cu_fail("cuMulticastBindMem", r); goto cleanup; }
  mc_bound = 1;

  /* Step 3: Map both unicast (local RW) and multicast (NVLS RW) VAs. */
  dawn_cu_mem_access_desc adesc;
  memset(&adesc, 0, sizeof adesc);
  adesc.location.type = DAWN_CU_MEM_LOC_TYPE_DEVICE;
  adesc.location.id = dev;
  adesc.flags = DAWN_CU_MEM_ACCESS_RW;

  r = api.mem_addr_reserve(&uc_ptr, alloc_sz, alloc_sz, 0, 0);
  if (r != 0) { fail = cudax_cu_fail("cuMemAddressReserve(uc)", r); goto cleanup; }
  r = api.mem_map(uc_ptr, alloc_sz, 0, phys_h, 0);
  if (r != 0) { fail = cudax_cu_fail("cuMemMap(uc)", r); goto cleanup; }
  r = api.mem_set_access(uc_ptr, alloc_sz, &adesc, 1);
  if (r != 0) { fail = cudax_cu_fail("cuMemSetAccess(uc)", r); goto cleanup; }

  r = api.mem_addr_reserve(&mc_ptr, alloc_sz, alloc_sz, 0, 0);
  if (r != 0) { fail = cudax_cu_fail("cuMemAddressReserve(mc)", r); goto cleanup; }
  r = api.mem_map(mc_ptr, alloc_sz, 0, mc_h, 0);
  if (r != 0) { fail = cudax_cu_fail("cuMemMap(mc)", r); goto cleanup; }
  r = api.mem_set_access(mc_ptr, alloc_sz, &adesc, 1);
  if (r != 0) { fail = cudax_cu_fail("cuMemSetAccess(mc)", r); goto cleanup; }

  r = api.memset_d8(uc_ptr, 0, alloc_sz);
  if (r != 0) { fail = cudax_cu_fail("cuMemsetD8_v2(nvls)", r); goto cleanup; }

  /* Barrier 2: all ranks bound & zeroed before returning. */
  tok_b = 3;
  if (rank == 0) {
    for (int i = 0; i < (int)world_size - 1; i++) {
      if (unix_read_all(peer_fds[i], &tok_b, 1) != 0) { fail = dawn_ffi_err("cudax.nvls_ipc", "barrier 2 recv failed"); goto cleanup; }
    }
    tok_b = 4;
    for (int i = 0; i < (int)world_size - 1; i++) {
      if (unix_write_all(peer_fds[i], &tok_b, 1) != 0) { fail = dawn_ffi_err("cudax.nvls_ipc", "barrier 2 send failed"); goto cleanup; }
    }
  } else {
    if (unix_write_all(cli_fd, &tok_b, 1) != 0 || unix_read_all(cli_fd, &tok_b, 1) != 0) {
      fail = dawn_ffi_err("cudax.nvls_ipc", "worker barrier 2 failed");
      goto cleanup;
    }
  }

  for (int i = 0; i < 16; i++) if (peer_fds[i] >= 0) close(peer_fds[i]);
  if (srv_fd >= 0) { close(srv_fd); (void)unlink(spath); }
  if (cli_fd >= 0) close(cli_fd);

  struct nvls_handle *nh = (struct nvls_handle *)calloc(1, sizeof *nh);
  if (!nh) { fail = dawn_ffi_err("cudax.no_memory", "cudax_nvls_join: handle alloc failed"); goto cleanup; }
  pthread_mutex_lock(&nvls_mu);
  nh->token = next_nvls_token++;
  nh->dev = dev;
  nh->mc_h = mc_h;
  nh->phys_h = phys_h;
  nh->uc_ptr = uc_ptr;
  nh->mc_ptr = mc_ptr;
  nh->size = alloc_sz;
  nh->next = nvls_handles;
  nvls_handles = nh;
  int64_t tok = nh->token;
  pthread_mutex_unlock(&nvls_mu);

  unsigned char out[32];
  wr_i64_le(out + 0, tok);
  wr_i64_le(out + 8, (int64_t)uc_ptr);
  wr_i64_le(out + 16, (int64_t)mc_ptr);
  wr_i64_le(out + 24, (int64_t)alloc_sz);
  return dawn_ffi_ok(dawn_ffi_bytes_copy(out, 32));

cleanup:
  if (share_fd >= 0) close(share_fd);
  for (int i = 0; i < 16; i++) if (peer_fds[i] >= 0) close(peer_fds[i]);
  if (srv_fd >= 0) { close(srv_fd); (void)unlink(spath); }
  if (cli_fd >= 0) close(cli_fd);
  if (mc_ptr) { (void)api.mem_unmap(mc_ptr, alloc_sz); (void)api.mem_addr_free(mc_ptr, alloc_sz); }
  if (uc_ptr) { (void)api.mem_unmap(uc_ptr, alloc_sz); (void)api.mem_addr_free(uc_ptr, alloc_sz); }
  if (mc_bound && mc_h && api.mc_unbind) (void)api.mc_unbind(mc_h, dev, 0, alloc_sz);
  if (phys_h) (void)api.mem_release(phys_h);
  if (mc_h) (void)api.mem_release(mc_h);
  return fail;
#endif
}

dawn_adt *DAWN_EXTERN(cudax_nvls_free)(int64_t tok) {
#ifdef __wasi__
  (void)tok;
  return cudax_unsupported();
#else
  pthread_mutex_lock(&nvls_mu);
  struct nvls_handle **pp = &nvls_handles;
  struct nvls_handle *found = NULL;
  while (*pp) {
    if ((*pp)->token == tok) {
      found = *pp;
      *pp = found->next;
      break;
    }
    pp = &(*pp)->next;
  }
  pthread_mutex_unlock(&nvls_mu);
  if (!found) {
    return dawn_ffi_err("cudax.bad_nvls", "cudax_nvls_free: unknown NVLS handle");
  }
  if (found->mc_ptr) { (void)api.mem_unmap(found->mc_ptr, found->size); (void)api.mem_addr_free(found->mc_ptr, found->size); }
  if (found->uc_ptr) { (void)api.mem_unmap(found->uc_ptr, found->size); (void)api.mem_addr_free(found->uc_ptr, found->size); }
  if (found->mc_h && api.mc_unbind) (void)api.mc_unbind(found->mc_h, found->dev, 0, found->size);
  if (found->phys_h) (void)api.mem_release(found->phys_h);
  if (found->mc_h) (void)api.mem_release(found->mc_h);
  free(found);
  return cudax_ok_unit();
#endif
}
