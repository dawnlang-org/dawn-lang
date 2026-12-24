# diff

Pure-Dawn, zero-dependency line-level diffing, Unified Diff parsing/patching, and three-way text merging (`diff3`) across Native, JVM, and WASI.

## Overview

`diff/diff` provides deterministic, stack-safe text diff and merge primitives:

- **Myers & Patience Diff**: `diff_myers` (exact shortest edit script in `O((N + M) D)`), `diff_patience` (unique-line LIS anchor partitioning + Myers gap fill), and `diff_stats`.
- **Unified Diff Codec & Patch Applier**: `make_unified_patch`, `format_unified_patch`, fail-closed `parse_unified_patch` (strict hunk count verification and `\ No newline at end of file` support), context-checked `apply_patch`, and invertible `reverse_patch`.
- **Three-Way Merge (`diff3`)**: `merge3` with automatic non-overlapping merge, convergent identical-edit detection, and standard `<<<<<<<` / `=======` / `>>>>>>>` conflict markers.

## Example

```dawn
use diff/diff

let patch = diff.make_unified_patch("a\nb\n", "a\nc\n", "a.txt", "b.txt", 3)
let applied = diff.apply_patch("a\nb\n", patch).expect("clean patch")
```
