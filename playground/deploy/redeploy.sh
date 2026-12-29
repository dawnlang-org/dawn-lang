#!/usr/bin/env bash
# Push the native playground runner and compiler to production. REPEATABLE step
# — assumes the one-time server setup in DEPLOY.md is already done (dawn-play
# user, C compiler, sudoers, the tmpfiles rule, and the gateway service/slice).
#
# Does NOT run itself as part of any build. Run it by hand when you mean to ship.
# Prerequisites: SSH key loaded; native release binary and runner binary built;
# DAWN_DEPLOY_COMMIT=$(git rev-parse HEAD) of the checkout this script is in.
set -euo pipefail

case "${1:-}" in
  '') preflight_only=0 ;;
  --preflight) preflight_only=1 ;;
  *) echo "usage: $0 [--preflight]" >&2; exit 2 ;;
esac
# The repo is resolved from this script's own location, never from $PWD (the
# same rule as site/redeploy.sh, which learned it on 2026-10-08 when a `cd`
# into a deleted worktree ran the script from the wrong checkout and shipped
# the wrong commit). The caller names the commit it means to ship
# (DAWN_DEPLOY_COMMIT, the full sha) and the script refuses unless its own
# checkout is exactly that commit with no tracked changes. This runs before
# anything is built or sent: the deploy ships a compiler, the runner binary
# and two units that must all come from one commit.
repo="$(cd "$(dirname "$0")/../.." && pwd)" || { echo "error: cannot resolve the repo from $0" >&2; exit 1; }
want_commit="${DAWN_DEPLOY_COMMIT:-}"
if ! printf '%s' "$want_commit" | grep -Eq '^[0-9a-f]{40}$'; then
  echo "refusing to deploy: DAWN_DEPLOY_COMMIT must be the full 40-hex commit sha to ship." >&2
  echo "  got: \"$want_commit\"" >&2
  echo "  e.g. DAWN_DEPLOY_COMMIT=\$(git rev-parse HEAD) in the checkout you mean to deploy" >&2
  exit 1
fi
have_commit="$(git -C "$repo" rev-parse HEAD)"
if [ "$have_commit" != "$want_commit" ]; then
  echo "refusing to deploy: this checkout ($repo) is not the requested commit." >&2
  echo "  DAWN_DEPLOY_COMMIT: $want_commit" >&2
  echo "  git rev-parse HEAD: $have_commit" >&2
  exit 1
fi
if [ -n "$(git -C "$repo" status --porcelain --untracked-files=no)" ]; then
  echo "refusing to deploy: the checkout has uncommitted changes to tracked files (HEAD $have_commit)." >&2
  git -C "$repo" status --porcelain --untracked-files=no >&2
  exit 1
fi
cd "$repo"

# Where this deploy logs in and what it calls the public API are two settings,
# not one name and a rule: the Playground may run on more than one server
# behind the same public origin, or be reached on the site's own host, which
# sits behind a caching proxy that does not carry ssh. So the ssh target is
# DEPLOY_HOST, named by the caller (with DEPLOY_USER; neither is committed,
# public repo) and never the site's host, and the public origin the closing
# health hint names is DAWN_SITE_PLAY_ORIGIN, defaulting to play.<site host>.
# DAWN_SITE_ORIGIN in the environment wins over scripts/repo.env, as for every
# other reader of that file; the file is read in a subshell so that it cannot
# overwrite what the caller set. (The LSP gateway's accepted Origin is the
# repo.env this deploy ships, not this shell's environment.)
site_origin="${DAWN_SITE_ORIGIN:-$(. "$repo/scripts/repo.env" && printf '%s' "$DAWN_SITE_ORIGIN")}"
[ -n "$site_origin" ] || { echo "error: scripts/repo.env names no DAWN_SITE_ORIGIN" >&2; exit 1; }
site_host="${site_origin#*://}"
site_host="${site_host%%/*}"
site_host="${site_host%%:*}"
play_origin="${DAWN_SITE_PLAY_ORIGIN:-https://play.$site_host}"
if ! printf '%s' "$play_origin" | grep -Eq '^https?://[A-Za-z0-9.:-]+$'; then
  echo "error: DAWN_SITE_PLAY_ORIGIN is \"$play_origin\", not an origin (http(s)://host[:port])." >&2
  exit 2
fi
if [ "$preflight_only" = 0 ]; then
  deploy_host="${DEPLOY_HOST:-}"
  if [ -z "$deploy_host" ]; then
    echo "refusing to deploy: DEPLOY_HOST is unset or empty." >&2
    echo "  Name the server to install the runner on; it is not derived from the site's name." >&2
    exit 1
  fi
  if ! printf '%s' "$deploy_host" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9.:-]*$'; then
    echo "refusing to deploy: DEPLOY_HOST is not a host name or address." >&2
    exit 1
  fi
  if [ "$deploy_host" = "$site_host" ]; then
    echo "refusing to deploy: DEPLOY_HOST is the site's own host ($site_host)," >&2
    echo "  which resolves to the CDN in front of the pages and does not carry ssh." >&2
    exit 1
  fi
  HOST="${DEPLOY_USER:?set DEPLOY_USER to the server login name}@$deploy_host"
fi
canary_no_previous="${DAWN_PLAY_CANARY_NO_PREVIOUS:-0}"
case "$canary_no_previous" in
  0|1) ;;
  *)
    echo "refusing to deploy: DAWN_PLAY_CANARY_NO_PREVIOUS must be 0 or 1 (got \"$canary_no_previous\")." >&2
    exit 1 ;;
esac
REMOTE=/opt/dawn
NATIVE_BIN="${DAWN_NATIVE_BIN:-dawnc-linux-x86_64}"
case "$NATIVE_BIN" in
  /*) ;;
  *) NATIVE_BIN="$PWD/$NATIVE_BIN" ;;
esac
# The runner (docs/playground-native-runner-design.md): the
# process-per-request binary dawn-play-native.socket starts. Built like the
# compiler, off the server, because the server has no C compiler and gets none:
#   ./dawnc-linux-x86_64 build playground -o dawn-play-linux-x86_64
# It is the only runner since K5, so there is no longer a way to deploy
# without it (DAWN_PLAY_NATIVE=0 shipped the JVM runner alone).
PLAY_NATIVE_BIN="${DAWN_PLAY_NATIVE_BIN:-dawn-play-linux-x86_64}"
case "$PLAY_NATIVE_BIN" in
  /*) ;;
  *) PLAY_NATIVE_BIN="$PWD/$PLAY_NATIVE_BIN" ;;
esac

# Used by the rollback copy below.
backup_failed() {
  echo "error: could not make a rollback copy; nothing was deployed." >&2
  echo "  Free some space, or set DAWN_DEPLOY_NO_BACKUP=1 to deploy without one." >&2
  exit 1
}

# Building the native release artifact is an independent, expensive gate and
# is deliberately not hidden inside a production deploy.  Reuse the exact
# artifact already verified by release-native.sh / CI.
if [ ! -x "$NATIVE_BIN" ]; then
  echo "error: $NATIVE_BIN is missing or not executable" >&2
  echo "build it first with: ./scripts/release-native.sh -o dawnc-linux-x86_64" >&2
  exit 1
fi
VERSION=$(sed -n 's/^pub const VERSION: String = "\(.*\)"$/\1/p' selfhost/src/version.dawn)
NATIVE_VERSION=$("$NATIVE_BIN" version)
# A binary that carries a build manifest appends its digest, ` b1:<12 hex>`;
# one built without it prints the bare line. Either is this tree's version.
# The digest is matched exactly, so a malformed tail still stops the deploy;
# the hex digits are spelled out because a range follows the locale's order.
NATIVE_BUILD=${NATIVE_VERSION#"dawnc $VERSION (native)"}
if [ "$NATIVE_BUILD" = "$NATIVE_VERSION" ] ||
    ! [[ -z "$NATIVE_BUILD" || "$NATIVE_BUILD" =~ ^\ b1:[0123456789abcdef]{12}$ ]]; then
  echo "error: native artifact says '$NATIVE_VERSION', expected dawnc $VERSION (native) [b1:<12 hex>]" >&2
  exit 1
fi

# The runner is checked the way the compiler is: before anything is shipped,
# against what this tree says. The toolchain id is what `dawnc version` prints
# after its name ("0.110.0 b1:<12 hex>"); the unit gets it as PLAY_TOOLCHAIN_ID
# so that /health answers without a child, and the binary is asked for /health
# with that id, here, on this machine (no server, no sandbox: /health runs
# nothing). A binary built from another tree, or one that cannot start, stops
# the deploy here and not after the restart.
PLAY_TOOLCHAIN_ID="${VERSION}${NATIVE_BUILD}"
if [ ! -x "$PLAY_NATIVE_BIN" ]; then
  echo "error: $PLAY_NATIVE_BIN is missing or not executable" >&2
  echo "build it first with: ./dawnc-linux-x86_64 build playground -o dawn-play-linux-x86_64" >&2
  exit 1
fi
PLAY_NATIVE_HEALTH=$(printf 'GET /health HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n' |
  PLAY_TOOLCHAIN_ID="$PLAY_TOOLCHAIN_ID" "$PLAY_NATIVE_BIN" serve 2>/dev/null || true)
case "$PLAY_NATIVE_HEALTH" in
  *'"ok":true,"version":"'"$VERSION"'"'*) ;;
  *)
    echo "error: $PLAY_NATIVE_BIN does not answer /health as release $VERSION:" >&2
    printf '%s\n' "$PLAY_NATIVE_HEALTH" >&2
    exit 1 ;;
esac

# The local preflight has no server credentials or connection. It checks full
# identities independently of the short version strings used by the canary.
python3 playground/deploy/preflight.py --native "$NATIVE_BIN" --runner "$PLAY_NATIVE_BIN"
if [ "$preflight_only" = 1 ]; then
  exit 0
fi

# The runner runs commands from the unit's default PATH. They are
# coreutils, util-linux and a C compiler for native `dawnc build`: `timeout`
# bounds a job, `flock` is the gate, `head` bounds a read, `chmod` and `rm`
# prepare and clear a request's directory, `cc` compiles emitted C to ELF.
echo "=== checking $HOST has the commands the runner runs ==="
# shellcheck disable=SC2016  # $c is the remote shell's
if ! ssh "$HOST" 'PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
  missing=""
  for c in timeout flock head chmod rm sh cc; do
    command -v "$c" >/dev/null 2>&1 || missing="$missing $c"
  done
  if [ -n "$missing" ]; then echo "missing:$missing" >&2; exit 1; fi'; then
  echo "error: the server lacks a command the runner needs (timeout, flock, head, chmod, rm, sh, cc)" >&2
  exit 1
fi

# Which runner nginx sends /api/run to is the server's configuration, changed
# by hand, so it is read, never assumed: the deploy used to end with "nginx
# still routes to the JVM runner" after every run, and was wrong once the switch
# had been made (#682). Read-only: the effective config (`nginx -T`, which needs
# root) or else the files under /etc/nginx, reduced to the proxy_pass target of
# the /api/run location. The `: nginx-routing` no-op is a marker for the deploy
# guards' ssh stub.
#
# It is read before anything is shipped because since K5 the answer can stop
# the deploy: the JVM runner is gone, so a host whose nginx still sends
# /api/run to its old port would be left serving whatever that process still
# runs, from sources this deploy no longer ships. That host must be switched
# first (DEPLOY.md, "Retiring the JVM runner"). A config that cannot be read,
# or names an upstream that is neither, is "cannot tell": a warning, not a
# refusal, as before.
# shellcheck disable=SC2016
REMOTE_ROUTING=': nginx-routing
  { sudo -n nginx -T 2>/dev/null || cat $(find /etc/nginx -type f 2>/dev/null) 2>/dev/null; } |
  awk "
    /^[ \t]*#/ { next }
    /location[^{]*\/api\/run[ \t]*\{/ { inloc = 1; next }
    /^[ \t]*location[ \t]/ { inloc = 0 }
    inloc && /proxy_pass/ { t = \$0; sub(/^.*proxy_pass[ \t]+/, \"\", t); sub(/;.*/, \"\", t); print t; inloc = 0 }
  "
'
echo "=== reading which runner nginx on $HOST routes /api/run to ==="
# shellcheck disable=SC2029
ROUTING_TARGETS=$(ssh "$HOST" "$REMOTE_ROUTING" 2>/dev/null | sed '/^$/d' | sort -u || true)
case "$ROUTING_TARGETS" in
  http://unix:*) ROUTING_LINE="nginx routes /api/run to the runner's socket ($ROUTING_TARGETS)." ;;
  http://127.0.0.1:8087/*|http://localhost:8087/*)
    echo "error: nginx routes /api/run to the JVM runner's port ($ROUTING_TARGETS), and this release has no JVM runner." >&2
    echo "  Point nginx at the runner's socket first (playground/deploy/nginx-play.conf; DEPLOY.md, \"Retiring the JVM runner\")." >&2
    exit 1 ;;
  "") ROUTING_LINE="cannot tell which runner nginx routes /api/run to: no proxy_pass found (config unreadable?). Check the server's nginx config." ;;
  *) ROUTING_LINE="cannot tell which runner nginx routes /api/run to: unrecognised upstream(s): $(printf '%s' "$ROUTING_TARGETS" | tr '\n' ' '). Check the server's nginx config." ;;
esac
echo "$ROUTING_LINE"

echo "=== syncing to $HOST:$REMOTE ==="

# Rollback point. Before anything on the server is replaced, the live runner
# side (bin, playground, packages, scripts, samples) is copied to
# $REMOTE/.prev-<live version>-<UTC stamp>-runner and the newest 3 are kept
# (scripts/deploy-backup.sh, which has the reasons). It fails closed: if the
# copy cannot be made the deploy stops here, before the first rsync. A rerun
# of this commit after a run that stopped part way keeps that run's copy
# instead of copying the half-deployed tree; the --done call at the end is
# what marks a run as finished.
# DAWN_DEPLOY_NO_BACKUP=1 skips it, for a disk that cannot hold a copy.
# DEPLOY.md, "Rollback", says how to restore one.
if [ "${DAWN_DEPLOY_NO_BACKUP:-}" = 1 ]; then
  echo "warning: DAWN_DEPLOY_NO_BACKUP=1, deploying without a rollback copy" >&2
else
  echo "=== keeping a rollback copy on $HOST ==="
  # shellcheck disable=SC2029
  if ! ssh "$HOST" bash -s -- "$REMOTE" "$REMOTE" runner "cmd:$REMOTE/bin/dawnc" "$want_commit" \
      bin playground packages scripts site <scripts/deploy-backup.sh; then
    backup_failed
  fi
fi
# Stage every runtime artifact beside the live paths so live serving stays
# byte-identical throughout upload, canary, and sample warming. None of
# bin/dawnc, bin/dawn-play, packages/, playground/sandbox/run-sandboxed.sh,
# playground/answers, playground/toolchain.env, or the systemd units are
# replaced until REMOTE_SWAP.
rsync -avz "$NATIVE_BIN" "$HOST:$REMOTE/bin/.dawnc.next"
rsync -avz "$PLAY_NATIVE_BIN" "$HOST:$REMOTE/bin/.dawn-play.next"
rsync -avz --delete packages/ "$HOST:$REMOTE/.packages.next/"
# The runner's README and the LSP gateway. Not the runner's sources: until K5
# the JVM runner compiled them on every start (`dawn run /opt/dawn/playground`);
# the binary needs none of them, and the packages below ship for the Tile IR
# view and the language server, which read them per request.
rsync -avz playground/README.md playground/lsp_gateway.py "$HOST:$REMOTE/playground/"
# The project the language server opens a tileir program in (lsp_gateway.py):
# its manifest names ../../packages/tileir, tileref and tileinterp, which are
# $REMOTE/packages above, so the three must ship together.
rsync -avz --delete playground/lsp-tile/ "$HOST:$REMOTE/playground/lsp-tile/"
# The site origin the gateway accepts and the smoke sends, named once in
# scripts/repo.env: dawn-play-lsp.service reads it as its EnvironmentFile, and
# lsp_gateway.py and lsp-smoke.py read it through repo_env.py by path.
rsync -avz scripts/repo.env scripts/repo_env.py "$HOST:$REMOTE/scripts/"
# Stage run-sandboxed.sh beside the live wrapper so a failed canary or warm
# pass never replaces the sandbox script under the previous live runner.
# sudoers.dawn-play whitelists the exact staged path `.run-sandboxed.sh.next`
# (no wildcards) so the candidate exercises the new wrapper before swap.
rsync -avz --exclude='/run-sandboxed.sh' playground/sandbox/ "$HOST:$REMOTE/playground/sandbox/"
rsync -avz playground/sandbox/run-sandboxed.sh "$HOST:$REMOTE/playground/sandbox/.run-sandboxed.sh.next"
rsync -avz playground/deploy/ "$HOST:$REMOTE/playground/deploy/"
# Keep lsp-measure.py's deployed default repo-shaped: its location under
# /opt/dawn/playground/deploy resolves these samples under /opt/dawn/site.
# --delete: the tree is the only source of these files, so anything left in the
# directory by hand is removed rather than kept beside a measurement run.
rsync -avz --delete site/play-ui/samples/ \
  "$HOST:$REMOTE/site/play-ui/samples/"
# shellcheck disable=SC2029
ssh "$HOST" "
  set -e
  chmod 755 '$REMOTE/bin/.dawnc.next' '$REMOTE/bin/.dawn-play.next' '$REMOTE/playground/sandbox/.run-sandboxed.sh.next'
  mkdir -p '$REMOTE/site/play-ui/samples'
  if ! sudo cmp -s '$REMOTE/playground/sandbox/sudoers.dawn-play' /etc/sudoers.d/dawn-play 2>/dev/null; then
    sudo visudo -cf '$REMOTE/playground/sandbox/sudoers.dawn-play'
    sudo install -m 440 -o root -g root '$REMOTE/playground/sandbox/sudoers.dawn-play' /etc/sudoers.d/dawn-play
  fi
"

# The remote half of the LSP restart (run after REMOTE_SWAP so dawn-play-lsp
# restarts onto the swapped-in dawnc and packages, and is never touched if the
# canary or warm pass fails). It is a variable rather than an inline argument
# so the contract test can run it here against stubbed systemctl: this is the
# least-executed code in the deploy, and it used to restart dawn-play-lsp
# unconditionally under `set -e`, so a machine that had not been through
# DEPLOY.md step 6 failed its next deploy, after the rsyncs.
# shellcheck disable=SC2016  # $LSP_INSTALLED is the remote shell's, not ours
REMOTE_RESTART='
  set -e
  LSP_INSTALLED=1
  systemctl cat dawn-play-lsp.service >/dev/null 2>&1 || LSP_INSTALLED=0
  if [ "$LSP_INSTALLED" = 0 ]; then
    echo "skip: dawn-play-lsp.service is not installed on this host."
    echo "      Install the systemd units first: DEPLOY.md step 6."
  else
    sudo systemctl restart dawn-play-lsp
    sudo systemctl is-active --quiet dawn-play-lsp
    /usr/bin/python3 -I -B /opt/dawn/playground/deploy/lsp-smoke.py
  fi
'

# The canary, before the swap: the binary this deploy ships against the one
# that is live, as dawn-play (the user the units run as, whom sudoers lets run
# the sandbox wrapper), both started per request the way the socket unit
# starts them, with the unit's environment overridden to the staged quartet
# (.dawnc.next, .packages.next, .run-sandboxed.sh.next) so live serving stays
# untouched until swap (playground/deploy/canary-check.py has the cases and
# thresholds): the candidate's own expected answers and access lines, the same
# answers as the previous runner, and on /run hello and /check hello, 20 spaced
# requests each, a p95 at most 1.15 x the previous one's + 100 ms. A runner
# change that is meant to change an answer says so with
# DAWN_PLAY_CANARY_ACCEPT_DIFF=1; the differences are printed either way. It
# adds roughly 2 to 4 minutes to a deploy. A failure leaves the previous live
# binary, compiler, packages, sandbox script, and units untouched.
# A deploy crossing an incompatible runtime boundary (for example the one-time
# JVM to pure-native runner cutover) may set DAWN_PLAY_CANARY_NO_PREVIOUS=1 to
# skip comparing against the incompatible previous binary while still running
# all candidate expectations, absolute latency ceilings, warm and live checks.
# shellcheck disable=SC2016  # the remote shell's variables
REMOTE_CANARY='
  set -e
  R=/opt/dawn
  D=/opt/dawn/playground/deploy
  B=/opt/dawn/bin
  P=/opt/dawn/playground
  ACCEPT=""
  if [ "$ACCEPT_DIFF" = 1 ]; then ACCEPT=--accept-diff; fi
  if [ "$NO_PREVIOUS" = 1 ]; then
    # shellcheck disable=SC2086  # ACCEPT is a flag or nothing
    sudo -n -u dawn-play /usr/bin/python3 -I -B "$D/canary-check.py" \
      --candidate "$B/.dawn-play.next" --no-previous \
      --unit "$D/dawn-play-native@.service" --toolchain-id "$TOOLCHAIN_ID" \
      --set "DAWNC_BIN=$B/.dawnc.next" \
      --set "PLAY_PACKAGES=$R/.packages.next" \
      --set "PLAY_SANDBOX_SCRIPT=$P/sandbox/.run-sandboxed.sh.next" $ACCEPT
  else
    # shellcheck disable=SC2086  # ACCEPT is a flag or nothing
    sudo -n -u dawn-play /usr/bin/python3 -I -B "$D/canary-check.py" \
      --candidate "$B/.dawn-play.next" --previous "$B/dawn-play" \
      --unit "$D/dawn-play-native@.service" \
      --prev-env-from /etc/systemd/system/dawn-play-native@.service \
      --toolchain-id "$TOOLCHAIN_ID" \
      --set "DAWNC_BIN=$B/.dawnc.next" \
      --set "PLAY_PACKAGES=$R/.packages.next" \
      --set "PLAY_SANDBOX_SCRIPT=$P/sandbox/.run-sandboxed.sh.next" $ACCEPT
  fi
'
# The sample answers (play/answers, docs/playground-native-runner-design.md
# 4.4), made before the swap and by the binary that is about to go live against
# the staged quartet (.dawnc.next, .packages.next, .run-sandboxed.sh.next). Its
# `warm` subcommand sends every sample in the tree just synced through its own
# routes, as dawn-play so that the jobs go through the real sandbox, into a
# staging directory under the work root. The staged files are copied into
# answers.next and only swapped over live answers inside REMOTE_SWAP. A sample
# that does not get an answer stops the deploy here with the previous live
# stack untouched: see play/warm.dawn for why that is a failure and not a warning.
# shellcheck disable=SC2016  # the remote shell's variables
REMOTE_WARM='
  set -e
  R=/opt/dawn
  D=/opt/dawn/playground/deploy
  B=/opt/dawn/bin
  P=/opt/dawn/playground
  STAGE=/var/lib/dawn-play/work/answers-stage
  sudo -n -u dawn-play /usr/bin/python3 -I -B "$D/canary-check.py" --warm \
    --candidate "$B/.dawn-play.next" --unit "$D/dawn-play-native@.service" --toolchain-id "$TOOLCHAIN_ID" \
    --set "DAWNC_BIN=$B/.dawnc.next" \
    --set "PLAY_PACKAGES=$R/.packages.next" \
    --set "PLAY_SANDBOX_SCRIPT=$P/sandbox/.run-sandboxed.sh.next" \
    --samples /opt/dawn/site/play-ui/samples --stage "$STAGE"
  rm -rf "$P/answers.next"
  mkdir -m 755 "$P/answers.next"
  cp "$STAGE"/* "$P/answers.next/"
  chmod 644 "$P/answers.next/"*
'
# The swap, with drain-before-mutate, automatic pre-swap snapshot + rollback
# trap, socket --live check, and LSP restart/smoke before snapshot cleanup.
# Before touching any live file:
#   1. Snapshot the active binaries, sandbox script, toolchain.env, and active
#      systemd units into $SNAP.
#   2. Stop dawn-play-native.socket and wait up to DAWN_DRAIN_WAIT_SECS (15s)
#      for any active dawn-play-native@*.service instances to exit so no live
#      previous runner can ever mix with a newly swapped sandbox/compiler/packages.
#   3. Swap packages, answers, dawnc, run-sandboxed.sh, toolchain.env, dawn-play,
#      and systemd units, daemon-reload, start dawn-play-native.socket, run
#      canary-check.py --live, and restart + smoke-test dawn-play-lsp.
# If any step fails, restore_prev stops the socket, restores all live files,
# directories, and systemd units, reloads and starts the socket, and restarts
# dawn-play-lsp. restore_prev deletes $SNAP ONLY when every recovery command
# succeeded; on any rollback error $SNAP is preserved and its path is printed.
# shellcheck disable=SC2016  # the remote shell's variables
REMOTE_SWAP_BODY='
  set -e
  R="${DAWN_REMOTE_ROOT:-/opt/dawn}"
  UNIT_DIR="${DAWN_UNIT_DIR:-/etc/systemd/system}"
  DRAIN_LIMIT="${DAWN_DRAIN_WAIT_SECS:-15}"
  D="$R/playground/deploy"
  B="$R/bin"
  P="$R/playground"
  SNAP="$R/.swap-prev.$$"
  SWAPPED=0
  SOCK_WAS_ACTIVE=0

  stop_and_drain_play() {
    sudo systemctl stop dawn-play-native.socket || return 1
    drain_left="$DRAIN_LIMIT"
    while :; do
      if ! active_inst="$(sudo systemctl list-units --type=service --state=active --no-legend --plain '\''dawn-play-native@*'\'')"; then
        echo "error: failed to query active dawn-play-native@* instances" >&2
        return 1
      fi
      if [ -z "$active_inst" ]; then
        return 0
      fi
      if [ "$drain_left" -le 0 ]; then
        echo "error: active dawn-play-native@* instances did not drain within ${DRAIN_LIMIT}s" >&2
        return 1
      fi
      sleep 1
      drain_left=$((drain_left - 1))
    done
  }

  restore_prev() {
    set +e
    restore_ok=1
    if [ "$SWAPPED" = 1 ]; then
      echo "error: swap or post-swap verification failed; rolling back live runner, compiler, packages, sandbox, answers, toolchain.env, and systemd units" >&2
      if ! stop_and_drain_play; then
        restore_ok=0
        echo "error: failed to stop and drain active runner instances before rollback" >&2
      elif [ -d "$SNAP" ]; then
        if [ -d "$R/.packages.prev" ]; then
          rm -rf "$R/.packages.failed" || restore_ok=0
          if [ -d "$R/packages" ]; then mv "$R/packages" "$R/.packages.failed" || restore_ok=0; fi
          mv "$R/.packages.prev" "$R/packages" || restore_ok=0
          rm -rf "$R/.packages.failed" || restore_ok=0
        fi
        if [ -d "$P/answers.prev" ]; then
          rm -rf "$P/answers.failed" || restore_ok=0
          if [ -d "$P/answers" ]; then mv "$P/answers" "$P/answers.failed" || restore_ok=0; fi
          mv "$P/answers.prev" "$P/answers" || restore_ok=0
          rm -rf "$P/answers.failed" || restore_ok=0
        fi
        if [ -f "$SNAP/dawnc" ]; then
          (cp -p "$SNAP/dawnc" "$B/.dawnc.rb" && mv "$B/.dawnc.rb" "$B/dawnc") || restore_ok=0
        fi
        if [ -f "$SNAP/run-sandboxed.sh" ]; then
          (cp -p "$SNAP/run-sandboxed.sh" "$P/sandbox/.run-sandboxed.sh.rb" && mv "$P/sandbox/.run-sandboxed.sh.rb" "$P/sandbox/run-sandboxed.sh") || restore_ok=0
        fi
        if [ -f "$SNAP/toolchain.env" ]; then
          (cp -p "$SNAP/toolchain.env" "$P/toolchain.env.rb" && mv "$P/toolchain.env.rb" "$P/toolchain.env") || restore_ok=0
        fi
        if [ -f "$SNAP/dawn-play" ]; then
          (cp -p "$SNAP/dawn-play" "$B/.dawn-play.rb" && mv "$B/.dawn-play.rb" "$B/dawn-play") || restore_ok=0
        fi
        UNIT_RB=0
        for u in dawn-play-native.socket dawn-play-native@.service; do
          if [ -f "$SNAP/units/$u" ]; then
            sudo install -m 644 "$SNAP/units/$u" "$UNIT_DIR/$u" || restore_ok=0
            UNIT_RB=1
          fi
        done
        if [ "$UNIT_RB" = 1 ]; then
          sudo systemctl daemon-reload || restore_ok=0
        fi
        if [ "$restore_ok" = 1 ]; then
          if [ "$SOCK_WAS_ACTIVE" = 1 ] || [ "$UNIT_RB" = 1 ]; then
            sudo systemctl start dawn-play-native.socket || restore_ok=0
          fi
          if systemctl cat dawn-play-lsp.service >/dev/null 2>&1; then
            sudo systemctl restart dawn-play-lsp || restore_ok=0
          fi
        else
          echo "error: refusing to start dawn-play-native.socket after incomplete rollback; restore manually from $SNAP" >&2
        fi
      else
        restore_ok=0
      fi
    elif [ "$SOCK_WAS_ACTIVE" = 1 ]; then
      sudo systemctl start dawn-play-native.socket || restore_ok=0
    fi
    if [ "$restore_ok" = 1 ]; then
      rm -rf "$SNAP"
    else
      echo "error: automatic rollback encountered errors; preserving snapshot at $SNAP for manual recovery" >&2
    fi
  }

  rm -rf "$SNAP" "$R/.packages.prev" "$P/answers.prev"
  mkdir -p "$SNAP/units"
  [ -f "$B/dawn-play" ] && cp -p "$B/dawn-play" "$SNAP/dawn-play"
  [ -f "$B/dawnc" ] && cp -p "$B/dawnc" "$SNAP/dawnc"
  [ -f "$P/sandbox/run-sandboxed.sh" ] && cp -p "$P/sandbox/run-sandboxed.sh" "$SNAP/run-sandboxed.sh"
  [ -f "$P/toolchain.env" ] && cp -p "$P/toolchain.env" "$SNAP/toolchain.env"
  for u in dawn-play-native.socket dawn-play-native@.service; do
    [ -f "$UNIT_DIR/$u" ] && cp -p "$UNIT_DIR/$u" "$SNAP/units/$u"
  done

  trap '\''rc=$?; if [ "$rc" -ne 0 ]; then restore_prev; fi; exit "$rc"'\'' EXIT

  # Stop accepting new connections and wait for in-flight runner instances to
  # exit before mutating any live file so no old runner mixes with new sandbox.
  if sudo systemctl is-active --quiet dawn-play-native.socket; then
    SOCK_WAS_ACTIVE=1
  fi
  stop_and_drain_play

  SWAPPED=1

  if [ -d "$R/packages" ]; then mv "$R/packages" "$R/.packages.prev"; fi
  mv "$R/.packages.next" "$R/packages"
  if [ -d "$P/answers" ]; then mv "$P/answers" "$P/answers.prev"; fi
  mv "$P/answers.next" "$P/answers"
  mv "$B/.dawnc.next" "$B/dawnc"
  mv "$P/sandbox/.run-sandboxed.sh.next" "$P/sandbox/run-sandboxed.sh"
  printf "PLAY_TOOLCHAIN_ID=\"%s\"\n" "$TOOLCHAIN_ID" >"$P/toolchain.env.next"
  mv "$P/toolchain.env.next" "$P/toolchain.env"
  mv "$B/.dawn-play.next" "$B/dawn-play"

  UNITS_CHANGED=0
  for u in dawn-play-native.socket dawn-play-native@.service; do
    if ! cmp -s "$D/$u" "$UNIT_DIR/$u"; then
      sudo install -m 644 "$D/$u" "$UNIT_DIR/$u"
      UNITS_CHANGED=1
    fi
  done
  if [ "$UNITS_CHANGED" = 1 ]; then sudo systemctl daemon-reload; fi
  sudo systemctl enable dawn-play-native.socket
  sudo systemctl start dawn-play-native.socket
  sudo systemctl is-active --quiet dawn-play-native.socket
  sudo -n -u dawn-play /usr/bin/python3 -I -B "$D/canary-check.py" --live --toolchain-id "$TOOLCHAIN_ID" --samples /opt/dawn/site/play-ui/samples
'
# shellcheck disable=SC2016  # the remote shell's variables
REMOTE_SWAP_CLEANUP='
  trap - EXIT
  rm -rf "$SNAP" "$R/.packages.prev" "$P/answers.prev"
'
REMOTE_SWAP="$REMOTE_SWAP_BODY
$REMOTE_RESTART
$REMOTE_SWAP_CLEANUP"
CANARY_ENV="TOOLCHAIN_ID='$PLAY_TOOLCHAIN_ID'; ACCEPT_DIFF='${DAWN_PLAY_CANARY_ACCEPT_DIFF:-}'; NO_PREVIOUS='$canary_no_previous';"
echo "=== checking the new runner against the live one (canary) ==="
# shellcheck disable=SC2029
if ! ssh "$HOST" "$CANARY_ENV $REMOTE_CANARY"; then
  echo "error: the runner canary failed its check; the new binary was not swapped in." >&2
  echo "  The previous live runner, compiler, packages, sandbox script, and units are untouched." >&2
  echo "  Fix and redeploy, or restore the rollback copy (playground/deploy/DEPLOY.md, \"Rollback copies\")." >&2
  exit 1
fi
echo "=== warming the sample answers with the new runner ==="
# shellcheck disable=SC2029
if ! ssh "$HOST" "$CANARY_ENV $REMOTE_WARM"; then
  echo "error: the sample answers could not be warmed; the new binary was not swapped in." >&2
  echo "  The previous live runner, compiler, packages, sandbox script, and units are untouched. Read the warm: lines above." >&2
  exit 1
fi
echo "=== swapping the runner in, checking through the socket, and restarting LSP ==="
# shellcheck disable=SC2029
if ! ssh "$HOST" "$CANARY_ENV $REMOTE_SWAP"; then
  echo "error: the new runner swap failed and was rolled back (or check live status if rollback errored)." >&2
  echo "  Read journalctl -u 'dawn-play-native@*' and systemctl status dawn-play-native.socket;" >&2
  echo "  restore the rollback copy if it did not recover (playground/deploy/DEPLOY.md, \"Rollback copies\")." >&2
  exit 1
fi

# Finished: the next deploy copies what is live now. Only a warning when it
# fails, since the runner is already live; a rerun of this same commit would
# then keep the older copy (DEPLOY.md, "Rollback copies").
# shellcheck disable=SC2029
if ! ssh "$HOST" bash -s -- --done "$REMOTE" runner <scripts/deploy-backup.sh; then
  echo "warning: could not clear $REMOTE/.deploy-pending-runner; remove it by hand" >&2
fi

echo "=== done ==="
# The public health endpoint is on the API's public origin, which is not
# necessarily this server's name: several servers can answer one origin, and
# the five `/api/*` endpoints follow the origin the pages were built with
# (docs/site-cdn-design.md). PLAY_HEALTH_URL overrides the whole URL.
echo "the runner is live on $deploy_host at /run/dawn-play/http.sock and passed its checks."
echo "$ROUTING_LINE"
echo "verify: curl ${PLAY_HEALTH_URL:-$play_origin/api/health}"
echo "   and: PLAY_API_URL=$play_origin/api PLAY_EXPECT_ORIGIN=$play_origin python3 -B scripts/play-live-check.py"
