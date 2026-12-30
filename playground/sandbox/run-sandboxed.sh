#!/bin/sh
# Run one command inside a throwaway systemd sandbox. Invoked by the dawn-play
# runner as `sudo -n run-sandboxed.sh run <id> <workdir> <cmd> [args...]`, and
# as `sudo -n run-sandboxed.sh stop <id>` when that command outlives the
# runner's time limit; whitelisted for the dawn-play user in sudoers (see
# sudoers.dawn-play). Everything the runner
# passes is untrusted, so this script hardcodes every limit and never interprets
# the arguments as anything but a literal argv to exec.
#
# Threat model: the command compiles/runs arbitrary user Dawn code via native
# `dawnc` and executes the resulting binary. Each invocation must not touch the
# network, the filesystem outside its own temp dir, other processes, or more
# than its slice of CPU/RAM/time.
#
# The runner passes the request's `box/` as <workdir>, not the request
# directory itself: the command's output files sit one level up, where the
# unit cannot rename or replace them (playground/src/play/exec.dawn).
set -eu

# The unit is named after an id the runner picks, 32 lowercase hex digits, so
# the runner can stop exactly the unit it started. It used to be anonymous,
# and on a timeout the runner could only SIGKILL `sudo`, which does not reach
# the unit `systemd-run --wait` started: the unit ran on to RuntimeMaxSec while
# the runner's gate admitted the next request (the same run/stop shape as
# run-lsp-sandboxed.sh). The id cannot name anything but a unit with this
# prefix.
PREFIX=dawn-play-run-

valid_id() {
  [ "${#1}" -eq 32 ] || return 1
  case "$1" in
    *[!0-9a-f]*) return 1 ;;
  esac
}

action=${1:-}
case "$action" in
  run)
    [ "$#" -ge 4 ] || { echo "run-sandboxed: expected run <id> <workdir> <cmd...>" >&2; exit 2; }
    ;;
  stop)
    [ "$#" -eq 2 ] || { echo "run-sandboxed: expected stop <id>" >&2; exit 2; }
    ;;
  *)
    echo "run-sandboxed: expected run or stop" >&2
    exit 2
    ;;
esac
valid_id "$2" || { echo "run-sandboxed: invalid unit id" >&2; exit 2; }
unit="${PREFIX}$2"
if [ "$action" = stop ]; then
  exec /usr/bin/systemctl stop "${unit}.service"
fi
shift 2

WORKDIR="$1"
shift

# Refuse anything but an absolute path under a playground work root, so a
# compromised runner can't point the sandbox's writable path at, say, /etc.
# The server uses /var/lib/dawn-play/work (NOT /tmp: DynamicUser implies a
# private /tmp that ReadWritePaths can't bind into); /tmp/dawn-play-* stays
# allowed for ad-hoc local testing.
case "$WORKDIR" in
  /var/lib/dawn-play/work/* | /tmp/dawn-play-*) : ;;
  *) echo "run-sandboxed: refusing workdir $WORKDIR" >&2; exit 3 ;;
esac

# The largest file the unit may write, its stdout included: the runner opened
# that file and the unit writes through the descriptor, but RLIMIT_FSIZE is
# the writer's, so it applies all the same. MemoryMax bounds what the private
# /tmp can hold; nothing bounded the disk under the work root, and a program
# printing at full speed for the length of its run left gigabytes behind on
# the host the blog shares. A playground executable or Core IR dump is a few
# megabytes and the runner shows 64 KB of output, so 32 MB is far from both.
SANDBOX_FSIZE=32M

# Cap native C backend parallelism inside the 512M transient unit: systemd-run
# starts with a clean environment, so an uncapped `dawnc build` defaults to
# host `nproc` parallel `cc1` workers alongside resident `dawnc`, which trips
# MemoryMax=512M OOM kill on heavy Tile IR samples (flash_attn, host_launch).
# Pinning DAWN_CC_JOBS=1 keeps peak memory well inside 512M without relaxing
# the cgroup ceiling or host slice budget.
SANDBOX_CC_JOBS=1
SANDBOX_COMPILER_JOBS=1

exec systemd-run \
  --quiet --wait --pipe --collect \
  --unit="$unit" \
  --setenv=DAWN_CC_JOBS=$SANDBOX_CC_JOBS \
  --setenv=DAWN_COMPILER_JOBS=$SANDBOX_COMPILER_JOBS \
  --property=DynamicUser=yes \
  --property=PrivateNetwork=yes \
  --property=PrivateDevices=yes \
  --property=ProtectSystem=strict \
  --property=ProtectHome=yes \
  --property=ProtectProc=invisible \
  --property="InaccessiblePaths=-/opt/dawnop -/opt/vaultwarden -/var/www -/etc/letsencrypt -/etc/nginx" \
  --property=ProtectKernelTunables=yes \
  --property=ProtectKernelModules=yes \
  --property=ProtectControlGroups=yes \
  --property=RestrictNamespaces=yes \
  --property=RestrictSUIDSGID=yes \
  --property=LockPersonality=yes \
  --property=NoNewPrivileges=yes \
  --property=CapabilityBoundingSet= \
  --property=SystemCallFilter=@system-service \
  --property=SystemCallFilter=~@privileged \
  --property=MemoryMax=512M \
  --property=MemorySwapMax=0 \
  --property=TasksMax=64 \
  --property=LimitFSIZE=$SANDBOX_FSIZE \
  --property=UMask=0000 \
  --property=CPUQuota=200% \
  --property=RuntimeMaxSec=15 \
  --property=TimeoutStopSec=3s \
  --property=WorkingDirectory="$WORKDIR" \
  --property=ReadWritePaths="$WORKDIR" \
  --property=BindReadOnlyPaths=/opt/dawn \
  -- "$@"
