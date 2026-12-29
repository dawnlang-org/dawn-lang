/* Focused ASan/UBSan unit test for NULL-defense in runtime/c/dawn_ffi.h.
 *
 * Why this file compiles in two modes (-DDAWN_NULL_TEST_STUB and
 * -DDAWN_NULL_TEST_HOST): dawn_ffi.h poisons dawn_drop so real C stubs cannot
 * manipulate reference counts directly. Splitting the stub calls and the
 * runtime-side assertions/drops across two translation units from one source
 * file keeps the poison fence intact while letting LeakSanitizer verify zero
 * leaks on every owned return value produced from NULL inputs. */

#ifdef DAWN_NULL_TEST_STUB

#include "dawn_ffi.h"
DAWN_FFI_REQUIRE(1);

int64_t null_test_str_len(const dawn_str *s) { return dawn_ffi_str_len(s); }
const char *null_test_str_data(const dawn_str *s) { return dawn_ffi_str_data(s); }
const char *null_test_cstr(const dawn_str *s) { return dawn_ffi_cstr(s); }
int64_t null_test_bytes_len(const dawn_bytes *b) { return dawn_ffi_bytes_len(b); }
const unsigned char *null_test_bytes_data(const dawn_bytes *b) { return dawn_ffi_bytes_data(b); }
dawn_str *null_test_str_copy(const char *p, int64_t n) { return dawn_ffi_str_copy(p, n); }
dawn_str *null_test_str_from_cstr(const char *c) { return dawn_ffi_str_from_cstr(c); }
dawn_bytes *null_test_bytes_copy(const void *p, int64_t n) { return dawn_ffi_bytes_copy(p, n); }
dawn_adt *null_test_err(const char *k, const char *m) { return dawn_ffi_err(k, m); }
bool null_test_is_ok(const dawn_adt *r) { return dawn_ffi_is_ok(r); }
bool null_test_is_some(const dawn_adt *o) { return dawn_ffi_is_some(o); }
void *null_test_payload(const dawn_adt *a) { return dawn_ffi_payload(a); }
const dawn_str *null_test_err_kind(const dawn_adt *r) { return dawn_ffi_err_kind(r); }
const dawn_str *null_test_err_message(const dawn_adt *r) { return dawn_ffi_err_message(r); }
int64_t null_test_peek_int(const void *p) { return dawn_ffi_peek_int(p); }
bool null_test_peek_bool(const void *p) { return dawn_ffi_peek_bool(p); }
double null_test_peek_float(const void *p) { return dawn_ffi_peek_float(p); }
_Noreturn void null_test_panic(const char *m) { dawn_ffi_panic(m); }

#else

#include "../rc-contract/unicode_stubs.h"

#include <stdio.h>
#include <string.h>

int64_t null_test_str_len(const dawn_str *s);
const char *null_test_str_data(const dawn_str *s);
const char *null_test_cstr(const dawn_str *s);
int64_t null_test_bytes_len(const dawn_bytes *b);
const unsigned char *null_test_bytes_data(const dawn_bytes *b);
dawn_str *null_test_str_copy(const char *p, int64_t n);
dawn_str *null_test_str_from_cstr(const char *c);
dawn_bytes *null_test_bytes_copy(const void *p, int64_t n);
dawn_adt *null_test_err(const char *k, const char *m);
bool null_test_is_ok(const dawn_adt *r);
bool null_test_is_some(const dawn_adt *o);
void *null_test_payload(const dawn_adt *a);
const dawn_str *null_test_err_kind(const dawn_adt *r);
const dawn_str *null_test_err_message(const dawn_adt *r);
int64_t null_test_peek_int(const void *p);
bool null_test_peek_bool(const void *p);
double null_test_peek_float(const void *p);
_Noreturn void null_test_panic(const char *m);

static int failed;

#define CHECK(c)                                                       \
  do {                                                                 \
    if (!(c)) {                                                        \
      fprintf(stderr, "null_safety failed (line %d): %s\n", __LINE__, #c); \
      failed = 1;                                                      \
    }                                                                  \
  } while (0)

int main(int argc, char **argv) {
  dawn_rt_init(argc, argv);
  if (argc == 2 && strcmp(argv[1], "--panic-null") == 0) {
    null_test_panic(NULL);
    return 0;
  }

  /* String and bytes readers on NULL */
  CHECK(null_test_str_len(NULL) == 0);
  CHECK(null_test_str_data(NULL) == NULL);
  CHECK(null_test_cstr(NULL) == NULL);
  CHECK(null_test_bytes_len(NULL) == 0);
  CHECK(null_test_bytes_data(NULL) == NULL);

  /* Constructors on NULL / non-positive lengths must return valid empty owned values */
  dawn_str *s1 = null_test_str_copy(NULL, 5);
  CHECK(s1 != NULL && s1->len == 0 && s1->p[0] == '\0');
  dawn_drop(s1);

  dawn_str *s2 = null_test_str_copy("abc", -3);
  CHECK(s2 != NULL && s2->len == 0 && s2->p[0] == '\0');
  dawn_drop(s2);

  dawn_str *s3 = null_test_str_from_cstr(NULL);
  CHECK(s3 != NULL && s3->len == 0 && s3->p[0] == '\0');
  dawn_drop(s3);

  dawn_bytes *b1 = null_test_bytes_copy(NULL, 8);
  CHECK(b1 != NULL && b1->len == 0);
  dawn_drop(b1);

  dawn_bytes *b2 = null_test_bytes_copy("abc", -1);
  CHECK(b2 != NULL && b2->len == 0);
  dawn_drop(b2);

  /* dawn_ffi_err on NULL kind / NULL message */
  dawn_adt *e1 = null_test_err(NULL, NULL);
  CHECK(e1 != NULL && e1->tag == DAWN_TAG_ERR);
  const dawn_str *k1 = null_test_err_kind(e1);
  const dawn_str *m1 = null_test_err_message(e1);
  CHECK(k1 != NULL && k1->len == 0);
  CHECK(m1 != NULL && m1->len == 0);
  dawn_drop(e1);

  dawn_adt *e2 = null_test_err("pkg.err", NULL);
  const dawn_str *k2 = null_test_err_kind(e2);
  const dawn_str *m2 = null_test_err_message(e2);
  CHECK(k2 != NULL && k2->len == 7 && memcmp(k2->p, "pkg.err", 7) == 0);
  CHECK(m2 != NULL && m2->len == 0);
  dawn_drop(e2);

  /* ADT predicates, payload, err readers, and scalar peeks on NULL / mismatched tags */
  CHECK(!null_test_is_ok(NULL));
  CHECK(!null_test_is_some(NULL));
  CHECK(null_test_payload(NULL) == NULL);
  CHECK(null_test_err_kind(NULL) == NULL);
  CHECK(null_test_err_message(NULL) == NULL);

  dawn_adt *none = dawn_none();
  CHECK(!null_test_is_some(none));
  CHECK(null_test_payload(none) == NULL);
  CHECK(null_test_err_kind(none) == NULL);
  CHECK(null_test_err_message(none) == NULL);
  dawn_drop(none);

  dawn_adt *ok = dawn_adt_new(DAWN_TAG_OK, 1, DAWN_MASK_ONE_BOXED);
  ok->fields[0].p = dawn_box_int(42);
  CHECK(null_test_is_ok(ok));
  CHECK(null_test_err_kind(ok) == NULL);
  CHECK(null_test_err_message(ok) == NULL);
  dawn_drop(ok);

  CHECK(null_test_peek_int(NULL) == 0);
  CHECK(!null_test_peek_bool(NULL));
  CHECK(null_test_peek_float(NULL) == 0.0);

  return failed;
}

#endif
