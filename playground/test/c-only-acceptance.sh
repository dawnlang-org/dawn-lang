#!/usr/bin/env bash
# Native Playground C and Core IR matrix gate. Modes 0..4 and all are manual
# latency sampling helpers, not per-push speed ratchets.
set -euo pipefail

unset DAWN_SEED_CHAIN DAWN_SEED
cd "$(dirname "$0")/../.."
ROOT="$PWD"
MODE=${1:-matrix}
case "$MODE" in matrix|all|0|1|2|3|4) ;; *) echo 'usage: c-only-acceptance.sh matrix|0|1|2|3|4|all' >&2; exit 2;; esac
DAWNC=${PLAY_TEST_DAWNC:-${DAWNC_BIN:-}}
if [ -n "$DAWNC" ]; then
  case "$DAWNC" in /*) ;; *) DAWNC="$ROOT/$DAWNC";; esac
  DAWNC=$(python3 -I -B "$ROOT/scripts/native_driver_contract.py" "$DAWNC") || exit 2
fi
W=$(mktemp -d)
trap 'rm -rf "${W:?}"' EXIT
mkdir -p "$W/work" "$W/slots"
export PLAY_UNSAFE_LOCAL=1 PLAY_WORK_ROOT="$W/work" PLAY_SLOT_DIR="$W/slots"
export PLAY_PACKAGES="$ROOT/packages" PLAY_COMPILE_TIMEOUT=60 PLAY_TIMEOUT=10
if [ -z "$DAWNC" ]; then
  if [ -x "$ROOT/dawnc-linux-x86_64" ]; then
    DAWNC="$ROOT/dawnc-linux-x86_64"
  else
    DAWNC=$(bash -euc '. site/dawnc.sh; site_dawnc' 2>/dev/null || true)
    [ -n "$DAWNC" ] && case "$DAWNC" in /*) ;; *) DAWNC="$ROOT/$DAWNC";; esac
  fi
  [ -n "$DAWNC" ] || { echo "FAIL: set PLAY_TEST_DAWNC or run site/prepare.sh first" >&2; exit 1; }
  DAWNC=$(python3 -I -B "$ROOT/scripts/native_driver_contract.py" "$DAWNC") || exit 2
fi
PLAY_TOOLCHAIN_ID=$("$DAWNC" --version | tail -n 1 | sed -e 's/^dawnc //' -e 's/ (native)//')
export PLAY_TOOLCHAIN_ID
export DAWNC_BIN="$DAWNC"
JAVA_HOME=/nonexistent "$DAWNC" build playground -o "$W/dawn-play"
JAVA_HOME=/nonexistent python3 -I -B playground/test/c-only-matrix.py "$W/dawn-play" "$DAWNC" "$MODE"
