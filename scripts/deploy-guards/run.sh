#!/usr/bin/env bash
# The refusals in site/redeploy.sh and playground/deploy/redeploy.sh, driven
# against the cases they exist to refuse, without touching a server.
#
#   ./scripts/deploy-guards/run.sh              # every case, then every mutant
#   ./scripts/deploy-guards/run.sh --no-mutants # cases only
#
# A deploy guard is invisible when it works: the run that should have been
# refused is the one that ships the wrong commit, and a green deploy and an
# unguarded deploy print the same thing. So each case here is a deploy that
# must stop, with the evidence that it stopped for the stated reason (the
# refusal text) and before the step it protects (no rsync or ssh in the call
# log). The controls matter as much: a script that refuses everything passes
# every refusal case, so the green runs must reach rsync and exit 0.
#
# How it stays offline. Both scripts resolve their repo from their own
# location, so each case builds a throwaway git checkout holding a copy of the
# real script plus stubs for what it calls (bin/dawn, site/build.sh, a
# "native" binary); ssh, rsync, scp, curl and sudo are PATH shims that only
# append to a call log (and fail on demand, by pattern, to stand in for a
# server that lacks something). The environment is cleared per run, so a
# DEPLOY_USER or DAWN_* in the caller's shell cannot leak in.
#
# Mutants. For each refusal case a mutant removes exactly the guard it covers
# (a literal substitution in the script copy; one that matches nothing is an
# error, so a reworded guard cannot quietly void its mutant) and the same case
# must then FAIL. That is the negative control: the case is shown to be able
# to see the guard go.
#
# The two scripts repeat the commit check verbatim on purpose: each must be
# runnable alone from a checkout, and a sourced helper would put a third file
# between the guard and the thing it guards. They are tested by the same case
# shapes instead.
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/deploy-guards.XXXXXX")"
trap 'rm -rf "$work"' EXIT

shims="$work/shims"
java_sentinels="$work/java-sentinels"
mkdir -p "$shims" "$java_sentinels/bin" "$work/home"
for t in java javac javap jar jshell; do
  cat >"$java_sentinels/bin/$t" <<'SH'
#!/bin/sh
printf '%s %s\n' "$0" "$*" >>"$STUB_LOG.java"
exit 97
SH
  chmod +x "$java_sentinels/bin/$t"
done
for t in ssh rsync scp curl sudo; do
  cat >"$shims/$t" <<'SH'
#!/bin/sh
printf '%s %s\n' "$(basename "$0")" "$*" >>"$STUB_LOG"
if [ -n "${SSH_FAIL:-}" ] && printf '%s' "$*" | grep -q -- "$SSH_FAIL"; then
  exit 1
fi
# The routing read (redeploy.sh REMOTE_ROUTING, marked by `: nginx-routing`)
# gets what the stubbed server's nginx would print: $STUB_ROUTING is the
# proxy_pass target of its /api/run location, or unset when it has none.
if [ "$(basename "$0")" = ssh ] && [ -n "${STUB_ROUTING:-}" ] &&
    printf '%s' "$*" | grep -q -- ': nginx-routing'; then
  printf '%s\n' "$STUB_ROUTING"
fi
exit 0
SH
  chmod +x "$shims/$t"
done

NOMUT=0
[ "${1:-}" = "--no-mutants" ] && NOMUT=1

fail=0
ok() { echo "PASS  $1"; }
bad() { echo "FAIL: $1" >&2; fail=1; }

# --- a throwaway checkout ---------------------------------------------------
# mkrepo <site|play|backup>: sets R. $MUT, if set, is "from=>to" applied once.
n=0
mkrepo() {
  n=$((n + 1))
  R="$work/r$n"
  mkdir -p "$R/site" "$R/scripts" "$R/bin" "$R/selfhost/src" "$R/playground/deploy"
  cp "$root/scripts/repo.env" "$root/scripts/deploy-backup.sh" "$R/scripts/"
  cp "$root/site/redeploy.sh" "$R/site/redeploy.sh"
  cp "$root/playground/deploy/redeploy.sh" "$R/playground/deploy/redeploy.sh"
  # The CDN helper: check-cf and plan are the real ones (no network); purge
  # and verify talk to Cloudflare and the public origin, so they are logged
  # and fail on demand ($CDN_FAIL names the subcommand). The helper's own
  # cases, network parts against a local mock, are c_cdn_self_test below.
  cp "$root/scripts/site-cdn.py" "$R/scripts/site-cdn-real.py"
  cat >"$R/scripts/site-cdn.py" <<'PY_STUB'
import os, subprocess, sys
cmd = sys.argv[1] if len(sys.argv) > 1 else ""
with open(os.environ["STUB_LOG"], "a") as log:
    log.write("site-cdn " + " ".join(sys.argv[1:]) + "\n")
if cmd in ("check-cf", "plan"):
    real = os.path.join(os.path.dirname(os.path.abspath(__file__)), "site-cdn-real.py")
    sys.exit(subprocess.call([sys.executable, "-B", real] + sys.argv[1:]))
if os.environ.get("CDN_FAIL") == cmd:
    print("stub: " + cmd + " failed", file=sys.stderr)
    sys.exit(1)
PY_STUB
  if [ -n "${MUT:-}" ]; then
    local f="$R/site/redeploy.sh"
    [ "$1" = play ] && f="$R/playground/deploy/redeploy.sh"
    [ "$1" = backup ] && f="$R/scripts/deploy-backup.sh"
    local from="${MUT%%=>*}" to="${MUT#*=>}" body new
    body="$(cat "$f"; printf x)"; body="${body%x}"
    new="${body/"$from"/"$to"}"
    if [ "$new" = "$body" ]; then
      echo "error: mutant '$from' matches nothing in $f" >&2
      exit 2
    fi
    printf '%s' "$new" >"$f"
  fi
  printf '#!/bin/sh\necho "dawn 9.9.9 b1:aaaaaaaaaaaa (selfhost)"\n' >"$R/bin/dawn"
  # Artifact identity behavior is tested against the real preflight verifier
  # separately. Here only the deploy ordering and native-only environment matter.
  cat >"$R/playground/deploy/preflight.py" <<'PY_STUB'
import os
assert 'DAWN_SEED_CHAIN' not in os.environ, os.environ.get('DAWN_SEED_CHAIN')
PY_STUB
  printf 'pub const VERSION: String = "9.9.9"\n' >"$R/selfhost/src/version.dawn"
  cat >"$R/site/build.sh" <<'SH'
#!/bin/sh
# Stub generator. BUILD_MODE picks what it leaves behind.
# The pause keeps the files newer than the deploy's stamp even on a clock that
# ticks coarsely (a build that finishes in the stamp's own tick is not newer).
sleep 0.05
echo build >>"$STUB_LOG"
echo "$DAWN_WASM_CC" >"$STUB_LOG.cc"
printf '%s' "${DAWN_SEED_CHAIN+set:$DAWN_SEED_CHAIN}" >"$STUB_LOG.chain"
mkdir -p site/build/tea site/dist/assets site/dist/zh
magic() { printf '\000asm\001\000\000\000' >"$1"; }
for name in counter todo search; do
  case "$BUILD_MODE:$name" in
    stale:counter) magic site/dist/assets/tea-$name.wasm ;; # leave the old build/ file
    missing:todo) magic site/build/tea/$name.wasm ;;   # dist copy never written
    placeholder:search) echo "wasm unavailable" >site/build/tea/$name.wasm
                        magic site/dist/assets/tea-$name.wasm ;;
    *) magic site/build/tea/$name.wasm; magic site/dist/assets/tea-$name.wasm ;;
  esac
done
o="$DAWN_SITE_PLAY_ORIGIN"
extra=""
if [ -n "${DAWN_SITE_PLAY_ORIGINS:-}" ]; then
  eps=""
  rest="${DAWN_SITE_PLAY_ORIGINS},"
  while [ -n "$rest" ]; do
    p="${rest%%,*}"; rest="${rest#*,}"
    p="$(printf '%s' "$p" | tr -d ' ')"
    eps="${eps:+${eps} }${p}/api/run"
  done
  ver="9.9.9"
  [ "$BUILD_MODE" = badendpoints ] && eps="https://wrong.example.test/api/run"
  [ "$BUILD_MODE" = badversion ] && ver="0.0.0"
  extra=" data-endpoints=\"$eps\" data-version=\"$ver\""
fi
echo "<div data-endpoint=\"$o/api/run\"$extra></div>" >site/dist/playground.html
if [ "$BUILD_MODE" = badpage ]; then o=https://elsewhere.test; fi
echo "<div data-endpoint=\"$o/api/run\"$extra></div>" >site/dist/zh/playground.html
SH
  chmod +x "$R/bin/dawn" "$R/site/build.sh"
  git -C "$R" init -q
  git -C "$R" config gc.auto 0
  git -C "$R" -c user.name=t -c user.email=t@t -c commit.gpgsign=false \
    -c core.hooksPath=/dev/null add -A
  git -C "$R" -c user.name=t -c user.email=t@t -c commit.gpgsign=false \
    -c core.hooksPath=/dev/null commit -q -m fixture
  HEAD_SHA="$(git -C "$R" rev-parse HEAD)"
}

# mknative <path> <version line> <health body>
mknative() {
  cat >"$1" <<SH
#!/bin/sh
case "\$1" in
  version|--version) echo '$2' ;;
  serve) cat >/dev/null; printf 'HTTP/1.1 200 OK\r\n\r\n%s' '$3' ;;
esac
SH
  chmod +x "$1"
}

# deploy <site|play> [env args...]: run the copy in $R with a cleared
# environment plus a good baseline; later args (VAR=x, -u VAR) win.
OUT="$work/out"; ERR="$work/err"; LOG="$work/log"
deploy() {
  local kind="$1"; shift
  : >"$LOG"; rm -f "$LOG.cc" "$LOG.chain" "$LOG.java"
  local script="$R/site/redeploy.sh"
  [ "$kind" = play ] && script="$R/playground/deploy/redeploy.sh"
  env -i PATH="$shims:/usr/bin:/bin" HOME="$work/home" STUB_LOG="$LOG" \
    DEPLOY_USER=u DEPLOY_HOST=origin.example.test DAWN_DEPLOY_COMMIT="$HEAD_SHA" \
    DAWN_SITE_PLAY_ORIGIN=https://play.example.test DAWN_SITE_CDN=none BUILD_MODE=ok \
    DAWN_NATIVE_BIN="$work/dawnc" DAWN_PLAY_NATIVE_BIN="$work/dawn-play" \
    env "$@" bash "$script" >"$OUT" 2>"$ERR"
  RC=$?
}

# refused <stderr pattern> <call-log pattern that must NOT appear>
refused() {
  [ "$RC" -ne 0 ] || { echo "  exit 0, wanted a refusal" >&2; return 1; }
  grep -Eq -- "$1" "$ERR" || { echo "  stderr lacks /$1/: $(head -c 300 "$ERR")" >&2; return 1; }
  if grep -Eq -- "$2" "$LOG"; then
    echo "  step ran that the guard protects: $(grep -E -- "$2" "$LOG" | head -1)" >&2
    return 1
  fi
}
shipped() { # exit 0, reached rsync, printed the closing line
  [ "$RC" -eq 0 ] && grep -q '^rsync' "$LOG" && grep -q '=== done ===' "$OUT"
}
GOODNATIVE() {
  mknative "$work/dawnc" 'dawnc 9.9.9 (native) b1:0123456789ab' x
  mknative "$work/dawn-play" x '{"ok":true,"version":"9.9.9"}'
}
NOSHIP='^(rsync|ssh)'
NOBUILD='^(build|rsync|ssh)'
OTHER=0123456789012345678901234567890123456789

# --- cases: each returns 0 when the script behaved ---------------------------
c_s_commit_unset()   { mkrepo site; deploy site -u DAWN_DEPLOY_COMMIT; refused 'DAWN_DEPLOY_COMMIT must be the full 40-hex' "$NOBUILD"; }
c_s_commit_short()   { mkrepo site; deploy site DAWN_DEPLOY_COMMIT="${HEAD_SHA:0:12}"; refused 'DAWN_DEPLOY_COMMIT must be the full 40-hex' "$NOBUILD"; }
c_s_commit_other()   { mkrepo site; deploy site DAWN_DEPLOY_COMMIT=$OTHER; refused 'is not the requested commit' "$NOBUILD"; }
c_s_dirty()          { mkrepo site; echo x >>"$R/scripts/repo.env"; deploy site; refused 'uncommitted changes to tracked files' "$NOBUILD"; }
c_s_no_user()        { mkrepo site; deploy site -u DEPLOY_USER; refused 'set DEPLOY_USER' "$NOBUILD"; }
c_s_origin_unset()   { mkrepo site; deploy site -u DAWN_SITE_PLAY_ORIGIN; refused 'DAWN_SITE_PLAY_ORIGIN is unset or empty' "$NOBUILD"; }
c_s_origin_empty()   { mkrepo site; deploy site DAWN_SITE_PLAY_ORIGIN=; refused 'DAWN_SITE_PLAY_ORIGIN is unset or empty' "$NOBUILD"; }
c_s_origin_path()    { mkrepo site; deploy site DAWN_SITE_PLAY_ORIGIN=https://play.example.test/; refused 'not an origin' "$NOBUILD"; }
c_s_origins_bad()    { mkrepo site; deploy site DAWN_SITE_PLAY_ORIGINS='https://a.example.test/api,https://b.example.test'; refused 'DAWN_SITE_PLAY_ORIGINS item .* is not an origin' "$NOBUILD"; }
c_s_origins_empty()  { mkrepo site; deploy site DAWN_SITE_PLAY_ORIGINS='https://a.example.test,'; refused 'contains an empty item' "$NOBUILD"; }
c_s_origins_dup()    { mkrepo site; deploy site DAWN_SITE_PLAY_ORIGINS='https://a.example.test,https://a.example.test'; refused 'contains duplicate origin' "$NOBUILD"; }
c_s_origins_count()  { mkrepo site; deploy site DAWN_SITE_PLAY_ORIGINS='https://a.example.test'; refused 'must name 2 to 4 origins' "$NOBUILD"; }
c_s_origins_page()   { mkrepo site; deploy site DAWN_SITE_PLAY_ORIGINS='https://a.example.test,https://b.example.test' BUILD_MODE=badendpoints; refused 'does not carry data-endpoints=' "$NOSHIP"; }
c_s_origins_ver()    { mkrepo site; deploy site DAWN_SITE_PLAY_ORIGINS='https://a.example.test,https://b.example.test' BUILD_MODE=badversion; refused 'does not carry data-version=' "$NOSHIP"; }
c_s_origins_green()  { mkrepo site; deploy site DAWN_SITE_PLAY_ORIGINS='https://a.example.test, https://b.example.test'; shipped; }
c_s_wasm_missing()   { mkrepo site; deploy site BUILD_MODE=missing; refused 'tea-todo.wasm is missing' "$NOSHIP"; }
c_s_wasm_placeholder() { mkrepo site; deploy site BUILD_MODE=placeholder; refused 'tea/search.wasm is not wasm' "$NOSHIP"; }
c_s_wasm_stale() {
  mkrepo site; mkdir -p "$R/site/build/tea"
  printf '\000asm\001\000\000\000' >"$R/site/build/tea/counter.wasm"
  touch -d '2020-01-01' "$R/site/build/tea/counter.wasm"
  deploy site BUILD_MODE=stale
  refused 'tea/counter.wasm was not rebuilt by this run' "$NOSHIP"
}
c_s_page_origin()    { mkrepo site; deploy site BUILD_MODE=badpage; refused 'zh/playground.html does not carry' "$NOSHIP"; }
c_s_cc_default() {
  mkrepo site; deploy site; shipped || return 1
  [ "$(cat "$LOG.cc")" = clang-20 ] || { echo "  build saw DAWN_WASM_CC=$(cat "$LOG.cc")" >&2; return 1; }
}
c_s_cc_override() {
  mkrepo site; deploy site DAWN_WASM_CC=clang-99; shipped || return 1
  [ "$(cat "$LOG.cc")" = clang-99 ]
}
# Site deployment runs on the native site pipeline (D12-3 / D12-4a): it must
# neither invoke any JDK tool on PATH/JAVA_HOME nor export DAWN_SEED_CHAIN=jar.
c_s_no_java_chain() {
  mkrepo site
  deploy site PATH="$java_sentinels/bin:$shims:/usr/bin:/bin" JAVA_HOME="$java_sentinels"
  shipped && [ ! -s "$LOG.java" ] && [ -z "$(cat "$LOG.chain")" ]
}
c_s_no_java_exec() {
  mkrepo site
  deploy site PATH="$java_sentinels/bin:$shims:/usr/bin:/bin" JAVA_HOME="$java_sentinels"
  shipped && [ ! -s "$LOG.java" ]
}

# The ssh target is named, never derived, and never the site's own host
# (behind the CDN, no ssh); DAWN_SITE_ORIGIN from the environment is what
# that comparison uses.
c_s_host_unset()     { mkrepo site; deploy site -u DEPLOY_HOST; refused 'DEPLOY_HOST is unset or empty' "$NOBUILD"; }
c_s_host_bad()       { mkrepo site; deploy site DEPLOY_HOST=-oProxyCommand=x; refused 'DEPLOY_HOST is not a host name' "$NOBUILD"; }
c_s_host_site() {
  mkrepo site; deploy site DAWN_SITE_ORIGIN=https://site.example.test DEPLOY_HOST=site.example.test
  refused "DEPLOY_HOST is the site's own host" "$NOBUILD"
}
c_s_origin_env() {
  mkrepo site; deploy site DAWN_SITE_ORIGIN=https://site.example.test; shipped &&
    grep -q '^site-cdn verify .*--origin https://site.example.test --play-origin https://play.example.test' "$LOG" &&
    grep -q '^ssh u@origin.example.test ' "$LOG"
}
# The cache in front of the pages is chosen, every time.
c_s_cdn_unset()      { mkrepo site; deploy site -u DAWN_SITE_CDN; refused 'DAWN_SITE_CDN is ""' "$NOBUILD"; }
c_s_cdn_typo()       { mkrepo site; deploy site DAWN_SITE_CDN=cloudfare; refused 'DAWN_SITE_CDN is "cloudfare"' "$NOBUILD"; }
# cloudflare: credentials are checked before anything is built, by the real
# helper, and never printed.
CF_ZONE=0123456789abcdef0123456789abcdef
CF_TOKEN=tok_a1B2c3D4e5F6g7H8i9J0k1L2m3N4
cf_token() { # cf_token <mode>: a token file in $work
  printf '%s\n' "$CF_TOKEN" >"$work/cf-token"; chmod "$1" "$work/cf-token"
}
c_s_cf_no_zone() {
  mkrepo site; cf_token 600
  deploy site DAWN_SITE_CDN=cloudflare DAWN_CF_TOKEN_FILE="$work/cf-token"
  refused 'DAWN_CF_ZONE_ID is unset' "$NOBUILD" && ! grep -q "$CF_TOKEN" "$OUT" "$ERR"
}
c_s_cf_loose_token() {
  mkrepo site; cf_token 644
  deploy site DAWN_SITE_CDN=cloudflare DAWN_CF_ZONE_ID=$CF_ZONE DAWN_CF_TOKEN_FILE="$work/cf-token"
  refused 'readable by group or others' "$NOBUILD" && ! grep -q "$CF_TOKEN" "$OUT" "$ERR"
}
c_s_cf_green() { # purged after the pages are live, before the read-back, values unprinted
  mkrepo site; cf_token 600
  deploy site DAWN_SITE_CDN=cloudflare DAWN_CF_ZONE_ID=$CF_ZONE DAWN_CF_TOKEN_FILE="$work/cf-token"
  shipped || return 1
  local r p v
  r="$(grep -n '^rsync' "$LOG" | tail -1 | cut -d: -f1)"
  p="$(grep -n '^site-cdn purge --urls ' "$LOG" | head -1 | cut -d: -f1)"
  v="$(grep -n '^site-cdn verify ' "$LOG" | head -1 | cut -d: -f1)"
  [ -n "$r" ] && [ -n "$p" ] && [ -n "$v" ] && [ "$r" -lt "$p" ] && [ "$p" -lt "$v" ] &&
    ! grep -q -e "$CF_TOKEN" -e "$CF_ZONE" "$OUT" "$ERR" "$LOG"
}
# A purge or a read-back that fails is a failed deploy: non-zero, no "done",
# and it says the files are live.
not_accepted() {
  [ "$RC" -ne 0 ] && grep -q '^rsync' "$LOG" && grep -q 'release is NOT accepted' "$ERR" &&
    ! grep -q '=== done ===' "$OUT"
}
c_s_cf_purge_fails() {
  mkrepo site; cf_token 600
  deploy site DAWN_SITE_CDN=cloudflare DAWN_CF_ZONE_ID=$CF_ZONE DAWN_CF_TOKEN_FILE="$work/cf-token" CDN_FAIL=purge
  not_accepted
}
c_s_verify_fails()   { mkrepo site; deploy site CDN_FAIL=verify; not_accepted; }
c_s_qiniu_missing()  { mkrepo site; deploy site DAWN_SITE_CDN=qiniu SSH_FAIL='test -f'; refused 'has no ~/qiniu-cdn-domain.py' '^(build|rsync)'; }
c_s_qiniu_purge_fails() { mkrepo site; deploy site DAWN_SITE_CDN=qiniu SSH_FAIL=refresh-dirs; not_accepted; }
c_s_none_green() {
  mkrepo site; deploy site; shipped && grep -q 'DAWN_SITE_CDN=none: no cache to purge' "$OUT" &&
    ! grep -q -e '^site-cdn purge' -e refresh-dirs "$LOG" && grep -q '^site-cdn verify ' "$LOG"
}
# The upload order: new fingerprinted assets, then the pages and the rest,
# then the deletions, and no rsync --delete anywhere.
c_s_upload_order() {
  mkrepo site; deploy site; shipped || return 1
  local h t d
  h="$(grep -n '^rsync .*hashed\.list0' "$LOG" | head -1 | cut -d: -f1)"
  t="$(grep -n '^rsync .*rest\.list0' "$LOG" | head -1 | cut -d: -f1)"
  d="$(grep -n '^ssh .*xargs -0 -r rm -f' "$LOG" | head -1 | cut -d: -f1)"
  [ -n "$h" ] && [ -n "$t" ] && [ -n "$d" ] && [ "$h" -lt "$t" ] && [ "$t" -lt "$d" ] &&
    ! grep -q '^rsync .*--delete' "$LOG" && [ -f "$R/site/dist/.dawn-manifest" ]
}
c_s_read_fails()     { mkrepo site; deploy site SSH_FAIL='find . -type f'; refused 'could not read /var/www/dawnlang/dist' '^rsync'; }
c_cdn_self_test()    { python3 -B "$root/scripts/site-cdn.py" --self-test >"$OUT" 2>&1; }
c_canary_self_test() { python3 -B "$root/playground/deploy/canary-check.py" --self-test >"$OUT" 2>&1; }

c_p_commit_unset()   { mkrepo play; GOODNATIVE; deploy play -u DAWN_DEPLOY_COMMIT; refused 'DAWN_DEPLOY_COMMIT must be the full 40-hex' "$NOSHIP"; }
c_p_commit_other()   { mkrepo play; GOODNATIVE; deploy play DAWN_DEPLOY_COMMIT=$OTHER; refused 'is not the requested commit' "$NOSHIP"; }
c_p_dirty()          { mkrepo play; GOODNATIVE; echo x >>"$R/scripts/repo.env"; deploy play; refused 'uncommitted changes to tracked files' "$NOSHIP"; }
c_p_no_user()        { mkrepo play; GOODNATIVE; deploy play -u DEPLOY_USER; refused 'set DEPLOY_USER' "$NOSHIP"; }
c_p_host_unset()     { mkrepo play; GOODNATIVE; deploy play -u DEPLOY_HOST; refused 'DEPLOY_HOST is unset or empty' "$NOSHIP"; }
c_p_host_site() {
  mkrepo play; GOODNATIVE; deploy play DAWN_SITE_ORIGIN=https://site.example.test DEPLOY_HOST=site.example.test
  refused "DEPLOY_HOST is the site's own host" "$NOSHIP"
}
# The environment wins over scripts/repo.env (the script used to source the
# file over it), and the public API origin is its own setting, apart from
# the ssh target: one script deploys to two servers behind one origin.
c_p_env_wins() {
  mkrepo play; GOODNATIVE; deploy play -u DAWN_SITE_PLAY_ORIGIN DAWN_SITE_ORIGIN=https://site.example.test
  shipped && grep -qF 'verify: curl https://play.site.example.test/api/health' "$OUT"
}
c_p_play_origin() {
  mkrepo play; GOODNATIVE; deploy play DEPLOY_HOST=second.example.test DAWN_SITE_PLAY_ORIGIN=https://api.example.test
  shipped && grep -qF 'verify: curl https://api.example.test/api/health' "$OUT" &&
    grep -q '^ssh u@second.example.test ' "$LOG" && ! grep -q 'api.example.test' "$LOG"
}
c_p_native_missing() { mkrepo play; GOODNATIVE; rm "$work/dawnc"; deploy play; refused 'release-native.sh' "$NOSHIP"; }
c_p_native_version() { mkrepo play; GOODNATIVE; mknative "$work/dawnc" 'dawnc 0.0.1 (native)' x; deploy play; refused 'native artifact says' "$NOSHIP"; }
c_p_native_tail()    { mkrepo play; GOODNATIVE; mknative "$work/dawnc" 'dawnc 9.9.9 (native) b1:zzz' x; deploy play; refused 'native artifact says' "$NOSHIP"; }
c_p_runner_missing() { mkrepo play; GOODNATIVE; rm "$work/dawn-play"; deploy play; refused 'build playground -o dawn-play-linux-x86_64' "$NOSHIP"; }
c_p_runner_health()  { mkrepo play; GOODNATIVE; mknative "$work/dawn-play" x '{"ok":true,"version":"0.0.1"}'; deploy play; refused 'does not answer /health as release 9.9.9' "$NOSHIP"; }
c_p_remote_cmds()    { mkrepo play; GOODNATIVE; deploy play SSH_FAIL='command -v'; refused 'server lacks a command' '^rsync'; }
c_p_no_java_chain() {
  mkrepo play; GOODNATIVE
  deploy play PATH="$java_sentinels/bin:$shims:/usr/bin:/bin" JAVA_HOME="$java_sentinels"
  shipped && [ ! -s "$LOG.java" ]
}
c_p_no_java_exec() {
  mkrepo play; GOODNATIVE
  deploy play PATH="$java_sentinels/bin:$shims:/usr/bin:/bin" JAVA_HOME="$java_sentinels"
  shipped && [ ! -s "$LOG.java" ]
}
# The canary runs before the swap and a failing one stops the deploy there:
# no live binary, compiler, packages, sandbox script, toolchain.env, unit, or
# LSP gateway is touched or restarted.
c_p_canary() {
  mkrepo play; GOODNATIVE; deploy play SSH_FAIL='canary-check'
  refused 'runner canary failed its check; the new binary was not swapped in' '--live' &&
    ! grep -q 'systemctl restart dawn-play-lsp' "$LOG" &&
    ! grep -qE 'rsync .*:/opt/dawn/packages/|mv .*bin/dawnc|mv .*run-sandboxed\.sh|toolchain\.env' "$LOG"
}
# A swap that fails midway or through the socket fails the deploy.
c_p_swap_check() {
  mkrepo play; GOODNATIVE; deploy play SSH_FAIL='--live'
  refused 'new runner swap failed and was rolled back' "$DONECALL"
}
c_p_green() { # canary before swap, and LSP gateway restart + smoke after swap
  mkrepo play; GOODNATIVE; deploy play; shipped || return 1
  local c w r
  c="$(grep -nF -- '--candidate "$B/.dawn-play.next" --previous "$B/dawn-play"' "$LOG" | head -1 | cut -d: -f1)"
  w="$(grep -nF -- 'mv "$B/.dawn-play.next" "$B/dawn-play"' "$LOG" | head -1 | cut -d: -f1)"
  r="$(grep -nF -- '/opt/dawn/playground/deploy/lsp-smoke.py' "$LOG" | tail -1 | cut -d: -f1)"
  [ -n "$c" ] && [ -n "$w" ] && [ -n "$r" ] && [ "$c" -lt "$w" ] && [ "$w" -lt "$r" ]
}
# The sample answers are made after the canary and before the swap, by the
# binary that is about to go live; a sample without an answer stops the deploy
# before the swap, and the check through the socket asks the store for the
# hello sample. A store made after the swap would leave the first requests of
# the new runner uncached, and one that failed quietly would ship the
# regression it exists to prevent.
c_p_warm_order() {
  mkrepo play; GOODNATIVE; deploy play; shipped || return 1
  local c w s
  c="$(grep -nF -- '--candidate "$B/.dawn-play.next" --previous "$B/dawn-play"' "$LOG" | head -1 | cut -d: -f1)"
  w="$(grep -nF -- 'canary-check.py" --warm' "$LOG" | head -1 | cut -d: -f1)"
  s="$(grep -nF -- 'mv "$B/.dawn-play.next" "$B/dawn-play"' "$LOG" | head -1 | cut -d: -f1)"
  [ -n "$c" ] && [ -n "$w" ] && [ -n "$s" ] && [ "$c" -lt "$w" ] && [ "$w" -lt "$s" ]
}
c_p_warm_fails() {
  mkrepo play; GOODNATIVE; deploy play SSH_FAIL='--warm'
  refused 'sample answers could not be warmed; the new binary was not swapped in' '--live'
}
c_p_live_store() {
  mkrepo play; GOODNATIVE; deploy play; shipped &&
    grep -qF -- '--live --toolchain-id "$TOOLCHAIN_ID" --samples /opt/dawn/site/play-ui/samples' "$LOG"
}
c_p_sandbox_staged() {
  mkrepo play; GOODNATIVE; deploy play; shipped || return 1
  local st c w s
  grep -qF -- "rsync -avz --exclude=/run-sandboxed.sh playground/sandbox/" "$LOG" ||
    grep -qF -- "rsync -avz --exclude='/run-sandboxed.sh' playground/sandbox/" "$LOG" || return 1
  ! grep -qE -- '^rsync -avz playground/sandbox/ ' "$LOG" || return 1
  st="$(grep -nF -- 'playground/sandbox/run-sandboxed.sh ' "$LOG" | grep -F '.run-sandboxed.sh.next' | head -1 | cut -d: -f1)"
  c="$(grep -nF -- '--candidate "$B/.dawn-play.next"' "$LOG" | head -1 | cut -d: -f1)"
  w="$(grep -nF -- 'canary-check.py" --warm' "$LOG" | head -1 | cut -d: -f1)"
  s="$(grep -nF -- 'mv "$P/sandbox/.run-sandboxed.sh.next" "$P/sandbox/run-sandboxed.sh"' "$LOG" | head -1 | cut -d: -f1)"
  [ -n "$st" ] && [ -n "$c" ] && [ -n "$w" ] && [ -n "$s" ] &&
    [ "$st" -lt "$c" ] && [ "$c" -lt "$w" ] && [ "$w" -lt "$s" ]
}
c_p_staged_dawnc_packages() {
  mkrepo play; GOODNATIVE; deploy play; shipped || return 1
  # Live dawnc and packages/ must never be overwritten before REMOTE_SWAP.
  ! grep -qE -- '^rsync .*:\/opt\/dawn\/packages\/$' "$LOG" || return 1
  grep -qF -- '.packages.next/' "$LOG" || return 1
  # Verify REMOTE_CANARY and REMOTE_WARM inject staged DAWNC_BIN, PLAY_PACKAGES, PLAY_SANDBOX_SCRIPT.
  local snippet rc_log="$work/staged-env.log"
  for var in REMOTE_CANARY REMOTE_WARM; do
    snippet="$(python3 -c '
import sys
text = open(sys.argv[1]).read()
marker = sys.argv[2] + "=\x27"
a = text.index(marker) + len(marker)
b = text.index("\n\x27\n", a)
print(text[a:b])
' "$R/playground/deploy/redeploy.sh" "$var")"
    : >"$rc_log"
    mkdir -p "$work/warm-stage"
    echo x >"$work/warm-stage/a.json"
    if [ "$var" = REMOTE_CANARY ]; then
      env -i PATH="$shims:/usr/bin:/bin" STUB_LOG="$rc_log" TOOLCHAIN_ID="9.9.9 b1:0123456789ab" ACCEPT_DIFF="" NO_PREVIOUS=1 bash -c "$snippet" || return 1
    else
      grep -qF -- '--set "DAWNC_BIN=$B/.dawnc.next"' <<< "$snippet" &&
        grep -qF -- '--set "PLAY_PACKAGES=$R/.packages.next"' <<< "$snippet" &&
        grep -qF -- '--set "PLAY_SANDBOX_SCRIPT=$P/sandbox/.run-sandboxed.sh.next"' <<< "$snippet" || return 1
      continue
    fi
    grep -qF -- '--set DAWNC_BIN=/opt/dawn/bin/.dawnc.next' "$rc_log" &&
      grep -qF -- '--set PLAY_PACKAGES=/opt/dawn/.packages.next' "$rc_log" &&
      grep -qF -- '--set PLAY_SANDBOX_SCRIPT=/opt/dawn/playground/sandbox/.run-sandboxed.sh.next' "$rc_log" || return 1
  done
}
extract_remote_swap() {
  python3 -c '
import sys
text = open(sys.argv[1]).read()
def grab(name):
    m = name + "=\x27"
    a = text.index(m) + len(m)
    b = text.index("\n\x27\n", a)
    return text[a:b].replace("\x27\\\x27\x27", "\x27")
out = grab("REMOTE_SWAP_BODY") + "\n" + grab("REMOTE_RESTART") + "\n" + grab("REMOTE_SWAP_CLEANUP") + "\n"
open(sys.argv[2], "w").write(out)
' "$R/playground/deploy/redeploy.sh" "$1"
}

setup_swap_fixture() {
  local sr="$1" su="$2"
  rm -rf "$sr" "$su"
  mkdir -p "$sr/bin" "$sr/packages" "$sr/.packages.next" "$sr/playground/sandbox" "$sr/playground/deploy" "$sr/playground/answers" "$sr/playground/answers.next" "$su"
  printf 'v110-runner\n' >"$sr/bin/dawn-play"
  printf 'v111-runner\n' >"$sr/bin/.dawn-play.next"
  printf 'v110-dawnc\n' >"$sr/bin/dawnc"
  printf 'v111-dawnc\n' >"$sr/bin/.dawnc.next"
  printf 'v110-sandbox-jar\n' >"$sr/playground/sandbox/run-sandboxed.sh"
  printf 'v111-sandbox-native\n' >"$sr/playground/sandbox/.run-sandboxed.sh.next"
  printf 'PLAY_TOOLCHAIN_ID="0.110.0 b1:old"\n' >"$sr/playground/toolchain.env"
  printf 'v110-pkg\n' >"$sr/packages/pkg.txt"
  printf 'v111-pkg\n' >"$sr/.packages.next/pkg.txt"
  printf 'v110-ans\n' >"$sr/playground/answers/a.json"
  printf 'v111-ans\n' >"$sr/playground/answers.next/a.json"
  printf 'v110-sock\n' >"$su/dawn-play-native.socket"
  printf 'v111-sock\n' >"$sr/playground/deploy/dawn-play-native.socket"
  printf 'Environment=PLAY_JDK=/opt/dawn/graalvm-21\n' >"$su/dawn-play-native@.service"
  printf 'Environment=DAWNC_BIN=/opt/dawn/bin/dawnc\n' >"$sr/playground/deploy/dawn-play-native@.service"
}

c_p_drain_before_swap() {
  mkrepo play
  local swap_snippet="$work/remote-swap-drain.sh"
  extract_remote_swap "$swap_snippet"
  local dr_shims="$work/dr-shims"
  mkdir -p "$dr_shims"
  cat >"$dr_shims/sudo" <<'SH'
#!/bin/sh
printf 'sudo %s\n' "$*" >>"$RB_LOG"
case "$1" in
  install) shift; exec /usr/bin/install "$@" ;;
  systemctl)
    if [ "${2:-}" = list-units ]; then
      [ "${STUB_LIST_FAIL:-0}" = 1 ] && exit 1
      if [ "${STUB_STUCK_ACTIVE:-0}" = 1 ]; then
        printf 'dawn-play-native@1.service loaded active running\n'
      fi
    fi
    exit 0 ;;
  -n) exit 0 ;;
esac
exit 0
SH
  cat >"$dr_shims/systemctl" <<'SH'
#!/bin/sh
if [ "${1:-}" = cat ]; then exit 1; fi
exit 0
SH
  chmod +x "$dr_shims/sudo" "$dr_shims/systemctl"

  local sr="$work/drain-root" su="$work/drain-units" rb_log="$work/drain.log" rc
  # 1. Verify stop + list-units drain run before live files are replaced (normal swap succeeds).
  setup_swap_fixture "$sr" "$su"; : >"$rb_log"
  rc=0
  env -i PATH="$dr_shims:/usr/bin:/bin" RB_LOG="$rb_log" STUB_STUCK_ACTIVE=0 \
    DAWN_REMOTE_ROOT="$sr" DAWN_UNIT_DIR="$su" DAWN_DRAIN_WAIT_SECS=1 TOOLCHAIN_ID="0.111.0 b1:new" \
    sh "$swap_snippet" >"$OUT" 2>"$ERR" || rc=$?
  [ "$rc" -eq 0 ] || return 1
  local l_stop l_drain l_start
  l_stop="$(grep -nF 'sudo systemctl stop dawn-play-native.socket' "$rb_log" | head -1 | cut -d: -f1)"
  l_drain="$(grep -nF 'sudo systemctl list-units --type=service --state=active' "$rb_log" | head -1 | cut -d: -f1)"
  l_start="$(grep -nF 'sudo systemctl start dawn-play-native.socket' "$rb_log" | head -1 | cut -d: -f1)"
  [ -n "$l_stop" ] && [ -n "$l_drain" ] && [ -n "$l_start" ] && [ "$l_stop" -lt "$l_drain" ] && [ "$l_drain" -lt "$l_start" ] || return 1
  [ ! -e "$sr"/.swap-prev.* ] || return 1

  # 2. If active instances fail to drain, fail before mutating live files and restart socket.
  setup_swap_fixture "$sr" "$su"; : >"$rb_log"
  rc=0
  env -i PATH="$dr_shims:/usr/bin:/bin" RB_LOG="$rb_log" STUB_STUCK_ACTIVE=1 \
    DAWN_REMOTE_ROOT="$sr" DAWN_UNIT_DIR="$su" DAWN_DRAIN_WAIT_SECS=1 TOOLCHAIN_ID="0.111.0 b1:new" \
    sh "$swap_snippet" >"$OUT" 2>"$ERR" || rc=$?
  [ "$rc" -ne 0 ] && grep -q 'did not drain within 1s' "$ERR" || return 1
  [ "$(cat "$sr/bin/dawn-play")" = "v110-runner" ] &&
    [ "$(cat "$sr/playground/sandbox/run-sandboxed.sh")" = "v110-sandbox-jar" ] &&
    [ "$(cat "$sr/bin/dawnc")" = "v110-dawnc" ] &&
    grep -qF 'sudo systemctl start dawn-play-native.socket' "$rb_log" || return 1

  # 3. If systemctl list-units fails (non-zero), fail closed immediately without mutating live files.
  setup_swap_fixture "$sr" "$su"; : >"$rb_log"
  rc=0
  env -i PATH="$dr_shims:/usr/bin:/bin" RB_LOG="$rb_log" STUB_LIST_FAIL=1 \
    DAWN_REMOTE_ROOT="$sr" DAWN_UNIT_DIR="$su" DAWN_DRAIN_WAIT_SECS=1 TOOLCHAIN_ID="0.111.0 b1:new" \
    sh "$swap_snippet" >"$OUT" 2>"$ERR" || rc=$?
  [ "$rc" -ne 0 ] && grep -q 'failed to query active dawn-play-native@\* instances' "$ERR" || return 1
  [ "$(cat "$sr/bin/dawn-play")" = "v110-runner" ] &&
    [ "$(cat "$sr/playground/sandbox/run-sandboxed.sh")" = "v110-sandbox-jar" ] &&
    [ "$(cat "$sr/bin/dawnc")" = "v110-dawnc" ] &&
    [ "$(cat "$sr/packages/pkg.txt")" = "v110-pkg" ] &&
    grep -qF 'sudo systemctl start dawn-play-native.socket' "$rb_log"
}

c_p_swap_rollback() {
  mkrepo play
  local swap_snippet="$work/remote-swap.sh"
  extract_remote_swap "$swap_snippet"

  local rb_shims="$work/rb-shims"
  mkdir -p "$rb_shims"
  cat >"$rb_shims/sudo" <<'SH'
#!/bin/sh
printf 'sudo %s\n' "$*" >>"$RB_LOG"
if [ -n "${RB_FAIL_MATCH:-}" ] &&
    printf '%s' "$*" | grep -qF -- "$RB_FAIL_MATCH" &&
    ! printf '%s' "$*" | grep -qF -- '.swap-prev.'; then
  exit 1
fi
case "$1" in
  install) shift; exec /usr/bin/install "$@" ;;
  systemctl) exit 0 ;;
  -n) exit 0 ;;
esac
exit 0
SH
  cat >"$rb_shims/systemctl" <<'SH'
#!/bin/sh
if [ "${1:-}" = cat ]; then
  [ "${STUB_LSP_PRESENT:-0}" = 1 ] && exit 0
  exit 1
fi
exit 0
SH
  chmod +x "$rb_shims/sudo" "$rb_shims/systemctl"

  local mode sr su rb_log rc lsp_present
  for mode in "dawn-play-native@.service" "--live" "is-active --quiet dawn-play-lsp"; do
    sr="$work/swap-root-${mode// /_}"; su="$work/swap-units-${mode// /_}"; rb_log="$work/rb-${mode// /_}.log"
    setup_swap_fixture "$sr" "$su"; : >"$rb_log"
    lsp_present=0; [ "$mode" = "is-active --quiet dawn-play-lsp" ] && lsp_present=1

    rc=0
    env -i PATH="$rb_shims:/usr/bin:/bin" RB_LOG="$rb_log" RB_FAIL_MATCH="$mode" STUB_LSP_PRESENT="$lsp_present" \
      DAWN_REMOTE_ROOT="$sr" DAWN_UNIT_DIR="$su" DAWN_DRAIN_WAIT_SECS=1 TOOLCHAIN_ID="0.111.0 b1:new" \
      sh "$swap_snippet" >"$OUT" 2>"$ERR" || rc=$?
    [ "$rc" -ne 0 ] || return 1
    [ "$(cat "$sr/bin/dawn-play")" = "v110-runner" ] || return 1
    [ "$(cat "$sr/bin/dawnc")" = "v110-dawnc" ] || return 1
    [ "$(cat "$sr/playground/sandbox/run-sandboxed.sh")" = "v110-sandbox-jar" ] || return 1
    [ "$(cat "$sr/playground/toolchain.env")" = 'PLAY_TOOLCHAIN_ID="0.110.0 b1:old"' ] || return 1
    [ "$(cat "$sr/packages/pkg.txt")" = "v110-pkg" ] || return 1
    [ "$(cat "$sr/playground/answers/a.json")" = "v110-ans" ] || return 1
    [ "$(cat "$su/dawn-play-native.socket")" = "v110-sock" ] || return 1
    [ "$(cat "$su/dawn-play-native@.service")" = "Environment=PLAY_JDK=/opt/dawn/graalvm-21" ] || return 1
    grep -qF 'sudo systemctl daemon-reload' "$rb_log" || return 1
    grep -qF 'sudo systemctl start dawn-play-native.socket' "$rb_log" || return 1
    if [ "$mode" = "is-active --quiet dawn-play-lsp" ]; then
      # On LSP failure rollback, restore_prev must stop and drain active runner instances before restoring files.
      local l_fail l_rb_stop l_rb_drain l_rb_inst
      l_fail="$(grep -nF 'sudo systemctl is-active --quiet dawn-play-lsp' "$rb_log" | head -1 | cut -d: -f1)"
      l_rb_stop="$(grep -nF 'sudo systemctl stop dawn-play-native.socket' "$rb_log" | tail -1 | cut -d: -f1)"
      l_rb_drain="$(grep -nF 'sudo systemctl list-units --type=service --state=active' "$rb_log" | tail -1 | cut -d: -f1)"
      l_rb_inst="$(grep -nF '.swap-prev.' "$rb_log" | head -1 | cut -d: -f1)"
      [ -n "$l_fail" ] && [ -n "$l_rb_stop" ] && [ -n "$l_rb_drain" ] && [ -n "$l_rb_inst" ] &&
        [ "$l_fail" -lt "$l_rb_stop" ] && [ "$l_rb_stop" -lt "$l_rb_drain" ] && [ "$l_rb_drain" -lt "$l_rb_inst" ] || return 1
    fi
    # Clean rollback removes $SNAP.
    [ ! -e "$sr"/.swap-prev.* ] || return 1
  done
}

c_p_rollback_keeps_snap() {
  mkrepo play
  local swap_snippet="$work/remote-swap-keep.sh"
  extract_remote_swap "$swap_snippet"
  local kp_shims="$work/kp-shims"
  mkdir -p "$kp_shims"
  cat >"$kp_shims/sudo" <<'SH'
#!/bin/sh
printf 'sudo %s\n' "$*" >>"$RB_LOG"
case "$*" in
  *--live*) exit 1 ;;
  *".swap-prev."*dawn-play-native@.service*) exit 1 ;;
esac
case "$1" in
  install) shift; exec /usr/bin/install "$@" ;;
  systemctl) exit 0 ;;
  -n) exit 0 ;;
esac
exit 0
SH
  cat >"$kp_shims/systemctl" <<'SH'
#!/bin/sh
if [ "${1:-}" = cat ]; then exit 1; fi
exit 0
SH
  chmod +x "$kp_shims/sudo" "$kp_shims/systemctl"

  local sr="$work/keep-root" su="$work/keep-units" rb_log="$work/keep.log" rc=0
  setup_swap_fixture "$sr" "$su"; : >"$rb_log"
  env -i PATH="$kp_shims:/usr/bin:/bin" RB_LOG="$rb_log" \
    DAWN_REMOTE_ROOT="$sr" DAWN_UNIT_DIR="$su" DAWN_DRAIN_WAIT_SECS=1 TOOLCHAIN_ID="0.111.0 b1:new" \
    sh "$swap_snippet" >"$OUT" 2>"$ERR" || rc=$?
  local l_rb_stop l_last_start
  l_rb_stop="$(grep -nF 'sudo systemctl stop dawn-play-native.socket' "$rb_log" | tail -1 | cut -d: -f1)"
  l_last_start="$(grep -nF 'sudo systemctl start dawn-play-native.socket' "$rb_log" | tail -1 | cut -d: -f1)"
  [ "$rc" -ne 0 ] &&
    grep -q 'refusing to start dawn-play-native.socket after incomplete rollback' "$ERR" &&
    grep -q 'preserving snapshot at ' "$ERR" &&
    [ -n "$l_rb_stop" ] && [ -n "$l_last_start" ] && [ "$l_last_start" -lt "$l_rb_stop" ] &&
    [ -d "$sr"/.swap-prev.* ] && [ -f "$sr"/.swap-prev.*/dawn-play ] && [ -f "$sr"/.swap-prev.*/units/dawn-play-native@.service ]
}
c_p_no_previous_bad() {
  mkrepo play; GOODNATIVE; deploy play DAWN_PLAY_CANARY_NO_PREVIOUS=yes
  refused 'DAWN_PLAY_CANARY_NO_PREVIOUS must be 0 or 1' "$NOSHIP"
}
c_p_no_previous_on() {
  mkrepo play; GOODNATIVE; deploy play DAWN_PLAY_CANARY_NO_PREVIOUS=1; shipped || return 1
  grep -qF -- "NO_PREVIOUS='1';" "$LOG" &&
    grep -qF -- '--candidate "$B/.dawn-play.next" --no-previous' "$LOG" || return 1
  # Verify REMOTE_CANARY branches cleanly for NO_PREVIOUS=0 vs NO_PREVIOUS=1.
  local snippet rc_log="$work/rc.log"
  snippet="$(python3 -c '
import sys
text = open(sys.argv[1]).read()
a = text.index("REMOTE_CANARY=\x27") + len("REMOTE_CANARY=\x27")
b = text.index("\n\x27\n", a)
print(text[a:b])
' "$R/playground/deploy/redeploy.sh")"
  : >"$rc_log"
  env -i PATH="$shims:/usr/bin:/bin" STUB_LOG="$rc_log" TOOLCHAIN_ID="9.9.9 b1:0123456789ab" ACCEPT_DIFF="" NO_PREVIOUS=1 bash -c "$snippet" &&
    grep -qF -- '--no-previous' "$rc_log" && ! grep -qF -- '--previous' "$rc_log" || return 1
  : >"$rc_log"
  env -i PATH="$shims:/usr/bin:/bin" STUB_LOG="$rc_log" TOOLCHAIN_ID="9.9.9 b1:0123456789ab" ACCEPT_DIFF="" NO_PREVIOUS=0 bash -c "$snippet" &&
    grep -qF -- '--previous /opt/dawn/bin/dawn-play' "$rc_log" && ! grep -qF -- '--no-previous' "$rc_log"
}
# The JVM runner's unit is never restarted or polled any more.
c_p_no_jvm() { mkrepo play; GOODNATIVE; deploy play; shipped && ! grep -Eq 'restart dawn-play( |$)|127\.0\.0\.1:8087/health' "$LOG"; }

# The routing line is read from the server, not assumed (#682). The stub prints
# the /api/run proxy_pass target; the deploy must say what it is, and since K5
# a host still routed to the JVM runner's port is refused before anything ships.
c_p_route_jvm() {
  mkrepo play; GOODNATIVE; deploy play STUB_ROUTING=http://127.0.0.1:8087/run
  refused 'this release has no JVM runner' '^rsync'
}
c_p_route_native() {
  mkrepo play; GOODNATIVE; deploy play STUB_ROUTING=http://unix:/run/dawn-play/http.sock:/run
  shipped && grep -q "nginx routes /api/run to the runner's socket" "$OUT" && ! grep -q 'cannot tell' "$OUT"
}
c_p_route_unknown() {
  mkrepo play; GOODNATIVE; deploy play
  shipped && grep -q 'cannot tell which runner nginx routes' "$OUT" && ! grep -q 'nginx routes /api/run to the' "$OUT"
}
c_p_route_odd() {
  mkrepo play; GOODNATIVE; deploy play STUB_ROUTING=http://10.9.9.9:1/run
  shipped && grep -q 'unrecognised upstream' "$OUT"
}

# --- the rollback copy -------------------------------------------------------
# The deploy side: the copy is asked for on the server before the first rsync,
# a refusal stops the deploy, and DAWN_DEPLOY_NO_BACKUP=1 skips it. The ssh
# shim only logs, so what these see is the call; the copy itself is run for
# real against scratch directories further down.
BKCALL='^ssh .*bash -s -- '
backup_before_rsync() { # $1 = the backup call must name this tag
  local b r
  b="$(grep -nE -- "$BKCALL.* $1 " "$LOG" | head -1 | cut -d: -f1)"
  r="$(grep -n '^rsync' "$LOG" | head -1 | cut -d: -f1)"
  [ -n "$b" ] && [ -n "$r" ] && [ "$b" -lt "$r" ]
}
c_p_backup_first()  { mkrepo play; GOODNATIVE; deploy play; shipped && backup_before_rsync runner; }
c_p_backup_closed() { mkrepo play; GOODNATIVE; deploy play SSH_FAIL='bash -s --'; refused 'could not make a rollback copy' '^rsync'; }
c_p_backup_escape() {
  mkrepo play; GOODNATIVE; deploy play DAWN_DEPLOY_NO_BACKUP=1 SSH_FAIL='bash -s --'
  shipped && ! grep -qE 'bash -s -- [^-]' "$LOG" && grep -q 'deploying without a rollback copy' "$ERR"
}
c_s_backup_first()  { mkrepo site; deploy site; shipped && backup_before_rsync site; }
c_s_backup_closed() { mkrepo site; deploy site SSH_FAIL='bash -s --'; refused 'could not make a rollback copy' '^rsync'; }
c_s_backup_escape() {
  mkrepo site; deploy site DAWN_DEPLOY_NO_BACKUP=1 SSH_FAIL='bash -s --'
  shipped && ! grep -qE 'bash -s -- [^-]' "$LOG" && grep -q 'deploying without a rollback copy' "$ERR"
}
# A finished deploy says so (--done), after what it ships is live: the swap
# check for the runner, the rsync for the site. A deploy that stops before
# that must not, or its rerun would copy the half-deployed tree.
DONECALL='^ssh .*bash -s -- --done '
c_p_done_last() {
  mkrepo play; GOODNATIVE; deploy play; shipped || return 1
  local d w
  d="$(grep -nE -- "$DONECALL/opt/dawn runner\$" "$LOG" | head -1 | cut -d: -f1)"
  w="$(grep -nF -- '--live' "$LOG" | tail -1 | cut -d: -f1)"
  [ -n "$d" ] && [ -n "$w" ] && [ "$d" -gt "$w" ]
}
c_p_no_done_on_fail() {
  mkrepo play; GOODNATIVE; deploy play SSH_FAIL='canary-check'
  refused 'runner canary failed its check' "$DONECALL"
}
c_s_done_last() {
  mkrepo site; deploy site; shipped || return 1
  local d r
  d="$(grep -nE -- "$DONECALL/opt/dawn site\$" "$LOG" | head -1 | cut -d: -f1)"
  r="$(grep -n '^rsync' "$LOG" | tail -1 | cut -d: -f1)"
  [ -n "$d" ] && [ -n "$r" ] && [ "$d" -gt "$r" ]
}
# The site's live version is read from a marker the deploy ships in the tree.
c_s_backup_marker() { mkrepo site; deploy site; shipped && [ "$(cat "$R/site/dist/.dawn-version")" = 9.9.9 ]; }

# The copy itself. bk <tag> <version-spec> <src>...: runs the real script on
# scratch directories $B (backups) and $S (the live tree).
B="$work/bk"; S="$work/live"
bk_setup() {
  rm -rf -- "${B:?}" "${S:?}"
  mkdir -p "$B" "$S/bin" "$S/playground" "$S/dist"
  printf '#!/bin/sh\necho "dawnc ${LIVE_VER:-1.2.3} (native) b1:0123456789ab"\n' >"$S/bin/dawnc"
  chmod +x "$S/bin/dawnc"
  echo src >"$S/playground/main.dawn"
  echo page >"$S/dist/index.html"
}
bk() {
  local tag="$1" spec="$2"; shift 2
  env -i PATH="${BK_PATH:-/usr/bin:/bin}" HOME="$work/home" LIVE_VER="${LIVE_VER:-}" \
    DEPLOY_BACKUP_STAMP="${STAMP:-}" bash "$R/scripts/deploy-backup.sh" "$B" "$S" "$tag" "$spec" \
    "${TARGET:-t0}" "$@" >"$OUT" 2>"$ERR"
  RC=$?
}
bk_done() { # bk_done <tag>: the deploy finished
  env -i PATH=/usr/bin:/bin HOME="$work/home" bash "$R/scripts/deploy-backup.sh" --done "$B" "$1" \
    >"$OUT" 2>"$ERR"
  RC=$?
}
bk_dirs() { (cd "$B" && ls -A | sort); }
c_b_keeps() {
  mkrepo backup; bk_setup
  STAMP=20260101T000001Z bk runner "cmd:$S/bin/dawnc" bin playground missing_dir
  [ "$RC" -eq 0 ] && [ "$(bk_dirs)" = ".deploy-pending-runner
.prev-1.2.3-20260101T000001Z-runner" ] &&
    grep -qx 'backup=.prev-1.2.3-20260101T000001Z-runner' "$B/.deploy-pending-runner" &&
    [ -x "$B/.prev-1.2.3-20260101T000001Z-runner/bin/dawnc" ] &&
    [ "$(cat "$B/.prev-1.2.3-20260101T000001Z-runner/playground/main.dawn")" = src ]
}
c_b_site_file() {
  mkrepo backup; bk_setup; echo 0.88.0 >"$S/dist/.dawn-version"
  STAMP=20260101T000001Z bk site "file:$S/dist/.dawn-version" dist
  [ "$RC" -eq 0 ] && [ -f "$B/.prev-0.88.0-20260101T000001Z-site/dist/index.html" ]
}
c_b_unknown() {
  mkrepo backup; bk_setup; rm "$S/bin/dawnc"
  STAMP=20260101T000001Z bk runner "cmd:$S/bin/dawnc" playground
  [ "$RC" -eq 0 ] && [ -d "$B/.prev-unknown-20260101T000001Z-runner" ] || return 1
  bk_setup; LIVE_VER='../../evil' STAMP=20260101T000001Z bk runner "cmd:$S/bin/dawnc" playground
  [ "$RC" -eq 0 ] && [ -d "$B/.prev-unknown-20260101T000001Z-runner" ]
}
# Five backups with versions chosen so that sorting the whole name (0.10 before
# 0.8) would drop the wrong ones; the newest three by stamp must remain, and
# the other tag, an old hand-made name and a stray file must not be touched.
c_b_rotate() {
  mkrepo backup; bk_setup
  mkdir "$B/.prev-088-runner" "$B/.prev-0.1.0-20250101T000000Z-site" "$B/.prev-0.1.0-20250101T000000Z-runner.partial"
  : >"$B/keepme"
  local i=0 v
  for v in 0.9.0 0.10.0 0.11.0 0.12.0 0.8.0; do
    i=$((i + 1))
    TARGET="c$i" LIVE_VER=$v STAMP="2026010${i}T000000Z" bk runner "cmd:$S/bin/dawnc" playground || return 1
    [ "$RC" -eq 0 ] || return 1
  done
  [ "$(bk_dirs)" = ".deploy-pending-runner
.prev-0.1.0-20250101T000000Z-runner.partial
.prev-0.1.0-20250101T000000Z-site
.prev-0.11.0-20260103T000000Z-runner
.prev-0.12.0-20260104T000000Z-runner
.prev-0.8.0-20260105T000000Z-runner
.prev-088-runner
keepme" ]
}
c_b_rotate_order() { c_b_rotate; } # same run; its mutant breaks the sort key
c_b_fail_closed() {
  mkrepo backup; bk_setup
  STAMP=20260101T000001Z bk runner "cmd:$S/bin/dawnc" playground || true
  mkdir "$work/cpfail"; printf '#!/bin/sh\nexit 1\n' >"$work/cpfail/cp"; chmod +x "$work/cpfail/cp"
  BK_PATH="$work/cpfail:/usr/bin:/bin" TARGET=t1 STAMP=20260102T000001Z bk runner "cmd:$S/bin/dawnc" playground
  [ "$RC" -ne 0 ] && grep -q 'nothing was deployed' "$ERR" &&
    [ "$(bk_dirs)" = ".deploy-pending-runner
.prev-1.2.3-20260101T000001Z-runner" ]
}
# v0.95.0: three finished deploys (0.91 to 0.93), then one deploy (c95) that
# fails part way three times, each run leaving more of the new release live.
# Only the first run copies; the two copies before it stay, and what that
# copy holds is the tree as it was before the deploy began.
rerun_three() {
  mkrepo backup; bk_setup
  local i=0 v
  for v in 0.91.0 0.92.0 0.93.0; do
    i=$((i + 1))
    TARGET="c$i" LIVE_VER=$v STAMP="2026100${i}T000000Z" bk runner "cmd:$S/bin/dawnc" bin playground
    [ "$RC" -eq 0 ] || return 1
    bk_done runner; [ "$RC" -eq 0 ] || return 1
  done
  TARGET=c95 LIVE_VER=0.94.0 STAMP=20261020T050941Z bk runner "cmd:$S/bin/dawnc" bin playground
  [ "$RC" -eq 0 ] || return 1
  echo half >"$S/playground/main.dawn"
  TARGET=c95 LIVE_VER=0.95.0 STAMP=20261020T052101Z bk runner "cmd:$S/bin/dawnc" bin playground
  [ "$RC" -eq 0 ] || return 1
  TARGET=c95 LIVE_VER=0.95.0 STAMP=20261020T052213Z bk runner "cmd:$S/bin/dawnc" bin playground
  [ "$RC" -eq 0 ] || return 1
}
c_b_rerun_keeps() {
  rerun_three || return 1
  [ "$(bk_dirs)" = ".deploy-pending-runner
.prev-0.92.0-20261002T000000Z-runner
.prev-0.93.0-20261003T000000Z-runner
.prev-0.94.0-20261020T050941Z-runner" ] || { echo "  left: $(bk_dirs | tr '\n' ' ')" >&2; return 1; }
  [ "$(cat "$B/.prev-0.94.0-20261020T050941Z-runner/playground/main.dawn")" = src ]
}
# Then the deploy finishes: the next run of it copies what is live and
# rotation drops the oldest, as before.
c_b_done_rotates() {
  rerun_three || return 1
  bk_done runner; [ "$RC" -eq 0 ] || return 1
  TARGET=c95 LIVE_VER=0.95.0 STAMP=20261020T060000Z bk runner "cmd:$S/bin/dawnc" bin playground
  [ "$RC" -eq 0 ] || return 1
  [ "$(bk_dirs)" = ".deploy-pending-runner
.prev-0.93.0-20261003T000000Z-runner
.prev-0.94.0-20261020T050941Z-runner
.prev-0.95.0-20261020T060000Z-runner" ] || { echo "  left: $(bk_dirs | tr '\n' ' ')" >&2; return 1; }
  [ "$(cat "$B/.prev-0.95.0-20261020T060000Z-runner/playground/main.dawn")" = half ]
}
# A different deploy after an unfinished one, or a marker whose copy is gone,
# takes a fresh copy: reusing would hand back something older than live.
c_b_other_target() {
  mkrepo backup; bk_setup
  TARGET=a STAMP=20260101T000001Z bk runner "cmd:$S/bin/dawnc" playground; [ "$RC" -eq 0 ] || return 1
  TARGET=b STAMP=20260102T000001Z bk runner "cmd:$S/bin/dawnc" playground
  [ "$RC" -eq 0 ] && [ -d "$B/.prev-1.2.3-20260102T000001Z-runner" ] &&
    grep -qx 'target=b' "$B/.deploy-pending-runner"
}
c_b_pending_gone() {
  mkrepo backup; bk_setup
  TARGET=a STAMP=20260101T000001Z bk runner "cmd:$S/bin/dawnc" playground; [ "$RC" -eq 0 ] || return 1
  rm -rf -- "${B:?}/.prev-1.2.3-20260101T000001Z-runner"
  TARGET=a STAMP=20260102T000001Z bk runner "cmd:$S/bin/dawnc" playground
  [ "$RC" -eq 0 ] && [ -d "$B/.prev-1.2.3-20260102T000001Z-runner" ]
}
c_b_bad_source() {
  mkrepo backup; bk_setup
  bk runner "cmd:$S/bin/dawnc" ../etc
  [ "$RC" -eq 2 ] && [ -z "$(bk_dirs)" ]
}

# What each mutant removes, as "from=>to". "-" = a control: nothing to remove.
mutant_for() {
  case "$1" in
    c_s_commit_unset|c_s_commit_short|c_p_commit_unset)
      echo "if ! printf '%s' \"\$want_commit\" | grep -Eq '^[0-9a-f]{40}\$'; then=>if false; then" ;;
    c_s_commit_other|c_p_commit_other) echo '[ "$have_commit" != "$want_commit" ]=>false' ;;
    c_s_dirty|c_p_dirty)
      echo 'if [ -n "$(git -C "$repo" status --porcelain --untracked-files=no)" ]; then=>if false; then' ;;
    c_s_no_user|c_p_no_user) echo '${DEPLOY_USER:?set DEPLOY_USER to the server login name}=>${DEPLOY_USER:-u}' ;;
    c_s_origin_unset|c_s_origin_empty) echo 'if [ -z "$play_origin" ]; then=>if false; then' ;;
    c_s_origin_path) echo "if ! printf '%s' \"\$play_origin\" | grep -Eq=>if false; then : | grep -Eq" ;;
    c_s_origins_bad) echo "if ! printf '%s' \"\$item\" | grep -Eq=>if false; then : | grep -Eq" ;;
    c_s_origins_empty) echo 'if [ -z "$item" ]; then=>if false; then' ;;
    c_s_origins_dup) echo '      *" $item "*)=>      __never__)' ;;
    c_s_origins_count) echo 'if [ "$play_origin_count" -lt 2 ] || [ "$play_origin_count" -gt 4 ]; then=>if false; then' ;;
    c_s_origins_page) echo 'if ! grep -qF "data-endpoints=\"$want_play_endpoints\"" "$page" 2>/dev/null; then=>if false; then' ;;
    c_s_origins_ver) echo 'if [ -n "$want_play_version" ] && ! grep -qF "data-version=\"$want_play_version\"" "$page" 2>/dev/null; then=>if false; then' ;;
    c_s_wasm_missing) echo 'if [ ! -f "$f" ]; then=>if false; then' ;;
    c_s_wasm_placeholder) echo 'elif ! is_wasm "$f"; then=>elif false; then' ;;
    c_s_wasm_stale) echo '[ ! "$f" -nt "$stamp" ]=>false' ;;
    c_s_page_origin) echo 'if ! grep -qF "data-endpoint=\"$play_origin/api/run\"" "$page" 2>/dev/null; then=>if false; then' ;;
    c_s_cc_default) echo '${DAWN_WASM_CC:-clang-20}=>${DAWN_WASM_CC:-clang}' ;;
    c_s_no_java_chain) echo 'set -euo pipefail=>set -euo pipefail; export DAWN_SEED_CHAIN=jar' ;;
    c_s_no_java_exec) echo 'set -euo pipefail=>set -euo pipefail; java -version || true' ;;
    c_p_native_missing) echo 'if [ ! -x "$NATIVE_BIN" ]; then=>if false; then' ;;
    c_p_native_version) echo 'NATIVE_BUILD=${NATIVE_VERSION#"dawnc $VERSION (native)"}=>NATIVE_BUILD=' ;;
    c_p_native_tail) echo '[0123456789abcdef]{12}=>.*' ;;
    c_p_runner_missing) echo 'if [ ! -x "$PLAY_NATIVE_BIN" ]; then=>if false; then' ;;
    c_p_runner_health) echo "*'\"ok\":true,\"version\":\"'\"\$VERSION\"'\"'*) ;;=>*) ;;" ;;
    c_p_remote_cmds) echo "if ! ssh \"\$HOST\" 'PATH=/usr=>if ! true \"\$HOST\" 'PATH=/usr" ;;
    c_p_no_java_chain) echo 'set -euo pipefail=>set -euo pipefail; export DAWN_SEED_CHAIN=jar' ;;
    c_p_no_java_exec) echo 'set -euo pipefail=>set -euo pipefail; java -version || true' ;;
    c_p_canary) echo 'if ! ssh "$HOST" "$CANARY_ENV $REMOTE_CANARY"; then=>if ! true "$HOST" "$CANARY_ENV $REMOTE_CANARY"; then' ;;
    c_p_swap_check) echo 'if ! ssh "$HOST" "$CANARY_ENV $REMOTE_SWAP"; then=>if ! true "$HOST" "$CANARY_ENV $REMOTE_SWAP"; then' ;;
    # the swap made before the canary: the order the case reads goes
    c_p_green) printf '%s\n' 'echo "=== checking the new runner against the live one (canary) ==="=>ssh "$HOST" "$CANARY_ENV $REMOTE_SWAP"' ;;
    c_p_warm_order) printf '%s\n' 'echo "=== warming the sample answers with the new runner ==="=>ssh "$HOST" "$CANARY_ENV $REMOTE_SWAP"' ;;
    c_p_warm_fails) echo 'if ! ssh "$HOST" "$CANARY_ENV $REMOTE_WARM"; then=>if ! true "$HOST" "$CANARY_ENV $REMOTE_WARM"; then' ;;
    c_p_live_store) echo ' --toolchain-id "$TOOLCHAIN_ID" --samples /opt/dawn/site/play-ui/samples=> --toolchain-id "$TOOLCHAIN_ID"' ;;
    c_p_sandbox_staged) echo "rsync -avz --exclude='/run-sandboxed.sh' playground/sandbox/=>rsync -avz playground/sandbox/" ;;
    c_p_staged_dawnc_packages) echo 'rsync -avz --delete packages/ "$HOST:$REMOTE/.packages.next/"=>rsync -avz --delete packages/ "$HOST:$REMOTE/packages/"' ;;
    c_p_drain_before_swap) echo 'sudo systemctl stop dawn-play-native.socket || return 1=>: skip-stop-socket' ;;
    c_p_swap_rollback) echo 'SWAPPED=1=>SWAPPED=0' ;;
    c_p_rollback_keeps_snap) echo 'if [ "$restore_ok" = 1 ]; then=>if true; then' ;;
    c_p_no_previous_bad) echo '  0|1) ;;=>  0|1|*) ;;' ;;
    c_p_no_previous_on) echo "NO_PREVIOUS='\$canary_no_previous';=>NO_PREVIOUS='0';" ;;
    c_p_no_jvm) echo 'sudo systemctl restart dawn-play-lsp=>sudo systemctl restart dawn-play dawn-play-lsp' ;;
    # the JVM port is not recognised: it ships, with "cannot tell"
    c_p_route_jvm) echo 'http://127.0.0.1:8087/*|http://localhost:8087/*)=>http://never.invalid/*)' ;;
    # an assumed answer instead of the read: native, unknown and odd must then fail
    c_p_route_native|c_p_route_unknown|c_p_route_odd)
      echo 'case "$ROUTING_TARGETS" in=>ROUTING_TARGETS=http://127.0.0.1:8087/run; case "$ROUTING_TARGETS" in' ;;
    c_p_backup_first|c_s_backup_first)
      echo 'if ! ssh "$HOST" bash -s --=>if ! true "$HOST" bash -s --' ;;
    c_p_backup_closed)
      printf '%s\n' '    backup_failed
  fi
fi=>    :
  fi
fi' ;;
    c_s_backup_closed)
      printf '%s\n' 'exit 1
  fi
fi
sed -n=>:
  fi
fi
sed -n' ;;
    c_p_backup_escape|c_s_backup_escape) echo 'if [ "${DAWN_DEPLOY_NO_BACKUP:-}" = 1 ]; then=>if false; then' ;;
    c_s_backup_marker) echo '>site/dist/.dawn-version=>>/dev/null' ;;
    c_b_keeps) echo 'mv -- "$partial" "$dest" || fail_partial=>: || fail_partial' ;;
    c_b_site_file) echo 'version=$(head -n 1 "$f"=>version=$(echo unknown' ;;
    c_b_unknown) echo "if ! printf '%s' \"\$version\" | grep -Eq '^[0-9A-Za-z]=>if false; then : | grep -Eq '^[0-9A-Za-z]" ;;
    c_b_rotate) echo 'if [ "$total" -gt "$keep" ]; then=>if false; then' ;;
    c_b_rotate_order) echo "printf '%s %s\\n' \"\$ts\" \"\$n\"=>printf '%s %s\\n' \"\$n\" \"\$n\"" ;;
    c_b_fail_closed) echo '"${present[@]}" "$partial/") || fail_partial=>"${present[@]}" "$partial/") || true' ;;
    c_b_bad_source) echo "''|/*|*..*) echo=>__never__) echo" ;;
    c_b_rerun_keeps) echo 'if [ -f "$pending" ]; then=>if false; then' ;;
    c_b_done_rotates) echo 'rm -f -- "$backup_dir/.deploy-pending-$tag"=>:' ;;
    c_b_other_target) echo 'if [ "$p_target" = "$target" ] &&=>if' ;;
    c_b_pending_gone) printf '%s\n' ' &&
      [ -d "$backup_dir/$p_backup" ]; then=>; then' ;;
    c_p_done_last) echo 'if ! ssh "$HOST" bash -s -- --done=>if ! true "$HOST" bash -s -- --done' ;;
    c_s_done_last) echo 'if ! ssh "$HOST" bash -s -- --done=>if ! true "$HOST" bash -s -- --done' ;;
    # finished declared before the canary: a failing canary run has said so
    c_p_no_done_on_fail) printf '%s\n' 'echo "=== checking the new runner against the live one (canary) ==="=>ssh "$HOST" bash -s -- --done "$REMOTE" runner </dev/null' ;;
    c_s_host_unset|c_p_host_unset) echo 'if [ -z "$deploy_host" ]; then=>if false; then' ;;
    c_s_host_bad) echo "if ! printf '%s' \"\$deploy_host\" | grep -Eq=>if false; then : | grep -Eq" ;;
    c_s_host_site|c_p_host_site) echo 'if [ "$deploy_host" = "$site_host" ]; then=>if false; then' ;;
    c_s_origin_env) echo 'site_origin="${DAWN_SITE_ORIGIN:-$(=>site_origin="$(' ;;
    c_s_cdn_unset|c_s_cdn_typo) echo '  qiniu|none) ;;=>  qiniu|none|*) ;;' ;;
    c_s_cf_no_zone|c_s_cf_loose_token) echo 'if ! python3 -B scripts/site-cdn.py check-cf; then=>if false; then' ;;
    c_s_cf_green) echo 'python3 -B scripts/site-cdn.py purge --urls "$plan_dir/purge.urls" ||=>true ||' ;;
    c_s_cf_purge_fails) echo 'not_accepted "the Cloudflare purge did not succeed."=>echo ignored' ;;
    c_s_verify_fails) echo 'not_accepted "$site_origin does not serve this build yet."=>echo ignored' ;;
    c_s_qiniu_missing) echo 'if ! ssh "$HOST" "test -f ~/qiniu-cdn-domain.py"; then=>if false; then' ;;
    c_s_qiniu_purge_fails) echo 'not_accepted "the qiniu purge did not succeed."=>echo ignored' ;;
    # the old single pass: everything in one rsync --delete
    c_s_upload_order) echo 'rsync -avz --from0 --files-from="$plan_dir/hashed.list0" site/dist/=>rsync -avz --delete site/dist/' ;;
    c_s_none_green) echo '    echo "=== DAWN_SITE_CDN=none: no cache to purge ===" ;;=>    ssh "$HOST" refresh-dirs ;;' ;;
    c_s_read_fails) echo 'if ! ssh "$HOST" "if [ -d=>if ! true "$HOST" "if [ -d' ;;
    # the bug this replaced: repo.env sourced over the caller's environment
    c_p_env_wins) echo 'site_origin="${DAWN_SITE_ORIGIN:-$(. "$repo/scripts/repo.env" && printf '"'"'%s'"'"' "$DAWN_SITE_ORIGIN")}"=>. "$repo/scripts/repo.env"; site_origin="$DAWN_SITE_ORIGIN"' ;;
    c_p_play_origin) echo '${PLAY_HEALTH_URL:-$play_origin/api/health}=>${PLAY_HEALTH_URL:-https://play.$site_host/api/health}' ;;
    *) echo - ;;
  esac
}

cases="$(declare -F | awk '$3 ~ /^c_/ {print $3}')"
for c in $cases; do
  MUT=""
  if "$c"; then ok "$c"; else bad "$c"; fi
done

if [ "$NOMUT" = 0 ]; then
  for c in $cases; do
    m="$(mutant_for "$c")"
    [ "$m" = - ] && continue
    MUT="$m"
    if "$c" 2>/dev/null; then
      bad "mutant of $c survived: the case does not see its guard go"
    else
      ok "mutant of $c is caught"
    fi
  done
fi
MUT=""
exit "$fail"
