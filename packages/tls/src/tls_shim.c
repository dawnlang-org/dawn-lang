/* Non-blocking OpenSSL 3 Memory-BIO shim for packages/tls.
 *
 * Why this file exists: keep OpenSSL outside runtime/c/dawn_rt.c and outside
 * the compiler link line. No OpenSSL headers and no -lssl/-lcrypto
 * flags are used; libcrypto.so.3 and libssl.so.3 are opened lazily via
 * dlopen(..., RTLD_NOW | RTLD_LOCAL), matching packages/sqlite's pattern.
 *
 * OpenSSL operates strictly on in-memory BIO pairs (BIO_s_mem), never touching
 * OS sockets or blocking syscalls. Dawn's std/net fibers own all socket reads,
 * writes, timeouts, and cancellation. Each session handle holds an owned
 * SSL_CTX and SSL behind a monotonic positive token protected by a mutex so
 * multiple std/domain threads stay isolated and LeakSanitizer sees zero roots
 * once handles close. */
#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif

#include "dawn_ffi.h"
DAWN_FFI_REQUIRE(1);

#ifdef __wasi__
static dawn_adt *tls_unsupported(void) {
  return dawn_ffi_err("tls.unsupported_backend", "TLS requires Linux native");
}
#else
#include <dlfcn.h>
#include <limits.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Opaque OpenSSL 3 types and stable ABI constants. */
typedef struct ssl_ctx_st SSL_CTX;
typedef struct ssl_st SSL;
typedef struct ssl_method_st SSL_METHOD;
typedef struct bio_st BIO;
typedef struct bio_method_st BIO_METHOD;
typedef struct x509_verify_param_st X509_VERIFY_PARAM;
typedef struct x509_store_st X509_STORE;
typedef struct x509_st X509;
typedef struct x509_name_st X509_NAME;
typedef struct x509_extension_st X509_EXTENSION;
typedef struct evp_pkey_st EVP_PKEY;
typedef struct evp_md_st EVP_MD;
typedef struct asn1_integer_st ASN1_INTEGER;
typedef struct asn1_time_st ASN1_TIME;

#define TLS_SSL_VERIFY_NONE 0x00
#define TLS_SSL_VERIFY_PEER 0x01
#define TLS_SSL_ERROR_NONE 0
#define TLS_SSL_ERROR_SSL 1
#define TLS_SSL_ERROR_WANT_READ 2
#define TLS_SSL_ERROR_WANT_WRITE 3
#define TLS_SSL_ERROR_SYSCALL 5
#define TLS_SSL_ERROR_ZERO_RETURN 6
#define TLS_SSL_FILETYPE_PEM 1
#define TLS_PROTO_1_2 0x0303
#define TLS_PROTO_1_3 0x0304
#define TLS_SSL_CTRL_SET_TLSEXT_HOSTNAME 55
#define TLS_SSL_CTRL_SET_MIN_PROTO_VERSION 123
#define TLS_TLSEXT_NAMETYPE_HOST_NAME 0
#define TLS_BIO_CTRL_PENDING 10
#define TLS_BIO_C_SET_BUF_MEM_EOF_RETURN 130
#define TLS_SSL_TLSEXT_ERR_OK 0
#define TLS_SSL_TLSEXT_ERR_NOACK 3
#define TLS_X509_V_OK 0
#define TLS_X509_V_ERR_HOSTNAME_MISMATCH 62
#define TLS_MBSTRING_ASC 0x1001
#define TLS_NID_SUBJECT_ALT_NAME 85

struct tls_api {
  const SSL_METHOD *(*TLS_client_method)(void);
  const SSL_METHOD *(*TLS_server_method)(void);
  SSL_CTX *(*SSL_CTX_new)(const SSL_METHOD *);
  void (*SSL_CTX_free)(SSL_CTX *);
  long (*SSL_CTX_ctrl)(SSL_CTX *, int, long, void *);
  int (*SSL_CTX_set_default_verify_paths)(SSL_CTX *);
  int (*SSL_CTX_load_verify_locations)(SSL_CTX *, const char *, const char *);
  int (*SSL_CTX_use_certificate_chain_file)(SSL_CTX *, const char *);
  int (*SSL_CTX_use_PrivateKey_file)(SSL_CTX *, const char *, int);
  int (*SSL_CTX_use_certificate)(SSL_CTX *, X509 *);
  int (*SSL_CTX_use_PrivateKey)(SSL_CTX *, EVP_PKEY *);
  int (*SSL_CTX_check_private_key)(const SSL_CTX *);
  void (*SSL_CTX_set_verify)(SSL_CTX *, int, void *);
  int (*SSL_CTX_set_alpn_protos)(SSL_CTX *, const unsigned char *, unsigned int);
  void (*SSL_CTX_set_alpn_select_cb)(
      SSL_CTX *,
      int (*cb)(SSL *, const unsigned char **, unsigned char *,
                const unsigned char *, unsigned int, void *),
      void *);
  X509_STORE *(*SSL_CTX_get_cert_store)(const SSL_CTX *);
  SSL *(*SSL_new)(SSL_CTX *);
  void (*SSL_free)(SSL *);
  void (*SSL_set_bio)(SSL *, BIO *, BIO *);
  void (*SSL_set_connect_state)(SSL *);
  void (*SSL_set_accept_state)(SSL *);
  long (*SSL_ctrl)(SSL *, int, long, void *);
  X509_VERIFY_PARAM *(*SSL_get0_param)(SSL *);
  void (*SSL_set_verify)(SSL *, int, void *);
  int (*SSL_do_handshake)(SSL *);
  int (*SSL_read)(SSL *, void *, int);
  int (*SSL_write)(SSL *, const void *, int);
  int (*SSL_shutdown)(SSL *);
  int (*SSL_get_error)(const SSL *, int);
  long (*SSL_get_verify_result)(const SSL *);
  const char *(*SSL_get_version)(const SSL *);
  const char *(*SSL_get_servername)(const SSL *, int);
  void (*SSL_get0_alpn_selected)(const SSL *, const unsigned char **, unsigned int *);

  int (*X509_VERIFY_PARAM_set1_host)(X509_VERIFY_PARAM *, const char *, size_t);
  int (*X509_STORE_add_cert)(X509_STORE *, X509 *);
  X509 *(*X509_new)(void);
  void (*X509_free)(X509 *);
  int (*X509_set_version)(X509 *, long);
  ASN1_INTEGER *(*X509_get_serialNumber)(X509 *);
  int (*ASN1_INTEGER_set)(ASN1_INTEGER *, long);
  ASN1_TIME *(*X509_getm_notBefore)(const X509 *);
  ASN1_TIME *(*X509_getm_notAfter)(const X509 *);
  ASN1_TIME *(*X509_gmtime_adj)(ASN1_TIME *, long);
  int (*X509_set_pubkey)(X509 *, EVP_PKEY *);
  X509_NAME *(*X509_get_subject_name)(const X509 *);
  int (*X509_NAME_add_entry_by_txt)(X509_NAME *, const char *, int,
                                    const unsigned char *, int, int, int);
  int (*X509_set_issuer_name)(X509 *, const X509_NAME *);
  X509_EXTENSION *(*X509V3_EXT_conf_nid)(void *, void *, int, const char *);
  int (*X509_add_ext)(X509 *, X509_EXTENSION *, int);
  void (*X509_EXTENSION_free)(X509_EXTENSION *);
  int (*X509_sign)(X509 *, EVP_PKEY *, const EVP_MD *);
  const EVP_MD *(*EVP_sha256)(void);
  EVP_PKEY *(*EVP_PKEY_Q_keygen)(void *, const char *, const char *, ...);
  void (*EVP_PKEY_free)(EVP_PKEY *);
  X509 *(*PEM_read_bio_X509)(BIO *, X509 **, void *, void *);
  EVP_PKEY *(*PEM_read_bio_PrivateKey)(BIO *, EVP_PKEY **, void *, void *);
  int (*PEM_write_bio_X509)(BIO *, X509 *);
  int (*PEM_write_bio_PrivateKey)(BIO *, const EVP_PKEY *, const void *,
                                  const unsigned char *, int, void *, void *);

  const BIO_METHOD *(*BIO_s_mem)(void);
  BIO *(*BIO_new)(const BIO_METHOD *);
  BIO *(*BIO_new_mem_buf)(const void *, int);
  int (*BIO_free)(BIO *);
  long (*BIO_ctrl)(BIO *, int, long, void *);
  int (*BIO_read)(BIO *, void *, int);
  int (*BIO_write)(BIO *, const void *, int);
  unsigned long (*ERR_get_error)(void);
  void (*ERR_error_string_n)(unsigned long, char *, size_t);
  void (*ERR_clear_error)(void);
  const char *(*OpenSSL_version)(int);
};

static pthread_mutex_t g_mu = PTHREAD_MUTEX_INITIALIZER;
static struct tls_api g_api;
static void *g_libcrypto;
static void *g_libssl;
static const char *g_loader_kind;
static char g_loader_msg[256];

static dawn_adt *tls_open_shared(const char *soname, void **out_handle) {
  void *h = dlopen(soname, RTLD_NOW | RTLD_LOCAL);
  if (!h) {
    char msg[256];
    snprintf(msg, sizeof(msg), "cannot load %s", soname);
    return dawn_ffi_err("tls.no_library", msg);
  }
  *out_handle = h;
  return NULL;
}

static dawn_adt *load_api(void) {
  pthread_mutex_lock(&g_mu);
  if (g_libssl && g_libcrypto) {
    pthread_mutex_unlock(&g_mu);
    return NULL;
  }
  if (g_loader_kind) {
    dawn_adt *err = dawn_ffi_err(g_loader_kind, g_loader_msg);
    pthread_mutex_unlock(&g_mu);
    return err;
  }

  void *cry = NULL;
  void *ssl = NULL;
#ifdef __APPLE__
  const char *cry_soname = "libcrypto.3.dylib";
  const char *ssl_soname = "libssl.3.dylib";
  const char *env_dir = getenv("DAWN_OPENSSL_DIR");
  const char *search_dirs[4];
  int ndirs = 0;
  char env_lib[512];
  if (env_dir && env_dir[0] != '\0') {
    snprintf(env_lib, sizeof(env_lib), "%s/lib", env_dir);
    search_dirs[ndirs++] = env_lib;
    search_dirs[ndirs++] = env_dir;
  }
  search_dirs[ndirs++] = "/opt/homebrew/opt/openssl@3/lib";
  search_dirs[ndirs++] = "/usr/local/opt/openssl@3/lib";
  char path_buf[640];
  for (int i = 0; i < ndirs && !cry; i++) {
    snprintf(path_buf, sizeof(path_buf), "%s/%s", search_dirs[i], cry_soname);
    cry = dlopen(path_buf, RTLD_NOW | RTLD_LOCAL);
  }
  dawn_adt *err = cry ? NULL : tls_open_shared(cry_soname, &cry);
  if (err) {
    g_loader_kind = "tls.no_library";
    snprintf(g_loader_msg, sizeof(g_loader_msg), "cannot load %s", cry_soname);
    pthread_mutex_unlock(&g_mu);
    return err;
  }
  for (int i = 0; i < ndirs && !ssl; i++) {
    snprintf(path_buf, sizeof(path_buf), "%s/%s", search_dirs[i], ssl_soname);
    ssl = dlopen(path_buf, RTLD_NOW | RTLD_LOCAL);
  }
  err = ssl ? NULL : tls_open_shared(ssl_soname, &ssl);
  if (err) {
    dlclose(cry);
    g_loader_kind = "tls.no_library";
    snprintf(g_loader_msg, sizeof(g_loader_msg), "cannot load %s", ssl_soname);
    pthread_mutex_unlock(&g_mu);
    return err;
  }
#else
  dawn_adt *err = tls_open_shared("libcrypto.so.3", &cry);
  if (err) {
    g_loader_kind = "tls.no_library";
    snprintf(g_loader_msg, sizeof(g_loader_msg), "cannot load libcrypto.so.3");
    pthread_mutex_unlock(&g_mu);
    return err;
  }
  err = tls_open_shared("libssl.so.3", &ssl);
  if (err) {
    dlclose(cry);
    g_loader_kind = "tls.no_library";
    snprintf(g_loader_msg, sizeof(g_loader_msg), "cannot load libssl.so.3");
    pthread_mutex_unlock(&g_mu);
    return err;
  }
#endif

#define RESOLVE_FROM(lib, sym)                                                 \
  do {                                                                         \
    *(void **)(&g_api.sym) = dlsym((lib), #sym);                               \
    if (!g_api.sym) {                                                          \
      g_loader_kind = "tls.no_symbol";                                         \
      snprintf(g_loader_msg, sizeof(g_loader_msg), "missing symbol %s", #sym); \
      memset(&g_api, 0, sizeof(g_api));                                        \
      dlclose(ssl);                                                            \
      dlclose(cry);                                                            \
      pthread_mutex_unlock(&g_mu);                                             \
      return dawn_ffi_err(g_loader_kind, g_loader_msg);                        \
    }                                                                          \
  } while (0)

  RESOLVE_FROM(ssl, TLS_client_method);
  RESOLVE_FROM(ssl, TLS_server_method);
  RESOLVE_FROM(ssl, SSL_CTX_new);
  RESOLVE_FROM(ssl, SSL_CTX_free);
  RESOLVE_FROM(ssl, SSL_CTX_ctrl);
  RESOLVE_FROM(ssl, SSL_CTX_set_default_verify_paths);
  RESOLVE_FROM(ssl, SSL_CTX_load_verify_locations);
  RESOLVE_FROM(ssl, SSL_CTX_use_certificate_chain_file);
  RESOLVE_FROM(ssl, SSL_CTX_use_PrivateKey_file);
  RESOLVE_FROM(ssl, SSL_CTX_use_certificate);
  RESOLVE_FROM(ssl, SSL_CTX_use_PrivateKey);
  RESOLVE_FROM(ssl, SSL_CTX_check_private_key);
  RESOLVE_FROM(ssl, SSL_CTX_set_verify);
  RESOLVE_FROM(ssl, SSL_CTX_set_alpn_protos);
  RESOLVE_FROM(ssl, SSL_CTX_set_alpn_select_cb);
  RESOLVE_FROM(ssl, SSL_CTX_get_cert_store);
  RESOLVE_FROM(ssl, SSL_new);
  RESOLVE_FROM(ssl, SSL_free);
  RESOLVE_FROM(ssl, SSL_set_bio);
  RESOLVE_FROM(ssl, SSL_set_connect_state);
  RESOLVE_FROM(ssl, SSL_set_accept_state);
  RESOLVE_FROM(ssl, SSL_ctrl);
  RESOLVE_FROM(ssl, SSL_get0_param);
  RESOLVE_FROM(ssl, SSL_set_verify);
  RESOLVE_FROM(ssl, SSL_do_handshake);
  RESOLVE_FROM(ssl, SSL_read);
  RESOLVE_FROM(ssl, SSL_write);
  RESOLVE_FROM(ssl, SSL_shutdown);
  RESOLVE_FROM(ssl, SSL_get_error);
  RESOLVE_FROM(ssl, SSL_get_verify_result);
  RESOLVE_FROM(ssl, SSL_get_version);
  RESOLVE_FROM(ssl, SSL_get_servername);
  RESOLVE_FROM(ssl, SSL_get0_alpn_selected);

  RESOLVE_FROM(cry, X509_VERIFY_PARAM_set1_host);
  RESOLVE_FROM(cry, X509_STORE_add_cert);
  RESOLVE_FROM(cry, X509_new);
  RESOLVE_FROM(cry, X509_free);
  RESOLVE_FROM(cry, X509_set_version);
  RESOLVE_FROM(cry, X509_get_serialNumber);
  RESOLVE_FROM(cry, ASN1_INTEGER_set);
  RESOLVE_FROM(cry, X509_getm_notBefore);
  RESOLVE_FROM(cry, X509_getm_notAfter);
  RESOLVE_FROM(cry, X509_gmtime_adj);
  RESOLVE_FROM(cry, X509_set_pubkey);
  RESOLVE_FROM(cry, X509_get_subject_name);
  RESOLVE_FROM(cry, X509_NAME_add_entry_by_txt);
  RESOLVE_FROM(cry, X509_set_issuer_name);
  RESOLVE_FROM(cry, X509V3_EXT_conf_nid);
  RESOLVE_FROM(cry, X509_add_ext);
  RESOLVE_FROM(cry, X509_EXTENSION_free);
  RESOLVE_FROM(cry, X509_sign);
  RESOLVE_FROM(cry, EVP_sha256);
  RESOLVE_FROM(cry, EVP_PKEY_Q_keygen);
  RESOLVE_FROM(cry, EVP_PKEY_free);
  RESOLVE_FROM(cry, PEM_read_bio_X509);
  RESOLVE_FROM(cry, PEM_read_bio_PrivateKey);
  RESOLVE_FROM(cry, PEM_write_bio_X509);
  RESOLVE_FROM(cry, PEM_write_bio_PrivateKey);

  RESOLVE_FROM(cry, BIO_s_mem);
  RESOLVE_FROM(cry, BIO_new);
  RESOLVE_FROM(cry, BIO_new_mem_buf);
  RESOLVE_FROM(cry, BIO_free);
  RESOLVE_FROM(cry, BIO_ctrl);
  RESOLVE_FROM(cry, BIO_read);
  RESOLVE_FROM(cry, BIO_write);
  RESOLVE_FROM(cry, ERR_get_error);
  RESOLVE_FROM(cry, ERR_error_string_n);
  RESOLVE_FROM(cry, ERR_clear_error);
  RESOLVE_FROM(cry, OpenSSL_version);
#undef RESOLVE_FROM

  g_libcrypto = cry;
  g_libssl = ssl;
  pthread_mutex_unlock(&g_mu);
  return NULL;
}

struct tls_handle {
  int64_t token;
  SSL_CTX *ctx;
  SSL *ssl;
  BIO *rbio;
  BIO *wbio;
  unsigned char *alpn_wire;
  size_t alpn_wire_len;
  int last_read_status; /* 0=data, 1=want_read, 2=want_write, 3=eof */
  struct tls_handle *next;
};

static struct tls_handle *g_handles;
static int64_t g_next_token = 1;

static struct tls_handle *find_handle_locked(int64_t token) {
  for (struct tls_handle *h = g_handles; h; h = h->next) {
    if (h->token == token) return h;
  }
  return NULL;
}

static struct tls_handle *get_handle(int64_t token) {
  pthread_mutex_lock(&g_mu);
  struct tls_handle *h = find_handle_locked(token);
  pthread_mutex_unlock(&g_mu);
  return h;
}

static dawn_adt *invalid_handle(void) {
  return dawn_ffi_err("tls.invalid_handle", "expired or unknown TLS handle");
}

static dawn_adt *openssl_error(const char *fallback_kind, SSL *ssl) {
  if (ssl) {
    long vr = g_api.SSL_get_verify_result(ssl);
    if (vr != TLS_X509_V_OK) {
      char msg[160];
      if (vr == TLS_X509_V_ERR_HOSTNAME_MISMATCH) {
        snprintf(msg, sizeof(msg),
                 "certificate hostname mismatch (X509_V_ERR_HOSTNAME_MISMATCH=%ld)", vr);
        return dawn_ffi_err("tls.hostname_mismatch", msg);
      }
      snprintf(msg, sizeof(msg), "certificate verification failed (verify_result=%ld)", vr);
      return dawn_ffi_err("tls.cert_verify_failed", msg);
    }
  }
  unsigned long code = g_api.ERR_get_error();
  char buf[256];
  if (code != 0) {
    g_api.ERR_error_string_n(code, buf, sizeof(buf));
  } else {
    snprintf(buf, sizeof(buf), "TLS operation failed");
  }
  return dawn_ffi_err(fallback_kind, buf);
}

static int alpn_select_cb(SSL *ssl, const unsigned char **out, unsigned char *outlen,
                          const unsigned char *in, unsigned int inlen, void *arg) {
  (void)ssl;
  struct tls_handle *h = (struct tls_handle *)arg;
  if (!h || !h->alpn_wire || h->alpn_wire_len == 0) return TLS_SSL_TLSEXT_ERR_NOACK;
  size_t spos = 0;
  while (spos < h->alpn_wire_len) {
    unsigned char slen = h->alpn_wire[spos++];
    if (spos + slen > h->alpn_wire_len) break;
    unsigned int cpos = 0;
    while (cpos < inlen) {
      unsigned char clen = in[cpos++];
      if (cpos + clen > inlen) break;
      if (clen == slen && memcmp(in + cpos, h->alpn_wire + spos, slen) == 0) {
        *out = in + cpos;
        *outlen = clen;
        return TLS_SSL_TLSEXT_ERR_OK;
      }
      cpos += clen;
    }
    spos += slen;
  }
  return TLS_SSL_TLSEXT_ERR_NOACK;
}

static int load_ca_pem_into_ctx(SSL_CTX *ctx, const char *pem, int64_t pem_len) {
  if (pem_len <= 0 || pem_len > INT_MAX) return 0;
  BIO *bio = g_api.BIO_new_mem_buf(pem, (int)pem_len);
  if (!bio) return 0;
  X509_STORE *store = g_api.SSL_CTX_get_cert_store(ctx);
  int count = 0;
  for (;;) {
    X509 *cert = g_api.PEM_read_bio_X509(bio, NULL, NULL, NULL);
    if (!cert) break;
    int added = g_api.X509_STORE_add_cert(store, cert);
    g_api.X509_free(cert);
    if (!added) {
      g_api.BIO_free(bio);
      return 0;
    }
    count++;
  }
  g_api.ERR_clear_error();
  g_api.BIO_free(bio);
  return count > 0;
}

static int load_server_pem_into_ctx(SSL_CTX *ctx, const char *cert_pem, int64_t cert_len,
                                    const char *key_pem, int64_t key_len) {
  if (cert_len <= 0 || cert_len > INT_MAX || key_len <= 0 || key_len > INT_MAX) return 0;
  BIO *cbio = g_api.BIO_new_mem_buf(cert_pem, (int)cert_len);
  if (!cbio) return 0;
  X509 *cert = g_api.PEM_read_bio_X509(cbio, NULL, NULL, NULL);
  g_api.BIO_free(cbio);
  if (!cert) return 0;
  int ok = g_api.SSL_CTX_use_certificate(ctx, cert);
  g_api.X509_free(cert);
  if (!ok) return 0;

  BIO *kbio = g_api.BIO_new_mem_buf(key_pem, (int)key_len);
  if (!kbio) return 0;
  EVP_PKEY *pkey = g_api.PEM_read_bio_PrivateKey(kbio, NULL, NULL, NULL);
  g_api.BIO_free(kbio);
  if (!pkey) return 0;
  ok = g_api.SSL_CTX_use_PrivateKey(ctx, pkey);
  g_api.EVP_PKEY_free(pkey);
  if (!ok) return 0;
  return g_api.SSL_CTX_check_private_key(ctx) == 1;
}

static dawn_adt *register_session(SSL_CTX *ctx, SSL *ssl, BIO *rbio, BIO *wbio,
                                  unsigned char *alpn_wire, size_t alpn_wire_len,
                                  struct tls_handle **out_h) {
  pthread_mutex_lock(&g_mu);
  if (g_next_token == INT64_MAX) {
    pthread_mutex_unlock(&g_mu);
    return dawn_ffi_err("tls.no_memory", "TLS handle token space exhausted");
  }
  struct tls_handle *h = calloc(1, sizeof(*h));
  if (!h) {
    pthread_mutex_unlock(&g_mu);
    return dawn_ffi_err("tls.no_memory", "TLS handle allocation failed");
  }
  h->token = g_next_token++;
  h->ctx = ctx;
  h->ssl = ssl;
  h->rbio = rbio;
  h->wbio = wbio;
  h->alpn_wire = alpn_wire;
  h->alpn_wire_len = alpn_wire_len;
  h->next = g_handles;
  g_handles = h;
  pthread_mutex_unlock(&g_mu);
  if (out_h) *out_h = h;
  return dawn_ffi_ok(dawn_ffi_box_int(h->token));
}

static void destroy_handle_struct(struct tls_handle *h) {
  if (!h) return;
  if (h->ssl) g_api.SSL_free(h->ssl); /* owns rbio and wbio */
  if (h->ctx) g_api.SSL_CTX_free(h->ctx);
  free(h->alpn_wire);
  free(h);
}
#endif

dawn_adt *DAWN_EXTERN(tls_openssl_version)(void) {
#ifdef __wasi__
  return tls_unsupported();
#else
  dawn_adt *err = load_api();
  if (err) return err;
  const char *v = g_api.OpenSSL_version(0);
  return dawn_ffi_ok(dawn_ffi_str_from_cstr(v ? v : "OpenSSL 3"));
#endif
}

dawn_adt *DAWN_EXTERN(tls_probe_missing_lib)(dawn_str *soname) {
#ifdef __wasi__
  return tls_unsupported();
#else
  const char *name = dawn_ffi_cstr(soname);
  if (!name) return dawn_ffi_err("tls.embedded_nul", "NUL in shared library name");
  void *h = NULL;
  dawn_adt *err = tls_open_shared(name, &h);
  if (err) return err;
  dlclose(h);
  return dawn_ffi_ok(dawn_ffi_box_unit());
#endif
}

dawn_adt *DAWN_EXTERN(tls_client_new)(dawn_str *server_name, bool verify_peer,
                                      bool min_tls_1_3, dawn_bytes *alpn_wire,
                                      dawn_str *ca_file, dawn_str *ca_pem) {
#ifdef __wasi__
  (void)server_name; (void)verify_peer; (void)min_tls_1_3;
  (void)alpn_wire; (void)ca_file; (void)ca_pem;
  return tls_unsupported();
#else
  const char *sni = dawn_ffi_cstr(server_name);
  const char *caf = dawn_ffi_cstr(ca_file);
  const char *cap = dawn_ffi_cstr(ca_pem);
  if (!sni || !caf || !cap) {
    return dawn_ffi_err("tls.embedded_nul", "NUL byte in TLS client configuration");
  }
  if (verify_peer && dawn_ffi_str_len(server_name) == 0) {
    return dawn_ffi_err("tls.invalid_config",
                        "server_name is required when verify_peer is true");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  g_api.ERR_clear_error();

  SSL_CTX *ctx = g_api.SSL_CTX_new(g_api.TLS_client_method());
  if (!ctx) return openssl_error("tls.invalid_config", NULL);

  long min_ver = min_tls_1_3 ? TLS_PROTO_1_3 : TLS_PROTO_1_2;
  if (g_api.SSL_CTX_ctrl(ctx, TLS_SSL_CTRL_SET_MIN_PROTO_VERSION, min_ver, NULL) != 1) {
    dawn_adt *e = openssl_error("tls.invalid_config", NULL);
    g_api.SSL_CTX_free(ctx);
    return e;
  }

  int64_t caf_len = dawn_ffi_str_len(ca_file);
  int64_t cap_len = dawn_ffi_str_len(ca_pem);
  if (cap_len > 0) {
    if (!load_ca_pem_into_ctx(ctx, cap, cap_len)) {
      g_api.SSL_CTX_free(ctx);
      return dawn_ffi_err("tls.invalid_config", "failed to parse CA PEM certificates");
    }
  } else if (caf_len > 0) {
    if (g_api.SSL_CTX_load_verify_locations(ctx, caf, NULL) != 1) {
      dawn_adt *e = openssl_error("tls.invalid_config", NULL);
      g_api.SSL_CTX_free(ctx);
      return e;
    }
  } else {
    if (g_api.SSL_CTX_set_default_verify_paths(ctx) != 1) {
      dawn_adt *e = openssl_error("tls.invalid_config", NULL);
      g_api.SSL_CTX_free(ctx);
      return e;
    }
  }

  int64_t alen = dawn_ffi_bytes_len(alpn_wire);
  if (alen > 0) {
    if (alen > UINT_MAX) {
      g_api.SSL_CTX_free(ctx);
      return dawn_ffi_err("tls.range", "ALPN wire list exceeds limit");
    }
    if (g_api.SSL_CTX_set_alpn_protos(ctx, dawn_ffi_bytes_data(alpn_wire),
                                      (unsigned int)alen) != 0) {
      g_api.SSL_CTX_free(ctx);
      return dawn_ffi_err("tls.invalid_config", "invalid ALPN protocol wire encoding");
    }
  }

  SSL *ssl = g_api.SSL_new(ctx);
  if (!ssl) {
    dawn_adt *e = openssl_error("tls.no_memory", NULL);
    g_api.SSL_CTX_free(ctx);
    return e;
  }

  BIO *rbio = g_api.BIO_new(g_api.BIO_s_mem());
  BIO *wbio = g_api.BIO_new(g_api.BIO_s_mem());
  if (!rbio || !wbio) {
    if (rbio) g_api.BIO_free(rbio);
    if (wbio) g_api.BIO_free(wbio);
    g_api.SSL_free(ssl);
    g_api.SSL_CTX_free(ctx);
    return dawn_ffi_err("tls.no_memory", "BIO_s_mem allocation failed");
  }
  g_api.BIO_ctrl(rbio, TLS_BIO_C_SET_BUF_MEM_EOF_RETURN, -1, NULL);
  g_api.BIO_ctrl(wbio, TLS_BIO_C_SET_BUF_MEM_EOF_RETURN, -1, NULL);
  g_api.SSL_set_bio(ssl, rbio, wbio);
  g_api.SSL_set_connect_state(ssl);

  if (dawn_ffi_str_len(server_name) > 0) {
    if (g_api.SSL_ctrl(ssl, TLS_SSL_CTRL_SET_TLSEXT_HOSTNAME,
                       TLS_TLSEXT_NAMETYPE_HOST_NAME, (void *)sni) != 1) {
      dawn_adt *e = openssl_error("tls.invalid_config", NULL);
      g_api.SSL_free(ssl);
      g_api.SSL_CTX_free(ctx);
      return e;
    }
    X509_VERIFY_PARAM *vp = g_api.SSL_get0_param(ssl);
    if (!vp || g_api.X509_VERIFY_PARAM_set1_host(
                   vp, sni, (size_t)dawn_ffi_str_len(server_name)) != 1) {
      g_api.SSL_free(ssl);
      g_api.SSL_CTX_free(ctx);
      return dawn_ffi_err("tls.invalid_config", "invalid hostname for verification");
    }
  }
  g_api.SSL_set_verify(ssl, verify_peer ? TLS_SSL_VERIFY_PEER : TLS_SSL_VERIFY_NONE, NULL);

  dawn_adt *res = register_session(ctx, ssl, rbio, wbio, NULL, 0, NULL);
  if (!dawn_ffi_is_ok(res)) {
    g_api.SSL_free(ssl);
    g_api.SSL_CTX_free(ctx);
  }
  return res;
#endif
}

dawn_adt *DAWN_EXTERN(tls_server_new)(dawn_str *cert_file, dawn_str *key_file,
                                      dawn_str *cert_pem, dawn_str *key_pem,
                                      bool min_tls_1_3, dawn_bytes *alpn_wire) {
#ifdef __wasi__
  (void)cert_file; (void)key_file; (void)cert_pem;
  (void)key_pem; (void)min_tls_1_3; (void)alpn_wire;
  return tls_unsupported();
#else
  const char *cf = dawn_ffi_cstr(cert_file);
  const char *kf = dawn_ffi_cstr(key_file);
  const char *cp = dawn_ffi_cstr(cert_pem);
  const char *kp = dawn_ffi_cstr(key_pem);
  if (!cf || !kf || !cp || !kp) {
    return dawn_ffi_err("tls.embedded_nul", "NUL byte in TLS server configuration");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  g_api.ERR_clear_error();

  SSL_CTX *ctx = g_api.SSL_CTX_new(g_api.TLS_server_method());
  if (!ctx) return openssl_error("tls.invalid_config", NULL);

  long min_ver = min_tls_1_3 ? TLS_PROTO_1_3 : TLS_PROTO_1_2;
  if (g_api.SSL_CTX_ctrl(ctx, TLS_SSL_CTRL_SET_MIN_PROTO_VERSION, min_ver, NULL) != 1) {
    dawn_adt *e = openssl_error("tls.invalid_config", NULL);
    g_api.SSL_CTX_free(ctx);
    return e;
  }

  if (dawn_ffi_str_len(cert_pem) > 0 && dawn_ffi_str_len(key_pem) > 0) {
    if (!load_server_pem_into_ctx(ctx, cp, dawn_ffi_str_len(cert_pem),
                                  kp, dawn_ffi_str_len(key_pem))) {
      dawn_adt *e = openssl_error("tls.invalid_config", NULL);
      g_api.SSL_CTX_free(ctx);
      return e;
    }
  } else if (dawn_ffi_str_len(cert_file) > 0 && dawn_ffi_str_len(key_file) > 0) {
    if (g_api.SSL_CTX_use_certificate_chain_file(ctx, cf) != 1 ||
        g_api.SSL_CTX_use_PrivateKey_file(ctx, kf, TLS_SSL_FILETYPE_PEM) != 1 ||
        g_api.SSL_CTX_check_private_key(ctx) != 1) {
      dawn_adt *e = openssl_error("tls.invalid_config", NULL);
      g_api.SSL_CTX_free(ctx);
      return e;
    }
  } else {
    g_api.SSL_CTX_free(ctx);
    return dawn_ffi_err("tls.invalid_config", "server certificate and private key are required");
  }

  unsigned char *alpn_copy = NULL;
  size_t alpn_len = (size_t)dawn_ffi_bytes_len(alpn_wire);
  if (alpn_len > 0) {
    alpn_copy = malloc(alpn_len);
    if (!alpn_copy) {
      g_api.SSL_CTX_free(ctx);
      return dawn_ffi_err("tls.no_memory", "ALPN buffer allocation failed");
    }
    memcpy(alpn_copy, dawn_ffi_bytes_data(alpn_wire), alpn_len);
  }

  SSL *ssl = g_api.SSL_new(ctx);
  if (!ssl) {
    dawn_adt *e = openssl_error("tls.no_memory", NULL);
    free(alpn_copy);
    g_api.SSL_CTX_free(ctx);
    return e;
  }
  BIO *rbio = g_api.BIO_new(g_api.BIO_s_mem());
  BIO *wbio = g_api.BIO_new(g_api.BIO_s_mem());
  if (!rbio || !wbio) {
    if (rbio) g_api.BIO_free(rbio);
    if (wbio) g_api.BIO_free(wbio);
    free(alpn_copy);
    g_api.SSL_free(ssl);
    g_api.SSL_CTX_free(ctx);
    return dawn_ffi_err("tls.no_memory", "BIO_s_mem allocation failed");
  }
  g_api.BIO_ctrl(rbio, TLS_BIO_C_SET_BUF_MEM_EOF_RETURN, -1, NULL);
  g_api.BIO_ctrl(wbio, TLS_BIO_C_SET_BUF_MEM_EOF_RETURN, -1, NULL);
  g_api.SSL_set_bio(ssl, rbio, wbio);
  g_api.SSL_set_accept_state(ssl);

  struct tls_handle *h = NULL;
  dawn_adt *res = register_session(ctx, ssl, rbio, wbio, alpn_copy, alpn_len, &h);
  if (!dawn_ffi_is_ok(res)) {
    free(alpn_copy);
    g_api.SSL_free(ssl);
    g_api.SSL_CTX_free(ctx);
    return res;
  }
  if (alpn_len > 0) {
    g_api.SSL_CTX_set_alpn_select_cb(ctx, alpn_select_cb, h);
  }
  return res;
#endif
}

dawn_adt *DAWN_EXTERN(tls_feed)(int64_t token, dawn_bytes *cipher) {
#ifdef __wasi__
  (void)token; (void)cipher;
  return tls_unsupported();
#else
  struct tls_handle *h = get_handle(token);
  if (!h) return invalid_handle();
  int64_t n = dawn_ffi_bytes_len(cipher);
  if (n == 0) return dawn_ffi_ok(dawn_ffi_box_int(0));
  if (n > INT_MAX) return dawn_ffi_err("tls.range", "ciphertext chunk exceeds C int range");
  int w = g_api.BIO_write(h->rbio, dawn_ffi_bytes_data(cipher), (int)n);
  if (w < 0) return dawn_ffi_err("tls.protocol_error", "BIO_write failed");
  return dawn_ffi_ok(dawn_ffi_box_int((int64_t)w));
#endif
}

dawn_adt *DAWN_EXTERN(tls_drain)(int64_t token, int64_t max_bytes) {
#ifdef __wasi__
  (void)token; (void)max_bytes;
  return tls_unsupported();
#else
  struct tls_handle *h = get_handle(token);
  if (!h) return invalid_handle();
  if (max_bytes <= 0 || max_bytes > 1048576) {
    max_bytes = 65536;
  }
  long pend = g_api.BIO_ctrl(h->wbio, TLS_BIO_CTRL_PENDING, 0, NULL);
  if (pend <= 0) {
    return dawn_ffi_ok(dawn_ffi_bytes_copy("", 0));
  }
  int want = (pend > max_bytes) ? (int)max_bytes : (int)pend;
  unsigned char stack_buf[16384];
  unsigned char *buf = (want <= (int)sizeof(stack_buf)) ? stack_buf : malloc((size_t)want);
  if (!buf) return dawn_ffi_err("tls.no_memory", "drain buffer allocation failed");
  int got = g_api.BIO_read(h->wbio, buf, want);
  if (got < 0) got = 0;
  dawn_bytes *out = dawn_ffi_bytes_copy(buf, (int64_t)got);
  if (buf != stack_buf) free(buf);
  return dawn_ffi_ok(out);
#endif
}

dawn_adt *DAWN_EXTERN(tls_handshake_step)(int64_t token) {
#ifdef __wasi__
  (void)token;
  return tls_unsupported();
#else
  struct tls_handle *h = get_handle(token);
  if (!h) return invalid_handle();
  g_api.ERR_clear_error();
  int r = g_api.SSL_do_handshake(h->ssl);
  if (r == 1) return dawn_ffi_ok(dawn_ffi_box_int(0));
  int e = g_api.SSL_get_error(h->ssl, r);
  if (e == TLS_SSL_ERROR_WANT_READ) return dawn_ffi_ok(dawn_ffi_box_int(1));
  if (e == TLS_SSL_ERROR_WANT_WRITE) return dawn_ffi_ok(dawn_ffi_box_int(2));
  return openssl_error("tls.handshake_failed", h->ssl);
#endif
}

dawn_adt *DAWN_EXTERN(tls_read_step)(int64_t token, int64_t max_bytes) {
#ifdef __wasi__
  (void)token; (void)max_bytes;
  return tls_unsupported();
#else
  struct tls_handle *h = get_handle(token);
  if (!h) return invalid_handle();
  if (max_bytes <= 0) return dawn_ffi_err("tls.range", "max_bytes must be positive");
  if (max_bytes > 1048576) max_bytes = 1048576;
  unsigned char stack_buf[16384];
  unsigned char *buf = (max_bytes <= (int64_t)sizeof(stack_buf))
                           ? stack_buf
                           : malloc((size_t)max_bytes);
  if (!buf) return dawn_ffi_err("tls.no_memory", "read buffer allocation failed");

  g_api.ERR_clear_error();
  int r = g_api.SSL_read(h->ssl, buf, (int)max_bytes);
  if (r > 0) {
    h->last_read_status = 0;
    dawn_bytes *out = dawn_ffi_bytes_copy(buf, (int64_t)r);
    if (buf != stack_buf) free(buf);
    return dawn_ffi_ok(out);
  }
  if (buf != stack_buf) free(buf);
  int e = g_api.SSL_get_error(h->ssl, r);
  if (e == TLS_SSL_ERROR_WANT_READ) {
    h->last_read_status = 1;
    return dawn_ffi_ok(dawn_ffi_bytes_copy("", 0));
  }
  if (e == TLS_SSL_ERROR_WANT_WRITE) {
    h->last_read_status = 2;
    return dawn_ffi_ok(dawn_ffi_bytes_copy("", 0));
  }
  if (e == TLS_SSL_ERROR_ZERO_RETURN) {
    h->last_read_status = 3;
    return dawn_ffi_ok(dawn_ffi_bytes_copy("", 0));
  }
  return openssl_error("tls.protocol_error", h->ssl);
#endif
}

dawn_adt *DAWN_EXTERN(tls_last_read_status)(int64_t token) {
#ifdef __wasi__
  (void)token;
  return tls_unsupported();
#else
  struct tls_handle *h = get_handle(token);
  if (!h) return invalid_handle();
  return dawn_ffi_ok(dawn_ffi_box_int((int64_t)h->last_read_status));
#endif
}

dawn_adt *DAWN_EXTERN(tls_write_step)(int64_t token, dawn_bytes *plain, int64_t offset) {
#ifdef __wasi__
  (void)token; (void)plain; (void)offset;
  return tls_unsupported();
#else
  struct tls_handle *h = get_handle(token);
  if (!h) return invalid_handle();
  int64_t total = dawn_ffi_bytes_len(plain);
  if (offset < 0 || offset > total) return dawn_ffi_err("tls.range", "write offset out of bounds");
  int64_t rem = total - offset;
  if (rem == 0) return dawn_ffi_ok(dawn_ffi_box_int(0));
  int chunk = (rem > 65536) ? 65536 : (int)rem;
  g_api.ERR_clear_error();
  int w = g_api.SSL_write(h->ssl, dawn_ffi_bytes_data(plain) + offset, chunk);
  if (w > 0) return dawn_ffi_ok(dawn_ffi_box_int((int64_t)w));
  int e = g_api.SSL_get_error(h->ssl, w);
  if (e == TLS_SSL_ERROR_WANT_READ) return dawn_ffi_ok(dawn_ffi_box_int(-1));
  if (e == TLS_SSL_ERROR_WANT_WRITE) return dawn_ffi_ok(dawn_ffi_box_int(-2));
  return openssl_error("tls.protocol_error", h->ssl);
#endif
}

dawn_adt *DAWN_EXTERN(tls_shutdown_step)(int64_t token) {
#ifdef __wasi__
  (void)token;
  return tls_unsupported();
#else
  struct tls_handle *h = get_handle(token);
  if (!h) return invalid_handle();
  g_api.ERR_clear_error();
  int r = g_api.SSL_shutdown(h->ssl);
  if (r == 1) return dawn_ffi_ok(dawn_ffi_box_int(1));
  if (r == 0) return dawn_ffi_ok(dawn_ffi_box_int(0));
  int e = g_api.SSL_get_error(h->ssl, r);
  if (e == TLS_SSL_ERROR_WANT_READ) return dawn_ffi_ok(dawn_ffi_box_int(-1));
  if (e == TLS_SSL_ERROR_WANT_WRITE) return dawn_ffi_ok(dawn_ffi_box_int(-2));
  return openssl_error("tls.protocol_error", h->ssl);
#endif
}

dawn_adt *DAWN_EXTERN(tls_info_version)(int64_t token) {
#ifdef __wasi__
  (void)token;
  return tls_unsupported();
#else
  struct tls_handle *h = get_handle(token);
  if (!h) return invalid_handle();
  const char *v = g_api.SSL_get_version(h->ssl);
  return dawn_ffi_ok(dawn_ffi_str_from_cstr(v ? v : ""));
#endif
}

dawn_adt *DAWN_EXTERN(tls_info_alpn)(int64_t token) {
#ifdef __wasi__
  (void)token;
  return tls_unsupported();
#else
  struct tls_handle *h = get_handle(token);
  if (!h) return invalid_handle();
  const unsigned char *p = NULL;
  unsigned int n = 0;
  g_api.SSL_get0_alpn_selected(h->ssl, &p, &n);
  if (!p || n == 0) return dawn_ffi_ok(dawn_ffi_str_from_cstr(""));
  return dawn_ffi_ok(dawn_ffi_str_copy((const char *)p, (int64_t)n));
#endif
}

dawn_adt *DAWN_EXTERN(tls_info_sni)(int64_t token) {
#ifdef __wasi__
  (void)token;
  return tls_unsupported();
#else
  struct tls_handle *h = get_handle(token);
  if (!h) return invalid_handle();
  const char *s = g_api.SSL_get_servername(h->ssl, TLS_TLSEXT_NAMETYPE_HOST_NAME);
  return dawn_ffi_ok(dawn_ffi_str_from_cstr(s ? s : ""));
#endif
}

dawn_adt *DAWN_EXTERN(tls_free_handle)(int64_t token) {
#ifdef __wasi__
  (void)token;
  return tls_unsupported();
#else
  pthread_mutex_lock(&g_mu);
  struct tls_handle **pp = &g_handles;
  struct tls_handle *found = NULL;
  while (*pp) {
    if ((*pp)->token == token) {
      found = *pp;
      *pp = found->next;
      break;
    }
    pp = &(*pp)->next;
  }
  pthread_mutex_unlock(&g_mu);
  if (found) destroy_handle_struct(found);
  return dawn_ffi_ok(dawn_ffi_box_unit());
#endif
}

/* Generate an ephemeral self-signed ECDSA P-256 certificate and private key
 * in memory (joined by ASCII RS 0x1E) for offline loopback tests without
 * spawning external openssl CLI tools or committing static private keys. */
dawn_adt *DAWN_EXTERN(tls_gen_self_signed)(dawn_str *cn, dawn_str *san) {
#ifdef __wasi__
  (void)cn; (void)san;
  return tls_unsupported();
#else
  const char *cn_c = dawn_ffi_cstr(cn);
  const char *san_c = dawn_ffi_cstr(san);
  if (!cn_c || !san_c) {
    return dawn_ffi_err("tls.embedded_nul", "NUL byte in certificate subject");
  }
  if (dawn_ffi_str_len(cn) == 0) {
    return dawn_ffi_err("tls.invalid_config", "common name must not be empty");
  }
  dawn_adt *err = load_api();
  if (err) return err;
  g_api.ERR_clear_error();

  EVP_PKEY *pkey = g_api.EVP_PKEY_Q_keygen(NULL, NULL, "EC", "P-256");
  if (!pkey) return openssl_error("tls.cert_gen_failed", NULL);

  X509 *cert = g_api.X509_new();
  if (!cert) {
    g_api.EVP_PKEY_free(pkey);
    return dawn_ffi_err("tls.no_memory", "X509 allocation failed");
  }

  int ok = 1;
  ok = ok && (g_api.X509_set_version(cert, 2) == 1);
  ok = ok && (g_api.ASN1_INTEGER_set(g_api.X509_get_serialNumber(cert), 1) == 1);
  ok = ok && (g_api.X509_gmtime_adj(g_api.X509_getm_notBefore(cert), -60) != NULL);
  ok = ok && (g_api.X509_gmtime_adj(g_api.X509_getm_notAfter(cert), 86400) != NULL);
  ok = ok && (g_api.X509_set_pubkey(cert, pkey) == 1);
  X509_NAME *name = g_api.X509_get_subject_name(cert);
  ok = ok && (name != NULL);
  ok = ok && (g_api.X509_NAME_add_entry_by_txt(
                  name, "CN", TLS_MBSTRING_ASC,
                  (const unsigned char *)cn_c, -1, -1, 0) == 1);
  ok = ok && (g_api.X509_set_issuer_name(cert, name) == 1);
  if (ok && dawn_ffi_str_len(san) > 0) {
    X509_EXTENSION *ext = g_api.X509V3_EXT_conf_nid(
        NULL, NULL, TLS_NID_SUBJECT_ALT_NAME, san_c);
    if (!ext) {
      ok = 0;
    } else {
      ok = (g_api.X509_add_ext(cert, ext, -1) == 1);
      g_api.X509_EXTENSION_free(ext);
    }
  }
  ok = ok && (g_api.X509_sign(cert, pkey, g_api.EVP_sha256()) > 0);
  if (!ok) {
    dawn_adt *e = openssl_error("tls.cert_gen_failed", NULL);
    g_api.X509_free(cert);
    g_api.EVP_PKEY_free(pkey);
    return e;
  }

  BIO *cbio = g_api.BIO_new(g_api.BIO_s_mem());
  BIO *kbio = g_api.BIO_new(g_api.BIO_s_mem());
  if (!cbio || !kbio) {
    if (cbio) g_api.BIO_free(cbio);
    if (kbio) g_api.BIO_free(kbio);
    g_api.X509_free(cert);
    g_api.EVP_PKEY_free(pkey);
    return dawn_ffi_err("tls.no_memory", "PEM BIO allocation failed");
  }
  ok = (g_api.PEM_write_bio_X509(cbio, cert) == 1) &&
       (g_api.PEM_write_bio_PrivateKey(kbio, pkey, NULL, NULL, 0, NULL, NULL) == 1);
  g_api.X509_free(cert);
  g_api.EVP_PKEY_free(pkey);
  if (!ok) {
    dawn_adt *e = openssl_error("tls.cert_gen_failed", NULL);
    g_api.BIO_free(cbio);
    g_api.BIO_free(kbio);
    return e;
  }

  long clen = g_api.BIO_ctrl(cbio, TLS_BIO_CTRL_PENDING, 0, NULL);
  long klen = g_api.BIO_ctrl(kbio, TLS_BIO_CTRL_PENDING, 0, NULL);
  if (clen <= 0 || klen <= 0) {
    g_api.BIO_free(cbio);
    g_api.BIO_free(kbio);
    return dawn_ffi_err("tls.cert_gen_failed", "empty PEM output");
  }
  size_t total = (size_t)clen + 1u + (size_t)klen;
  char *out = malloc(total);
  if (!out) {
    g_api.BIO_free(cbio);
    g_api.BIO_free(kbio);
    return dawn_ffi_err("tls.no_memory", "PEM output buffer allocation failed");
  }
  int r1 = g_api.BIO_read(cbio, out, (int)clen);
  out[r1] = 0x1e;
  int r2 = g_api.BIO_read(kbio, out + r1 + 1, (int)klen);
  g_api.BIO_free(cbio);
  g_api.BIO_free(kbio);
  if (r1 != (int)clen || r2 != (int)klen) {
    free(out);
    return dawn_ffi_err("tls.cert_gen_failed", "short PEM read");
  }
  dawn_str *s = dawn_ffi_str_copy(out, (int64_t)total);
  free(out);
  return dawn_ffi_ok(s);
#endif
}

/* ---- Bounded in-memory byte slot boxes for cooperative fiber batches ----
 * Why this lives here: std/net.fiber_spawn runs callbacks returning Unit
 * without capturing outer mutable vars. Keeping a tiny mutex-protected array
 * of owned byte buffers behind a monotonic token lets https_batch collect
 * arbitrary binary responses in deterministic input order with zero temp
 * files, zero extra sockets, and guaranteed bracket cleanup under LSan. */

#ifndef __wasi__
struct tls_slot_entry {
  unsigned char *data;
  size_t len;
};

struct tls_slot_box {
  int64_t token;
  int64_t count;
  struct tls_slot_entry *slots;
  struct tls_slot_box *next;
};

static pthread_mutex_t g_slot_mu = PTHREAD_MUTEX_INITIALIZER;
static struct tls_slot_box *g_slot_boxes = NULL;
static int64_t g_next_slot_token = 1;

static struct tls_slot_box *find_slot_box_locked(int64_t token) {
  struct tls_slot_box *cur = g_slot_boxes;
  while (cur) {
    if (cur->token == token) return cur;
    cur = cur->next;
  }
  return NULL;
}

static void destroy_slot_box(struct tls_slot_box *box) {
  if (!box) return;
  if (box->slots) {
    for (int64_t i = 0; i < box->count; i++) {
      free(box->slots[i].data);
    }
    free(box->slots);
  }
  free(box);
}
#endif

dawn_adt *DAWN_EXTERN(tls_slot_alloc)(int64_t count) {
#ifdef __wasi__
  (void)count;
  return tls_unsupported();
#else
  if (count < 0 || count > 65536) {
    return dawn_ffi_err("tls.range", "batch slot count out of range");
  }
  struct tls_slot_box *box = calloc(1, sizeof(*box));
  if (!box) {
    return dawn_ffi_err("tls.no_memory", "slot box allocation failed");
  }
  if (count > 0) {
    box->slots = calloc((size_t)count, sizeof(*box->slots));
    if (!box->slots) {
      free(box);
      return dawn_ffi_err("tls.no_memory", "slot array allocation failed");
    }
  }
  box->count = count;
  pthread_mutex_lock(&g_slot_mu);
  int64_t tok = g_next_slot_token++;
  box->token = tok;
  box->next = g_slot_boxes;
  g_slot_boxes = box;
  pthread_mutex_unlock(&g_slot_mu);
  return dawn_ffi_ok(dawn_ffi_box_int(tok));
#endif
}

dawn_adt *DAWN_EXTERN(tls_slot_set)(int64_t token, int64_t index, dawn_bytes *data) {
#ifdef __wasi__
  (void)token; (void)index; (void)data;
  return tls_unsupported();
#else
  int64_t n = dawn_ffi_bytes_len(data);
  const unsigned char *src = dawn_ffi_bytes_data(data);
  unsigned char *copy = NULL;
  if (n > 0) {
    copy = malloc((size_t)n);
    if (!copy) {
      return dawn_ffi_err("tls.no_memory", "slot copy allocation failed");
    }
    memcpy(copy, src, (size_t)n);
  }
  pthread_mutex_lock(&g_slot_mu);
  struct tls_slot_box *box = find_slot_box_locked(token);
  if (!box || index < 0 || index >= box->count) {
    pthread_mutex_unlock(&g_slot_mu);
    free(copy);
    return dawn_ffi_err("tls.invalid_handle", "invalid batch slot handle or index");
  }
  free(box->slots[index].data);
  box->slots[index].data = copy;
  box->slots[index].len = (size_t)n;
  pthread_mutex_unlock(&g_slot_mu);
  return dawn_ffi_ok(dawn_ffi_box_unit());
#endif
}

dawn_adt *DAWN_EXTERN(tls_slot_get)(int64_t token, int64_t index) {
#ifdef __wasi__
  (void)token; (void)index;
  return tls_unsupported();
#else
  pthread_mutex_lock(&g_slot_mu);
  struct tls_slot_box *box = find_slot_box_locked(token);
  if (!box || index < 0 || index >= box->count) {
    pthread_mutex_unlock(&g_slot_mu);
    return dawn_ffi_err("tls.invalid_handle", "invalid batch slot handle or index");
  }
  const unsigned char *ptr = box->slots[index].data;
  size_t len = box->slots[index].len;
  dawn_bytes *out = dawn_ffi_bytes_copy(ptr ? ptr : (const unsigned char *)"", (int64_t)len);
  pthread_mutex_unlock(&g_slot_mu);
  return dawn_ffi_ok(out);
#endif
}

dawn_adt *DAWN_EXTERN(tls_slot_free)(int64_t token) {
#ifdef __wasi__
  (void)token;
  return tls_unsupported();
#else
  pthread_mutex_lock(&g_slot_mu);
  struct tls_slot_box **pp = &g_slot_boxes;
  struct tls_slot_box *found = NULL;
  while (*pp) {
    if ((*pp)->token == token) {
      found = *pp;
      *pp = found->next;
      break;
    }
    pp = &(*pp)->next;
  }
  pthread_mutex_unlock(&g_slot_mu);
  if (found) destroy_slot_box(found);
  return dawn_ffi_ok(dawn_ffi_box_unit());
#endif
}
