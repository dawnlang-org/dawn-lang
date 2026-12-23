/* CUDA Driver API dynamic loader and GPU host runtime unit (rt_gpu_cuda).
 *
 * Split from dawn_rt.c so non-GPU native and WASI builds skip CUDA host
 * bindings and GPU edits do not invalidate core/net/domain .o caches.
 * Feature-test macros are guarded so scripts/imm-contract/imm_test.c may
 * #include both dawn_rt.c and dawn_rt_gpu_cuda.c in one translation unit. */

#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif
#ifndef _DEFAULT_SOURCE
#define _DEFAULT_SOURCE 1
#endif

#include "dawn_rt_internal.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* ---- GPU: the CUDA driver behind std/gpu's with_gpu_real -------------------
 *
 * The dawn_gpu_*_host family is the `RtGpu` runtime module
 * (docs/tile-backend-design.md 4.4). It reaches the driver through
 * dlopen("libcuda.so.1") rather than a link-time -lcuda, so a machine with
 * no GPU compiles and runs every other native program unchanged and learns
 * about the gap only when a program installs `with_gpu_real` and issues an
 * operation. (glibc 2.34 and later carry dlopen in libc itself, so no -ldl
 * is added to any link line.)
 *
 * Every function answers a `Result[_, ForeignError]` itself and never
 * faults. A driver refusal becomes `Err(ForeignError { kind, message })`
 * with kind = "cuda." ++ cuGetErrorName(result), message naming the driver
 * call and the numeric CUresult; a missing library or symbol is
 * `gpu.no_driver`. The one exception to "the raw device outcome" is a grid
 * or length that does not fit the driver's unsigned parameter, refused here
 * as `gpu.bad_grid` / `gpu.bad_length` rather than truncated into a launch
 * of the wrong size.
 *
 * State is one process-wide context, opened by the first operation that
 * needs it (cuInit, device 0, cuCtxCreate_v2) and released by
 * dawn_gpu_close_host, which std/gpu calls when the handler's body has
 * returned: cuCtxDestroy_v2 frees every allocation and module of the
 * context, then the library handle is dlclose'd. The versioned symbol names
 * (`_v2`) are the ones cuda.h maps the plain names to; dlsym has to spell
 * them itself.
 *
 * The launch shape is cuda-tile's host example: a Tile IR kernel is
 * launched with the grid counting tile blocks, block dims (1, 1, 1) and no
 * dynamic shared memory; the kernel's parameters are its entry's pointer
 * arguments, one 8-byte device pointer each, in order.
 *
 * The section between these two markers is what scripts/tile-gpu-diff's
 * ledger gate compares across commits; keep it contiguous.
 * === DAWN_RT_GPU_BEGIN === */

#ifndef __wasi__
#include <dlfcn.h>

typedef int dawn_cu_result;
typedef int dawn_cu_device;
typedef void *dawn_cu_context;
typedef void *dawn_cu_module;
typedef void *dawn_cu_function;
typedef void *dawn_cu_event;
typedef void *dawn_cu_stream;
typedef void *dawn_cu_graph;
typedef void *dawn_cu_graph_exec;
typedef unsigned long long dawn_cu_deviceptr;

#define DAWN_CU_STREAM_NON_BLOCKING 1u
#define DAWN_CU_STREAM_CAPTURE_MODE_THREAD_LOCAL 1

/* Stable CUDA Driver API attribute constants (cuda.h). */
#define DAWN_CU_DEV_ATTR_MAX_SHARED_MEMORY_PER_BLOCK 8
#define DAWN_CU_DEV_ATTR_MULTIPROCESSOR_COUNT 16
#define DAWN_CU_DEV_ATTR_L2_CACHE_SIZE 38
#define DAWN_CU_DEV_ATTR_COMPUTE_CAPABILITY_MAJOR 75
#define DAWN_CU_DEV_ATTR_COMPUTE_CAPABILITY_MINOR 76
#define DAWN_CU_DEV_ATTR_MAX_SHARED_MEMORY_PER_BLOCK_OPTIN 97

#define DAWN_CU_FUNC_ATTR_MAX_THREADS_PER_BLOCK 0
#define DAWN_CU_FUNC_ATTR_SHARED_SIZE_BYTES 1
#define DAWN_CU_FUNC_ATTR_LOCAL_SIZE_BYTES 3
#define DAWN_CU_FUNC_ATTR_NUM_REGS 4

typedef struct {
  int64_t id;
  dawn_cu_event ev;
} dawn_gpu_event_slot;

typedef struct {
  int64_t handle;
  dawn_cu_deviceptr devptr;
  int64_t nbytes;
} dawn_gpu_buf_slot;

typedef struct {
  int64_t id;
  dawn_cu_stream st;
} dawn_gpu_stream_slot;

typedef struct {
  int64_t id;
  dawn_cu_graph_exec exec;
  int64_t num_nodes;
} dawn_gpu_graph_slot;

#define DAWN_GPU_MAX_DEVS 16

typedef struct {
  dawn_cu_device dev;
  dawn_cu_context ctx;
  bool retained;
  dawn_gpu_event_slot *events;
  size_t events_len;
  size_t events_cap;
  dawn_gpu_buf_slot *bufs;
  size_t bufs_len;
  size_t bufs_cap;
  dawn_gpu_stream_slot *streams;
  size_t streams_len;
  size_t streams_cap;
  dawn_gpu_graph_slot *graphs;
  size_t graphs_len;
  size_t graphs_cap;
  dawn_cu_stream active_stream;
  int64_t active_stream_id;
  dawn_cu_stream saved_stream;
  int64_t saved_stream_id;
  int64_t capturing_stream_id;
} dawn_gpu_dev_slot;

static struct {
  void *lib;
  bool lib_loaded;
  int driver_version; /* cuDriverGetVersion: 12060 for 560.94, 13000 and up for r580 */
  int device_count;
  int active_dev;
  int64_t next_event_id;
  int64_t next_stream_id;
  int64_t next_graph_id;
  dawn_gpu_dev_slot devs[DAWN_GPU_MAX_DEVS];
  dawn_cu_result (*init)(unsigned int);
  dawn_cu_result (*driver_get_version)(int *);
  dawn_cu_result (*device_get_count)(int *);
  dawn_cu_result (*device_get)(dawn_cu_device *, int);
  dawn_cu_result (*device_get_name)(char *, int, dawn_cu_device);
  dawn_cu_result (*device_get_attribute)(int *, int, dawn_cu_device);
  dawn_cu_result (*device_total_mem)(size_t *, dawn_cu_device);
  dawn_cu_result (*primary_ctx_retain)(dawn_cu_context *, dawn_cu_device);
  dawn_cu_result (*primary_ctx_release)(dawn_cu_device);
  dawn_cu_result (*ctx_set_current)(dawn_cu_context);
  dawn_cu_result (*ctx_synchronize)(void);
  dawn_cu_result (*mem_alloc)(dawn_cu_deviceptr *, size_t);
  dawn_cu_result (*mem_free)(dawn_cu_deviceptr);
  dawn_cu_result (*memcpy_htod)(dawn_cu_deviceptr, const void *, size_t);
  dawn_cu_result (*memcpy_dtoh)(void *, dawn_cu_deviceptr, size_t);
  dawn_cu_result (*module_load_data)(dawn_cu_module *, const void *);
  dawn_cu_result (*module_unload)(dawn_cu_module);
  dawn_cu_result (*module_get_function)(dawn_cu_function *, dawn_cu_module, const char *);
  dawn_cu_result (*module_get_global)(dawn_cu_deviceptr *, size_t *, dawn_cu_module, const char *);
  dawn_cu_result (*func_get_attribute)(int *, int, dawn_cu_function);
  dawn_cu_result (*launch_kernel)(dawn_cu_function, unsigned int, unsigned int, unsigned int,
                                  unsigned int, unsigned int, unsigned int, unsigned int,
                                  void *, void **, void **);
  dawn_cu_result (*event_create)(dawn_cu_event *, unsigned int);
  dawn_cu_result (*event_record)(dawn_cu_event, void *);
  dawn_cu_result (*event_synchronize)(dawn_cu_event);
  dawn_cu_result (*event_elapsed_time)(float *, dawn_cu_event, dawn_cu_event);
  dawn_cu_result (*event_destroy)(dawn_cu_event);
  dawn_cu_result (*stream_create)(dawn_cu_stream *, unsigned int);
  dawn_cu_result (*stream_synchronize)(dawn_cu_stream);
  dawn_cu_result (*stream_destroy)(dawn_cu_stream);
  dawn_cu_result (*stream_begin_capture)(dawn_cu_stream, int);
  dawn_cu_result (*stream_end_capture)(dawn_cu_stream, dawn_cu_graph *);
  dawn_cu_result (*graph_get_nodes)(dawn_cu_graph, void *, size_t *);
  dawn_cu_result (*graph_instantiate_with_flags)(dawn_cu_graph_exec *, dawn_cu_graph, unsigned long long);
  dawn_cu_result (*graph_destroy)(dawn_cu_graph);
  dawn_cu_result (*graph_launch)(dawn_cu_graph_exec, dawn_cu_stream);
  dawn_cu_result (*graph_exec_destroy)(dawn_cu_graph_exec);
  dawn_cu_result (*get_error_name)(dawn_cu_result, const char **);
} dawn_gpu;

/* `Err(ForeignError { kind, message, cause: None })`, both strings copied. */
static dawn_adt *dawn_gpu_refuse(const char *kind, const char *message) {
  dawn_adt *a = dawn_adt_new(DAWN_TAG_FOREIGN_ERROR, 3, DAWN_MASK_THREE_BOXED);
  a->fields[0].p = dawn_str_copy(kind, (int64_t)strlen(kind));
  a->fields[1].p = dawn_str_copy(message, (int64_t)strlen(message));
  a->fields[2].p = dawn_none();
  return dawn_err(a);
}

/* A driver refusal as the error model spells it: the CUresult's own name
 * under `cuda.`, and a message that says which call and which number. */
static dawn_adt *dawn_gpu_cu_error(const char *call, dawn_cu_result r) {
  const char *name = NULL;
  if (dawn_gpu.get_error_name == NULL || dawn_gpu.get_error_name(r, &name) != 0 || name == NULL) {
    name = "CUDA_ERROR_UNKNOWN";
  }
  char kind[128];
  char message[256];
  snprintf(kind, sizeof kind, "cuda.%s", name);
  snprintf(message, sizeof message, "%s: CUresult %d (%s)", call, r, name);
  return dawn_gpu_refuse(kind, message);
}

static dawn_gpu_dev_slot *dawn_gpu_cur(void) {
  return &dawn_gpu.devs[dawn_gpu.active_dev];
}

static void dawn_gpu_reset(void) {
  for (int i = 0; i < DAWN_GPU_MAX_DEVS; i++) {
    dawn_sys_free(dawn_gpu.devs[i].events);
    dawn_sys_free(dawn_gpu.devs[i].bufs);
    dawn_sys_free(dawn_gpu.devs[i].streams);
    dawn_sys_free(dawn_gpu.devs[i].graphs);
  }
  if (dawn_gpu.lib != NULL) dlclose(dawn_gpu.lib);
  memset(&dawn_gpu, 0, sizeof dawn_gpu);
}

/* One symbol, or the reason there is none (NULL means it was found). */
static dawn_adt *dawn_gpu_sym(void **slot, const char *name) {
  *slot = dlsym(dawn_gpu.lib, name);
  if (*slot != NULL) return NULL;
  char message[256];
  snprintf(message, sizeof message, "libcuda.so.1 has no %s", name);
  return dawn_gpu_refuse("gpu.no_driver", message);
}

#define DAWN_GPU_SYM(field, name) \
  do { \
    dawn_adt *e_ = dawn_gpu_sym((void **)&dawn_gpu.field, name); \
    if (e_ != NULL) { dawn_gpu_reset(); return e_; } \
  } while (0)

/* Load libcuda.so.1, resolve entry points, and initialize the CUDA driver once
 * without retaining a device primary context yet. */
static dawn_adt *dawn_gpu_load_driver(void) {
  if (dawn_gpu.lib_loaded) return NULL;
  dawn_gpu.lib = dlopen("libcuda.so.1", RTLD_NOW | RTLD_LOCAL);
  if (dawn_gpu.lib == NULL) {
    const char *why = dlerror();
    char message[512];
    snprintf(message, sizeof message, "cannot load libcuda.so.1: %s", why == NULL ? "dlopen failed" : why);
    memset(&dawn_gpu, 0, sizeof dawn_gpu);
    return dawn_gpu_refuse("gpu.no_driver", message);
  }
  DAWN_GPU_SYM(get_error_name, "cuGetErrorName");
  DAWN_GPU_SYM(init, "cuInit");
  DAWN_GPU_SYM(driver_get_version, "cuDriverGetVersion");
  DAWN_GPU_SYM(device_get_count, "cuDeviceGetCount");
  DAWN_GPU_SYM(device_get, "cuDeviceGet");
  DAWN_GPU_SYM(device_get_name, "cuDeviceGetName");
  DAWN_GPU_SYM(device_get_attribute, "cuDeviceGetAttribute");
  DAWN_GPU_SYM(device_total_mem, "cuDeviceTotalMem_v2");
  DAWN_GPU_SYM(primary_ctx_retain, "cuDevicePrimaryCtxRetain");
  {
    void *sym_p = dlsym(dawn_gpu.lib, "cuDevicePrimaryCtxRelease_v2");
    if (sym_p == NULL) sym_p = dlsym(dawn_gpu.lib, "cuDevicePrimaryCtxRelease");
    if (sym_p == NULL) {
      dawn_gpu_reset();
      return dawn_gpu_refuse("gpu.no_driver", "libcuda.so.1 has no cuDevicePrimaryCtxRelease");
    }
    memcpy(&dawn_gpu.primary_ctx_release, &sym_p, sizeof sym_p);
  }
  DAWN_GPU_SYM(ctx_set_current, "cuCtxSetCurrent");
  DAWN_GPU_SYM(ctx_synchronize, "cuCtxSynchronize");
  DAWN_GPU_SYM(mem_alloc, "cuMemAlloc_v2");
  DAWN_GPU_SYM(mem_free, "cuMemFree_v2");
  DAWN_GPU_SYM(memcpy_htod, "cuMemcpyHtoD_v2");
  DAWN_GPU_SYM(memcpy_dtoh, "cuMemcpyDtoH_v2");
  DAWN_GPU_SYM(module_load_data, "cuModuleLoadData");
  DAWN_GPU_SYM(module_unload, "cuModuleUnload");
  DAWN_GPU_SYM(module_get_function, "cuModuleGetFunction");
  DAWN_GPU_SYM(module_get_global, "cuModuleGetGlobal_v2");
  DAWN_GPU_SYM(func_get_attribute, "cuFuncGetAttribute");
  DAWN_GPU_SYM(launch_kernel, "cuLaunchKernel");
  DAWN_GPU_SYM(event_create, "cuEventCreate");
  DAWN_GPU_SYM(event_record, "cuEventRecord");
  DAWN_GPU_SYM(event_synchronize, "cuEventSynchronize");
  DAWN_GPU_SYM(event_elapsed_time, "cuEventElapsedTime");
  DAWN_GPU_SYM(event_destroy, "cuEventDestroy_v2");
  DAWN_GPU_SYM(stream_create, "cuStreamCreate");
  DAWN_GPU_SYM(stream_synchronize, "cuStreamSynchronize");
  DAWN_GPU_SYM(stream_destroy, "cuStreamDestroy_v2");
  /* Graph symbols are loaded optionally so older drivers still open basic GPU contexts;
   * graph entry points refuse with gpu.driver_too_old if any required symbol is absent. */
  {
    void *sym_p = dlsym(dawn_gpu.lib, "cuStreamBeginCapture_v2");
    if (sym_p == NULL) sym_p = dlsym(dawn_gpu.lib, "cuStreamBeginCapture");
    memcpy(&dawn_gpu.stream_begin_capture, &sym_p, sizeof sym_p);
    sym_p = dlsym(dawn_gpu.lib, "cuStreamEndCapture");
    memcpy(&dawn_gpu.stream_end_capture, &sym_p, sizeof sym_p);
    sym_p = dlsym(dawn_gpu.lib, "cuGraphGetNodes");
    memcpy(&dawn_gpu.graph_get_nodes, &sym_p, sizeof sym_p);
    sym_p = dlsym(dawn_gpu.lib, "cuGraphInstantiateWithFlags");
    memcpy(&dawn_gpu.graph_instantiate_with_flags, &sym_p, sizeof sym_p);
    sym_p = dlsym(dawn_gpu.lib, "cuGraphDestroy");
    memcpy(&dawn_gpu.graph_destroy, &sym_p, sizeof sym_p);
    sym_p = dlsym(dawn_gpu.lib, "cuGraphLaunch");
    memcpy(&dawn_gpu.graph_launch, &sym_p, sizeof sym_p);
    sym_p = dlsym(dawn_gpu.lib, "cuGraphExecDestroy");
    memcpy(&dawn_gpu.graph_exec_destroy, &sym_p, sizeof sym_p);
  }
  dawn_cu_result r = dawn_gpu.init(0);
  if (r != 0) { dawn_adt *e = dawn_gpu_cu_error("cuInit", r); dawn_gpu_reset(); return e; }
  if (dawn_gpu.driver_get_version(&dawn_gpu.driver_version) != 0) dawn_gpu.driver_version = 0;
  int count = 0;
  r = dawn_gpu.device_get_count(&count);
  if (r != 0) { dawn_adt *e = dawn_gpu_cu_error("cuDeviceGetCount", r); dawn_gpu_reset(); return e; }
  dawn_gpu.device_count = count;
  if (dawn_gpu.next_event_id < 1) dawn_gpu.next_event_id = 1;
  if (dawn_gpu.next_stream_id < 1) dawn_gpu.next_stream_id = 1;
  if (dawn_gpu.next_graph_id < 1) dawn_gpu.next_graph_id = 1;
  dawn_gpu.active_dev = 0;
  dawn_gpu.lib_loaded = true;
  return NULL;
}

/* Retain the CUDA Primary Context for device `ord` and bind it current on the
 * calling host thread so Dawn shares the exact same CUcontext with CUDA Runtime
 * consumers such as NCCL. */
static dawn_adt *dawn_gpu_ensure_device(int ord) {
  dawn_adt *e = dawn_gpu_load_driver();
  if (e != NULL) return e;
  if (ord < 0 || ord >= dawn_gpu.device_count || ord >= DAWN_GPU_MAX_DEVS) {
    char message[160];
    snprintf(message, sizeof message,
             "gpu device ordinal %d out of range (visible devices: %d, max slots: %d)",
             ord, dawn_gpu.device_count, DAWN_GPU_MAX_DEVS);
    return dawn_gpu_refuse("gpu.bad_device", message);
  }
  dawn_gpu_dev_slot *slot = &dawn_gpu.devs[ord];
  if (!slot->retained) {
    dawn_cu_device dev = 0;
    dawn_cu_result r = dawn_gpu.device_get(&dev, ord);
    if (r != 0) return dawn_gpu_cu_error("cuDeviceGet", r);
    dawn_cu_context ctx = NULL;
    r = dawn_gpu.primary_ctx_retain(&ctx, dev);
    if (r != 0) return dawn_gpu_cu_error("cuDevicePrimaryCtxRetain", r);
    slot->dev = dev;
    slot->ctx = ctx;
    slot->retained = true;
    slot->active_stream = NULL;
    slot->active_stream_id = 0;
    slot->saved_stream = NULL;
    slot->saved_stream_id = 0;
    slot->capturing_stream_id = 0;
  }
  dawn_cu_result r = dawn_gpu.ctx_set_current(slot->ctx);
  if (r != 0) return dawn_gpu_cu_error("cuCtxSetCurrent", r);
  dawn_gpu.active_dev = ord;
  return NULL;
}

/* Ensure the currently selected device's primary context is retained and current. */
static dawn_adt *dawn_gpu_open(void) {
  return dawn_gpu_ensure_device(dawn_gpu.active_dev);
}

/* The CUDA generation that built a cubin is in its ELF header: EI_ABIVERSION
 * (byte 8) is 8 from CUDA 13 on, and a Tile IR cubin needs a driver of that
 * generation (r580, API 13000). A driver of an older generation does not
 * refuse such an image cleanly: 560.94 (API 12060) answers
 * CUDA_ERROR_INVALID_IMAGE from cuModuleLoadData on some heap layouts and
 * writes through a null pointer inside it on others (measured across
 * optimisation levels and std variants, 2026-09-02). So the refusal is made
 * here, before the loader sees the bytes, and it names both numbers. */
static dawn_adt *dawn_gpu_image_needs_newer_driver(const dawn_bytes *cubin) {
  if (cubin->len < 16 || memcmp(cubin->p, "\x7f" "ELF", 4) != 0) return NULL;
  int abi = cubin->p[8];
  int need = abi >= 8 ? 13000 : 0;
  if (dawn_gpu.driver_version >= need) return NULL;
  char message[256];
  snprintf(message, sizeof message,
           "cuModuleLoadData: a cubin with ELF ABI version %d needs driver API %d and this driver is %d",
           abi, need, dawn_gpu.driver_version);
  return dawn_gpu_refuse("gpu.driver_too_old", message);
}

dawn_adt *dawn_gpu_load_module_host(const dawn_bytes *cubin) {
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  e = dawn_gpu_image_needs_newer_driver(cubin);
  if (e != NULL) return e;
  dawn_cu_module mod = NULL;
  dawn_cu_result r = dawn_gpu.module_load_data(&mod, cubin->p);
  if (r != 0) return dawn_gpu_cu_error("cuModuleLoadData", r);
  return dawn_ok(dawn_box_int((int64_t)(intptr_t)mod));
}

dawn_adt *dawn_gpu_alloc_host(int64_t nbytes) {
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  if (nbytes < 0) return dawn_gpu_refuse("gpu.bad_length", "gpu_alloc_host: negative byte count");
  dawn_cu_deviceptr p = 0;
  dawn_cu_result r = dawn_gpu.mem_alloc(&p, (size_t)nbytes);
  if (r != 0) return dawn_gpu_cu_error("cuMemAlloc_v2", r);
  return dawn_ok(dawn_box_int((int64_t)p));
}

/* The packed-format seam: std/gpu has already laid the buffer out byte for
 * byte (every format, f64 and i64 included: std/gpu's `bytes.pack_ints`), so the
 * runtime copies and knows no format. */
dawn_adt *dawn_gpu_memcpy_htod_host(int64_t devptr, const dawn_bytes *data) {
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  dawn_cu_result r = dawn_gpu.memcpy_htod((dawn_cu_deviceptr)devptr, data->p, (size_t)data->len);
  if (r != 0) return dawn_gpu_cu_error("cuMemcpyHtoD_v2", r);
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

dawn_adt *dawn_gpu_memcpy_dtoh_host(int64_t devptr, int64_t nbytes) {
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  if (nbytes < 0) return dawn_gpu_refuse("gpu.bad_length", "gpu_memcpy_dtoh_host: negative byte count");
  unsigned char *buf = (unsigned char *)dawn_alloc((size_t)(nbytes > 0 ? nbytes : 1));
  dawn_cu_result r = dawn_gpu.memcpy_dtoh(buf, (dawn_cu_deviceptr)devptr, (size_t)nbytes);
  if (r != 0) {
    dawn_free(buf);
    return dawn_gpu_cu_error("cuMemcpyDtoH_v2", r);
  }
  return dawn_ok(dawn_bytes_of(buf, nbytes));
}

dawn_adt *dawn_gpu_launch_host(int64_t module, dawn_str *kernel, int64_t gx, int64_t gy,
                               int64_t gz, const dawn_array *args) {
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  /* each grid dimension is an unsigned int and the driver's own ceiling is
   * 2^31 - 1: a count that does not fit is refused, never truncated into a
   * smaller grid */
  if (gx < 0 || gx > 0x7fffffff || gy < 0 || gy > 0x7fffffff || gz < 0 || gz > 0x7fffffff) {
    return dawn_gpu_refuse("gpu.bad_grid", "gpu_launch_host: a grid dimension does not fit a launch dimension");
  }
  if (dawn_has_nul(kernel)) {
    return dawn_gpu_refuse("gpu.bad_kernel_name", "gpu_launch_host: kernel name contains NUL");
  }
  char stack_name[128];
  char *name = (kernel->len < (int64_t)sizeof stack_name)
    ? stack_name
    : (char *)dawn_alloc((size_t)kernel->len + 1);
  if (kernel->len > 0) memcpy(name, kernel->p, (size_t)kernel->len);
  name[kernel->len] = '\0';
  dawn_cu_function fn = NULL;
  dawn_cu_result r = dawn_gpu.module_get_function(&fn, (dawn_cu_module)(intptr_t)module, name);
  if (name != stack_name) dawn_free(name);
  if (r != 0) return dawn_gpu_cu_error("cuModuleGetFunction", r);
  int64_t n = dawn_array_len(args);
  dawn_cu_deviceptr stack_ptrs[16];
  void *stack_params[16];
  dawn_cu_deviceptr *ptrs = (n <= 16)
    ? stack_ptrs
    : (dawn_cu_deviceptr *)dawn_alloc((size_t)n * sizeof(dawn_cu_deviceptr));
  void **params = (n <= 16)
    ? stack_params
    : (void **)dawn_alloc((size_t)n * sizeof(void *));
  for (int64_t i = 0; i < n; i++) {
    ptrs[i] = (dawn_cu_deviceptr)dawn_peek_int(dawn_array_get(args, i)); /* borrowed */
    params[i] = &ptrs[i];
  }
  r = dawn_gpu.launch_kernel(fn, (unsigned int)gx, (unsigned int)gy, (unsigned int)gz, 1, 1, 1, 0,
                             dawn_gpu_cur()->active_stream, params, NULL);
  if (params != stack_params) dawn_free(params);
  if (ptrs != stack_ptrs) dawn_free(ptrs);
  if (r != 0) return dawn_gpu_cu_error("cuLaunchKernel", r);
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

/* One module-level symbol, as the driver sees it: cuModuleGetGlobal_v2
 * answers the device address and the byte size of a global the module
 * DECLARED PUBLIC, and CUDA_ERROR_NOT_FOUND for a name it does not export
 * (a `private` global is a local ELF binding and is not exported). The two
 * numbers cross back as an Array[Int] of exactly two elements, address
 * first: the array is the shape both backends can name, and a tuple across
 * this boundary is not. The size is a size_t out-parameter, which is why
 * the symbol is the _v2 one -- the unversioned cuModuleGetGlobal takes an
 * unsigned int there and libcuda maps the plain name to it. */
dawn_adt *dawn_gpu_module_global_host(int64_t module, dawn_str *name) {
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  if (dawn_has_nul(name)) {
    return dawn_gpu_refuse("gpu.bad_symbol_name", "gpu_module_global_host: symbol name contains NUL");
  }
  char *sym = (char *)dawn_alloc((size_t)name->len + 1);
  if (name->len > 0) memcpy(sym, name->p, (size_t)name->len);
  sym[name->len] = '\0';
  dawn_cu_deviceptr p = 0;
  size_t nbytes = 0;
  dawn_cu_result r = dawn_gpu.module_get_global(&p, &nbytes, (dawn_cu_module)(intptr_t)module, sym);
  dawn_free(sym);
  if (r != 0) return dawn_gpu_cu_error("cuModuleGetGlobal_v2", r);
  dawn_array *a = dawn_array_new();
  a = dawn_array_push_own(a, dawn_box_int((int64_t)p));
  a = dawn_array_push_own(a, dawn_box_int((int64_t)nbytes));
  return dawn_ok(a);
}

dawn_adt *dawn_gpu_free_host(int64_t devptr) {
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  dawn_cu_result r = dawn_gpu.mem_free((dawn_cu_deviceptr)devptr);
  if (r != 0) return dawn_gpu_cu_error("cuMemFree_v2", r);
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

dawn_adt *dawn_gpu_sync_host(void) {
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  if (dawn_gpu_cur()->capturing_stream_id != 0) {
    return dawn_gpu_refuse("gpu.capture_forbidden_op",
                           "gpu_sync_host: cannot synchronize context during active graph capture");
  }
  dawn_cu_result r = dawn_gpu.ctx_synchronize();
  if (r != 0) return dawn_gpu_cu_error("cuCtxSynchronize", r);
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

static void dawn_gpu_close_slot(int ord) {
  if (ord < 0 || ord >= DAWN_GPU_MAX_DEVS) return;
  dawn_gpu_dev_slot *slot = &dawn_gpu.devs[ord];
  if (slot->retained) {
    if (dawn_gpu.ctx_set_current != NULL && slot->ctx != NULL) {
      (void)dawn_gpu.ctx_set_current(slot->ctx);
    }
    if (slot->capturing_stream_id != 0 && slot->active_stream != NULL &&
        dawn_gpu.stream_end_capture != NULL) {
      dawn_cu_graph tmp = NULL;
      (void)dawn_gpu.stream_end_capture(slot->active_stream, &tmp);
      if (tmp != NULL && dawn_gpu.graph_destroy != NULL) (void)dawn_gpu.graph_destroy(tmp);
    }
    slot->active_stream = NULL;
    slot->active_stream_id = 0;
    slot->saved_stream = NULL;
    slot->saved_stream_id = 0;
    slot->capturing_stream_id = 0;
    if (dawn_gpu.graph_exec_destroy != NULL) {
      for (size_t i = 0; i < slot->graphs_len; i++) {
        (void)dawn_gpu.graph_exec_destroy(slot->graphs[i].exec);
      }
    }
    if (dawn_gpu.stream_destroy != NULL) {
      for (size_t i = 0; i < slot->streams_len; i++) {
        (void)dawn_gpu.stream_destroy(slot->streams[i].st);
      }
    }
    if (dawn_gpu.event_destroy != NULL) {
      for (size_t i = 0; i < slot->events_len; i++) {
        (void)dawn_gpu.event_destroy(slot->events[i].ev);
      }
    }
    if (dawn_gpu.ctx_set_current != NULL) (void)dawn_gpu.ctx_set_current(NULL);
    if (dawn_gpu.primary_ctx_release != NULL) (void)dawn_gpu.primary_ctx_release(slot->dev);
  }
  dawn_sys_free(slot->events);
  dawn_sys_free(slot->bufs);
  dawn_sys_free(slot->streams);
  dawn_sys_free(slot->graphs);
  memset(slot, 0, sizeof *slot);
}

dawn_unit dawn_gpu_close_host(void) {
  if (dawn_gpu.lib_loaded) {
    dawn_gpu_close_slot(dawn_gpu.active_dev);
    int next_retained = -1;
    for (int i = 0; i < DAWN_GPU_MAX_DEVS; i++) {
      if (dawn_gpu.devs[i].retained) {
        next_retained = i;
        break;
      }
    }
    if (next_retained >= 0) {
      dawn_gpu.active_dev = next_retained;
      if (dawn_gpu.ctx_set_current != NULL && dawn_gpu.devs[next_retained].ctx != NULL) {
        (void)dawn_gpu.ctx_set_current(dawn_gpu.devs[next_retained].ctx);
      }
      return DAWN_UNIT;
    }
  }
  dawn_gpu_reset();
  return DAWN_UNIT;
}

static dawn_adt *dawn_gpu_device_name_for_dev(dawn_cu_device dev) {
  char name[256];
  memset(name, 0, sizeof name);
  dawn_cu_result r = dawn_gpu.device_get_name(name, (int)(sizeof name - 1), dev);
  if (r != 0) return dawn_gpu_cu_error("cuDeviceGetName", r);
  name[sizeof name - 1] = '\0';
  return dawn_ok(dawn_str_copy(name, (int64_t)strlen(name)));
}

static dawn_adt *dawn_gpu_device_attrs_for_dev(dawn_cu_device dev) {
  int cc_major = 0;
  int cc_minor = 0;
  int sm_count = 0;
  int l2_bytes = 0;
  int max_smem = 0;
  size_t total_mem = 0;
  dawn_cu_result r = dawn_gpu.device_get_attribute(&cc_major, DAWN_CU_DEV_ATTR_COMPUTE_CAPABILITY_MAJOR, dev);
  if (r != 0) return dawn_gpu_cu_error("cuDeviceGetAttribute(COMPUTE_CAPABILITY_MAJOR)", r);
  r = dawn_gpu.device_get_attribute(&cc_minor, DAWN_CU_DEV_ATTR_COMPUTE_CAPABILITY_MINOR, dev);
  if (r != 0) return dawn_gpu_cu_error("cuDeviceGetAttribute(COMPUTE_CAPABILITY_MINOR)", r);
  r = dawn_gpu.device_get_attribute(&sm_count, DAWN_CU_DEV_ATTR_MULTIPROCESSOR_COUNT, dev);
  if (r != 0) return dawn_gpu_cu_error("cuDeviceGetAttribute(MULTIPROCESSOR_COUNT)", r);
  r = dawn_gpu.device_get_attribute(&l2_bytes, DAWN_CU_DEV_ATTR_L2_CACHE_SIZE, dev);
  if (r != 0) return dawn_gpu_cu_error("cuDeviceGetAttribute(L2_CACHE_SIZE)", r);
  r = dawn_gpu.device_total_mem(&total_mem, dev);
  if (r != 0) return dawn_gpu_cu_error("cuDeviceTotalMem_v2", r);
  r = dawn_gpu.device_get_attribute(&max_smem, DAWN_CU_DEV_ATTR_MAX_SHARED_MEMORY_PER_BLOCK_OPTIN, dev);
  if (r != 0 || max_smem <= 0) {
    r = dawn_gpu.device_get_attribute(&max_smem, DAWN_CU_DEV_ATTR_MAX_SHARED_MEMORY_PER_BLOCK, dev);
    if (r != 0) return dawn_gpu_cu_error("cuDeviceGetAttribute(MAX_SHARED_MEMORY_PER_BLOCK)", r);
  }
  dawn_array *a = dawn_array_new();
  a = dawn_array_push_own(a, dawn_box_int((int64_t)cc_major));
  a = dawn_array_push_own(a, dawn_box_int((int64_t)cc_minor));
  a = dawn_array_push_own(a, dawn_box_int((int64_t)sm_count));
  a = dawn_array_push_own(a, dawn_box_int((int64_t)l2_bytes));
  a = dawn_array_push_own(a, dawn_box_int((int64_t)total_mem));
  a = dawn_array_push_own(a, dawn_box_int((int64_t)max_smem));
  return dawn_ok(a);
}

dawn_adt *dawn_gpu_device_name_host(void) {
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  return dawn_gpu_device_name_for_dev(dawn_gpu_cur()->dev);
}

dawn_adt *dawn_gpu_device_attrs_host(void) {
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  return dawn_gpu_device_attrs_for_dev(dawn_gpu_cur()->dev);
}

dawn_adt *dawn_gpu_device_count_host(void) {
  dawn_adt *e = dawn_gpu_load_driver();
  if (e != NULL) return e;
  return dawn_ok(dawn_box_int((int64_t)dawn_gpu.device_count));
}

static dawn_adt *dawn_gpu_resolve_ordinal(int64_t ordinal, const char *who, dawn_cu_device *out_dev) {
  if (ordinal < 0 || ordinal >= DAWN_GPU_MAX_DEVS) {
    char message[160];
    snprintf(message, sizeof message, "%s: device ordinal %lld out of range [0, %d)",
             who, (long long)ordinal, DAWN_GPU_MAX_DEVS);
    return dawn_gpu_refuse("gpu.bad_device", message);
  }
  dawn_adt *e = dawn_gpu_load_driver();
  if (e != NULL) return e;
  if (ordinal >= (int64_t)dawn_gpu.device_count) {
    char message[160];
    snprintf(message, sizeof message, "%s: device ordinal %lld out of range (visible devices: %d)",
             who, (long long)ordinal, dawn_gpu.device_count);
    return dawn_gpu_refuse("gpu.bad_device", message);
  }
  dawn_cu_result r = dawn_gpu.device_get(out_dev, (int)ordinal);
  if (r != 0) return dawn_gpu_cu_error("cuDeviceGet", r);
  return NULL;
}

dawn_adt *dawn_gpu_device_name_at_host(int64_t ordinal) {
  dawn_cu_device dev = 0;
  dawn_adt *e = dawn_gpu_resolve_ordinal(ordinal, "gpu_device_name_at_host", &dev);
  if (e != NULL) return e;
  return dawn_gpu_device_name_for_dev(dev);
}

dawn_adt *dawn_gpu_device_attrs_at_host(int64_t ordinal) {
  dawn_cu_device dev = 0;
  dawn_adt *e = dawn_gpu_resolve_ordinal(ordinal, "gpu_device_attrs_at_host", &dev);
  if (e != NULL) return e;
  return dawn_gpu_device_attrs_for_dev(dev);
}

dawn_adt *dawn_gpu_set_device_host(int64_t ordinal) {
  if (ordinal < 0 || ordinal >= DAWN_GPU_MAX_DEVS) {
    char message[160];
    snprintf(message, sizeof message, "gpu_set_device_host: device ordinal %lld out of range [0, %d)",
             (long long)ordinal, DAWN_GPU_MAX_DEVS);
    return dawn_gpu_refuse("gpu.bad_device", message);
  }
  if (dawn_gpu.lib_loaded && dawn_gpu_cur()->capturing_stream_id != 0) {
    return dawn_gpu_refuse("gpu.capture_forbidden_op",
                           "gpu_set_device_host: cannot switch GPU device during active graph capture");
  }
  dawn_adt *e = dawn_gpu_ensure_device((int)ordinal);
  if (e != NULL) return e;
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

dawn_adt *dawn_gpu_kernel_attrs_host(const dawn_bytes *cubin, dawn_str *kernel) {
  if (dawn_has_nul(kernel)) {
    return dawn_gpu_refuse("gpu.bad_kernel_name", "gpu_kernel_attrs_host: kernel name contains NUL");
  }
  if (cubin->len <= 0) {
    return dawn_gpu_refuse("gpu.bad_image", "gpu_kernel_attrs_host: empty cubin");
  }
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  e = dawn_gpu_image_needs_newer_driver(cubin);
  if (e != NULL) return e;
  dawn_cu_module mod = NULL;
  dawn_cu_result r = dawn_gpu.module_load_data(&mod, cubin->p);
  if (r != 0) return dawn_gpu_cu_error("cuModuleLoadData", r);
  char *name = (char *)dawn_alloc((size_t)kernel->len + 1);
  if (kernel->len > 0) memcpy(name, kernel->p, (size_t)kernel->len);
  name[kernel->len] = '\0';
  dawn_cu_function fn = NULL;
  r = dawn_gpu.module_get_function(&fn, mod, name);
  dawn_free(name);
  if (r != 0) {
    dawn_gpu.module_unload(mod);
    return dawn_gpu_cu_error("cuModuleGetFunction", r);
  }
  int local_bytes = 0;
  int num_regs = 0;
  int shared_bytes = 0;
  int max_threads = 0;
  r = dawn_gpu.func_get_attribute(&local_bytes, DAWN_CU_FUNC_ATTR_LOCAL_SIZE_BYTES, fn);
  if (r == 0) r = dawn_gpu.func_get_attribute(&num_regs, DAWN_CU_FUNC_ATTR_NUM_REGS, fn);
  if (r == 0) r = dawn_gpu.func_get_attribute(&shared_bytes, DAWN_CU_FUNC_ATTR_SHARED_SIZE_BYTES, fn);
  if (r == 0) r = dawn_gpu.func_get_attribute(&max_threads, DAWN_CU_FUNC_ATTR_MAX_THREADS_PER_BLOCK, fn);
  dawn_gpu.module_unload(mod);
  if (r != 0) return dawn_gpu_cu_error("cuFuncGetAttribute", r);
  dawn_array *a = dawn_array_new();
  a = dawn_array_push_own(a, dawn_box_int((int64_t)local_bytes));
  a = dawn_array_push_own(a, dawn_box_int((int64_t)num_regs));
  a = dawn_array_push_own(a, dawn_box_int((int64_t)shared_bytes));
  a = dawn_array_push_own(a, dawn_box_int((int64_t)max_threads));
  return dawn_ok(a);
}

static size_t dawn_gpu_find_event_idx(const dawn_gpu_dev_slot *slot, int64_t id) {
  for (size_t i = 0; i < slot->events_len; i++) {
    if (slot->events[i].id == id) return i;
  }
  return slot->events_len;
}

dawn_adt *dawn_gpu_event_create_host(void) {
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  dawn_gpu_dev_slot *slot = dawn_gpu_cur();
  dawn_cu_event ev = NULL;
  dawn_cu_result r = dawn_gpu.event_create(&ev, 0);
  if (r != 0) return dawn_gpu_cu_error("cuEventCreate", r);
  if (slot->events_len == slot->events_cap) {
    size_t ncap = slot->events_cap == 0 ? 16 : slot->events_cap * 2;
    dawn_gpu_event_slot *grown =
      (dawn_gpu_event_slot *)dawn_sys_realloc(slot->events, ncap * sizeof(dawn_gpu_event_slot));
    if (grown == NULL) {
      dawn_gpu.event_destroy(ev);
      return dawn_gpu_refuse("gpu.out_of_memory", "gpu_event_create_host: host allocation failed");
    }
    slot->events = grown;
    slot->events_cap = ncap;
  }
  int64_t id = dawn_gpu.next_event_id++;
  slot->events[slot->events_len].id = id;
  slot->events[slot->events_len].ev = ev;
  slot->events_len++;
  return dawn_ok(dawn_box_int(id));
}

dawn_adt *dawn_gpu_event_record_host(int64_t ev_id) {
  if (!dawn_gpu.lib_loaded) {
    return dawn_gpu_refuse("gpu.no_such_event", "gpu_event_record_host: unknown or destroyed event handle");
  }
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  dawn_gpu_dev_slot *slot = dawn_gpu_cur();
  size_t idx = dawn_gpu_find_event_idx(slot, ev_id);
  if (idx == slot->events_len) {
    return dawn_gpu_refuse("gpu.no_such_event", "gpu_event_record_host: unknown or destroyed event handle");
  }
  dawn_cu_result r = dawn_gpu.event_record(slot->events[idx].ev, NULL);
  if (r != 0) return dawn_gpu_cu_error("cuEventRecord", r);
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

dawn_adt *dawn_gpu_event_sync_host(int64_t ev_id) {
  if (!dawn_gpu.lib_loaded) {
    return dawn_gpu_refuse("gpu.no_such_event", "gpu_event_sync_host: unknown or destroyed event handle");
  }
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  dawn_gpu_dev_slot *slot = dawn_gpu_cur();
  size_t idx = dawn_gpu_find_event_idx(slot, ev_id);
  if (idx == slot->events_len) {
    return dawn_gpu_refuse("gpu.no_such_event", "gpu_event_sync_host: unknown or destroyed event handle");
  }
  dawn_cu_result r = dawn_gpu.event_synchronize(slot->events[idx].ev);
  if (r != 0) return dawn_gpu_cu_error("cuEventSynchronize", r);
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

dawn_adt *dawn_gpu_event_elapsed_ms_host(int64_t start_id, int64_t stop_id) {
  if (!dawn_gpu.lib_loaded) {
    return dawn_gpu_refuse("gpu.no_such_event", "gpu_event_elapsed_ms_host: unknown or destroyed event handle");
  }
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  dawn_gpu_dev_slot *slot = dawn_gpu_cur();
  size_t si = dawn_gpu_find_event_idx(slot, start_id);
  size_t ei = dawn_gpu_find_event_idx(slot, stop_id);
  if (si == slot->events_len || ei == slot->events_len) {
    return dawn_gpu_refuse("gpu.no_such_event", "gpu_event_elapsed_ms_host: unknown or destroyed event handle");
  }
  float ms = 0.0f;
  dawn_cu_result r = dawn_gpu.event_elapsed_time(&ms, slot->events[si].ev, slot->events[ei].ev);
  if (r != 0) return dawn_gpu_cu_error("cuEventElapsedTime", r);
  return dawn_ok(dawn_box_float((double)ms));
}

dawn_adt *dawn_gpu_event_destroy_host(int64_t ev_id) {
  if (!dawn_gpu.lib_loaded) {
    return dawn_gpu_refuse("gpu.no_such_event", "gpu_event_destroy_host: unknown or destroyed event handle");
  }
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  dawn_gpu_dev_slot *slot = dawn_gpu_cur();
  size_t idx = dawn_gpu_find_event_idx(slot, ev_id);
  if (idx == slot->events_len) {
    return dawn_gpu_refuse("gpu.no_such_event", "gpu_event_destroy_host: unknown or destroyed event handle");
  }
  dawn_cu_event ev = slot->events[idx].ev;
  slot->events[idx] = slot->events[slot->events_len - 1];
  slot->events_len--;
  dawn_cu_result r = dawn_gpu.event_destroy(ev);
  if (r != 0) return dawn_gpu_cu_error("cuEventDestroy_v2", r);
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

static size_t dawn_gpu_find_buf_idx(const dawn_gpu_dev_slot *slot, int64_t handle) {
  for (size_t i = 0; i < slot->bufs_len; i++) {
    if (slot->bufs[i].handle == handle) return i;
  }
  return slot->bufs_len;
}

dawn_unit dawn_gpu_track_buf_host(int64_t handle, int64_t devptr, int64_t nbytes) {
  if (handle <= 0 || nbytes < 0) return DAWN_UNIT;
  dawn_gpu_dev_slot *slot = dawn_gpu_cur();
  size_t idx = dawn_gpu_find_buf_idx(slot, handle);
  if (idx < slot->bufs_len) {
    slot->bufs[idx].devptr = (dawn_cu_deviceptr)devptr;
    slot->bufs[idx].nbytes = nbytes;
    return DAWN_UNIT;
  }
  if (slot->bufs_len == slot->bufs_cap) {
    size_t ncap = slot->bufs_cap == 0 ? 32 : slot->bufs_cap * 2;
    dawn_gpu_buf_slot *grown =
      (dawn_gpu_buf_slot *)dawn_sys_realloc(slot->bufs, ncap * sizeof(dawn_gpu_buf_slot));
    if (grown == NULL) return DAWN_UNIT;
    slot->bufs = grown;
    slot->bufs_cap = ncap;
  }
  slot->bufs[slot->bufs_len].handle = handle;
  slot->bufs[slot->bufs_len].devptr = (dawn_cu_deviceptr)devptr;
  slot->bufs[slot->bufs_len].nbytes = nbytes;
  slot->bufs_len++;
  return DAWN_UNIT;
}

dawn_unit dawn_gpu_untrack_buf_host(int64_t handle) {
  dawn_gpu_dev_slot *slot = dawn_gpu_cur();
  size_t idx = dawn_gpu_find_buf_idx(slot, handle);
  if (idx < slot->bufs_len) {
    slot->bufs[idx] = slot->bufs[slot->bufs_len - 1];
    slot->bufs_len--;
  }
  return DAWN_UNIT;
}

dawn_adt *dawn_gpu_device_ptr_raw_host(int64_t handle) {
  if (!dawn_gpu.lib_loaded) {
    return dawn_gpu_refuse("gpu.no_such_buffer",
                           "gpu_device_ptr_raw_host: unknown, freed, or cross-device buffer handle");
  }
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  dawn_gpu_dev_slot *slot = dawn_gpu_cur();
  size_t idx = dawn_gpu_find_buf_idx(slot, handle);
  if (idx == slot->bufs_len) {
    return dawn_gpu_refuse("gpu.no_such_buffer",
                           "gpu_device_ptr_raw_host: unknown, freed, or cross-device buffer handle");
  }
  dawn_array *a = dawn_array_new();
  a = dawn_array_push_own(a, dawn_box_int((int64_t)slot->bufs[idx].devptr));
  a = dawn_array_push_own(a, dawn_box_int(slot->bufs[idx].nbytes));
  return dawn_ok(a);
}

dawn_adt *dawn_gpu_memcpy_htod_offset_host(int64_t handle, int64_t dst_byte_offset,
                                           const dawn_bytes *data) {
  if (dst_byte_offset < 0 || data->len < 0) {
    return dawn_gpu_refuse("gpu.bad_range", "gpu_memcpy_htod_offset_host: negative offset or length");
  }
  if (!dawn_gpu.lib_loaded) {
    return dawn_gpu_refuse("gpu.no_such_buffer", "gpu_memcpy_htod_offset_host: unknown or freed buffer handle");
  }
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  dawn_gpu_dev_slot *slot = dawn_gpu_cur();
  if (slot->capturing_stream_id != 0) {
    return dawn_gpu_refuse("gpu.capture_forbidden_op",
                           "gpu_memcpy_htod_offset_host: synchronous HtoD copy forbidden during graph capture");
  }
  size_t idx = dawn_gpu_find_buf_idx(slot, handle);
  if (idx == slot->bufs_len) {
    return dawn_gpu_refuse("gpu.no_such_buffer", "gpu_memcpy_htod_offset_host: unknown or freed buffer handle");
  }
  int64_t total = slot->bufs[idx].nbytes;
  if (dst_byte_offset > total || data->len > total - dst_byte_offset) {
    return dawn_gpu_refuse("gpu.bad_range", "gpu_memcpy_htod_offset_host: byte range exceeds buffer size");
  }
  if (data->len == 0) return dawn_ok(dawn_box_unit(DAWN_UNIT));
  dawn_cu_deviceptr dst = slot->bufs[idx].devptr + (dawn_cu_deviceptr)(size_t)dst_byte_offset;
  dawn_cu_result r = dawn_gpu.memcpy_htod(dst, data->p, (size_t)data->len);
  if (r != 0) return dawn_gpu_cu_error("cuMemcpyHtoD_v2", r);
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

dawn_adt *dawn_gpu_memcpy_dtoh_offset_host(int64_t handle, int64_t src_byte_offset,
                                           int64_t nbytes) {
  if (src_byte_offset < 0 || nbytes < 0) {
    return dawn_gpu_refuse("gpu.bad_range", "gpu_memcpy_dtoh_offset_host: negative offset or length");
  }
  if (!dawn_gpu.lib_loaded) {
    return dawn_gpu_refuse("gpu.no_such_buffer", "gpu_memcpy_dtoh_offset_host: unknown or freed buffer handle");
  }
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  dawn_gpu_dev_slot *slot = dawn_gpu_cur();
  if (slot->capturing_stream_id != 0) {
    return dawn_gpu_refuse("gpu.capture_forbidden_op",
                           "gpu_memcpy_dtoh_offset_host: synchronous DtoH copy forbidden during graph capture");
  }
  size_t idx = dawn_gpu_find_buf_idx(slot, handle);
  if (idx == slot->bufs_len) {
    return dawn_gpu_refuse("gpu.no_such_buffer", "gpu_memcpy_dtoh_offset_host: unknown or freed buffer handle");
  }
  int64_t total = slot->bufs[idx].nbytes;
  if (src_byte_offset > total || nbytes > total - src_byte_offset) {
    return dawn_gpu_refuse("gpu.bad_range", "gpu_memcpy_dtoh_offset_host: byte range exceeds buffer size");
  }
  unsigned char *buf = (unsigned char *)dawn_alloc((size_t)(nbytes > 0 ? nbytes : 1));
  if (nbytes == 0) return dawn_ok(dawn_bytes_of(buf, 0));
  dawn_cu_deviceptr src = slot->bufs[idx].devptr + (dawn_cu_deviceptr)(size_t)src_byte_offset;
  dawn_cu_result r = dawn_gpu.memcpy_dtoh(buf, src, (size_t)nbytes);
  if (r != 0) {
    dawn_free(buf);
    return dawn_gpu_cu_error("cuMemcpyDtoH_v2", r);
  }
  return dawn_ok(dawn_bytes_of(buf, nbytes));
}

static size_t dawn_gpu_find_stream_idx(const dawn_gpu_dev_slot *slot, int64_t id) {
  for (size_t i = 0; i < slot->streams_len; i++) {
    if (slot->streams[i].id == id) return i;
  }
  return slot->streams_len;
}

static size_t dawn_gpu_find_graph_idx(const dawn_gpu_dev_slot *slot, int64_t id) {
  for (size_t i = 0; i < slot->graphs_len; i++) {
    if (slot->graphs[i].id == id) return i;
  }
  return slot->graphs_len;
}

static dawn_adt *dawn_gpu_check_graph_syms(const char *who) {
  if (dawn_gpu.stream_begin_capture == NULL || dawn_gpu.stream_end_capture == NULL ||
      dawn_gpu.graph_instantiate_with_flags == NULL || dawn_gpu.graph_destroy == NULL ||
      dawn_gpu.graph_launch == NULL || dawn_gpu.graph_exec_destroy == NULL) {
    char msg[256];
    snprintf(msg, sizeof msg, "%s: CUDA driver lacks CUDA Graph capture/instantiate APIs", who);
    return dawn_gpu_refuse("gpu.driver_too_old", msg);
  }
  return NULL;
}

dawn_adt *dawn_gpu_stream_create_host(void) {
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  dawn_gpu_dev_slot *slot = dawn_gpu_cur();
  if (slot->capturing_stream_id != 0) {
    return dawn_gpu_refuse("gpu.capture_forbidden_op",
                           "gpu_stream_create_host: cannot create stream during active graph capture");
  }
  dawn_cu_stream st = NULL;
  dawn_cu_result r = dawn_gpu.stream_create(&st, DAWN_CU_STREAM_NON_BLOCKING);
  if (r != 0) return dawn_gpu_cu_error("cuStreamCreate", r);
  if (slot->streams_len == slot->streams_cap) {
    size_t ncap = slot->streams_cap == 0 ? 16 : slot->streams_cap * 2;
    dawn_gpu_stream_slot *grown =
      (dawn_gpu_stream_slot *)dawn_sys_realloc(slot->streams, ncap * sizeof(dawn_gpu_stream_slot));
    if (grown == NULL) {
      (void)dawn_gpu.stream_destroy(st);
      return dawn_gpu_refuse("gpu.out_of_memory", "gpu_stream_create_host: host allocation failed");
    }
    slot->streams = grown;
    slot->streams_cap = ncap;
  }
  int64_t id = dawn_gpu.next_stream_id++;
  slot->streams[slot->streams_len].id = id;
  slot->streams[slot->streams_len].st = st;
  slot->streams_len++;
  return dawn_ok(dawn_box_int(id));
}

dawn_adt *dawn_gpu_stream_ptr_raw_host(int64_t stream_id) {
  if (stream_id == 0) return dawn_ok(dawn_box_int(0));
  if (!dawn_gpu.lib_loaded) {
    return dawn_gpu_refuse("gpu.no_such_stream",
                           "gpu_stream_ptr_raw_host: unknown, destroyed, or cross-device stream handle");
  }
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  dawn_gpu_dev_slot *slot = dawn_gpu_cur();
  size_t idx = dawn_gpu_find_stream_idx(slot, stream_id);
  if (idx == slot->streams_len) {
    return dawn_gpu_refuse("gpu.no_such_stream",
                           "gpu_stream_ptr_raw_host: unknown, destroyed, or cross-device stream handle");
  }
  return dawn_ok(dawn_box_int((int64_t)(intptr_t)slot->streams[idx].st));
}

dawn_adt *dawn_gpu_set_stream_host(int64_t stream_id) {
  if (!dawn_gpu.lib_loaded) {
    if (stream_id == 0) return dawn_ok(dawn_box_int(0));
    return dawn_gpu_refuse("gpu.no_such_stream",
                           "gpu_set_stream_host: unknown, destroyed, or cross-device stream handle");
  }
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  dawn_gpu_dev_slot *slot = dawn_gpu_cur();
  if (slot->capturing_stream_id != 0) {
    return dawn_gpu_refuse("gpu.capture_forbidden_op",
                           "gpu_set_stream_host: cannot switch active stream during active graph capture");
  }
  int64_t prev = slot->active_stream_id;
  if (stream_id == 0) {
    slot->active_stream = NULL;
    slot->active_stream_id = 0;
    return dawn_ok(dawn_box_int(prev));
  }
  size_t idx = dawn_gpu_find_stream_idx(slot, stream_id);
  if (idx == slot->streams_len) {
    return dawn_gpu_refuse("gpu.no_such_stream",
                           "gpu_set_stream_host: unknown, destroyed, or cross-device stream handle");
  }
  slot->active_stream = slot->streams[idx].st;
  slot->active_stream_id = stream_id;
  return dawn_ok(dawn_box_int(prev));
}

dawn_adt *dawn_gpu_stream_sync_host(int64_t stream_id) {
  if (!dawn_gpu.lib_loaded) {
    return dawn_gpu_refuse("gpu.no_such_stream",
                           "gpu_stream_sync_host: unknown or destroyed stream handle");
  }
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  dawn_gpu_dev_slot *slot = dawn_gpu_cur();
  if (slot->capturing_stream_id != 0) {
    return dawn_gpu_refuse("gpu.capture_forbidden_op",
                           "gpu_stream_sync_host: cannot synchronize stream during active graph capture");
  }
  size_t idx = dawn_gpu_find_stream_idx(slot, stream_id);
  if (idx == slot->streams_len) {
    return dawn_gpu_refuse("gpu.no_such_stream",
                           "gpu_stream_sync_host: unknown or destroyed stream handle");
  }
  dawn_cu_result r = dawn_gpu.stream_synchronize(slot->streams[idx].st);
  if (r != 0) return dawn_gpu_cu_error("cuStreamSynchronize", r);
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

dawn_adt *dawn_gpu_stream_destroy_host(int64_t stream_id) {
  if (!dawn_gpu.lib_loaded) {
    return dawn_gpu_refuse("gpu.no_such_stream",
                           "gpu_stream_destroy_host: unknown or destroyed stream handle");
  }
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  dawn_gpu_dev_slot *slot = dawn_gpu_cur();
  if (slot->capturing_stream_id == stream_id && stream_id != 0) {
    return dawn_gpu_refuse("gpu.capture_in_progress",
                           "gpu_stream_destroy_host: cannot destroy stream while capture is active");
  }
  if (slot->active_stream_id == stream_id && stream_id != 0) {
    return dawn_gpu_refuse("gpu.stream_in_use",
                           "gpu_stream_destroy_host: cannot destroy stream while it is the active launch stream");
  }
  size_t idx = dawn_gpu_find_stream_idx(slot, stream_id);
  if (idx == slot->streams_len) {
    return dawn_gpu_refuse("gpu.no_such_stream",
                           "gpu_stream_destroy_host: unknown or destroyed stream handle");
  }
  dawn_cu_stream st = slot->streams[idx].st;
  slot->streams[idx] = slot->streams[slot->streams_len - 1];
  slot->streams_len--;
  dawn_cu_result r = dawn_gpu.stream_destroy(st);
  if (r != 0) return dawn_gpu_cu_error("cuStreamDestroy_v2", r);
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

dawn_adt *dawn_gpu_graph_capture_begin_host(int64_t stream_id) {
  if (!dawn_gpu.lib_loaded) {
    return dawn_gpu_refuse("gpu.no_such_stream",
                           "gpu_graph_capture_begin_host: unknown or destroyed stream handle");
  }
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  e = dawn_gpu_check_graph_syms("gpu_graph_capture_begin_host");
  if (e != NULL) return e;
  dawn_gpu_dev_slot *slot = dawn_gpu_cur();
  if (slot->capturing_stream_id != 0) {
    return dawn_gpu_refuse("gpu.nested_capture",
                           "gpu_graph_capture_begin_host: nested CUDA graph capture is forbidden");
  }
  size_t idx = dawn_gpu_find_stream_idx(slot, stream_id);
  if (idx == slot->streams_len) {
    return dawn_gpu_refuse("gpu.no_such_stream",
                           "gpu_graph_capture_begin_host: unknown or destroyed stream handle");
  }
  dawn_cu_stream st = slot->streams[idx].st;
  dawn_cu_result r = dawn_gpu.stream_begin_capture(st, DAWN_CU_STREAM_CAPTURE_MODE_THREAD_LOCAL);
  if (r != 0) return dawn_gpu_cu_error("cuStreamBeginCapture_v2", r);
  slot->saved_stream = slot->active_stream;
  slot->saved_stream_id = slot->active_stream_id;
  slot->active_stream = st;
  slot->active_stream_id = stream_id;
  slot->capturing_stream_id = stream_id;
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

dawn_adt *dawn_gpu_graph_capture_end_host(int64_t stream_id) {
  if (!dawn_gpu.lib_loaded) {
    return dawn_gpu_refuse("gpu.not_capturing",
                           "gpu_graph_capture_end_host: stream is not actively capturing a graph");
  }
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  e = dawn_gpu_check_graph_syms("gpu_graph_capture_end_host");
  if (e != NULL) return e;
  dawn_gpu_dev_slot *slot = dawn_gpu_cur();
  if (slot->capturing_stream_id == 0 || slot->capturing_stream_id != stream_id) {
    return dawn_gpu_refuse("gpu.not_capturing",
                           "gpu_graph_capture_end_host: stream is not actively capturing a graph");
  }
  dawn_cu_stream st = slot->active_stream;
  slot->active_stream = slot->saved_stream;
  slot->active_stream_id = slot->saved_stream_id;
  slot->saved_stream = NULL;
  slot->saved_stream_id = 0;
  slot->capturing_stream_id = 0;
  dawn_cu_graph graph = NULL;
  dawn_cu_result r = dawn_gpu.stream_end_capture(st, &graph);
  if (r != 0) {
    if (graph != NULL) (void)dawn_gpu.graph_destroy(graph);
    return dawn_gpu_cu_error("cuStreamEndCapture", r);
  }
  if (graph == NULL) {
    return dawn_gpu_refuse("gpu.empty_graph", "gpu_graph_capture_end_host: capture yielded null graph");
  }
  size_t num_nodes = 0;
  if (dawn_gpu.graph_get_nodes != NULL) {
    if (dawn_gpu.graph_get_nodes(graph, NULL, &num_nodes) == 0 && num_nodes == 0) {
      (void)dawn_gpu.graph_destroy(graph);
      return dawn_gpu_refuse("gpu.empty_graph", "gpu_graph_capture_end_host: captured graph has 0 nodes");
    }
  }
  dawn_cu_graph_exec exec = NULL;
  r = dawn_gpu.graph_instantiate_with_flags(&exec, graph, 0ULL);
  (void)dawn_gpu.graph_destroy(graph);
  if (r != 0) return dawn_gpu_cu_error("cuGraphInstantiateWithFlags", r);
  if (slot->graphs_len == slot->graphs_cap) {
    size_t ncap = slot->graphs_cap == 0 ? 16 : slot->graphs_cap * 2;
    dawn_gpu_graph_slot *grown =
      (dawn_gpu_graph_slot *)dawn_sys_realloc(slot->graphs, ncap * sizeof(dawn_gpu_graph_slot));
    if (grown == NULL) {
      (void)dawn_gpu.graph_exec_destroy(exec);
      return dawn_gpu_refuse("gpu.out_of_memory", "gpu_graph_capture_end_host: host allocation failed");
    }
    slot->graphs = grown;
    slot->graphs_cap = ncap;
  }
  int64_t id = dawn_gpu.next_graph_id++;
  slot->graphs[slot->graphs_len].id = id;
  slot->graphs[slot->graphs_len].exec = exec;
  slot->graphs[slot->graphs_len].num_nodes = (int64_t)num_nodes;
  slot->graphs_len++;
  return dawn_ok(dawn_box_int(id));
}

dawn_unit dawn_gpu_graph_capture_abort_host(int64_t stream_id) {
  if (dawn_gpu.lib_loaded) {
    dawn_gpu_dev_slot *slot = dawn_gpu_cur();
    if (slot->retained && slot->capturing_stream_id != 0 &&
        slot->capturing_stream_id == stream_id && slot->active_stream != NULL) {
      dawn_cu_stream st = slot->active_stream;
      slot->active_stream = slot->saved_stream;
      slot->active_stream_id = slot->saved_stream_id;
      slot->saved_stream = NULL;
      slot->saved_stream_id = 0;
      slot->capturing_stream_id = 0;
      if (dawn_gpu.stream_end_capture != NULL) {
        dawn_cu_graph tmp = NULL;
        (void)dawn_gpu.stream_end_capture(st, &tmp);
        if (tmp != NULL && dawn_gpu.graph_destroy != NULL) (void)dawn_gpu.graph_destroy(tmp);
      }
    }
  }
  return DAWN_UNIT;
}

dawn_adt *dawn_gpu_graph_launch_host(int64_t graph_id, int64_t stream_id) {
  if (!dawn_gpu.lib_loaded) {
    return dawn_gpu_refuse("gpu.no_such_graph",
                           "gpu_graph_launch_host: unknown or destroyed graph handle");
  }
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  e = dawn_gpu_check_graph_syms("gpu_graph_launch_host");
  if (e != NULL) return e;
  dawn_gpu_dev_slot *slot = dawn_gpu_cur();
  if (slot->capturing_stream_id != 0) {
    return dawn_gpu_refuse("gpu.capture_forbidden_op",
                           "gpu_graph_launch_host: cannot launch graph during active capture");
  }
  size_t gidx = dawn_gpu_find_graph_idx(slot, graph_id);
  if (gidx == slot->graphs_len) {
    return dawn_gpu_refuse("gpu.no_such_graph",
                           "gpu_graph_launch_host: unknown or destroyed graph handle");
  }
  size_t sidx = dawn_gpu_find_stream_idx(slot, stream_id);
  if (sidx == slot->streams_len) {
    return dawn_gpu_refuse("gpu.no_such_stream",
                           "gpu_graph_launch_host: unknown or destroyed stream handle");
  }
  dawn_cu_result r = dawn_gpu.graph_launch(slot->graphs[gidx].exec, slot->streams[sidx].st);
  if (r != 0) return dawn_gpu_cu_error("cuGraphLaunch", r);
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

dawn_adt *dawn_gpu_graph_destroy_host(int64_t graph_id) {
  if (!dawn_gpu.lib_loaded) {
    return dawn_gpu_refuse("gpu.no_such_graph",
                           "gpu_graph_destroy_host: unknown or destroyed graph handle");
  }
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  e = dawn_gpu_check_graph_syms("gpu_graph_destroy_host");
  if (e != NULL) return e;
  dawn_gpu_dev_slot *slot = dawn_gpu_cur();
  if (slot->capturing_stream_id != 0) {
    return dawn_gpu_refuse("gpu.capture_forbidden_op",
                           "gpu_graph_destroy_host: cannot destroy graph during active capture");
  }
  size_t gidx = dawn_gpu_find_graph_idx(slot, graph_id);
  if (gidx == slot->graphs_len) {
    return dawn_gpu_refuse("gpu.no_such_graph",
                           "gpu_graph_destroy_host: unknown or destroyed graph handle");
  }
  dawn_cu_graph_exec exec = slot->graphs[gidx].exec;
  slot->graphs[gidx] = slot->graphs[slot->graphs_len - 1];
  slot->graphs_len--;
  dawn_cu_result r = dawn_gpu.graph_exec_destroy(exec);
  if (r != 0) return dawn_gpu_cu_error("cuGraphExecDestroy", r);
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

dawn_adt *dawn_gpu_graph_nodes_host(int64_t graph_id) {
  if (!dawn_gpu.lib_loaded) {
    return dawn_gpu_refuse("gpu.no_such_graph",
                           "gpu_graph_nodes_host: unknown or destroyed graph handle");
  }
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  dawn_gpu_dev_slot *slot = dawn_gpu_cur();
  size_t gidx = dawn_gpu_find_graph_idx(slot, graph_id);
  if (gidx == slot->graphs_len) {
    return dawn_gpu_refuse("gpu.no_such_graph",
                           "gpu_graph_nodes_host: unknown or destroyed graph handle");
  }
  return dawn_ok(dawn_box_int(slot->graphs[gidx].num_nodes));
}

dawn_adt *dawn_gpu_event_record_on_host(int64_t ev_id, int64_t stream_id) {
  if (!dawn_gpu.lib_loaded) {
    return dawn_gpu_refuse("gpu.no_such_event",
                           "gpu_event_record_on_host: unknown or destroyed event handle");
  }
  dawn_adt *e = dawn_gpu_open();
  if (e != NULL) return e;
  dawn_gpu_dev_slot *slot = dawn_gpu_cur();
  size_t eidx = dawn_gpu_find_event_idx(slot, ev_id);
  if (eidx == slot->events_len) {
    return dawn_gpu_refuse("gpu.no_such_event",
                           "gpu_event_record_on_host: unknown or destroyed event handle");
  }
  dawn_cu_stream st = NULL;
  if (stream_id != 0) {
    size_t sidx = dawn_gpu_find_stream_idx(slot, stream_id);
    if (sidx == slot->streams_len) {
      return dawn_gpu_refuse("gpu.no_such_stream",
                             "gpu_event_record_on_host: unknown or destroyed stream handle");
    }
    st = slot->streams[sidx].st;
  }
  dawn_cu_result r = dawn_gpu.event_record(slot->events[eidx].ev, st);
  if (r != 0) return dawn_gpu_cu_error("cuEventRecord", r);
  return dawn_ok(dawn_box_unit(DAWN_UNIT));
}

#else /* __wasi__: no dlopen, no driver, no device */

static dawn_adt *dawn_gpu_refuse_wasi(const char *call) {
  dawn_adt *a = dawn_adt_new(DAWN_TAG_FOREIGN_ERROR, 3, DAWN_MASK_THREE_BOXED);
  a->fields[0].p = DAWN_LIT("gpu.unsupported_backend");
  char message[128];
  snprintf(message, sizeof message, "%s: the GPU runtime is not available on wasm", call);
  a->fields[1].p = dawn_str_copy(message, (int64_t)strlen(message));
  a->fields[2].p = dawn_none();
  return dawn_err(a);
}

dawn_adt *dawn_gpu_load_module_host(const dawn_bytes *cubin) {
  (void)cubin;
  return dawn_gpu_refuse_wasi("gpu_load_module_host");
}
dawn_adt *dawn_gpu_alloc_host(int64_t nbytes) {
  (void)nbytes;
  return dawn_gpu_refuse_wasi("gpu_alloc_host");
}
dawn_adt *dawn_gpu_memcpy_htod_host(int64_t devptr, const dawn_bytes *data) {
  (void)devptr;
  (void)data;
  return dawn_gpu_refuse_wasi("gpu_memcpy_htod_host");
}
dawn_adt *dawn_gpu_memcpy_dtoh_host(int64_t devptr, int64_t nbytes) {
  (void)devptr;
  (void)nbytes;
  return dawn_gpu_refuse_wasi("gpu_memcpy_dtoh_host");
}
dawn_adt *dawn_gpu_launch_host(int64_t module, dawn_str *kernel, int64_t gx, int64_t gy,
                               int64_t gz, const dawn_array *args) {
  (void)module;
  (void)kernel;
  (void)gx;
  (void)gy;
  (void)gz;
  (void)args;
  return dawn_gpu_refuse_wasi("gpu_launch_host");
}
dawn_adt *dawn_gpu_module_global_host(int64_t module, dawn_str *name) {
  (void)module;
  (void)name;
  return dawn_gpu_refuse_wasi("gpu_module_global_host");
}
dawn_adt *dawn_gpu_free_host(int64_t devptr) {
  (void)devptr;
  return dawn_gpu_refuse_wasi("gpu_free_host");
}
dawn_adt *dawn_gpu_sync_host(void) { return dawn_gpu_refuse_wasi("gpu_sync_host"); }
dawn_unit dawn_gpu_close_host(void) { return DAWN_UNIT; }
dawn_adt *dawn_gpu_device_name_host(void) { return dawn_gpu_refuse_wasi("gpu_device_name_host"); }
dawn_adt *dawn_gpu_device_attrs_host(void) { return dawn_gpu_refuse_wasi("gpu_device_attrs_host"); }
dawn_adt *dawn_gpu_kernel_attrs_host(const dawn_bytes *cubin, dawn_str *kernel) {
  (void)cubin;
  (void)kernel;
  return dawn_gpu_refuse_wasi("gpu_kernel_attrs_host");
}
dawn_adt *dawn_gpu_event_create_host(void) { return dawn_gpu_refuse_wasi("gpu_event_create_host"); }
dawn_adt *dawn_gpu_event_record_host(int64_t ev) {
  (void)ev;
  return dawn_gpu_refuse_wasi("gpu_event_record_host");
}
dawn_adt *dawn_gpu_event_sync_host(int64_t ev) {
  (void)ev;
  return dawn_gpu_refuse_wasi("gpu_event_sync_host");
}
dawn_adt *dawn_gpu_event_elapsed_ms_host(int64_t start, int64_t stop) {
  (void)start;
  (void)stop;
  return dawn_gpu_refuse_wasi("gpu_event_elapsed_ms_host");
}
dawn_adt *dawn_gpu_event_destroy_host(int64_t ev) {
  (void)ev;
  return dawn_gpu_refuse_wasi("gpu_event_destroy_host");
}
dawn_unit dawn_gpu_track_buf_host(int64_t handle, int64_t devptr, int64_t nbytes) {
  (void)handle;
  (void)devptr;
  (void)nbytes;
  return DAWN_UNIT;
}
dawn_unit dawn_gpu_untrack_buf_host(int64_t handle) {
  (void)handle;
  return DAWN_UNIT;
}
dawn_adt *dawn_gpu_memcpy_htod_offset_host(int64_t handle, int64_t dst_byte_offset,
                                           const dawn_bytes *data) {
  (void)handle;
  (void)dst_byte_offset;
  (void)data;
  return dawn_gpu_refuse_wasi("gpu_memcpy_htod_offset_host");
}
dawn_adt *dawn_gpu_memcpy_dtoh_offset_host(int64_t handle, int64_t src_byte_offset,
                                           int64_t nbytes) {
  (void)handle;
  (void)src_byte_offset;
  (void)nbytes;
  return dawn_gpu_refuse_wasi("gpu_memcpy_dtoh_offset_host");
}
dawn_adt *dawn_gpu_stream_create_host(void) { return dawn_gpu_refuse_wasi("gpu_stream_create_host"); }
dawn_adt *dawn_gpu_stream_sync_host(int64_t stream) {
  (void)stream;
  return dawn_gpu_refuse_wasi("gpu_stream_sync_host");
}
dawn_adt *dawn_gpu_stream_destroy_host(int64_t stream) {
  (void)stream;
  return dawn_gpu_refuse_wasi("gpu_stream_destroy_host");
}
dawn_adt *dawn_gpu_graph_capture_begin_host(int64_t stream) {
  (void)stream;
  return dawn_gpu_refuse_wasi("gpu_graph_capture_begin_host");
}
dawn_adt *dawn_gpu_graph_capture_end_host(int64_t stream) {
  (void)stream;
  return dawn_gpu_refuse_wasi("gpu_graph_capture_end_host");
}
dawn_unit dawn_gpu_graph_capture_abort_host(int64_t stream) {
  (void)stream;
  return DAWN_UNIT;
}
dawn_adt *dawn_gpu_graph_launch_host(int64_t graph, int64_t stream) {
  (void)graph;
  (void)stream;
  return dawn_gpu_refuse_wasi("gpu_graph_launch_host");
}
dawn_adt *dawn_gpu_graph_destroy_host(int64_t graph) {
  (void)graph;
  return dawn_gpu_refuse_wasi("gpu_graph_destroy_host");
}
dawn_adt *dawn_gpu_graph_nodes_host(int64_t graph) {
  (void)graph;
  return dawn_gpu_refuse_wasi("gpu_graph_nodes_host");
}
dawn_adt *dawn_gpu_event_record_on_host(int64_t ev, int64_t stream) {
  (void)ev;
  (void)stream;
  return dawn_gpu_refuse_wasi("gpu_event_record_on_host");
}
dawn_adt *dawn_gpu_device_count_host(void) {
  return dawn_gpu_refuse_wasi("gpu_device_count_host");
}
dawn_adt *dawn_gpu_device_name_at_host(int64_t ordinal) {
  (void)ordinal;
  return dawn_gpu_refuse_wasi("gpu_device_name_at_host");
}
dawn_adt *dawn_gpu_device_attrs_at_host(int64_t ordinal) {
  (void)ordinal;
  return dawn_gpu_refuse_wasi("gpu_device_attrs_at_host");
}
dawn_adt *dawn_gpu_set_device_host(int64_t ordinal) {
  (void)ordinal;
  return dawn_gpu_refuse_wasi("gpu_set_device_host");
}
dawn_adt *dawn_gpu_device_ptr_raw_host(int64_t handle) {
  (void)handle;
  return dawn_gpu_refuse_wasi("gpu_device_ptr_raw_host");
}
dawn_adt *dawn_gpu_stream_ptr_raw_host(int64_t stream) {
  (void)stream;
  return dawn_gpu_refuse_wasi("gpu_stream_ptr_raw_host");
}
dawn_adt *dawn_gpu_set_stream_host(int64_t stream) {
  (void)stream;
  return dawn_gpu_refuse_wasi("gpu_set_stream_host");
}
#endif
/* === DAWN_RT_GPU_END === */
