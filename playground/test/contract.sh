#!/bin/sh
# Contract test for dawn-play: boots the native runner in local (direct) mode,
# drives /run, /check and /compile (c, core, tile) through every branch, checks
# the JSON responses and the access log, then shuts it down.
# Requires: a native dawnc (PLAY_TEST_DAWNC or prepared native tool), a C
# compiler (CC, default cc), python3 (for JSON assertions and the socket), curl.
# Zero JDK or JVM usage anywhere in this contract.
set -e

unset DAWN_SEED_CHAIN DAWN_SEED
export JAVA_HOME=/nonexistent

# The Python entry validates the stable selector before any build or session.
# Its child returns only after this shell's EXIT cleanup has completed.
if [ "${1:-}" != --execute-selector ]; then
  exec python3 -I -B "$(dirname "$0")/contract_shards.py" "$@"
fi
shift
[ "$#" = 0 ] || exit 2
: "${PLAY_CONTRACT_GROUPS:?validated groups are required}"
: "${PLAY_CONTRACT_GROUP_LOG:?a private completion log is required}"
if [ -n "${DAWN_PLAY_CONTRACT_JOBS:-}" ]; then
  case "$DAWN_PLAY_CONTRACT_JOBS" in
    ''|*[!0-9]*|0)
      echo "FAIL: DAWN_PLAY_CONTRACT_JOBS must be a positive integer: $DAWN_PLAY_CONTRACT_JOBS" >&2
      exit 2 ;;
  esac
  PLAY_JOBS=$DAWN_PLAY_CONTRACT_JOBS
else
  PLAY_JOBS=$(python3 -c 'import os
c = len(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else (os.cpu_count() or 1)
print(max(1, min(c, 4)))')
fi
selected() { case " $PLAY_CONTRACT_GROUPS " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
completed() { printf '%s\n' "$1" >>"$PLAY_CONTRACT_GROUP_LOG"; }
cd "$(dirname "$0")/.."
ROOT=$(cd .. && pwd)

# The run wrapper's argument contract, which is all of it that runs without
# sudo and systemd: an action, a 32-hex unit id, and for `run` a work dir and
# a command. Everything else is refused (exit 2) before anything is executed,
# and a work dir outside the work roots is refused with 3.
WRAP=sandbox/run-sandboxed.sh
sh -n "$WRAP"
ID=0123456789abcdef0123456789abcdef
wrap_refuses() { # expected-status, args...
  want=$1; shift
  st=0; sh "$WRAP" "$@" >/dev/null 2>&1 || st=$?
  [ "$st" = "$want" ] || { echo "FAIL: run-sandboxed.sh $* exited $st, expected $want"; exit 1; }
}
wrap_refuses 2
wrap_refuses 2 /tmp/dawn-play-x true
wrap_refuses 2 run abc /tmp/dawn-play-x true
wrap_refuses 2 run "$ID" /tmp/dawn-play-x
wrap_refuses 2 stop ../../x
wrap_refuses 2 stop 0123456789ABCDEF0123456789abcdef
wrap_refuses 2 stop "$ID" extra
wrap_refuses 3 run "$ID" /etc true
echo "  ok  the run wrapper takes only run/stop with a unit id"

# The deploy pieces that run without a server.
python3 -I -B deploy/canary-check.py --self-test >/dev/null || { echo "FAIL: canary-check.py self-test"; exit 1; }
conf_count() { grep -c "$1" deploy/nginx-play.conf; }
if [ "$(conf_count 'proxy_pass http://unix:/run/dawn-play/http.sock:/')" != 4 ] ||
    [ "$(conf_count '127.0.0.1:8087')" != 0 ] ||
    [ "$(conf_count 'proxy_pass http://127.0.0.1:8088/lsp')" != 1 ] ||
    [ "$(conf_count 'client_body_timeout 10s')" != 3 ]; then
  echo "FAIL: nginx-play.conf does not send exactly the four runner locations to the runner's socket"; exit 1
fi
python3 -I -B deploy/nginx-cors-check.py --self-test >/dev/null || { echo "FAIL: nginx-cors-check.py self-test"; exit 1; }
python3 -I -B deploy/nginx-cors-check.py deploy/nginx-play.conf || { echo "FAIL: nginx-play.conf CORS"; exit 1; }
echo "  ok  canary check self-test; nginx routes the runner to its socket; nginx CORS on every runner route"

export PLAY_PACKAGES="$ROOT/packages"
export PLAY_TIMEOUT=3
export PLAY_COMPILE_TIMEOUT=60
export PLAY_UNSAFE_LOCAL=1

DAWNC_DIR=""
if [ -n "${PLAY_TEST_DAWNC:-}" ]; then
  DAWNC_REAL=$PLAY_TEST_DAWNC
  case "$DAWNC_REAL" in /*) ;; *) DAWNC_REAL="$ROOT/$DAWNC_REAL" ;; esac
  DAWNC_REAL=$(python3 -I -B "$ROOT/scripts/native_driver_contract.py" "$DAWNC_REAL") || exit 2
elif [ -x "$ROOT/dawnc-linux-x86_64" ]; then
  DAWNC_REAL=$(python3 -I -B "$ROOT/scripts/native_driver_contract.py" "$ROOT/dawnc-linux-x86_64") || exit 2
else
  DAWNC_CAND=$(cd "$ROOT" && bash -euc '. site/dawnc.sh; site_dawnc' 2>/dev/null || true)
  if [ -n "$DAWNC_CAND" ]; then
    case "$DAWNC_CAND" in /*) ;; *) DAWNC_CAND="$ROOT/$DAWNC_CAND" ;; esac
    DAWNC_REAL=$(python3 -I -B "$ROOT/scripts/native_driver_contract.py" "$DAWNC_CAND") || exit 2
  else
    DAWNC_DIR=$(mktemp -d "${TMPDIR:-/tmp}/dawn-play-dawnc.XXXXXX")
    "$ROOT/bin/dawn" emitc "$ROOT/selfhost/src/nmain.dawn" --split "$DAWNC_DIR/c" >"$DAWNC_DIR/build.log" 2>&1 &&
      "$ROOT/scripts/cc-units.sh" -o "$DAWNC_DIR/dawnc" "$DAWNC_DIR/c" >>"$DAWNC_DIR/build.log" 2>&1 ||
      { echo "FAIL: cannot build dawnc"; tail -n 20 "$DAWNC_DIR/build.log"; rm -rf "${DAWNC_DIR:?}"; exit 1; }
    DAWNC_REAL=$DAWNC_DIR/dawnc
  fi
fi

NATIVE_DIR=$(mktemp -d "${TMPDIR:-/tmp}/dawn-play-native.XXXXXX")
NATLOG="$NATIVE_DIR/calls"
: >"$NATLOG"
printf '#!/bin/sh\nprintf "%%s\\n" "$1" >>"%s"\nexec "%s" "$@"\n' "$NATLOG" "$DAWNC_REAL" >"$NATIVE_DIR/dawnc"
chmod 755 "$NATIVE_DIR/dawnc"
export DAWNC_BIN="$NATIVE_DIR/dawnc"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/dawn-play-work.XXXXXX")
export PLAY_WORK_ROOT="$WORK"
ANSWERS="$WORK.answers"
mkdir -p "$ANSWERS" "$WORK.cc-cache"
export PLAY_ANSWERS="$ANSWERS"
export DAWN_CC_CACHE_DIR="${DAWN_CC_CACHE_DIR:-$WORK.cc-cache}"
SOCK="dawn-play-test-$$-${WORK##*.}"
LOG=$(mktemp "${TMPDIR:-/tmp}/dawn-play-test.XXXXXX")
trap '{ [ -z "${RUNNER_BUILD_PID:-}" ] || kill -TERM "-$RUNNER_BUILD_PID" 2>/dev/null || kill -TERM "$RUNNER_BUILD_PID" 2>/dev/null || true; }; { [ -z "${SRV:-}" ] || kill -TERM "-$SRV" 2>/dev/null || true; }; { [ -z "$DAWNC_DIR" ] || rm -rf "${DAWNC_DIR:?}"; }; rm -rf "${WORK:?}" "${WORK:?}.ref" "${WORK:?}.cases" "${WORK:?}.bin" "${WORK:?}.answers" "${WORK:?}.cc-cache" "${WORK:?}.samples" "${WORK:?}.badsamples"; rm -f "${WORK:?}.canary"; { [ -z "$NATIVE_DIR" ] || rm -rf "$NATIVE_DIR"; }; { [ -z "${SRV2:-}" ] || kill -TERM "-$SRV2" 2>/dev/null || true; }; [ "${fail:-1}" = "0" ] && rm -f "$LOG" || echo "runner log: $LOG"; true' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# Overlap building the native runner (`dawnc build playground`) with the
# independent WebSocket/LSP bridge contract when both run in this selector.
RUNNER_BUILD_PID=""
if [ -z "${PLAY_TEST_NATIVE_BIN:-}" ] && selected lsp-session && [ "$PLAY_JOBS" -gt 1 ]; then
  mkdir -p "$WORK.bin"
  python3 -c 'import os, sys; os.setsid(); os.environ.pop("DAWN_SEED_CHAIN", None); os.environ.pop("DAWN_SEED", None); os.environ["JAVA_HOME"] = "/nonexistent"; os.execvp(sys.argv[1], sys.argv[1:])' \
    "$DAWNC_REAL" build "$ROOT/playground" -o "$WORK.bin/dawn-play" >"$WORK.bin/build.log" 2>&1 &
  RUNNER_BUILD_PID=$!
fi

if selected lsp-session; then
  PLAY_TEST_DAWNC="$DAWNC_REAL" ./test/lsp-contract.sh
  completed lsp-session
fi

if [ -n "${PLAY_TEST_NATIVE_BIN:-}" ]; then
  NATIVE_BIN=$PLAY_TEST_NATIVE_BIN
  [ -x "$NATIVE_BIN" ] || { echo "FAIL: PLAY_TEST_NATIVE_BIN=$NATIVE_BIN is not an executable"; exit 1; }
elif [ -n "$RUNNER_BUILD_PID" ]; then
  if ! wait "$RUNNER_BUILD_PID"; then
    RUNNER_BUILD_PID=""
    echo "FAIL: cannot build the runner"
    tail -n 20 "$WORK.bin/build.log"
    exit 1
  fi
  RUNNER_BUILD_PID=""
  NATIVE_BIN="$WORK.bin/dawn-play"
else
  mkdir -p "$WORK.bin"
  "$DAWNC_REAL" build "$ROOT/playground" -o "$WORK.bin/dawn-play" >"$WORK.bin/build.log" 2>&1 ||
    { echo "FAIL: cannot build the runner"; tail -n 20 "$WORK.bin/build.log"; exit 1; }
  NATIVE_BIN="$WORK.bin/dawn-play"
fi
echo "runner: $NATIVE_BIN"

PLAY_TOOLCHAIN_ID=$("$DAWNC_REAL" --version 2>/dev/null | tail -n 1 | sed -e 's/^dawnc //' -e 's/ (native)//')
export PLAY_TOOLCHAIN_ID

start_runner() { # socket, log
  python3 -c 'import os, sys; os.setsid(); os.environ.pop("LANG", None); os.environ["LC_ALL"] = "POSIX"; os.execvp(sys.argv[1], sys.argv[1:])' \
    python3 -I -B "$ROOT/playground/test/inetd.py" "$1" "$NATIVE_BIN" serve >"$2" 2>&1 &
}
start_runner "$SOCK" "$LOG"
SRV=$!
URL=http://localhost
curl() { command curl --abstract-unix-socket "$SOCK" "$@"; }

HEALTH_WAIT=${PLAY_TEST_HEALTH_WAIT:-60}
wait_started=$(date +%s)
deadline=$((wait_started + HEALTH_WAIT))
waited=""
until curl -s --noproxy '*' --max-time 5 -o /dev/null "$URL/health"; do
  if ! kill -0 "$SRV" 2>/dev/null && ! kill -0 "-$SRV" 2>/dev/null; then
    waited="exited before /health answered"; break
  fi
  if [ "$(date +%s)" -ge "$deadline" ]; then
    waited="did not answer /health within ${HEALTH_WAIT}s"; break
  fi
  sleep 0.3
done
if [ -n "$waited" ]; then
  echo "FAIL: the runner $waited (PLAY_TEST_HEALTH_WAIT=$HEALTH_WAIT)"
  echo "---- runner log, last 40 lines"
  tail -n 40 "$LOG" || true
  exit 1
fi
echo "runner answered /health after $(($(date +%s) - wait_started))s"

pass=0
fail=0
if selected main-http-session-including-cleanup; then
REQ_MAX=$((PLAY_COMPILE_TIMEOUT + PLAY_TIMEOUT + 10))
check() { # name, curl-data, python-assertion, [endpoint (default: run)]
  body=$(curl -s --noproxy '*' --max-time "$REQ_MAX" -X POST --data "$2" "$URL/${4:-run}" || true)
  if printf '%s' "$body" | python3 -c "import os,sys,json,re; raw=sys.stdin.read(); d=json.loads(raw); assert ($3), d" 2>/dev/null; then
    pass=$((pass + 1)); echo "  ok  $1"
  else
    fail=$((fail + 1)); echo "FAIL  $1"; echo "        $body"
  fi
}

health=$(curl -s --noproxy '*' --max-time 10 "$URL/health" || true)
echo "health: $health"
want_build=$("$DAWNC_REAL" --version 2>/dev/null | sed -n 's/^dawnc .* \(b1:[0-9a-f]*\)$/\1/p' | tail -n 1)
if printf '%s' "$health" | WANT_BUILD="$want_build" python3 -c "import os,sys,json,re; d=json.load(sys.stdin); assert d['ok'] is True and re.fullmatch(r'[0-9]+[.][0-9]+[.][0-9]+', d['version']) and re.fullmatch(r'b1:[0-9a-f]{12}', d['build']) and d['build'] == os.environ['WANT_BUILD'], d" 2>/dev/null; then
  pass=$((pass + 1)); echo "  ok  health carries the compiler version and build"
else
  fail=$((fail + 1)); echo "FAIL  health carries the compiler version and build (want build '$want_build')"
fi

check "hello runs, exit 0" \
  '{"code":"pub fn main() -> Unit !io = println(\"hi\")"}' \
  'd["ok"] and d["phase"]=="run" and d["exit"]==0 and d["output"]=="hi\n"'

check "exit and ms are JSON integers" \
  '{"code":"pub fn main() -> Unit !io = println(\"hi\")"}' \
  '"\"exit\":0" in raw and "\"exit\":0." not in raw and re.search(r"\"ms\":[0-9]+[,}]", raw)'

check "compile error, path sanitized" \
  '{"code":"pub fn main() -> Unit !io = println(nope)"}' \
  'not d["ok"] and d["phase"]=="compile" and "prog.dawn" in d["output"] and "/var/" not in d["output"] and "T/dawn-play" not in d["output"]'

check "runtime panic names its call site, exit 1" \
  '{"code":"pub fn main() -> Unit !io = panic(\"boom\")"}' \
  'd["phase"]=="run" and d["exit"]==1 and "panic: boom at prog.dawn:1:29\n" in d["output"]'

check "run output never names the work root" \
  '{"code":"fn f() -> Option[Int] = None\npub fn main() -> Unit !io = println(to_string(f()!))"}' \
  'd["phase"]=="run" and d["exit"]==1 and "unwrapped None from f() at prog.dawn:2" in d["output"] and os.environ["PLAY_WORK_ROOT"] not in d["output"] and "dawn-play-" not in d["output"]'

check "infinite loop times out" \
  '{"code":"pub fn main() -> Unit !io = {\n  println(\"x\")\n  var i = 0\n  while true {\n    if i < 0 { println(\"never\") }\n    i = (i + 1) & 1\n  }\n}"}' \
  'not d["ok"] and d["phase"]=="timeout" and d["output"]=="x\n"'

# The child's output files live beside its box, not in it, and the runner
# reads them back without following a link or opening anything but a regular
# file. Pure Dawn using std/io (zero `use java`).
CANARY="$WORK.canary"
printf 'canary-%s\n' "$$" >"$CANARY"
code_json() { # program text with @CMD@ replaced by a shell command
  python3 -c 'import json,sys; print(json.dumps({"code": sys.stdin.read().replace("@CMD@", sys.argv[1].replace(chr(92), chr(92) * 2).replace(chr(34), chr(92) + chr(34)).replace("$", chr(92) + "$"))}))' "$1" <<'DAWN'
use std/str
use std/io
use std/io.{with_fs_real, with_proc_real}

pub fn main() -> Unit !io = {
  println("before the swap")
  let exe = match with_fs_real(() => io.real_path("/proc/self/exe")) {
    Ok(p) -> p
    Err(_) -> ""
  }
  let here = str.take(exe, len(exe) - len("/prog"))
  let cmd = "for f; do [ -e \"\$f\" ] && { @CMD@; }; done; true"
  let _ = with_proc_real(() => io.run(["sh", "-c", cmd, "sh", here ++ "/run.txt", here ++ "/../run.txt"], "", ""))
  println("after the swap")
}
DAWN
}

check "an output file swapped for a link does not leak its target" \
  "$(code_json "ln -sf '$CANARY' \"\$f\"")" \
  'd["phase"]=="run" and d["output"]==""'

check "an output file swapped for a FIFO does not hang the request" \
  "$(code_json 'rm -f "$f" && mkfifo "$f"')" \
  'd["phase"]=="run" and d["output"]==""'
check "a second FIFO swap does not hang it either" \
  "$(code_json 'rm -f "$f" && mkfifo "$f"')" \
  'd["phase"]=="run" and d["output"]==""'
check "the gate is free after both" \
  '{"code":"pub fn main() -> Unit !io = println(\"hi\")"}' \
  'd["ok"] and d["output"]=="hi\n"'

check "huge output answers truncated, capped at the limit" \
  '{"code":"use std/str\npub fn main() -> Unit !io = {\n  let s = str.repeat(\"x\", 65536)\n  for i in range(0, 1000) { print(s) }\n}"}' \
  'd["phase"]=="run" and d["exit"]==0 and d["truncated"] is True and len(d["output"].encode()) <= 65536 + 64 and d["output"].endswith("(output truncated)")'

check "/check on good code -> all-clear, no run" \
  '{"code":"pub fn main() -> Unit !io = println(\"hi\")"}' \
  'd["ok"] and d["phase"]=="check" and "output" not in d and re.search(r"\"ms\":[0-9]+[,}]", raw)' \
  check

check "/check on bad code -> compile diagnostics" \
  '{"code":"pub fn main() -> Unit !io = println(nope)"}' \
  'not d["ok"] and d["phase"]=="compile" and "prog.dawn" in d["output"] and "undefined" in d["output"]' \
  check

check "/check on use java -> native refusal diagnostic" \
  '{"code":"use java \"java.lang.System\"\npub fn main() -> Unit !io = println(\"x\")"}' \
  'not d["ok"] and d["phase"]=="compile" and "`use java` is not available in this compiler" in d["output"]' \
  check

# ---- POST /compile: C text (mapped), Core IR dump, and Tile IR ----
CASES="$WORK.cases"
mkdir -p "$CASES"
python3 - "$CASES" "$ROOT" <<'PY'
import sys
out, root = sys.argv[1], sys.argv[2]
open(f"{out}/starter.dawn", "w", encoding="utf-8").write(open(f"{root}/site/play-ui/samples/fizzbuzz.dawn", encoding="utf-8").read())
open(f"{out}/odd.dawn", "w", encoding="utf-8").write(
    '# comment with a tab\there and a 中文 word\n'
    'type Wéird = | A_1 | B\n'
    'fn größe(x: Int) -> Int = x + 1\n'
    'fn _a__b(x: Int) -> Int = größe(x) * 2\n'
    'pub fn main() -> Unit !io = {\n'
    '  let s = "line1\\nline2 \\"q\\" \\\\ \U0001F600 中"\n'
    '  println(s ++ to_string(_a__b(3)))\n'
    '}\n')
open(f"{out}/wide.dawn", "w").write(
    "".join(f"fn f{i}(x: Int) -> Int = x*{i}+x*3+x*5+1\n" for i in range(1300))
    + 'pub fn main() -> Unit !io = println(to_string(f1(2)))\n')
open(f"{out}/many.dawn", "w").write(
    'pub fn main() -> Unit !io = {\n' + '  println("x")\n' * 2500 + '}\n')
open(f"{out}/fresh.dawn", "w").write('pub fn main() -> Unit !io = println("fresh")\n')
open(f"{out}/broken.dawn", "w").write('pub fn main() -> Unit !io = println(nope)\n')
tile = open(f"{root}/playground/test/tile_vadd.dawn", encoding="utf-8").read()
open(f"{out}/tile.dawn", "w", encoding="utf-8").write(tile)
for name in ("tile_hostif", "tile_broken", "tile_entry6"):
    open(f"{out}/{name}.dawn", "w", encoding="utf-8").write(open(f"{root}/playground/test/{name}.dawn", encoding="utf-8").read())
open(f"{out}/tile_syntax.dawn", "w", encoding="utf-8").write(tile + "\nfn broken(\n")
open(f"{out}/tile_attn.dawn", "w", encoding="utf-8").write(open(f"{root}/site/play-ui/samples/flash_attn.dawn", encoding="utf-8").read())
open(f"{out}/tile_smuggle.dawn", "w", encoding="utf-8").write("use json/value.{Json}\npub fn smuggled(j: Json) -> Json = j\n" + tile)
PY
compile_body() { # program file, target
  python3 -c 'import json,sys; print(json.dumps({"code": open(sys.argv[1], encoding="utf-8").read(), "target": sys.argv[2]}))' "$1" "$2"
}
RESP_N=0
PREV=""
ccheck() { # name, program file, target, python-assertion
  RESP_N=$((RESP_N + 1))
  out="$CASES/resp.$RESP_N"
  curl -s --noproxy '*' --max-time "$REQ_MAX" -X POST --data "$(compile_body "$2" "$3")" \
    "$URL/compile" >"$out" || true
  if PREV="$PREV" python3 -c "import os,sys,json,re; raw=sys.stdin.read(); d=json.loads(raw); prev=json.load(open(os.environ['PREV'])) if os.environ['PREV'] else None; assert ($4), d" <"$out" 2>/dev/null; then
    pass=$((pass + 1)); echo "  ok  $1"
  else
    fail=$((fail + 1)); echo "FAIL  $1"; echo "        $(head -c 600 "$out")"
  fi
  PREV="$out"
}

SOUND='d["ok"] is True and d["phase"]=="compile-view" and d["gaps"]["count"]==0 and [c["id"] for c in d["calls"]]==list(range(len(d["calls"]))) and all(c["parent"]<c["id"] for c in d["calls"]) and d["pane"]["shown"]==len(d["pane"]["text"]) and [o["call"] for o in d["pane"]["outs"]]==list(range(len(d["pane"]["outs"]))) and all(1<=a<z<=d["pane"]["shown"]+1 for o in d["pane"]["outs"] for a,z in o["lines"]) and all(1<=l<=d["pane"]["shown"] and 0<=a<=z<=len(d["pane"]["text"][l-1]) for o in d["pane"]["outs"] for l,a,z in o["marks"]) and os.environ["PLAY_WORK_ROOT"] not in raw and "dawn-play-" not in raw and re.search(r"\"ms\":[0-9]+[,}]", raw)'

ccheck "compile: the C text of a starter, no gap, its calls placed in it" "$CASES/starter.dawn" c \
  "$SOUND"' and d["target"]=="c" and d["cached"] is False and d["pane"]["kind"]=="c" and len(d["calls"])>=1 and any("prog__main" in l for l in d["pane"]["text"]) and any(o["marks"] for o in d["pane"]["outs"]) and re.fullmatch(r"b1:[0-9a-f]{12}", d["build"])'

ccheck "compile: the same program again answers the same, uncached" "$CASES/starter.dawn" c \
  'd["cached"] is False and prev is not None and {k:v for k,v in d.items() if k not in ("cached","ms")}=={k:v for k,v in prev.items() if k not in ("cached","ms")}'

ccheck "compile: the Core IR dump of a starter renders cleanly" "$CASES/starter.dawn" core \
  "$SOUND"' and d["target"]=="core" and d["cached"] is False and d["pane"]["kind"]=="core" and d["calls_total"]==0 and d["pane"]["shown"]>0 and any("fn prog.main" in l for l in d["pane"]["text"]) and re.fullmatch(r"b1:[0-9a-f]{12}", d["build"])'

ccheck "compile: names outside ASCII map cleanly (Core IR)" "$CASES/odd.dawn" core \
  "$SOUND"' and d["pane"]["kind"]=="core" and any("größe" in l for l in d["pane"]["text"]) and d["cached"] is False'
ccheck "compile: and so does the C text of them" "$CASES/odd.dawn" c \
  "$SOUND"' and d["cached"] is False and len(d["calls"])>=3'

ccheck "compile: an error carries the diagnostics, without the work directory" "$CASES/broken.dawn" c \
  'not d["ok"] and d["phase"]=="compile" and "prog.dawn:1" in d["output"] and "undefined variable: nope" in d["output"] and os.environ["PLAY_WORK_ROOT"] not in raw and "dawn-play-" not in raw and "cached" not in d'
checked=$(curl -s --noproxy '*' --max-time "$REQ_MAX" -X POST --data "$(python3 -c 'import json,sys; print(json.dumps({"code": open(sys.argv[1]).read()}))' "$CASES/broken.dawn")" "$URL/check" || true)
if printf '%s' "$checked" | CASE="$PREV" python3 -c "import os,sys,json; assert json.load(sys.stdin) == json.load(open(os.environ['CASE']))" 2>/dev/null; then
  pass=$((pass + 1)); echo "  ok  compile: the diagnostics are /check's, byte for byte"
else
  fail=$((fail + 1)); echo "FAIL  compile: the diagnostics are /check's, byte for byte"; echo "        $checked"
fi
ccheck "compile: the same error for Core IR" "$CASES/broken.dawn" core \
  'not d["ok"] and d["phase"]=="compile" and d == prev'

# ---- the Tile IR view: the program is run natively, its output is the pane.
TILE_PROJ="$CASES/tileproj"
mkdir -p "$TILE_PROJ/src"
cp "$CASES/tile.dawn" "$TILE_PROJ/src/main.dawn"
printf 'schema = 1\nname = "tp"\nversion = "0.0.0"\n\n[deps]\ntileir = "%s/packages/tileir"\ntileref = "%s/packages/tileref"\ntileinterp = "%s/packages/tileinterp"\n' "$ROOT" "$ROOT" "$ROOT" >"$TILE_PROJ/dawn.toml"
"$DAWNC_REAL" build -O0 "$TILE_PROJ" -o "$CASES/tile_expected_bin" >/dev/null 2>&1 && "$CASES/tile_expected_bin" >"$CASES/tile.expected" 2>/dev/null || true
tile_ccheck() { # name, program file, extra request fields (JSON object), assertion
  RESP_N=$((RESP_N + 1))
  out="$CASES/resp.$RESP_N"
  curl -s --noproxy '*' --max-time "$REQ_MAX" -X POST \
    --data "$(python3 -c 'import json,sys; d={"code": open(sys.argv[1], encoding="utf-8").read(), "target": "tile"}; d.update(json.loads(sys.argv[2])); print(json.dumps(d))' "$2" "$3")" \
    "$URL/compile" >"$out" || true
  if EXPECTED="$CASES/tile.expected" python3 -c "import os,sys,json,re; raw=sys.stdin.read(); d=json.loads(raw); expected=open(os.environ['EXPECTED'], encoding='utf-8').read(); assert ($4), d" <"$out" 2>/dev/null; then
    pass=$((pass + 1)); echo "  ok  $1"
  else
    fail=$((fail + 1)); echo "FAIL  $1"; echo "        $(head -c 600 "$out")"
  fi
}
tile_ccheck "compile: a tileir program's pane is the text dawnc run prints, and its calls are paired with the source" "$CASES/tile.dawn" '{}' \
  'len(expected)>200 and d["ok"] is True and d["phase"]=="compile-view" and d["target"]=="tile" and d["cached"] is False and d["pane"]["kind"]=="tile" and "\n".join(d["pane"]["text"])+"\n"==expected and d["pane"]["shown"]==len(d["pane"]["text"]) and d["pane"]["truncated"] is False and "unmapped" not in d and [c["name"] for c in d["calls"]]==["store_cell","add","load_cell","load_cell"] and [c["parent"] for c in d["calls"]]==[-1,0,1,1] and len(d["pane"]["outs"])==4 and all(o["lines"] for o in d["pane"]["outs"]) and d["gaps"]["count"]==0 and os.environ["PLAY_WORK_ROOT"] not in raw and "dawn-play-" not in raw and "explore_probe" not in raw and "@@tile" not in raw'
cp "$CASES/tile.expected" "$CASES/tile.vadd.expected"
cp "$CASES/tile_entry6.dawn" "$TILE_PROJ/src/main.dawn"
"$DAWNC_REAL" build -O0 "$TILE_PROJ" -o "$CASES/tile_entry6_bin" >/dev/null 2>"$CASES/tile.entry6.err" && "$CASES/tile_entry6_bin" >"$CASES/tile.expected" 2>>"$CASES/tile.entry6.err"
tile_ccheck "compile: trace6 keeps projected cells and pairs every actual call" "$CASES/tile_entry6.dawn" '{}' \
  'd["ok"] is True and "unmapped" not in d and "\n".join(d["pane"]["text"])+"\n"==expected and d["gaps"]["count"]==0 and len(d["calls"])==len(d["pane"]["outs"]) and any(c["name"]=="tile_shape" for c in d["calls"]) and any(c["name"]=="scalar" for c in d["calls"]) and any("%arg5: tile<i32>" in l for l in d["pane"]["text"])'
cp "$CASES/tile.vadd.expected" "$CASES/tile.expected"
TILE_EXPECTED="$CASES/tile.expected"
ATTN_GOLDEN="$ROOT/site/play-ui/samples/flash_attn.out"
export TILE_EXPECTED ATTN_GOLDEN
ATTN_FIRST=$(grep -n '^fn flash_attn\[' "$CASES/tile_attn.dawn" | cut -d: -f1)
export ATTN_FIRST
tile_ccheck "compile: a kernel with a loop and carried variables is paired call by call" "$CASES/tile_attn.dawn" '{}' \
  'd["ok"] is True and "unmapped" not in d and d["calls_total"]==29 and d["gaps"]["count"]==0 and any(c["name"]=="staged_for" for c in d["calls"]) and any(c["parent"]>=0 and d["calls"][c["parent"]]["name"]=="staged_for" for c in d["calls"]) and len(d["pane"]["outs"])==29 and d["pane"]["text"][1].lstrip().startswith("entry @flash_attn_bf16_demo(") and d["src"]["first"]==int(os.environ["ATTN_FIRST"])'
tile_ccheck "compile: a kernel the pairing cannot follow keeps its plain pane and says why" "$CASES/tile_hostif.dawn" '{}' \
  'd["ok"] is True and d["phase"]=="compile-view" and "calls" not in d and "host control flow" in d["unmapped"] and d["pane"]["kind"]=="tile" and any("cuda_tile.module" in l for l in d["pane"]["text"]) and "@@tile" not in raw'
tile_ccheck "compile: a tileir program with a compile error answers a diagnostic, not a pane" "$CASES/tile_broken.dawn" '{}' \
  'd["ok"] is False and d["phase"]=="compile" and "nope" in d["output"] and "pane" not in d and "@@tile" not in raw and "explore_probe" not in raw'
SMUGGLE="{\"dawn_toml\": \"schema = 1\\nname = \\\"x\\\"\\nversion = \\\"0.0.0\\\"\\n[deps]\\ntileir = \\\"$ROOT/packages/tileir\\\"\\njson = \\\"$ROOT/packages/json\\\"\\n\"}"
tile_ccheck "compile: a dependency the visitor supplies is not honoured, so another package does not resolve" "$CASES/tile_smuggle.dawn" "$SMUGGLE" \
  'd["ok"] is False and d["phase"]=="compile" and "json" in d["output"] and "pane" not in d'

# ---- a tileir program is a project on every route ----
run_data() { # program file, extra request fields (JSON object)
  python3 -c 'import json,sys; d={"code": open(sys.argv[1], encoding="utf-8").read()}; d.update(json.loads(sys.argv[2])); print(json.dumps(d))' "$1" "$2"
}
check "run: a tileir program runs and prints its Tile IR" "$(run_data "$CASES/tile.dawn" '{}')" \
  'd["ok"] is True and d["phase"]=="run" and d["exit"]==0 and d["truncated"] is False and d["output"]==open(os.environ["TILE_EXPECTED"], encoding="utf-8").read() and len(d["output"])>200 and os.environ["PLAY_WORK_ROOT"] not in raw and "dawn-play-" not in raw'
check "run: the flash attention starter records, interprets and prints the answer its .out pins" "$(run_data "$CASES/tile_attn.dawn" '{}')" \
  'd["ok"] is True and d["phase"]=="run" and d["exit"]==0 and d["output"]==open(os.environ["ATTN_GOLDEN"], encoding="utf-8").read()'
check "run: a tileir program with a compile error answers a diagnostic" "$(run_data "$CASES/tile_broken.dawn" '{}')" \
  'd["ok"] is False and d["phase"]=="compile" and "nope" in d["output"] and os.environ["PLAY_WORK_ROOT"] not in raw and "dawn-play-" not in raw'
check "run: a dependency the visitor supplies is not honoured, so another package does not resolve" \
  "$(run_data "$CASES/tile_smuggle.dawn" "$SMUGGLE")" \
  'd["ok"] is False and d["phase"]=="compile" and "json" in d["output"]'
check "check: a tileir program has no diagnostics" "$(run_data "$CASES/tile.dawn" '{}')" \
  'd["ok"] is True and d["phase"]=="check"' check
check "run: a program that does not import tileir is still the single file it was" \
  '{"code":"pub fn main() -> Unit !io = println(nope)"}' \
  'not d["ok"] and d["phase"]=="compile" and "prog.dawn" in d["output"] and "src/main.dawn" not in d["output"]'
ccheck "compile: the C text of a tileir program is its own module's, no gap, its calls placed in it" "$CASES/tile.dawn" c \
  "$SOUND"' and d["target"]=="c" and d["cached"] is False and d["pane"]["kind"]=="c" and d["calls_total"]>=4 and d["pane"]["total"]>1000 and d["pane"]["shown"]<400 and any("main__vadd" in l for l in d["pane"]["text"])'
ccheck "compile: and so is its Core IR dump" "$CASES/tile.dawn" core \
  "$SOUND"' and d["target"]=="core" and d["pane"]["kind"]=="core" and d["cached"] is False and d["calls_total"]==0 and d["pane"]["shown"]>0 and any("module main" in l for l in d["pane"]["text"])'
ccheck "compile: the flash attention starter's C text pairs its operators, no gap" "$CASES/tile_attn.dawn" c \
  "$SOUND"' and d["pane"]["kind"]=="c" and d["calls_total"]==102 and sum(c["name"] in ("mul","sub","add","div") for c in d["calls"])>=7 and any(c["name"]=="from_float" for c in d["calls"]) and any(c["name"]=="fa_tail_scores" for c in d["calls"]) and any(c["name"]=="select" for c in d["calls"]) and d["pane"]["total"]>80000 and d["pane"]["shown"]>100 and any("main__flash_1attn" in l for l in d["pane"]["text"])'
ccheck "compile: the Core IR dump of it renders cleanly" "$CASES/tile_attn.dawn" core \
  "$SOUND"' and d["pane"]["kind"]=="core" and d["cached"] is False and d["calls_total"]==0 and d["pane"]["shown"]>0 and any("flash_attn" in l for l in d["pane"]["text"])'
ccheck "compile: a dependency the visitor supplies is not honoured by the C view either" "$CASES/tile_smuggle.dawn" c \
  'd["ok"] is False and d["phase"]=="compile" and "json" in d["output"] and "pane" not in d'

# The two limits. 1,500 functions emit more than 256 KiB of Core IR; 2,500
# calls exceed CALL_LIMIT (2,000). Each answer is cut, says so, and stays sound.
ccheck "compile: a pane past its byte limit is cut at a line and says so" "$CASES/wide.dawn" core \
  "$SOUND"' and d["pane"]["truncated"] is True and d["pane"]["shown"]<d["pane"]["total"] and sum(len(l.encode())+1 for l in d["pane"]["text"])<=262144 and sum(len(l.encode())+1 for l in d["pane"]["text"])>262144-400'
ccheck "compile: calls past 2,000 are left out, counted and the rest stays whole" "$CASES/many.dawn" c \
  "$SOUND"' and d["calls_truncated"] is True and len(d["calls"])==2000 and d["calls_total"]==2500 and len(d["pane"]["outs"])==2000'
ccheck "compile: a program inside both limits is not marked cut" "$CASES/starter.dawn" c \
  'd["pane"]["truncated"] is False and d["calls_truncated"] is False and d["calls_total"]==len(d["calls"])'

# Refusals before anything runs.
body_status() { # data, expected status
  got=$(curl -s --noproxy '*' --max-time "$REQ_MAX" -o "$CASES/refusal" -w '%{http_code}' -X POST --data "$1" "$URL/compile" || true)
  [ "$got" = "$2" ]
}
refuses() { # name, data, status, text the refusal must name
  if body_status "$2" "$3" && grep -q "$4" "$CASES/refusal" && grep -q '"phase":"error"' "$CASES/refusal"; then
    pass=$((pass + 1)); echo "  ok  $1"
  else
    fail=$((fail + 1)); echo "FAIL  $1 (wanted $3 naming $4)"; echo "        $(head -c 300 "$CASES/refusal")"
  fi
}
refuses "compile: a target that is not offered is 400" '{"code":"x","target":"asm"}' 400 'target'
refuses "compile: retired jvm target is 400" '{"code":"x","target":"jvm"}' 400 'target'
refuses "compile: tile for a program that does not import tileir is 400, in one sentence" '{"code":"pub fn main() -> Unit !io = println(\"hi\")","target":"tile"}' 400 'imports tileir'
refuses "compile: no target is 400" '{"code":"x"}' 400 'missing field'
refuses "compile: a target that is not a string is 400" '{"code":"x","target":3}' 400 'must be a string'
refuses "compile: no code is 400" '{"target":"c"}' 400 'code'
refuses "compile: bad JSON is 400" 'not json' 400 'invalid JSON'
bigc=$(python3 -c 'print("{\"target\":\"c\",\"code\":\"" + "/"*70000 + "\"}")')
if body_status "$bigc" 413; then
  pass=$((pass + 1)); echo "  ok  compile: an oversized body is 413"
else
  fail=$((fail + 1)); echo "FAIL  compile: an oversized body is 413 (got $got)"
fi
code=$(curl -s --noproxy '*' --max-time "$REQ_MAX" -o /dev/null -w '%{http_code}' "$URL/compile" || true)
[ "$code" = "405" ] && { pass=$((pass+1)); echo "  ok  compile: GET -> 405"; } || { fail=$((fail+1)); echo "FAIL  compile: GET -> $code"; }

# /compile shares /check's two permits and its two-second patience.
SPIN='{"code":"pub fn main() -> Unit !io = {\n  println(\"x\")\n  var i = 0\n  while true {\n    if i < 0 { println(\"never\") }\n    i = (i + 1) & 1\n  }\n}"}'
curl -s --noproxy '*' --max-time "$REQ_MAX" -X POST --data "$SPIN" "$URL/run" >/dev/null &
SPIN1=$!
curl -s --noproxy '*' --max-time "$REQ_MAX" -X POST --data "$SPIN" "$URL/run" >/dev/null &
SPIN2=$!
sleep 0.7
unique=$(python3 -c 'import json; print(json.dumps({"code": "pub fn main() -> Unit !io = println(\"saturated\")", "target": "c"}))')
if body_status "$unique" 429 && grep -q 'server busy' "$CASES/refusal"; then
  pass=$((pass + 1)); echo "  ok  compile: with both permits held it is turned away with 429"
else
  fail=$((fail + 1)); echo "FAIL  compile: with both permits held it is turned away with 429 (got $got)"; echo "        $(head -c 300 "$CASES/refusal")"
fi
wait "$SPIN1" "$SPIN2" || true
ccheck "compile: the permits come back" "$CASES/fresh.dawn" c 'd["ok"] is True and d["cached"] is False'

# ---- native subcommand & fault checks ----
calls() { wc -l <"$NATLOG" | tr -d ' '; }
post() { # socket, endpoint, data
  command curl --abstract-unix-socket "$1" -s --noproxy '*' --max-time "$REQ_MAX" -X POST --data "$3" "$URL/$2" || true
}
ok_case() { # name, condition-exit-status
  if [ "$2" = "0" ]; then pass=$((pass + 1)); echo "  ok  $1"; else fail=$((fail + 1)); echo "FAIL  $1"; fi
}

n0=$(calls)
body=$(post "$SOCK" check '{"code":"pub fn main() -> Unit !io = println(\"hi\")"}')
st=0; printf '%s' "$body" | python3 -c 'import sys,json; d=json.load(sys.stdin); assert d["ok"] is True, d' || st=1
[ "$(calls)" -gt "$n0" ] && [ "$(tail -n 1 "$NATLOG")" = "check" ] || st=1
ok_case "native check: a plain program is checked by dawnc" "$st"

# A runner without dawnc refuses C and Core IR with 503 and logs it.
SOCK2="$SOCK-2"
LOG2=$(mktemp "${TMPDIR:-/tmp}/dawn-play-test2.XXXXXX")
WORK_REF="$WORK.ref"
mkdir -p "$WORK_REF"
PLAY_WORK_ROOT="$WORK_REF" DAWNC_BIN=/nonexistent/dawnc start_runner "$SOCK2" "$LOG2"
SRV2=$!
deadline2=$(($(date +%s) + HEALTH_WAIT))
until command curl --abstract-unix-socket "$SOCK2" -s --noproxy '*' --max-time 5 -o /dev/null "$URL/health"; do
  [ "$(date +%s)" -ge "$deadline2" ] && { echo "FAIL: the no-dawnc runner did not answer /health"; tail -n 20 "$LOG2"; exit 1; }
  sleep 0.3
done
for target in c core; do
  prog="{\"code\":\"pub fn main() -> Unit !io = println(\\\"hi\\\")\",\"target\":\"$target\"}"
  b=$(post "$SOCK2" compile "$prog")
  st=0
  B="$b" python3 -c 'import os,json; d=json.loads(os.environ["B"]); assert d["ok"] is False and "dawnc unavailable" in d["output"], d' || st=1
  ok_case "native $target: a runner without dawnc refuses it" "$st"
done
grep -q 'no native dawnc' "$LOG2" && st=0 || st=1
ok_case "the runner without dawnc says so in its log" "$st"
kill -TERM "-$SRV2" 2>/dev/null || true
rm -f "$LOG2"

# Tile IR parse faults: timeout or parse diagnostic keeps the plain pane cleanly.
RECOVERY_PROJ="$NATIVE_DIR/recovery"
mkdir -p "$RECOVERY_PROJ/src"
cp "$CASES/tile.dawn" "$RECOVERY_PROJ/src/main.dawn"
sed 's/name = "tp"/name = "tile"/' "$TILE_PROJ/dawn.toml" >"$RECOVERY_PROJ/dawn.toml"
"$DAWNC_REAL" build -O0 "$RECOVERY_PROJ" -o "$RECOVERY_PROJ/prog"
cat >"$NATIVE_DIR/parse-fault" <<'FAULT'
#!/bin/sh
if [ "$1" = --version ]; then
  exec "$PLAY_TEST_DAWNC_REAL" "$@"
fi
if [ "$1" = parse ]; then
  printf '%s\n' "$1" >>"$PLAY_TEST_PARSE_LOG"
  case "$PLAY_TEST_PARSE_FAULT" in
    timeout) exec sleep 6 ;;
    diagnostic) echo 'error: parse failed'; exit 1 ;;
  esac
fi
if [ "$1" = build ] && [ "$PLAY_TEST_PARSE_FAULT" = timeout ]; then
  [ "$#" -eq 5 ] && [ "$2" = -O0 ] && [ "$4" = -o ]
  cmp "$3/src/main.dawn" "$PLAY_TEST_RECOVERY_PROJ/src/main.dawn"
  cmp "$3/dawn.toml" "$PLAY_TEST_RECOVERY_PROJ/dawn.toml"
  [ ! -e "$3/src/explore_probe.dawn" ]
  cp "$PLAY_TEST_RECOVERY_PROJ/prog" "$5"
  echo build >>"$PLAY_TEST_RECOVERY_PROJ/calls"
  exit 0
fi
exec "$PLAY_TEST_DAWNC_REAL" "$@"
FAULT
chmod 755 "$NATIVE_DIR/parse-fault"
st=0
data=$(compile_body "$CASES/tile.dawn" tile)
for fault in timeout diagnostic; do
  ftmp=$(mktemp -d "${TMPDIR:-/tmp}/play-fault-${fault}.XXXXXX")
  mkdir -p "$ftmp/work"
  flog="$ftmp/parse-calls"
  : >"$flog"
  : >"$RECOVERY_PROJ/calls"
  budget=$PLAY_COMPILE_TIMEOUT
  [ "$fault" = timeout ] && budget=3
  resp=$(printf 'POST /compile HTTP/1.1\r\nHost: x\r\nConnection: close\r\nContent-Length: %s\r\n\r\n%s' "${#data}" "$data" |
    PLAY_WORK_ROOT="$ftmp/work" \
    PLAY_TEST_DAWNC_REAL="$DAWNC_REAL" \
    PLAY_TEST_PARSE_LOG="$flog" \
    PLAY_TEST_PARSE_FAULT="$fault" \
    PLAY_TEST_RECOVERY_PROJ="$RECOVERY_PROJ" \
    DAWNC_BIN="$NATIVE_DIR/parse-fault" \
    PLAY_COMPILE_TIMEOUT="$budget" \
    "$NATIVE_BIN" serve 2>/dev/null) || st=1
  RESP="$resp" FAULT="$fault" EXPECTED="$CASES/tile.expected" python3 - <<'PY' || st=1
import json, os
body = os.environ["RESP"].split("\r\n\r\n", 1)[1]
d = json.loads(body)
fault = os.environ["FAULT"]
want = "the parse timed out" if fault == "timeout" else "the program does not parse"
assert d["ok"] is True and d["cached"] is False, (fault, d)
assert d["unmapped"] == want and "calls" not in d and d["pane"]["kind"] == "tile", (fault, d)
assert "\n".join(d["pane"]["text"]) + "\n" == open(os.environ["EXPECTED"], encoding="utf-8").read(), (fault, d)
PY
  [ "$(grep -c '^parse$' "$flog")" -eq 1 ] || st=1
  if [ "$fault" = timeout ]; then [ "$(wc -l <"$RECOVERY_PROJ/calls")" -eq 1 ] || st=1; fi
  rm -rf "$ftmp"
done
ok_case "native parse: timeouts and parse diagnostics fall back cleanly to the plain Tile IR pane" "$st"

check "bad JSON -> error" \
  'not json at all' \
  'not d["ok"] and d["phase"]=="error"'

check "missing code -> error" \
  '{"foo":1}' \
  'not d["ok"] and "code" in d["output"]'

big=$(python3 -c 'print("{\"code\":\"" + "/"*70000 + "\"}")')
code=$(printf '%s' "$big" | curl -s --noproxy '*' --max-time "$REQ_MAX" -o /dev/null -w '%{http_code}' -X POST --data @- "$URL/run" || true)
[ "$code" = "413" ] && { pass=$((pass+1)); echo "  ok  oversized body -> 413"; } || { fail=$((fail+1)); echo "FAIL  oversized body -> $code"; }

code=$(curl -s --noproxy '*' --max-time "$REQ_MAX" -o /dev/null -w '%{http_code}' "$URL/run" || true)
[ "$code" = "405" ] && { pass=$((pass+1)); echo "  ok  GET -> 405"; } || { fail=$((fail+1)); echo "FAIL  GET -> $code"; }

# ---- the sample answer store ----
SAMPLES="$WORK.samples"
mkdir -p "$SAMPLES"
printf 'pub fn main() -> Unit !io = println("answer-store-sample")\n' >"$SAMPLES/store.dawn"
STORE_RUN=$(python3 -c 'import json,sys; print(json.dumps({"code": open(sys.argv[1], encoding="utf-8").read()}))' "$SAMPLES/store.dawn")
STORE_RUN_PLUS=$(python3 -c 'import json,sys; print(json.dumps({"code": open(sys.argv[1], encoding="utf-8").read() + " "}))' "$SAMPLES/store.dawn")
STORE_C=$(python3 -c 'import json,sys; print(json.dumps({"code": open(sys.argv[1], encoding="utf-8").read(), "target": "c"}))' "$SAMPLES/store.dawn")
STORE_CORE=$(python3 -c 'import json,sys; print(json.dumps({"code": open(sys.argv[1], encoding="utf-8").read(), "target": "core"}))' "$SAMPLES/store.dawn")
live_run=$(curl -s --noproxy '*' --max-time "$REQ_MAX" -X POST --data "$STORE_RUN" "$URL/run" || true)
live_c=$(curl -s --noproxy '*' --max-time "$REQ_MAX" -X POST --data "$STORE_C" "$URL/compile" || true)
live_core=$(curl -s --noproxy '*' --max-time "$REQ_MAX" -X POST --data "$STORE_CORE" "$URL/compile" || true)
st=0
[ -z "$(ls -A "$ANSWERS")" ] || st=1
LIVE="$live_run" python3 -c 'import os,json; d=json.loads(os.environ["LIVE"]); assert d["ok"] is True and d["output"]=="answer-store-sample\n" and "cached" not in d, d' || st=1
LIVE="$live_c" python3 -c 'import os,json; d=json.loads(os.environ["LIVE"]); assert d["ok"] is True and d["cached"] is False, d' || st=1
LIVE="$live_core" python3 -c 'import os,json; d=json.loads(os.environ["LIVE"]); assert d["ok"] is True and d["cached"] is False, d' || st=1
if [ "$st" = "0" ]; then pass=$((pass + 1)); echo "  ok  store: with no answers kept, a sample is compiled and run"; else fail=$((fail + 1)); echo "FAIL  store: with no answers kept, a sample is compiled and run"; fi

if "$NATIVE_BIN" warm "$SAMPLES" "$ANSWERS" >"$WORK.warm.log" 2>&1; then st=0; else st=1; fi
[ "$(ls -A "$ANSWERS" | wc -l)" -eq 3 ] || st=1
[ "$st" = "0" ] || cat "$WORK.warm.log"
if [ "$st" = "0" ]; then pass=$((pass + 1)); echo "  ok  store: warm keeps the run, C and Core IR views of a sample"; else fail=$((fail + 1)); echo "FAIL  store: warm keeps the run, C and Core IR views of a sample"; fi
rm -f "$WORK.warm.log"

hit_run=$(curl -s --noproxy '*' --max-time "$REQ_MAX" -X POST --data "$STORE_RUN" "$URL/run" || true)
st=0
LIVE="$live_run" HIT="$hit_run" python3 -c '
import os,re
live, hit = os.environ["LIVE"], os.environ["HIT"]
norm = lambda t: re.sub(r"\"ms\":[0-9]+", "\"ms\":0", t)
assert hit.endswith(",\"cached\":true}"), hit
assert norm(hit[:-len(",\"cached\":true}")] + "}") == norm(live), (live, hit)' || st=1
if [ "$st" = "0" ]; then pass=$((pass + 1)); echo "  ok  store: a hit on /run is the live answer plus cached:true, byte for byte"; else fail=$((fail + 1)); echo "FAIL  store: a hit on /run is the live answer plus cached:true, byte for byte"; fi

hit_c=$(curl -s --noproxy '*' --max-time "$REQ_MAX" -X POST --data "$STORE_C" "$URL/compile" || true)
hit_core=$(curl -s --noproxy '*' --max-time "$REQ_MAX" -X POST --data "$STORE_CORE" "$URL/compile" || true)
st=0
LIVE="$live_c" HIT="$hit_c" python3 -c '
import os,json,re
live,hit = os.environ["LIVE"],os.environ["HIT"]
assert json.loads(live)["cached"] is False and json.loads(hit)["cached"] is True
norm = lambda t: re.sub(r"\"ms\":[0-9]+", "\"ms\":0", t).replace("\"cached\":true", "\"cached\":false")
assert norm(live) == norm(hit), (live,hit)' || st=1
LIVE="$live_core" HIT="$hit_core" python3 -c '
import os,json,re
live,hit = os.environ["LIVE"],os.environ["HIT"]
assert json.loads(live)["cached"] is False and json.loads(hit)["cached"] is True
norm = lambda t: re.sub(r"\"ms\":[0-9]+", "\"ms\":0", t).replace("\"cached\":true", "\"cached\":false")
assert norm(live) == norm(hit), (live,hit)' || st=1
if [ "$st" = "0" ]; then pass=$((pass + 1)); echo "  ok  store: hits on /compile (c and core) match live views with cached:true"; else fail=$((fail + 1)); echo "FAIL  store: hits on /compile (c and core) match live views with cached:true"; fi

miss_run=$(curl -s --noproxy '*' --max-time "$REQ_MAX" -X POST --data "$STORE_RUN_PLUS" "$URL/run" || true)
st=0
MISS="$miss_run" python3 -c 'import os,json; d=json.loads(os.environ["MISS"]); assert d["ok"] is True and d["output"]=="answer-store-sample\n" and "cached" not in d, d' || st=1
if [ "$st" = "0" ]; then pass=$((pass + 1)); echo "  ok  store: one more byte in the source is a miss"; else fail=$((fail + 1)); echo "FAIL  store: one more byte in the source is a miss"; fi

other_tc=$(printf 'POST /run HTTP/1.1\r\nHost: x\r\nConnection: close\r\nContent-Length: %s\r\n\r\n%s' "${#STORE_RUN}" "$STORE_RUN" |
  PLAY_TOOLCHAIN_ID="0.0.0 b1:000000000000" "$NATIVE_BIN" serve 2>/dev/null | python3 -c 'import sys; print(sys.stdin.buffer.read().split(b"\r\n\r\n", 1)[1].decode())')
st=0
MISS="$other_tc" python3 -c 'import os,json; d=json.loads(os.environ["MISS"]); assert d["ok"] is True and d["output"]=="answer-store-sample\n" and "cached" not in d, d' || st=1
if [ "$st" = "0" ]; then pass=$((pass + 1)); echo "  ok  store: another toolchain id is a miss"; else fail=$((fail + 1)); echo "FAIL  store: another toolchain id is a miss"; fi

BAD="$WORK.badsamples"
mkdir -p "$BAD"
printf 'pub fn main() -> Unit !io = println(nope)\n' >"$BAD/broken.dawn"
st=0
if "$NATIVE_BIN" warm "$BAD" "$WORK.badsamples/out" >"$WORK.warm.log" 2>&1; then st=1; fi
grep -q 'no answer was kept for: broken.dawn run' "$WORK.warm.log" || st=1
[ "$st" = "0" ] || cat "$WORK.warm.log"
rm -f "$WORK.warm.log"
if [ "$st" = "0" ]; then pass=$((pass + 1)); echo "  ok  store: a sample that gets no answer fails the warm-up"; else fail=$((fail + 1)); echo "FAIL  store: a sample that gets no answer fails the warm-up"; fi
fi

if selected c-http-sentinel; then
  python3 -I -B test/c-only-contract.py "$NATIVE_BIN" "$DAWNC_REAL"
  completed c-http-sentinel
fi
if selected complete-c-mutant-matrix; then
  python3 -I -B "$ROOT/scripts/play-c-only-contract/controls.py" "$DAWNC_REAL"
  completed complete-c-mutant-matrix
fi
if selected complete-tile-probe-session; then
  python3 -I -B test/tile-probe-contract.py "$NATIVE_BIN" "$DAWNC_REAL"
  completed complete-tile-probe-session
fi

if selected main-http-session-including-cleanup; then
MARK_CODE='pub fn main() -> Unit !io = println("k5-access-log-marker")'
MARK_JSON=$(python3 -c 'import json,sys; print(json.dumps({"code": sys.argv[1]}))' "$MARK_CODE")
MARK_C=$(python3 -c 'import json,sys; print(json.dumps({"code": sys.argv[1], "target": "c"}))' "$MARK_CODE")
curl -s --noproxy '*' --max-time "$REQ_MAX" -X POST --data "$MARK_JSON" "$URL/run" >/dev/null || true
curl -s --noproxy '*' --max-time "$REQ_MAX" -X POST --data "$MARK_C" "$URL/compile" >/dev/null || true
curl -s --noproxy '*' --max-time "$REQ_MAX" -X POST --data "$MARK_JSON" "$URL/check" >/dev/null || true
curl -s --noproxy '*' --max-time 10 -o /dev/null "$URL/health" || true
if MARK_CODE="$MARK_CODE" python3 - "$LOG" <<'PY'
import hashlib, os, re, sys
log = open(sys.argv[1], encoding="utf-8", errors="replace").read()
code = os.environ["MARK_CODE"]
digest = hashlib.sha256(code.encode()).hexdigest()
tc = os.environ["PLAY_TOOLCHAIN_ID"].replace(" ", "/")
assert "k5-access-log-marker" not in log, "the log carries the program's text"
for want in (f"200 POST /run toolchain={tc} src_sha256={digest}\n",
             f"200 POST /compile toolchain={tc} src_sha256={digest} target=c\n",
             f"200 POST /check toolchain={tc} src_sha256={digest}\n",
             f"200 GET /health toolchain={tc}\n"):
    assert want in log, (want, log[-2000:])
lines = [l for l in log.splitlines() if re.match(r"^[0-9]{3} (GET|POST) /", l)]
assert lines and all(" toolchain=" in l for l in lines), lines
assert all(re.search(r" src_sha256=([0-9a-f]{64}|-)( |$)", l) for l in lines if re.match(r"^[0-9]{3} POST /(run|check|compile) ", l)), lines
PY
then
  pass=$((pass + 1)); echo "  ok  the access log names each program by its digest and toolchain, never by its text"
else
  fail=$((fail + 1)); echo "FAIL  the access log names each program by its digest and toolchain, never by its text"
fi

left=$(find "$WORK" -mindepth 1 -maxdepth 1 -name 'dawn-play-*' | head -n 5)
if [ -z "$left" ]; then
  pass=$((pass + 1)); echo "  ok  no request directory left in the work root"
else
  fail=$((fail + 1)); echo "FAIL  request directories left in the work root:"; echo "$left"
fi

echo "----"
echo "$pass passed, $fail failed"
[ "$fail" = "0" ]
completed main-http-session-including-cleanup
fi
