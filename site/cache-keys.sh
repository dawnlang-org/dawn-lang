#!/usr/bin/env bash
# Preparation only: never sourced or run by site/build.sh.
# Prints the one cache key CI's actions/cache uses for the site's native
# binaries, as a `native=<value>` line (append to $GITHUB_OUTPUT). The cache
# holds the directory site/build/native: dawnc built from HEAD plus every
# program in site/native-progs.txt (the generator, the search probe, and
# whatever is listed there later).
#
# The key is a sha256 over:
#   - the dawnc stamp and full host-bound compilation identity
#     (site/native_tool.py capture --full: compilation_without_toolchain_sha256,
#     compilation_sha256 including toolchain_sha256, and development_cc, so two
#     runners with different C toolchains never collide on one primary cache key
#     and force a cold prepare rebuild on every run),
#   - the preparation recipe digest (site/inputs.py recipe-sha, single source of
#     truth over site/inputs.py RECIPE so any recipe edit that makes
#     site/prepare.sh rebuild the tool also moves the primary key and allows
#     actions/cache to save the refreshed directory), and
#   - each program's site_prog_key, from the same functions site/build.sh uses
#     to decide whether its local copy is current (site/dawnc.sh).
# Any change to the native build closure, the host C toolchain, the preparation
# recipe, or a *.dawn / dawn.toml of a program or its path dependencies moves
# the key. On an exact miss the workflow restores the newest older cache by
# prefix, and the script then keeps what its own stored keys still match and
# rebuilds the rest; so a stale restore can only save time. Needs python3 and
# git, not ./bin/dawn (D12-3 K5); builds nothing.
set -euo pipefail
cd "$(dirname "$0")/.."
. site/dawnc.sh
_site_capture_lines="$(python3 -B site/native_tool.py capture --full | python3 -B -c '
import json, sys
d = json.load(sys.stdin)
print(d["compilation_without_toolchain_sha256"])
print(d["compilation_sha256"], str(bool(d["development_cc"])).lower())
')"
_SITE_DAWNC_STAMP_CACHE="${_site_capture_lines%%$'\n'*}"
_site_tool_full_key="${_site_capture_lines#*$'\n'}"
printf 'native=%s\n' "$({ printf '%s\n' "$_SITE_DAWNC_STAMP_CACHE" "$_site_tool_full_key"; python3 -B site/inputs.py recipe-sha; site_prog_keys; } | sha256sum | cut -d' ' -f1)"
