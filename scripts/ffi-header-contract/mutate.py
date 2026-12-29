#!/usr/bin/env python3
"""Break one rule of dawn_ffi.h / its dawn_rt.c implementation in a copy of the tree.

    scripts/ffi-header-contract/mutate.py <mutation> <tree-root>

run.sh applies one mutation to a private copy of runtime/c and requires the
contract to go red for it. The anchors live here, in the registry shape
mutation-anchor-preflight.py discovers, so they have two consumers: run.sh
applies them, and the preflight proves each exactly-once against the checkout
before anything is built.

What each one breaks, and what must see it:

  abi-mismatch      the ABI number moves; the stub still asks for the old one,
                    so its compile must fail
  cstr-truncates    a string with an embedded NUL is handed to the library as
                    the C string up to the NUL instead of being refused
  err-mask-short    the ForeignError the runtime builds hides two of its three
                    reference fields from the drop: leaked, and the mask is
                    not the runtime's
  bytes-cut-at-nul  bytes copied from C stop at the first zero byte
  fence-open        dawn_ffi.h re-includes dawn_rt.h, so fault_stub.c and all
                    layout/symbol leak probes in layout_leak_stub.c compile
                    (proving their red under the real header was opaque
                    encapsulation rather than unrelated syntax mistakes)
"""

from pathlib import Path
import sys

H = "runtime/c/dawn_ffi.h"
C = "runtime/c/dawn_rt.c"

MUTATIONS = {
    "abi-mismatch": ((
        H,
        "#define DAWN_FFI_ABI 1\n",
        "#define DAWN_FFI_ABI 2\n",
    ),),
    "cstr-truncates": ((
        C,
        "  if (s->len > 0 && memchr(s->p, 0, (size_t)s->len) != NULL) {\n    return NULL;\n  }\n",
        "",
    ),),
    "err-mask-short": ((
        C,
        "  dawn_adt *e = dawn_adt_new(DAWN_TAG_FOREIGN_ERROR, 3, DAWN_MASK_THREE_BOXED);\n"
        "  e->fields[0].p = dawn_str_copy(k, (int64_t)strlen(k));\n",
        "  dawn_adt *e = dawn_adt_new(DAWN_TAG_FOREIGN_ERROR, 3, DAWN_MASK_ONE_BOXED);\n"
        "  e->fields[0].p = dawn_str_copy(k, (int64_t)strlen(k));\n",
    ),),
    "bytes-cut-at-nul": ((
        C,
        "  int64_t copy_n = n;\n"
        "  unsigned char *buf = (unsigned char *)dawn_alloc((size_t)copy_n + 1);\n",
        "  const void *nul = memchr(p, 0, (size_t)n);\n"
        "  int64_t copy_n = nul ? (int64_t)((const char *)nul - (const char *)p) : n;\n"
        "  unsigned char *buf = (unsigned char *)dawn_alloc((size_t)copy_n + 1);\n",
    ),),
    "fence-open": ((
        H,
        "#include <stdint.h>\n",
        "#include <stdint.h>\n#include \"dawn_rt.h\"\n",
    ),),
}


def main() -> None:
    if len(sys.argv) != 3:
        raise SystemExit("usage: mutate.py <mutation> <tree-root>")
    mutation, root = sys.argv[1], Path(sys.argv[2])
    if mutation not in MUTATIONS:
        raise SystemExit(f"unknown mutation: {mutation}")
    for rel, old, new in MUTATIONS[mutation]:
        path = root / rel
        text = path.read_text()
        count = text.count(old)
        if count != 1:
            raise SystemExit(f"{mutation}: mutation anchor in {rel} is not unique "
                             f"({count} matches)")
        path.write_text(text.replace(old, new))


if __name__ == "__main__":
    main()
