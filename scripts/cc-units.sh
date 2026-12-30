#!/usr/bin/env bash
# Compile the translation units `__emitc --split` / `dawnc emitc --split`
# wrote, in parallel, and link them with the runtime into one native binary
# (docs/c-tu-split-design.md, knife 2).
#
# Why a script of its own rather than an `xargs` line in each caller: five
# places build the native driver from nmain.dawn (native-fixpoint, the
# release artifact, native-selfhost-tests, the wasm-target job and the wasm
# harnesses' fallback), and the one thing they must agree on is the flag row.
# Before the split it was one `cc` line copied five times, and copying it was
# harmless because a copy was the whole recipe; with a parallel compile and a
# separate link, a copy that drifted on one flag would build a different
# compiler in one gate only.
#
# Why not inside dawnc: `dawnc build` drives cc through `io.run`, which waits
# for each process before starting the next (Proc has no spawn/wait yet,
# ruling 4.f), so the driver compiles the same units in one cc command, one
# after another. The scripts are where the parallelism is available today.
#
# Two properties the callers rely on:
#
#   - the link order is fixed: the units by name (tu00.c, tu01.c, ...), then
#     the runtime, then any extra C file in the order given. Never completion
#     order, which is what keeps two links of the same units byte-identical
#     (release-native.sh compares two) whatever finished compiling first.
#   - the compile order is not: the largest file starts first, so the longest
#     compile is not the last one started. Without LTO the objects, and so the
#     binary, do not depend on it or on the job count (design §4.4).
#
# The reference-count fast paths are not inlined unless asked (--inline-rc =
# -DDAWN_RT_INLINE_RC). Every CI job that builds the compiler goes through this
# script, and the define costs the C compiler about 80% more CPU for a binary
# that is only run to be tested (docs/native-inline-design.md section 10);
# release-native.sh, whose binary users run, passes it.
#
#   scripts/cc-units.sh [--qualification] [--static] [--inline-rc] [--cc-family clang|gcc] [--runtime DIR] -o OUT UNITS_DIR [EXTRA.c ...]
#
# UNITS_DIR holds dawn_prog.h and tu*.c, or a single main.c for a text with
# no unit markers. CC picks the compiler (default cc), CC_JOBS the number of
# compiles at once (default: every core). Clang-only warning and sysroot flags
# (`-Wno-parentheses-equality`, `--gcc-install-dir=...`) are applied only for
# clang; shared safety and determinism flags stay identical across clang and gcc.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)

static=()
inline=()
qualification=()
cc_family=""
# The qualification snapshot contains GCC 13. Clang otherwise chooses a newer
# installed GCC on hosted runners. Keep selection and the probe's flag query
# here so compilation, linking and identity checks cannot drift apart.
qualification_flags=(--gcc-install-dir=/usr/lib/gcc/x86_64-linux-gnu/13)
out=
depfiles=
runtime="$root/runtime/c"
while [ $# -gt 0 ]; do
  case $1 in
    --print-qualification-flags) printf '%s\n' "${qualification_flags[@]}"; exit 0 ;;
    --qualification) qualification=("${qualification_flags[@]}"); shift ;;
    --static) static=(-static); shift ;;
    --inline-rc) inline=(-DDAWN_RT_INLINE_RC); shift ;;
    --cc-family)
      cc_family=${2:?--cc-family needs clang or gcc}
      shift 2
      ;;
    --cc-family=*)
      cc_family=${1#--cc-family=}
      shift
      ;;
    --runtime) runtime=${2:?--runtime needs a directory}; shift 2 ;;
    --depfiles) depfiles=${2:?--depfiles needs a directory}; mkdir -p "$depfiles"; shift 2 ;;
    -o) out=$2; shift 2 ;;
    *) break ;;
  esac
done
if [ -z "$out" ] || [ $# -lt 1 ]; then
  echo "usage: $0 [--qualification] [--static] [--inline-rc] [--cc-family clang|gcc] [--runtime DIR] -o OUT UNITS_DIR [EXTRA.c ...]" >&2
  exit 2
fi
units=$1
shift

if [ ! -d "$runtime" ] || [ ! -f "$runtime/dawn_rt.c" ] || [ ! -f "$runtime/dawn_rt.h" ]; then
  echo "FAIL: runtime-input: --runtime must contain dawn_rt.c and dawn_rt.h" >&2
  exit 2
fi

cc_bin="${CC:-cc}"
detect_cc_family() {
  local bin="$1"
  local resolved real_path base real_base magic ver_line
  resolved=$(command -v "$bin" 2>/dev/null || printf '%s' "$bin")
  if command -v readlink >/dev/null 2>&1; then
    real_path=$(readlink -f "$resolved" 2>/dev/null || printf '%s' "$resolved")
  else
    real_path="$resolved"
  fi
  base="${bin##*/}"
  base="${base,,}"
  real_base="${real_path##*/}"
  real_base="${real_base,,}"
  # Dry-run stub used by minimal-PATH recipe checks (e.g. CC=/usr/bin/true).
  if [ "$base" = true ] || [ "$real_base" = true ]; then
    printf 'clang\n'
    return 0
  fi
  # Mock compiler wrappers in contract tests (e.g. fixture-cc, fp-contract cc)
  # log every invocation and do not implement `--version`. Keep `#!` wrappers
  # probe-free: match explicit `gcc`/`clang` names and keep historical clang
  # defaults for generic wrappers.
  magic=""
  if [ -r "$real_path" ]; then
    LC_ALL=C IFS= read -r -n 2 magic <"$real_path" 2>/dev/null || magic=""
  fi
  if [ "$magic" = '#!' ]; then
    case "$base" in
      *gcc*) printf 'gcc\n'; return 0 ;;
      *clang*) printf 'clang\n'; return 0 ;;
      *) printf 'clang\n'; return 0 ;;
    esac
  fi
  ver_line=""
  LC_ALL=C IFS= read -r ver_line < <("$bin" --version 2>&1 || true)
  ver_line="${ver_line,,}"
  case "$ver_line" in
    *clang*) printf 'clang\n'; return 0 ;;
    *gcc*) printf 'gcc\n'; return 0 ;;
  esac
  case "$real_base" in
    *clang*) printf 'clang\n'; return 0 ;;
    *gcc*) printf 'gcc\n'; return 0 ;;
  esac
  echo "FAIL: cc-family: unsupported C compiler family for $bin" >&2
  return 2
}

if [ -n "$cc_family" ]; then
  case "$cc_family" in
    clang|gcc) ;;
    *) echo "FAIL: cc-family: expected clang or gcc, got '$cc_family'" >&2; exit 2 ;;
  esac
else
  cc_family=$(detect_cc_family "$cc_bin")
fi

family_flags=()
qual_flags=()
if [ "$cc_family" = clang ]; then
  family_flags=(-Wno-parentheses-equality)
  qual_flags=("${qualification[@]+"${qualification[@]}"}")
fi

jobs="${CC_JOBS:-$(nproc 2>/dev/null || echo 4)}"
ccflags=(-std=c11 "${family_flags[@]+"${family_flags[@]}"}" -O2 -fwrapv -fexceptions -fno-strict-aliasing -ffp-contract=off -pthread "${qual_flags[@]+"${qual_flags[@]}"}" "${inline[@]+"${inline[@]}"}" -I "$runtime")

srcs=()
while IFS= read -r f; do srcs+=("$f"); done < <(find "$units" -maxdepth 1 -name 'tu*.c' | LC_ALL=C sort)
if [ ${#srcs[@]} -eq 0 ]; then
  if [ -f "$units/main.c" ]; then
    srcs=("$units/main.c")
  else
    echo "FAIL: $units holds no translation unit (tu*.c or main.c)" >&2
    exit 1
  fi
fi
unit_srcs=("${srcs[@]}")
srcs+=("$runtime/dawn_rt.c")
if grep -q -E 'dawn_rt_net_register|dawn_io_net_' "${unit_srcs[@]}"; then
  net_rt="$runtime/dawn_rt_net_linux.c"
  if [ "$(uname -s)" = Darwin ] && [ -f "$runtime/dawn_rt_net_kqueue.c" ]; then
    net_rt="$runtime/dawn_rt_net_kqueue.c"
  fi
  if [ -f "$net_rt" ]; then
    srcs+=("$net_rt")
  fi
fi
if [ -f "$runtime/dawn_rt_domain.c" ] && grep -q -E 'dawn_io_domain_|dawn_io_tchan_|dawn_io_shared_|dawn_shared_' "${unit_srcs[@]}"; then
  srcs+=("$runtime/dawn_rt_domain.c")
fi
srcs+=("$@")

objdir=$(mktemp -d "${TMPDIR:-/tmp}/cc-units.XXXXXX")
trap 'rm -rf "$objdir"' EXIT

# `size src obj` rows, largest first, then handed to xargs two at a time
objs=()
list="$objdir/list"
: > "$list.unsorted"
i=0
for src in "${srcs[@]}"; do
  obj="$objdir/$(printf '%03d' "$i").o"
  objs+=("$obj")
  printf '%s\t%s\t%s\n' "$(wc -c < "$src" | tr -d ' ')" "$src" "$obj" >> "$list.unsorted"
  i=$((i + 1))
done
sort -t "$(printf '\t')" -k1,1nr "$list.unsorted" | cut -f2,3 | tr '\t' '\n' > "$list"

# xargs appends each pair after the fixed compiler row, so the last two
# arguments are the source and the object. It exits non-zero when any compile
# failed, and cc has already said why on stderr; the script stops there,
# before a link of half the units.
xargs -d '\n' -n 2 -P "$jobs" bash -c \
  'depdir=$1; shift; n=$#; obj=${!n}; deps=();
   if [ -n "$depdir" ]; then deps=(-MD -MF "$depdir/${obj##*/}.d" -MT dawn-native-deps); fi
   exec "${@:1:n-2}" "${deps[@]}" -c "${@:n-1:1}" -o "$obj"' _ "$depfiles" "$cc_bin" "${ccflags[@]}" < "$list" \
  || { echo "FAIL: compiling the units in $units" >&2; exit 1; }

"$cc_bin" "${ccflags[@]}" "${static[@]}" -o "$out" "${objs[@]}" -lm
