/* Keep SQLite outside the compiler and the Dawn allocator. The table stores
 * only C resources, never borrowed Dawn values. Positive tokens are never reused;
 * deleting the final entry leaves no global root hiding a leaked SQLite object.
 * One-time library loading uses pthread_once; handle tables are thread-local so
 * share-nothing std/domain threads stay isolated with zero single-thread locks.
 * Each connection owns a bounded 64-slot LRU prepared-statement cache fronted by
 * a 2-hit scan-resistant admission ring so hot parameterized SQL avoids repeated
 * sqlite3_prepare_v2 / sqlite3_finalize overhead while one-off queries never
 * pollute the cache and schema DDL / errors invalidate cleanly.
 * Production resolves one system soname; fixtures interpose the loader externally. */
#include "dawn_ffi.h"
DAWN_FFI_REQUIRE(1);

#ifdef __wasi__
static dawn_adt *unsupported(void) {
  return dawn_ffi_err("sqlite.unsupported_backend", "SQLite requires Linux native");
}
#else
#include <dlfcn.h>
#include <limits.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include "sqlite_api.h"

static struct sqlite_api api;
static void *library;
static const char *loader_kind;
static const char *loader_message;
static pthread_once_t load_once = PTHREAD_ONCE_INIT;

#ifdef __APPLE__
#define DAWN_SQLITE_SONAME "libsqlite3.dylib"
#else
#define DAWN_SQLITE_SONAME "libsqlite3.so.0"
#endif

static void load_api_once(void) {
  void *lib = dlopen(DAWN_SQLITE_SONAME, RTLD_NOW | RTLD_LOCAL);
  if (!lib) {
    loader_kind = "sqlite.no_library";
    loader_message = "cannot load " DAWN_SQLITE_SONAME;
    return;
  }
#define RESOLVE(field) do { \
  *(void **)(&api.field) = dlsym(lib, "sqlite3_" #field); \
  if (!api.field) { loader_kind = "sqlite.no_symbol"; \
    loader_message = "missing sqlite3_" #field; dlclose(lib); \
    memset(&api, 0, sizeof(api)); return; } \
} while (0)
  RESOLVE(open_v2); RESOLVE(close); RESOLVE(prepare_v2); RESOLVE(finalize);
  RESOLVE(reset); RESOLVE(clear_bindings);
  RESOLVE(errmsg); RESOLVE(extended_errcode); RESOLVE(libversion_number);
  if (api.libversion_number() < 3035005) {
    dlclose(lib); memset(&api, 0, sizeof(api));
    loader_kind = "sqlite.version"; loader_message = "SQLite 3.35.5 or newer is required";
    return;
  }
  RESOLVE(bind_parameter_count); RESOLVE(bind_int64); RESOLVE(bind_double);
  RESOLVE(bind_text); RESOLVE(bind_null); RESOLVE(step); RESOLVE(column_count);
  RESOLVE(column_type); RESOLVE(column_int64); RESOLVE(column_double);
  RESOLVE(column_text); RESOLVE(column_bytes); RESOLVE(column_name); RESOLVE(changes);
  RESOLVE(last_insert_rowid); RESOLVE(get_autocommit); RESOLVE(busy_timeout);
  RESOLVE(db_config); RESOLVE(load_extension); RESOLVE(free);
  library = lib;
#undef RESOLVE
}

static dawn_adt *load_api(void) {
  pthread_once(&load_once, load_api_once);
  if (library) return NULL;
  return dawn_ffi_err(loader_kind ? loader_kind : "sqlite.no_library",
                      loader_message ? loader_message : "cannot load " DAWN_SQLITE_SONAME);
}

#define STMT_CACHE_CAP 64
#define STMT_SEEN_CAP 128
#define STMT_CACHE_MAX_SQL 16384

struct stmt_cache_entry {
  char *sql;
  size_t sql_len;
  uint64_t hash;
  sqlite3_stmt *stmt;
  bool in_use;
  bool invalidated;
  uint64_t lru_tick;
};

struct stmt_cache {
  struct stmt_cache_entry slots[STMT_CACHE_CAP];
  uint64_t seen_hashes[STMT_SEEN_CAP];
  unsigned seen_pos;
  int last_hit;
  uint64_t tick;
};

struct handle {
  int64_t token, parent;
  int kind, state;
  bool is_ddl;
  int last_err_rc;
  union { sqlite3 *db; sqlite3_stmt *stmt; } ptr;
  struct stmt_cache *cache;
  struct stmt_cache_entry *slot;
  struct handle *next;
};
static _Thread_local struct handle *handles;
static _Thread_local int64_t next_token = 1;

static uint64_t sql_hash(const char *data, size_t n) {
  uint64_t h = 14695981039346656037ULL;
  for (size_t i = 0; i < n; i++) {
    h ^= (unsigned char)data[i];
    h *= 1099511628211ULL;
  }
  return h ? h : 1ULL;
}

static bool ascii_space(unsigned char c) {
  return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f' || c == '\v';
}

static bool tail_is_blank(const char *tail) {
  if (!tail) return true;
  while (*tail) {
    if (!ascii_space((unsigned char)*tail)) return false;
    tail++;
  }
  return true;
}

static bool kw_eq_ci(const char *tok, size_t len, const char *kw) {
  size_t i = 0;
  for (; i < len && kw[i]; i++) {
    unsigned char c = (unsigned char)tok[i];
    if (c >= 'a' && c <= 'z') c = (unsigned char)(c - 'a' + 'A');
    if (c != (unsigned char)kw[i]) return false;
  }
  return i == len && kw[i] == '\0';
}

/* Detect DDL / schema-mutating statements after skipping leading whitespace
 * and SQL comments. Such statements are never cached and flush the connection's
 * statement cache on completion so column metadata stays exact before step(). */
static bool sql_is_schema_ddl(const char *s, size_t n) {
  size_t i = 0;
  while (i < n) {
    if (ascii_space((unsigned char)s[i])) { i++; continue; }
    if (i + 1 < n && s[i] == '-' && s[i + 1] == '-') {
      i += 2;
      while (i < n && s[i] != '\n') i++;
      continue;
    }
    if (i + 1 < n && s[i] == '/' && s[i + 1] == '*') {
      i += 2;
      while (i + 1 < n && !(s[i] == '*' && s[i + 1] == '/')) i++;
      if (i + 1 < n) i += 2; else return true;
      continue;
    }
    break;
  }
  size_t start = i;
  while (i < n && i - start < 16) {
    unsigned char c = (unsigned char)s[i];
    if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_') i++;
    else break;
  }
  size_t len = i - start;
  if (len == 0) return false;
  const char *tok = s + start;
  return kw_eq_ci(tok, len, "CREATE") || kw_eq_ci(tok, len, "ALTER") ||
         kw_eq_ci(tok, len, "DROP") || kw_eq_ci(tok, len, "ATTACH") ||
         kw_eq_ci(tok, len, "DETACH") || kw_eq_ci(tok, len, "VACUUM") ||
         kw_eq_ci(tok, len, "PRAGMA") || kw_eq_ci(tok, len, "REINDEX");
}

static void stmt_cache_clear_slot(struct stmt_cache_entry *slot) {
  free(slot->sql);
  memset(slot, 0, sizeof(*slot));
}

static void stmt_cache_invalidate_all(struct stmt_cache *cache) {
  if (!cache) return;
  for (int i = 0; i < STMT_CACHE_CAP; i++) {
    struct stmt_cache_entry *e = &cache->slots[i];
    if (!e->stmt) continue;
    if (e->in_use) {
      e->invalidated = true;
    } else {
      api.finalize(e->stmt);
      stmt_cache_clear_slot(e);
    }
  }
}

static bool stmt_cache_should_admit(struct stmt_cache *cache, uint64_t h) {
  for (int i = 0; i < STMT_SEEN_CAP; i++) {
    if (cache->seen_hashes[i] == h) return true;
  }
  cache->seen_hashes[cache->seen_pos] = h;
  cache->seen_pos = (cache->seen_pos + 1) % STMT_SEEN_CAP;
  return false;
}

static struct stmt_cache_entry *stmt_cache_find(
    struct stmt_cache *cache, uint64_t h, const char *sql, size_t len) {
  struct stmt_cache_entry *mru = &cache->slots[cache->last_hit];
  if (mru->stmt && !mru->invalidated && mru->hash == h && mru->sql_len == len &&
      memcmp(mru->sql, sql, len) == 0) {
    return mru;
  }
  for (int i = 0; i < STMT_CACHE_CAP; i++) {
    struct stmt_cache_entry *e = &cache->slots[i];
    if (e->stmt && !e->invalidated && e->hash == h && e->sql_len == len &&
        memcmp(e->sql, sql, len) == 0) {
      cache->last_hit = i;
      return e;
    }
  }
  return NULL;
}

static struct stmt_cache_entry *stmt_cache_alloc_slot(struct stmt_cache *cache) {
  struct stmt_cache_entry *victim = NULL;
  for (int i = 0; i < STMT_CACHE_CAP; i++) {
    struct stmt_cache_entry *e = &cache->slots[i];
    if (!e->stmt) return e;
    if (!e->in_use && (!victim || e->lru_tick < victim->lru_tick)) victim = e;
  }
  if (!victim) return NULL;
  api.finalize(victim->stmt);
  stmt_cache_clear_slot(victim);
  return victim;
}

static struct handle *find_handle(int64_t token, int kind) {
  for (struct handle *h = handles; h; h = h->next)
    if (h->token == token && h->kind == kind) return h;
  return NULL;
}
static struct handle *statement(int64_t db, int64_t token) {
  struct handle *h = find_handle(token, 2);
  if (!find_handle(db, 1) || !h || h->parent != db) return NULL;
  return h;
}
static struct handle *new_handle(int kind, int64_t parent) {
  if (next_token == INT64_MAX) return NULL;
  struct handle *h = calloc(1, sizeof(*h));
  if (!h) return NULL;
  h->token = next_token++; h->kind = kind; h->parent = parent;
  h->next = handles; handles = h;
  return h;
}
static void forget(struct handle *h) {
  struct handle **p = &handles;
  while (*p != h) p = &(*p)->next;
  *p = h->next; free(h);
}
static dawn_adt *invalid(void) {
  return dawn_ffi_err("sqlite.invalid_handle", "expired handle or wrong parent connection");
}
static dawn_adt *unit(void) { return dawn_ffi_ok(dawn_ffi_box_unit()); }
static dawn_adt *integer(int64_t n) { return dawn_ffi_ok(dawn_ffi_box_int(n)); }
static dawn_adt *failure(sqlite3 *db, int rc) {
  const char *kind;
  switch (rc & 255) {
    case 5: kind = "sqlite.busy"; break;
    case 6: kind = "sqlite.locked"; break;
    case 7: kind = "sqlite.no_memory"; break;
    case 8: kind = "sqlite.readonly"; break;
    case 14: kind = "sqlite.cant_open"; break;
    case 19: kind = "sqlite.constraint"; break;
    default: kind = "sqlite.error"; break;
  }
  return dawn_ffi_err(kind, db ? api.errmsg(db) : "SQLite operation failed");
}
static dawn_adt *close_handle(int64_t token, bool quiet) {
  struct handle *h = find_handle(token, 1);
  if (!h) return quiet ? unit() : invalid();
  dawn_adt *error = NULL;
  for (struct handle *s = handles, *next; s; s = next) {
    next = s->next;
    if (s->kind == 2 && s->parent == token) {
      if (s->slot) {
        stmt_cache_clear_slot(s->slot);
        s->slot = NULL;
      }
      int rc = api.finalize(s->ptr.stmt);
      if (rc && !error) error = failure(h->ptr.db, rc);
      forget(s);
    }
  }
  if (h->cache) {
    for (int i = 0; i < STMT_CACHE_CAP; i++) {
      struct stmt_cache_entry *e = &h->cache->slots[i];
      if (!e->stmt) continue;
      int crc = api.finalize(e->stmt);
      if (crc && !error) error = failure(h->ptr.db, crc);
      stmt_cache_clear_slot(e);
    }
    free(h->cache);
    h->cache = NULL;
  }
  int rc = api.close(h->ptr.db);
  if (rc) { if (!error) error = failure(h->ptr.db, rc); }
  /* Retire the token even on a close error; never hide unreleased C resources
   * behind a permanent global root. The caller observes the cleanup failure. */
  forget(h);
  return error ? error : unit();
}
static dawn_adt *finalize_handle(int64_t db, int64_t token, bool quiet) {
  struct handle *h = statement(db, token);
  if (!h) return quiet && !find_handle(token, 2) ? unit() : invalid();
  struct handle *d = find_handle(db, 1);
  if (h->is_ddl && d && d->cache) stmt_cache_invalidate_all(d->cache);
  if (h->slot && h->state != 3 && !h->slot->invalidated) {
    int r_rc = api.reset(h->ptr.stmt);
    int cb_rc = r_rc == 0 ? api.clear_bindings(h->ptr.stmt) : r_rc;
    if (r_rc == 0 && cb_rc == 0) {
      h->slot->in_use = false;
      if (d && d->cache) h->slot->lru_tick = ++d->cache->tick;
      forget(h);
      return unit();
    }
    stmt_cache_clear_slot(h->slot);
    h->slot = NULL;
  } else if (h->slot) {
    stmt_cache_clear_slot(h->slot);
    h->slot = NULL;
  }
  int rc = api.finalize(h->ptr.stmt);
  forget(h); /* finalize destroys the statement even when it reports a step error. */
  return rc ? failure(d->ptr.db, rc) : unit();
}
#endif

dawn_adt *DAWN_EXTERN(sqlite_open)(dawn_str *path, bool uri) {
#ifdef __wasi__
  return unsupported();
#else
  const char *name = dawn_ffi_cstr(path);
  if (!name) return dawn_ffi_err("sqlite.embedded_nul", "NUL in database path");
  dawn_adt *error = load_api(); if (error) return error;
  sqlite3 *db = NULL;
  int rc = api.open_v2(name, &db, 2 | 4 | 0x10000 | (uri ? 0x40 : 0), NULL);
  if (rc) { error = failure(db, rc); if (db) api.close(db); return error; }
  struct handle *h = new_handle(1, 0);
  if (!h) { api.close(db); return dawn_ffi_err("sqlite.no_memory", "handle allocation failed"); }
  h->cache = calloc(1, sizeof(*h->cache));
  h->ptr.db = db; return integer(h->token);
#endif
}
dawn_adt *DAWN_EXTERN(sqlite_close)(int64_t db) {
#ifdef __wasi__
  return unsupported();
#else
  return close_handle(db, false);
#endif
}
dawn_adt *DAWN_EXTERN(sqlite_release_db)(int64_t db) {
#ifdef __wasi__
  return unsupported();
#else
  return close_handle(db, true);
#endif
}
dawn_adt *DAWN_EXTERN(sqlite_prepare)(int64_t db, dawn_str *sql) {
#ifdef __wasi__
  return unsupported();
#else
  struct handle *h = find_handle(db, 1); if (!h) return invalid();
  const char *text = dawn_ffi_cstr(sql);
  if (!text) return dawn_ffi_err("sqlite.embedded_nul", "NUL in SQL");
  size_t sql_len = (size_t)dawn_ffi_str_len(sql);
  if (sql_len >= (size_t)INT_MAX) return dawn_ffi_err("sqlite.range", "SQL exceeds C int length");
  bool is_ddl = sql_is_schema_ddl(text, sql_len);
  uint64_t hash = 0;
  bool reentrant_hit = false;
  if (!is_ddl && h->cache && sql_len > 0 && sql_len <= STMT_CACHE_MAX_SQL) {
    hash = sql_hash(text, sql_len);
    struct stmt_cache_entry *hit = stmt_cache_find(h->cache, hash, text, sql_len);
    if (hit) {
      if (!hit->in_use) {
        struct handle *s = new_handle(2, db);
        if (!s) return dawn_ffi_err("sqlite.no_memory", "handle allocation failed");
        hit->in_use = true;
        hit->lru_tick = ++h->cache->tick;
        s->ptr.stmt = hit->stmt;
        s->slot = hit;
        return integer(s->token);
      }
      /* Same SQL is already checked out by an outer cursor on this connection:
       * prepare an uncached temporary statement so the outer state stays intact. */
      reentrant_hit = true;
    }
  }
  sqlite3_stmt *stmt = NULL; const char *tail = NULL;
  int rc = api.prepare_v2(h->ptr.db, text, (int)sql_len + 1, &stmt, &tail);
  if (rc) { dawn_adt *e = failure(h->ptr.db, rc); if (stmt) api.finalize(stmt); return e; }
  if (!stmt) return dawn_ffi_err("sqlite.empty_sql", "expected one SQL statement");
  bool clean_tail = tail_is_blank(tail);
  /* Let SQLite parse the suffix: comments and quoted semicolons are not SQL splitting. */
  while (tail && *tail) {
    sqlite3_stmt *extra = NULL; const char *next = NULL;
    rc = api.prepare_v2(h->ptr.db, tail, -1, &extra, &next);
    if (rc || extra) {
      dawn_adt *e = rc ? failure(h->ptr.db, rc) : dawn_ffi_err("sqlite.multiple_statements", "expected one SQL statement");
      if (extra) api.finalize(extra);
      api.finalize(stmt); return e;
    }
    if (next == tail) break;
    tail = next;
  }
  struct handle *s = new_handle(2, db);
  if (!s) { api.finalize(stmt); return dawn_ffi_err("sqlite.no_memory", "handle allocation failed"); }
  s->ptr.stmt = stmt;
  s->is_ddl = is_ddl;
  if (!is_ddl && !reentrant_hit && clean_tail && h->cache &&
      sql_len > 0 && sql_len <= STMT_CACHE_MAX_SQL &&
      stmt_cache_should_admit(h->cache, hash)) {
    struct stmt_cache_entry *slot = stmt_cache_alloc_slot(h->cache);
    if (slot) {
      char *copy = malloc(sql_len + 1);
      if (copy) {
        memcpy(copy, text, sql_len + 1);
        slot->sql = copy;
        slot->sql_len = sql_len;
        slot->hash = hash;
        slot->stmt = stmt;
        slot->in_use = true;
        slot->invalidated = false;
        slot->lru_tick = ++h->cache->tick;
        s->slot = slot;
      }
    }
  }
  return integer(s->token);
#endif
}
dawn_adt *DAWN_EXTERN(sqlite_finalize)(int64_t db, int64_t stmt) {
#ifdef __wasi__
  return unsupported();
#else
  return finalize_handle(db, stmt, false);
#endif
}
dawn_adt *DAWN_EXTERN(sqlite_release_stmt)(int64_t db, int64_t stmt) {
#ifdef __wasi__
  return unsupported();
#else
  return finalize_handle(db, stmt, true);
#endif
}

#ifndef __wasi__
static dawn_adt *range_error(void) { return dawn_ffi_err("sqlite.range", "index, size or timeout outside C int range"); }
static dawn_adt *state_error(void) { return dawn_ffi_err("sqlite.statement_state", "operation invalid in this statement state"); }
#define BIND_CHECK struct handle *d = find_handle(db, 1); \
  if (s->state != 0) return state_error(); \
  if (index < 1 || index > api.bind_parameter_count(s->ptr.stmt)) return range_error()
#define COLUMN_CHECK if (s->state != 1) return state_error(); \
  if (index < 0 || index >= api.column_count(s->ptr.stmt)) return range_error()

/* Reject overlong encodings, surrogates, truncation and values above U+10FFFF.
 * SQLite permits arbitrary TEXT bytes; Dawn String requires valid UTF-8. */
static bool valid_utf8(const unsigned char *p, int n) {
  for (int i = 0; i < n;) {
    unsigned c = p[i++], v, count, minimum;
    if (c < 0x80) continue;
    if (c >= 0xc2 && c <= 0xdf) { v = c & 31; count = 1; minimum = 0x80; }
    else if (c >= 0xe0 && c <= 0xef) { v = c & 15; count = 2; minimum = 0x800; }
    else if (c >= 0xf0 && c <= 0xf4) { v = c & 7; count = 3; minimum = 0x10000; }
    else return false;
    if ((unsigned)(n - i) < count) return false;
    while (count--) { c = p[i++]; if ((c & 0xc0) != 0x80) return false; v = (v << 6) | (c & 63); }
    if (v < minimum || v > 0x10ffff || (v >= 0xd800 && v <= 0xdfff)) return false;
  }
  return true;
}
#endif

dawn_adt *DAWN_EXTERN(sqlite_bind_count)(int64_t db, int64_t stmt) {
#ifdef __wasi__
  return unsupported();
#else
  struct handle *s = statement(db, stmt); if (!s) return invalid();
  return integer(api.bind_parameter_count(s->ptr.stmt));
#endif
}

dawn_adt *DAWN_EXTERN(sqlite_bind_int)(int64_t db, int64_t stmt, int64_t index, int64_t value) {
#ifdef __wasi__
  return unsupported();
#else
  struct handle *s = statement(db, stmt); if (!s) return invalid();
  BIND_CHECK; int rc = api.bind_int64(s->ptr.stmt, (int)index, value); return rc ? failure(d->ptr.db, rc) : unit();
#endif
}

dawn_adt *DAWN_EXTERN(sqlite_bind_float)(int64_t db, int64_t stmt, int64_t index, double value) {
#ifdef __wasi__
  return unsupported();
#else
  struct handle *s = statement(db, stmt); if (!s) return invalid();
  BIND_CHECK; int rc = api.bind_double(s->ptr.stmt, (int)index, value); return rc ? failure(d->ptr.db, rc) : unit();
#endif
}

dawn_adt *DAWN_EXTERN(sqlite_bind_null)(int64_t db, int64_t stmt, int64_t index) {
#ifdef __wasi__
  return unsupported();
#else
  struct handle *s = statement(db, stmt); if (!s) return invalid();
  BIND_CHECK; int rc = api.bind_null(s->ptr.stmt, (int)index); return rc ? failure(d->ptr.db, rc) : unit();
#endif
}

dawn_adt *DAWN_EXTERN(sqlite_bind_text)(int64_t db, int64_t stmt, int64_t index, dawn_str *value) {
#ifdef __wasi__
  return unsupported();
#else
  struct handle *s = statement(db, stmt); if (!s) return invalid();
  BIND_CHECK;
  if (dawn_ffi_str_len(value) > INT_MAX) return range_error();
  /* Arguments are borrowed: TRANSIENT copies before Dawn can release value.
   * STATIC would retain a dangling pointer after this call. Length preserves NUL. */
  int rc = api.bind_text(s->ptr.stmt, (int)index, dawn_ffi_str_data(value),
                         (int)dawn_ffi_str_len(value), (void (*)(void *))-1);
  return rc ? failure(d->ptr.db, rc) : unit();
#endif
}

dawn_adt *DAWN_EXTERN(sqlite_step)(int64_t db, int64_t stmt) {
#ifdef __wasi__
  return unsupported();
#else
  struct handle *s = statement(db, stmt); if (!s) return invalid();
  if (s->state > 1) return state_error();
  int rc = api.step(s->ptr.stmt);
  s->state = rc == 100 ? 1 : rc == 101 ? 2 : 3;
  if (s->state == 3 && (rc & 255) == 17) {
    struct handle *d = find_handle(db, 1);
    if (d && d->cache) stmt_cache_invalidate_all(d->cache);
  }
  return rc == 100 || rc == 101 ? integer(rc) : failure(find_handle(db, 1)->ptr.db, rc);
#endif
}

dawn_adt *DAWN_EXTERN(sqlite_column_count)(int64_t db, int64_t stmt) {
#ifdef __wasi__
  return unsupported();
#else
  struct handle *s = statement(db, stmt); if (!s) return invalid();
  return integer(api.column_count(s->ptr.stmt));
#endif
}

dawn_adt *DAWN_EXTERN(sqlite_column_type)(int64_t db, int64_t stmt, int64_t index) {
#ifdef __wasi__
  return unsupported();
#else
  struct handle *s = statement(db, stmt); if (!s) return invalid();
  COLUMN_CHECK; return integer(api.column_type(s->ptr.stmt, (int)index));
#endif
}

dawn_adt *DAWN_EXTERN(sqlite_column_int)(int64_t db, int64_t stmt, int64_t index) {
#ifdef __wasi__
  return unsupported();
#else
  struct handle *s = statement(db, stmt); if (!s) return invalid();
  COLUMN_CHECK; return integer(api.column_int64(s->ptr.stmt, (int)index));
#endif
}

dawn_adt *DAWN_EXTERN(sqlite_column_float)(int64_t db, int64_t stmt, int64_t index) {
#ifdef __wasi__
  return unsupported();
#else
  struct handle *s = statement(db, stmt); if (!s) return invalid();
  COLUMN_CHECK; return dawn_ffi_ok(dawn_ffi_box_float(api.column_double(s->ptr.stmt, (int)index)));
#endif
}

dawn_adt *DAWN_EXTERN(sqlite_column_text)(int64_t db, int64_t stmt, int64_t index) {
#ifdef __wasi__
  return unsupported();
#else
  struct handle *s = statement(db, stmt); if (!s) return invalid();
  COLUMN_CHECK;
  const unsigned char *text = api.column_text(s->ptr.stmt, (int)index);
  int size = api.column_bytes(s->ptr.stmt, (int)index);
  if (!text) return failure(find_handle(db, 1)->ptr.db, 7);
  if (!valid_utf8(text, size)) return dawn_ffi_err("sqlite.invalid_utf8", "column is not valid UTF-8");
  /* Copy now: the next conversion, step or finalize can invalidate text. */
  return dawn_ffi_ok(dawn_ffi_str_copy((const char *)text, size));
#endif
}

dawn_adt *DAWN_EXTERN(sqlite_column_name)(int64_t db, int64_t stmt, int64_t index) {
#ifdef __wasi__
  return unsupported();
#else
  struct handle *s = statement(db, stmt); if (!s) return invalid();
  if (index < 0 || index >= api.column_count(s->ptr.stmt)) return range_error();
  const char *name = api.column_name(s->ptr.stmt, (int)index);
  if (!name) return failure(find_handle(db, 1)->ptr.db, 7);
  if (!valid_utf8((const unsigned char *)name, (int)strlen(name))) return dawn_ffi_err("sqlite.invalid_utf8", "column name is not valid UTF-8");
  return dawn_ffi_ok(dawn_ffi_str_from_cstr(name));
#endif
}

dawn_adt *DAWN_EXTERN(sqlite_changes)(int64_t db) {
#ifdef __wasi__
  return unsupported();
#else
  struct handle *d = find_handle(db, 1); if (!d) return invalid();
  return integer(api.changes(d->ptr.db));
#endif
}

dawn_adt *DAWN_EXTERN(sqlite_last_id)(int64_t db) {
#ifdef __wasi__
  return unsupported();
#else
  struct handle *d = find_handle(db, 1); if (!d) return invalid();
  return integer(api.last_insert_rowid(d->ptr.db));
#endif
}

dawn_adt *DAWN_EXTERN(sqlite_autocommit)(int64_t db) {
#ifdef __wasi__
  return unsupported();
#else
  struct handle *d = find_handle(db, 1); if (!d) return invalid();
  return dawn_ffi_ok(dawn_ffi_box_bool(api.get_autocommit(d->ptr.db) != 0));
#endif
}

dawn_adt *DAWN_EXTERN(sqlite_busy_timeout)(int64_t db, int64_t ms) {
#ifdef __wasi__
  return unsupported();
#else
  struct handle *d = find_handle(db, 1); if (!d) return invalid();
  if (ms < 0 || ms > INT_MAX) return range_error();
  int rc = api.busy_timeout(d->ptr.db, (int)ms);
  return rc ? failure(d->ptr.db, rc) : unit();
#endif
}


dawn_adt *DAWN_EXTERN(sqlite_load_extension)(int64_t db, dawn_str *path, dawn_adt *entry) {
#ifdef __wasi__
  return unsupported();
#else
  struct handle *d = find_handle(db, 1); if (!d) return invalid();
  const char *file = dawn_ffi_cstr(path), *symbol = NULL;
  if (dawn_ffi_is_some(entry)) symbol = dawn_ffi_cstr((dawn_str *)dawn_ffi_payload(entry));
  if (!file || (dawn_ffi_is_some(entry) && !symbol))
    return dawn_ffi_err("sqlite.embedded_nul", "NUL in extension path or entry");
  /* db_config enables ONLY the C API, never the SQL load_extension function. */
  int rc = api.db_config(d->ptr.db, 1005, 1, NULL);
  if (rc) return failure(d->ptr.db, rc);
  char *message = NULL;
  rc = api.load_extension(d->ptr.db, file, symbol, &message);
  dawn_adt *error = rc ? dawn_ffi_err("sqlite.extension", message ? message : api.errmsg(d->ptr.db)) : NULL;
  if (message) api.free(message);
  int disabled = api.db_config(d->ptr.db, 1005, 0, NULL);
  if (error) return error; /* Preserve the load failure after closing the C gate. */
  return disabled ? failure(d->ptr.db, disabled) : unit();
#endif
}

/* ---- Direct unboxed hot-path helpers (strictly additive) ----------------- */
#ifndef __wasi__
static void (*sqlite_transient_dtor(void))(void *) {
  return (void (*)(void *))(intptr_t)(-1);
}
#endif

int64_t DAWN_EXTERN(sqlite_prepare_raw)(int64_t db, dawn_str *sql) {
#ifdef __wasi__
  (void)db; (void)sql;
  return 0;
#else
  struct handle *h = find_handle(db, 1);
  if (!h || !h->cache) return 0;
  const char *sql_cstr = dawn_ffi_cstr(sql);
  if (!sql_cstr) return 0;
  size_t sql_len = (size_t)dawn_ffi_str_len(sql);
  if (sql_len == 0 || sql_len > STMT_CACHE_MAX_SQL) return 0;
  uint64_t hash = sql_hash(sql_cstr, sql_len);
  struct stmt_cache_entry *hit = stmt_cache_find(h->cache, hash, sql_cstr, sql_len);
  if (!hit || hit->in_use) return 0;
  struct handle *s = new_handle(2, db);
  if (!s) return 0;
  hit->in_use = true;
  hit->lru_tick = ++h->cache->tick;
  s->ptr.stmt = hit->stmt;
  s->slot = hit;
  return s->token;
#endif
}

int64_t DAWN_EXTERN(sqlite_finalize_raw)(int64_t db, int64_t stmt) {
#ifdef __wasi__
  (void)db; (void)stmt;
  return 1;
#else
  struct handle *h = statement(db, stmt);
  if (!h || h->is_ddl || !h->slot || h->state == 3 || h->slot->invalidated) return 1;
  struct handle *d = find_handle(db, 1);
  int r_rc = api.reset(h->ptr.stmt);
  int cb_rc = r_rc == 0 ? api.clear_bindings(h->ptr.stmt) : r_rc;
  if (r_rc == 0 && cb_rc == 0) {
    h->slot->in_use = false;
    if (d && d->cache) h->slot->lru_tick = ++d->cache->tick;
    forget(h);
    return 0;
  }
  return 1;
#endif
}

int64_t DAWN_EXTERN(sqlite_bind_count_raw)(int64_t db, int64_t stmt) {
#ifdef __wasi__
  (void)db; (void)stmt;
  return -100;
#else
  struct handle *s = statement(db, stmt);
  if (!s) return -1;
  return (int64_t)api.bind_parameter_count(s->ptr.stmt);
#endif
}

int64_t DAWN_EXTERN(sqlite_column_count_raw)(int64_t db, int64_t stmt) {
#ifdef __wasi__
  (void)db; (void)stmt;
  return -100;
#else
  struct handle *s = statement(db, stmt);
  if (!s) return -1;
  return (int64_t)api.column_count(s->ptr.stmt);
#endif
}

int64_t DAWN_EXTERN(sqlite_bind_int_raw)(int64_t db, int64_t stmt, int64_t index, int64_t v) {
#ifdef __wasi__
  (void)db; (void)stmt; (void)index; (void)v;
  return -100;
#else
  struct handle *s = statement(db, stmt);
  if (!s) return -1;
  if (s->state != 0) return -2;
  if (index < 1 || index > api.bind_parameter_count(s->ptr.stmt)) return -4;
  int rc = api.bind_int64(s->ptr.stmt, (int)index, v);
  if (rc) { s->last_err_rc = rc; return -3; }
  return 0;
#endif
}

int64_t DAWN_EXTERN(sqlite_bind_float_raw)(int64_t db, int64_t stmt, int64_t index, double v) {
#ifdef __wasi__
  (void)db; (void)stmt; (void)index; (void)v;
  return -100;
#else
  struct handle *s = statement(db, stmt);
  if (!s) return -1;
  if (s->state != 0) return -2;
  if (index < 1 || index > api.bind_parameter_count(s->ptr.stmt)) return -4;
  int rc = api.bind_double(s->ptr.stmt, (int)index, v);
  if (rc) { s->last_err_rc = rc; return -3; }
  return 0;
#endif
}

int64_t DAWN_EXTERN(sqlite_bind_null_raw)(int64_t db, int64_t stmt, int64_t index) {
#ifdef __wasi__
  (void)db; (void)stmt; (void)index;
  return -100;
#else
  struct handle *s = statement(db, stmt);
  if (!s) return -1;
  if (s->state != 0) return -2;
  if (index < 1 || index > api.bind_parameter_count(s->ptr.stmt)) return -4;
  int rc = api.bind_null(s->ptr.stmt, (int)index);
  if (rc) { s->last_err_rc = rc; return -3; }
  return 0;
#endif
}

int64_t DAWN_EXTERN(sqlite_bind_text_raw)(int64_t db, int64_t stmt, int64_t index, dawn_str *v) {
#ifdef __wasi__
  (void)db; (void)stmt; (void)index; (void)v;
  return -100;
#else
  struct handle *s = statement(db, stmt);
  if (!s) return -1;
  if (s->state != 0) return -2;
  if (index < 1 || index > api.bind_parameter_count(s->ptr.stmt)) return -4;
  int64_t n = dawn_ffi_str_len(v);
  if (n > INT_MAX) return -4;
  int rc = api.bind_text(s->ptr.stmt, (int)index, dawn_ffi_str_data(v), (int)n, sqlite_transient_dtor());
  if (rc) { s->last_err_rc = rc; return -3; }
  return 0;
#endif
}

int64_t DAWN_EXTERN(sqlite_step_raw)(int64_t db, int64_t stmt) {
#ifdef __wasi__
  (void)db; (void)stmt;
  return -100;
#else
  struct handle *s = statement(db, stmt);
  if (!s) return -1;
  if (s->state > 1) return -2;
  int rc = api.step(s->ptr.stmt);
  s->state = rc == 100 ? 1 : rc == 101 ? 2 : 3;
  if (rc == 100 || rc == 101) return (int64_t)rc;
  if ((rc & 255) == 17) {
    struct handle *d = find_handle(db, 1);
    if (d && d->cache) stmt_cache_invalidate_all(d->cache);
  }
  s->last_err_rc = rc;
  return -3;
#endif
}

dawn_adt *DAWN_EXTERN(sqlite_stmt_error)(int64_t db, int64_t stmt, int64_t code) {
#ifdef __wasi__
  (void)db; (void)stmt; (void)code;
  return unsupported();
#else
  if (code == -100) return dawn_ffi_err("sqlite.unsupported_backend", "unsupported backend");
  if (code == -1) return invalid();
  if (code == -2) return state_error();
  if (code == -4) return range_error();
  struct handle *s = statement(db, stmt);
  if (!s) return invalid();
  struct handle *d = find_handle(db, 1);
  return failure(d ? d->ptr.db : NULL, s->last_err_rc);
#endif
}

int64_t DAWN_EXTERN(sqlite_col_type_raw)(int64_t db, int64_t stmt, int64_t index) {
#ifdef __wasi__
  (void)db; (void)stmt; (void)index;
  return -100;
#else
  struct handle *s = statement(db, stmt);
  if (!s) return -1;
  if (s->state != 1) return -2;
  if (index < 0 || index >= api.column_count(s->ptr.stmt)) return -4;
  return (int64_t)api.column_type(s->ptr.stmt, (int)index);
#endif
}

dawn_adt *DAWN_EXTERN(sqlite_col_int_direct)(int64_t db, int64_t stmt, int64_t index) {
#ifdef __wasi__
  (void)db; (void)stmt; (void)index;
  return unsupported();
#else
  struct handle *s = statement(db, stmt);
  if (!s) return invalid();
  if (s->state != 1) return state_error();
  if (index < 0 || index >= api.column_count(s->ptr.stmt)) return range_error();
  if (api.column_type(s->ptr.stmt, (int)index) == 5) {
    return dawn_ffi_err("sqlite.type_mismatch", "expected Int, got Null");
  }
  return integer(api.column_int64(s->ptr.stmt, (int)index));
#endif
}

dawn_adt *DAWN_EXTERN(sqlite_col_float_direct)(int64_t db, int64_t stmt, int64_t index) {
#ifdef __wasi__
  (void)db; (void)stmt; (void)index;
  return unsupported();
#else
  struct handle *s = statement(db, stmt);
  if (!s) return invalid();
  if (s->state != 1) return state_error();
  if (index < 0 || index >= api.column_count(s->ptr.stmt)) return range_error();
  if (api.column_type(s->ptr.stmt, (int)index) == 5) {
    return dawn_ffi_err("sqlite.type_mismatch", "expected Float, got Null");
  }
  return dawn_ffi_ok(dawn_ffi_box_float(api.column_double(s->ptr.stmt, (int)index)));
#endif
}

dawn_adt *DAWN_EXTERN(sqlite_col_bool_direct)(int64_t db, int64_t stmt, int64_t index) {
#ifdef __wasi__
  (void)db; (void)stmt; (void)index;
  return unsupported();
#else
  struct handle *s = statement(db, stmt);
  if (!s) return invalid();
  if (s->state != 1) return state_error();
  if (index < 0 || index >= api.column_count(s->ptr.stmt)) return range_error();
  if (api.column_type(s->ptr.stmt, (int)index) == 5) {
    return dawn_ffi_err("sqlite.type_mismatch", "expected Bool, got Null");
  }
  long long n = api.column_int64(s->ptr.stmt, (int)index);
  if (n == 0 || n == 1) {
    return dawn_ffi_ok(dawn_ffi_box_bool(n != 0));
  }
  char msg[96];
  snprintf(msg, sizeof(msg), "expected Bool (0 or 1), got Integer(%lld)", n);
  return dawn_ffi_err("sqlite.type_mismatch", msg);
#endif
}

dawn_adt *DAWN_EXTERN(sqlite_col_text_direct)(int64_t db, int64_t stmt, int64_t index) {
#ifdef __wasi__
  (void)db; (void)stmt; (void)index;
  return unsupported();
#else
  struct handle *s = statement(db, stmt);
  if (!s) return invalid();
  if (s->state != 1) return state_error();
  if (index < 0 || index >= api.column_count(s->ptr.stmt)) return range_error();
  if (api.column_type(s->ptr.stmt, (int)index) == 5) {
    return dawn_ffi_err("sqlite.type_mismatch", "expected String, got Null");
  }
  const unsigned char *raw = api.column_text(s->ptr.stmt, (int)index);
  int nbytes = api.column_bytes(s->ptr.stmt, (int)index);
  if (!raw) return failure(find_handle(db, 1)->ptr.db, 7);
  if (!valid_utf8(raw, nbytes)) {
    return dawn_ffi_err("sqlite.invalid_utf8", "column is not valid UTF-8");
  }
  /* Copy immediately so subsequent step or finalize never invalidates the string. */
  dawn_str *copied = dawn_ffi_str_copy((const char *)raw, nbytes);
  return dawn_ffi_ok(copied);
#endif
}
