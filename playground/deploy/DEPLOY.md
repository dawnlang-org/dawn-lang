# Deploying dawn-play

Two parts: a **one-time server setup**, then the repeatable **`redeploy.sh`**.
Nothing here runs automatically — the runner ships only when you run the script
by hand, with the server reachable.

## One-time server setup (as root on each Playground server)

1. **Service user** (unprivileged, distinct from the blog backend):
   ```sh
   useradd --system --no-create-home --shell /usr/sbin/nologin dawn-play
   ```

2. **A C compiler and Python 3 (zero JDK required).** The runner compiles and
   runs user programs natively with `/opt/dawn/bin/dawnc` (`dawnc build`,
   `dawnc check`, `dawnc emitc`, `dawnc __lower --dump`, `dawnc parse`) inside
   the throwaway systemd sandbox units. No JDK, `java`, `javap` or
   `dawn-selfhost.jar` is installed or used on the server. The bounded
   WebSocket gateway uses only Python's standard library and the native
   `dawnc`.
   ```sh
   sudo apt-get install -y python3 clang
   ```
   `redeploy.sh` checks that `timeout flock head chmod rm sh cc` exist on the
   server's default `PATH` before syncing anything.

3. **Layout** under `/opt/dawn` (owned by your deploy user, readable by dawn-play):
   ```
   /opt/dawn/bin/dawnc                     # static native compiler and LSP server (rsynced)
   /opt/dawn/bin/dawn-play                 # the runner binary (rsynced beside it, renamed in after the canary)
   /opt/dawn/playground/toolchain.env       # PLAY_TOOLCHAIN_ID for the runner unit (written by redeploy.sh)
   /opt/dawn/playground/answers/            # the sample answers for this toolchain, read-only for the runner (made by redeploy.sh, see "Sample answers")
   /opt/dawn/playground/lsp_gateway.py      # loopback WebSocket bridge (rsynced)
   /opt/dawn/playground/sandbox/            # sandbox scripts (rsynced)
   /opt/dawn/playground/deploy/             # systemd/nginx source snippets (rsynced)
   /opt/dawn/packages/                       # tileir/tileref/tileinterp for the Tile IR view and the LSP's tile project (rsynced)
   /opt/dawn/playground/lsp-tile/            # project a tileir program is opened in by the LSP bridge (rsynced; deps are ../../packages)
   /opt/dawn/site/play-ui/samples/           # starter samples, read by lsp-measure (rsynced)
   /opt/dawn/scripts/repo.env                # the site origin the LSP gateway accepts (rsynced)
   /opt/dawn/scripts/repo_env.py             # its Python reader (rsynced)
   ```
   The runner's own sources are not on the server: the binary is built off
   it (`dawnc build playground`). Until K5 the JVM runner compiled
   `playground/src` at every start, which is why older layouts have it. The
   Tile IR view (`POST /compile` with `target: "tile"`) points a generated
   project at `packages/tileir`, `packages/tileref` and `packages/tileinterp`: `PLAY_PACKAGES` names the directory and
   defaults to `/opt/dawn/packages`, which is where the sync puts it, so the
   unit file needs no new line. The runner checks both manifests exist at start
   and answers that target with 503 when they do not.

4. **Work root** — per-request dirs live here, NOT under /tmp (DynamicUser
   implies a private /tmp that can't bind a /tmp work dir). Parents are `0711`
   so the sandbox's DynamicUser can traverse in:
   ```sh
   sudo mkdir -p /var/lib/dawn-play/work
   sudo chown -R dawn-play:dawn-play /var/lib/dawn-play
   sudo chmod 0711 /var/lib/dawn-play /var/lib/dawn-play/work
   sudo install -m 644 /opt/dawn/playground/deploy/dawn-play.tmpfiles /etc/tmpfiles.d/dawn-play.conf
   ```
   The tmpfiles rule removes request directories older than an hour, the ones
   a killed request left behind (no request lives past the runner unit's
   `RuntimeMaxSec=60`); `systemd-tmpfiles-clean.timer` applies it daily.

5. **Sandbox wrapper + sudoers** (the wrapper hardcodes every limit; sudoers
   whitelists only it, with any args — do NOT add a trailing `""`, that means
   "zero args only" and denies every real call):
   ```sh
   chmod 755 /opt/dawn/playground/sandbox/run-sandboxed.sh \
     /opt/dawn/playground/sandbox/run-lsp-sandboxed.sh
   visudo -cf /opt/dawn/playground/sandbox/sudoers.dawn-play   # validate first
   install -m 440 -o root -g root /opt/dawn/playground/sandbox/sudoers.dawn-play \
     /etc/sudoers.d/dawn-play
   ```

6. **systemd units** — `dawn-play-native.socket` and the template
   `dawn-play-native@.service` own `/run`, `/check`, `/compile` and
   `/health`: systemd accepts each connection on `/run/dawn-play/http.sock`
   and starts one runner process for it. `redeploy.sh` installs and enables
   these two itself, after its canary has passed (see "The runner canary").
   `dawn-play-lsp.service` owns the loopback WebSocket gateway. Each accepted
   WebSocket owns one transient native LSP service, all held under the
   aggregate `dawn-play-lsp.slice` ceiling. `dawn-play-lsp.service` takes the
   accepted Origin from `/opt/dawn/scripts/repo.env` (`EnvironmentFile=`,
   `DAWN_SITE_ORIGIN`), so run `redeploy.sh` once before installing it; a unit
   installed from an older tree still names the origin itself and keeps
   working until it is reinstalled from this one:
   ```sh
   install -m 644 /opt/dawn/playground/deploy/dawn-play-lsp.service \
     /etc/systemd/system/dawn-play-lsp.service
   install -m 644 /opt/dawn/playground/deploy/dawn-play-lsp.slice \
     /etc/systemd/system/dawn-play-lsp.slice
   systemctl daemon-reload
   systemctl enable --now dawn-play-lsp
   sudo -u dawn-play curl -s --unix-socket /run/dawn-play/http.sock http://localhost/health
                                           # -> {"ok":true,"version":"<release>","build":"b1:..."}
   systemctl is-active dawn-play-lsp       # -> active
   ```
   The gateway keeps one single-use warm child ready (`PLAY_LSP_WARM_POOL_SIZE`,
   default 1 in the gateway itself, pinned to 1 in the unit), so a fresh
   connection does not wait for `dawnc lsp` to prepare its std. A warm child has
   received nothing yet, serves exactly one connection and is stopped with it;
   warm and active children together stay within `PLAY_LSP_MAX_SESSIONS`, so
   the slice ceiling is unchanged. Because the gateway's default is on, a new
   `lsp_gateway.py` under an older unit file starts the pool too. To turn it
   off without a code change, add a drop-in with
   `Environment=PLAY_LSP_WARM_POOL_SIZE=0` and restart the unit. Each session's
   end line in the journal carries `pool_hit`, `acquire_ms`, `warm_age_ms`,
   `init_ms`, `close_by`, `close_code` and a sanitized `close_reason`.

7. **Validate the sandbox** — run every item in `sandbox/SANDBOX.md`'s
   malicious-sample checklist against the runner's socket
   (`sudo -u dawn-play curl --unix-socket /run/dawn-play/http.sock http://localhost/run ...`)
   **before** exposing `/api/run` publicly (results from the first deploy are
   recorded there).

8. **nginx**: add `nginx-play.conf`'s locations into the existing
   `server { server_name dawnlang.org; … }`, and all listed
   `limit_req_zone` / `limit_conn_zone` declarations into `http { … }`. Then
   `nginx -t && systemctl reload nginx`. The shipped snippet routes `/api/run`,
   `/api/check`, `/api/compile` and `/api/health` to the runner's unix socket,
   the three POSTs each with its own zone (`playrun`, `playcheck`,
   `playcompile`) and a 10 s `client_body_timeout`; a missing `/api/compile` location
   answers 404 from the static site, not from the runner. The socket admits
   the group `www-data` (`SocketGroup=` in the socket unit), which is nginx's
   user on this host; where nginx runs as another user, change that line. The `playcompile`
   rate (30r/m, burst 6) is provisional until a week of access-log data.
   When the site page and the API are on different hosts (the live setup:
   the site calls a dedicated play host), also declare the
   `$play_cors` map from the snippet's header in `http { … }`; the REST
   locations then answer preflight and add `Access-Control-Allow-Origin` (with
   `always`, so 413/429 carry it) for that one origin only. `/api/lsp` gets no
   CORS headers, the gateway checks `Origin` itself. Observed on the live
   host (2026-10-12), and what the snippet reproduces: preflight on
   `/api/run`, `/api/check`, `/api/compile` and `/api/health` answers 204 with
   `Access-Control-Allow-Origin` (the site origin), `-Allow-Methods: POST, GET,
   OPTIONS`, `-Allow-Headers: Content-Type`, `-Max-Age: 600` and
   `Vary: Origin`; the actual requests carry `Access-Control-Allow-Origin` and
   `Vary: Origin`, on 400s too. Any other origin gets the same replies minus
   `Access-Control-Allow-Origin`, which the browser then refuses.
   `deploy/nginx-cors-check.py` (run by `test/contract.sh`) fails when a
   runner location loses any of these headers or a runner route has no
   location.
   `/api/lsp` must preserve the browser's
   `Origin` and `Sec-WebSocket-Protocol: dawn-lsp-v1` headers and rewrite to the
   gateway's loopback-only `/lsp` route, as the shipped snippet does.

## Repeatable deploys

```sh
./scripts/release-native.sh -o dawnc-linux-x86_64  # or reuse the release asset
./dawnc-linux-x86_64 build playground -o dawn-play-linux-x86_64
DAWN_DEPLOY_COMMIT=$(git rev-parse HEAD) playground/deploy/redeploy.sh --preflight
DEPLOY_USER=<server login> DEPLOY_HOST=<server> \
  DAWN_SITE_PLAY_ORIGIN=<public API origin> \
  DAWN_DEPLOY_COMMIT=$(git rev-parse HEAD) playground/deploy/redeploy.sh
PLAY_EXPECT_ORIGIN=<public API origin> scripts/play-live-check.py   # then verify what is deployed
```

`redeploy.sh` syncs the toolchain, the gateway and the runner binary,
restarts the gateway, holds the new runner to the live one (the canary),
swaps it in and checks it through the socket.

Where it logs in and what the public calls are two settings. `DEPLOY_HOST`
is the ssh target and has no default: when the Playground runs on more than
one server behind one public origin, the same commit is deployed to each by
running the script once per `DEPLOY_HOST`, with nothing in the tree changed.
It may not be the site's own host, which resolves to the CDN in front of the
pages and does not carry ssh. `DAWN_SITE_PLAY_ORIGIN` is the public API origin
the closing hint names (default `https://play.<site host>`); it may be a
dedicated API host or the site origin itself, when the origin server answers
`/api` on the site's host. `DAWN_SITE_ORIGIN` in the environment wins over
`scripts/repo.env`, as for every other reader of that file; the gateway's
accepted Origin is still the `repo.env` the deploy ships.

`--preflight` runs only the local checks, without a login name, server
connection, or JDK. It checks the native compiler's full build manifest against
its `--version` line and recomputes that manifest from the current portable
source with `dawnc emitc`, and checks the runner against the current
`playground` project. It prints SHA-256 and full build IDs separately for both
native products (`native` and `runner`). This is a deployment check; release
stage-B provenance still comes from the release metadata and receipt.

The deployed playground is 100% native: neither `redeploy.sh`, `preflight.py`,
the runner service, the sandbox, nor the LSP gateway sets `DAWN_SEED_CHAIN=jar`
or invokes Java.

The redeploy's LSP health check is an end-to-end smoke, not only a systemd
status: `deploy/lsp-smoke.py` performs the WebSocket handshake, initializes the
real sandboxed native server, opens the fixed scratch buffer, waits for a
diagnostics notification and completes the close handshake.

`systemctl is-active dawn-play-lsp` does not mean the gateway is listening:
the unit is `Type=simple`, so systemd calls it active as soon as `python3` is
started, before `asyncio.start_server()` binds `127.0.0.1:8088`. The v0.95.0
deploy ran the smoke in that window and failed with `ConnectionRefusedError`
(systemd "Started" and the gateway's "listening" line in the same second); a
second redeploy passed. The smoke therefore retries a refused or timed-out
TCP connect with exponential backoff (0.1 s, doubling) for at most 10 s
(`PLAY_LSP_SMOKE_CONNECT_SECONDS`), printing each retry and the final count on
stderr; after the connect, every handshake, child or diagnostics failure is
still fail-fast, and only an explicit HTTP 503 is retried as before. A gateway
that never comes up fails the deploy after those 10 s with
`gateway not accepting on 127.0.0.1:8088 after N connect retries`. This is a
change to `lsp-smoke.py` only, which `redeploy.sh` ships with
`playground/deploy/`: the unit file is unchanged, so no `daemon-reload` is
needed for it.

`redeploy.sh` refuses to run unless `DAWN_DEPLOY_COMMIT` is the full sha of its own
checkout's HEAD and tracked files are clean (before any build or ssh). It
installs the runner's socket and service template itself, when they differ
from the installed ones; it does **not** install `dawn-play-lsp.service` or the
slice: when either changes, copy it to `/etc/systemd/system/`, `daemon-reload`
and restart by hand. `DAWN_NATIVE_BIN=/path/to/dawnc-linux-x86_64` and
`DAWN_PLAY_NATIVE_BIN=/path/to/dawn-play-linux-x86_64` select already built
artifacts outside the repository root.

Before it ships anything it also reads which upstream the live nginx gives
`/api/run` (read-only, over its ssh session) and stops if that is still the
JVM runner's `127.0.0.1:8087`: since K5 there is no JVM runner, and that host
must be switched first ("Retiring the JVM runner" below). A config it cannot read, or an
upstream it does not recognise, is reported and does not stop the deploy.

Before first exposure, run the fresh-process resource matrix inside the final
parent cgroup with the same release binary. It records ten processes per case,
including all five samples, exact 64 KiB source, one-in-flight burst, semantic
queries, 60-second idle and disconnect cleanup:

```sh
python3 -B playground/deploy/lsp-measure.py \
  --dawnc /opt/dawn/bin/dawnc --iterations 10 \
  --host-label production-cgroup --harness-commit <commit> \
  --output /new/path/lsp-measure.tsv
```

The sample scenario reads the five starter programs from `site/play-ui/samples/`
relative to the harness, which is why the layout above keeps that directory
beside `playground/` on the server. Point `--samples` at another directory to
measure a different set; the failure names the directory it searched.

The checked-in WSL2 run is development evidence only. Apply the admission math
and stop conditions in `docs/playground-lsp-design.md` to production results;
do not infer the host budget from the WSL2 worker.

**Order matters when the samples change.** The starter samples in
`site/play-ui/samples/` are compiled by the deployed runner, so ship the runner
*before* `site/redeploy.sh`. Backwards, the sidebar offers a program its own
runner rejects — which is the state the v0.51.0 upgrade had to unwind, the
runner having sat thirteen days behind the tree with each half self-consistent.

**The site is built on the deploying machine, with a native generator.**
Prepare the native tool first with `./site/prepare.sh`, then run
`site/redeploy.sh`. `site/redeploy.sh` runs `site/build.sh` runs the site generator and the search budget probe as native
binaries built with `dawnc build` (cached under `site/build/` and keyed on
their sources), so both site and playground deployment need a C compiler (`cc`)
and `clang-20` with no JDK and no `DAWN_SEED_CHAIN=jar`. The first build of a
new commit pays to compile `dawnc`; later builds of the same compiler sources
reuse it. Nothing about the server changes: it still only receives `site/dist`.

`play-live-check.py` is the check that would have caught it: it runs every
sample against the deployed `/api/run`, compares stdout byte-for-byte with the
`.out` beside it, asserts the compiler version in both directions (the retired
`fn(c) =>` lambda rejected *and* the bare arrow accepted), checks that the
`version` in `/health` is the tree's `VERSION`, and confirms the bundle nginx
serves carries the current spelling. Health checks cannot see any
of that — the old runner answered `/health` with `ok` the whole time.

## The native compiler in `/run`, `/check` and `/compile`

`/run`, `/check`, `/compile` (`c`, `core`, `tile`) and `/api/lsp` all run
`/opt/dawn/bin/dawnc` inside the sandbox units; no JVM compiler or JDK is
present. `DAWNC_BIN` names `/opt/dawn/bin/dawnc`. `/compile` targets `c` and
`core` require valid deployment metadata (`PLAY_TOOLCHAIN_ID`) and a matching
`dawnc --version`, refusing with 503 if either is missing or mismatched.
Programs containing `use java` receive the native compiler's refusal diagnostic
directly.

## The runner canary

`dawn-play-native.socket` and `dawn-play-native@.service` run the runner
(`docs/playground-native-runner-design.md`): systemd accepts every connection
on `/run/dawn-play/http.sock` (`Accept=yes`) and starts one `dawn-play serve`
process for it, which answers one request and exits. Nothing is resident, so
a deploy changes the runner by renaming a new binary over
`/opt/dawn/bin/dawn-play`; the next connection starts the new one.

The binary is built off the server, next to the compiler (no C compiler on
the server). Before it ships anything `redeploy.sh` asks the binary for
`/health` with this tree's toolchain id (a binary of another release stops the
deploy), and asks the server whether `timeout flock head chmod rm sh` exist on
the default PATH (the runner runs them; a missing one would otherwise show as a
failing `/run` behind a green `/health`).

The new binary is synced to `/opt/dawn/bin/.dawn-play.next` and checked
against the live one before it replaces it, by `canary-check.py` as
`dawn-play`. Both binaries are started per request, the request on stdin, with
the unit's environment and this deploy's toolchain id, on the toolchain the
deploy has just synced, so their jobs go through the real sudo wrapper,
sandbox units and flock slots:

- the candidate's own answers: `/health` names this release and build, hello
  prints hello, a compile error is a diagnostic with no server path in it, the
  refusals (bad JSON, bad UTF-8, oversize, empty body, 404, 405) have their
  statuses; and each request leaves one access line naming the toolchain and,
  for a program, its SHA-256, never its text;
- the same status and body (`ms` aside) as the live runner for every case:
  same toolchain, so a difference is the runner's own. A deploy whose runner
  change is meant to change an answer sets `DAWN_PLAY_CANARY_ACCEPT_DIFF=1`;
  the differences are printed either way;
- the latency gate, the two interleaved: for `/run` hello and `/check` hello
  (20 requests each, spaced out), the candidate's p95 is at most 1.15 times
  the live one's plus 100 ms (and below the absolute ceilings `RUN_CEILING_MS`
  and `CHECK_CEILING_MS`).

For a one-time cross-runtime cutover where the live previous binary cannot run
under the new service environment (for example migrating from a `v0.110.0` JVM
runner to the `v0.111.0+` pure-native runner), set
`DAWN_PLAY_CANARY_NO_PREVIOUS=1` (default `0`). That passes `--no-previous` to
`canary-check.py`, skipping only the comparison against the incompatible
previous binary while still enforcing all candidate expectations, access-line
checks, absolute latency ceilings, `--warm`, and `--live` verification.

Before the swap, `redeploy.sh` stages `.dawnc.next`, `.dawn-play.next`,
`.packages.next`, `.run-sandboxed.sh.next`, and `answers.next` beside the live
paths and validates/updates `/etc/sudoers.d/dawn-play` (which whitelists the
exact fixed path `/opt/dawn/playground/sandbox/.run-sandboxed.sh.next` with no
wildcards). Both `REMOTE_CANARY` and `REMOTE_WARM` pass explicit `--set`
overrides (`DAWNC_BIN`, `PLAY_PACKAGES`, `PLAY_SANDBOX_SCRIPT`) to the
candidate while `canary-check.py` isolates `--previous` onto the live unit
(`--prev-env-from /etc/systemd/system/dawn-play-native@.service`) and live
`toolchain.env` without candidate overrides, so the live runner, compiler,
packages, sandbox script, answers, `toolchain.env`, systemd units, and LSP
gateway remain untouched. Inside `REMOTE_SWAP`, `redeploy.sh` snapshots all
live files and active systemd units, stops `dawn-play-native.socket`, waits for
in-flight `dawn-play-native@*.service` instances to drain before mutating any
live file, swaps all files and units, starts the socket, verifies `--live`, and
restarts + smoke-tests `dawn-play-lsp`. Any failure triggers automatic rollback
(preserving the snapshot directory if rollback itself encounters an error), and
snapshots are cleaned up only after `--live` and the LSP smoke pass.

It adds roughly 2 to 4 minutes to a deploy. A failing canary or warm pass stops
the deploy before any live path changes; a failing swap rolls back automatically.
Fix and redeploy, or restore the rollback copy.

### Sample answers

A sample the page offers (`site/play-ui/samples/*.dawn`) is a program known at
deploy time, so its answer is computed then and the runner only reads it
(docs/playground-native-runner-design.md 4.4). After the canary passes and
before the swap, `redeploy.sh` runs the new binary's `warm` pass as
`dawn-play` (`canary-check.py --warm`, which gives it the unit's environment
and this deploy's toolchain id): it sends every sample's `/run`, its `/compile`
c and core views, and for a program that imports tileir its tile view, through
the runner's own routes, sandbox and flock slots, into
`/var/lib/dawn-play/work/answers-stage`. The deploy user copies that into
`/opt/dawn/playground/answers.next` and renames it over `answers`; the unit's
`PLAY_ANSWERS=/opt/dawn/playground/answers` is how the runner finds it. About
14 samples take a few minutes, a busy gate is waited out, and any sample that
gets no answer (it does not compile, it times out) stops the deploy before the
swap with the previous runner live.

The key is the toolchain id, the endpoint and target and the SHA-256 of the
source, so a new toolchain never reads an old answer and a sample that has
been edited by one byte is compiled as usual. A hit carries `"cached":true`.
Nothing is written while serving. To look: `ls /opt/dawn/playground/answers`
(a deploy leaves roughly three files per plain sample, one more for a tileir
one), and for a request, the access line's `src_sha256` against the sample.
To switch the store off without a deploy, unset `PLAY_ANSWERS` in the unit
(or `rm -rf` the directory): every request is then compiled, as before.

The canary itself runs with `PLAY_ANSWERS=` empty, so that its byte compare
against the live runner, which has no store, is of two live answers. After the
swap `canary-check.py --live --samples` asks through the socket for the hello
sample as it is on disk (it must come back `cached` with the output of its
`.out` file) and for the same sample with one more byte (it must not).

After it passes, `redeploy.sh` writes `toolchain.env`, renames the binary into
place, installs the two units if they differ from the installed ones (and
restarts the socket only when its own unit changed, since a restart closes the
socket nginx sends every request to), and checks through the socket itself:
`/health` answers this release and build, its p95 over 100 new connections is
at most 25 ms (the real `Accept=yes` start-up; measured 7.7 to 7.9 ms on the
production host), and `/run` hello prints hello.

Until K5 the canary was a comparison of the native runner with the JVM
runner of the same commit; with one runner left, the live binary is the
reference (the design's K5 record says why not a recorded answer set).

The socket is its own directory (`/run/dawn-play`), the flock slots another
(`RuntimeDirectory=dawn-play-slots` in the service, `Preserve=yes`). They must
not be one directory: a `RuntimeDirectory` is removed when its service stops,
and with `Accept=yes` every request is a service that stops.

Watch: `journalctl -u 'dawn-play-native@*'` (one access line per request on
stderr: status, method, path, `toolchain=<version>/<build>` and, for `/run`,
`/check` and `/compile`, `src_sha256=<hex>` of the program, plus the `429`
waits of the flock gate) and `systemctl status dawn-play-native.socket`.

## Retiring the JVM runner (one time, the first deploy after K5)

The JVM runner (`dawn-play.service` on `127.0.0.1:8087`) carried no traffic
after nginx was pointed at the socket on 2026-10-09; it only answered the old
canary. Its unit file is no longer in this tree and `redeploy.sh` no longer
restarts it, so on the server, once, as root, after a deploy of this tree has
passed:

```sh
# nginx must already send /api/* to the socket; redeploy.sh refuses otherwise
nginx -T 2>/dev/null | grep -n 'proxy_pass http://127.0.0.1:8087'   # expect nothing
systemctl disable --now dawn-play.service
rm /etc/systemd/system/dawn-play.service
systemctl daemon-reload
systemctl reset-failed dawn-play.service 2>/dev/null || true
ss -ltnp | grep ':8087 '                                            # expect nothing
# leftovers of the JVM runner's start-up compile, owned by dawn-play
find /tmp -maxdepth 1 -name 'selfhost-run*' -user dawn-play -exec rm -rf {} +
# its sources, which only it compiled
rm -rf /opt/dawn/playground/src /opt/dawn/playground/dawn.toml
# age out request directories the JVM runner's start-up sweep used to remove
install -m 644 /opt/dawn/playground/deploy/dawn-play.tmpfiles /etc/tmpfiles.d/dawn-play.conf
systemd-tmpfiles --clean /etc/tmpfiles.d/dawn-play.conf
```

Do not roll back past K5 by running an older tag's `redeploy.sh`: it restarts
`dawn-play.service`, which is gone, and stops there after its rsyncs. Restore
a rollback copy instead (next section); it holds the runner binary, so it
needs no JVM unit.

## Rollback copies and restoring one

Both `playground/deploy/redeploy.sh` and `site/redeploy.sh` keep a rollback
copy on the server before they replace anything (`scripts/deploy-backup.sh`,
run over ssh). The copies sit in `/opt/dawn` (`DAWN_BACKUP_DIR` overrides it
for the site script) and are named
`.prev-<live version>-<UTC stamp>-<runner|site>`, for example
`.prev-0.88.0-20261014T101500Z-runner`. The version is read from the live
artifact (`bin/dawnc version`, or the `.dawn-version` marker in the site
tree) and is `unknown` when it cannot be read. The newest 3 of each kind are
kept; older ones are removed by exact name, nothing else is touched.

A failed deploy that you run again does not take another copy. Each copy
leaves `.deploy-pending-<runner|site>` beside it, naming the copy and the
deploy's commit (`DAWN_DEPLOY_COMMIT`), and the deploy removes that marker
only once it has finished (for the runner, after the swapped-in binary passed
its check; for the site, after the rsync). A rerun that finds the marker for
the same commit, with its copy still there, keeps that copy and copies
nothing: what is live then is part old release, part new, and the copy from
the first attempt is still the exact state before the deploy began. This is
why: on v0.95.0 the runner deploy failed three times, each attempt copied the
tree it found, and rotation removed the 0.91.0, 0.92.0 and 0.93.0 copies to
keep two of the half-deployed state (labelled 0.95.0, because the first
attempt had already replaced `bin/dawnc`), leaving one clean rollback point.
Of the alternatives, counting distinct versions instead of runs would still
have kept the mislabelled half-deployed copies and dropped clean ones, and
marking them partial afterwards needs the same "did it finish" signal this
marker already is. A different commit, or a marker whose copy is gone, takes
a fresh copy as usual. If the closing step cannot remove the marker the
deploy prints a warning; remove it by hand
(`rm /opt/dawn/.deploy-pending-runner`), or a later rerun of that same commit
would keep the older copy instead of copying the finished one.

The copy fails closed: if it cannot be made (no room, a copy error), the
deploy stops before the first rsync and nothing on the server has changed.
`DAWN_DEPLOY_NO_BACKUP=1` skips it and prints a warning; use it only when the
disk cannot hold a copy, and take one by hand if you can.

The runner copy holds `bin`, `playground` (including `toolchain.env`,
`sandbox/run-sandboxed.sh`, and `deploy/dawn-play-native*` unit templates),
`packages`, `scripts` and `site` as they were under `/opt/dawn`; the site copy
holds `dist`. To restore the runner side (including systemd units and
environment variables such as `PLAY_JDK`, `DAWN_BIN`, and `DAWN_SEED_CHAIN=jar`
when rolling back across the `v0.110.0` JVM to `v0.111.0` pure-native cutover),
pick the copy, put the directories and systemd units back, reload systemd, and
restart:

```sh
ls -d /opt/dawn/.prev-*-runner
B=/opt/dawn/.prev-0.88.0-20261014T101500Z-runner
for d in bin playground packages scripts site; do
  [ -d "$B/$d" ] && rsync -a --delete "$B/$d/" "/opt/dawn/$d/"
done
for u in dawn-play-native.socket dawn-play-native@.service; do
  [ -f "$B/playground/deploy/$u" ] && sudo install -m 644 "$B/playground/deploy/$u" "/etc/systemd/system/$u"
done
sudo systemctl daemon-reload
sudo systemctl restart dawn-play-native.socket dawn-play-lsp
```

The `--delete` makes each directory (including `playground/toolchain.env` and
`playground/sandbox/run-sandboxed.sh`) exactly what it was, and reinstalling
the unit files restores the service `Environment=` lines (`PLAY_JDK`,
`DAWN_BIN`, `DAWN_SEED_CHAIN=jar` on pre-`v0.111.0` copies, or pure-native
`DAWNC_BIN` on `v0.111.0+` copies). Check the result with
`sudo -u dawn-play curl -s --unix-socket /run/dawn-play/http.sock http://localhost/health`.
A copy made before K5 also holds `playground/src` and `dawn.toml`; they are
inert without the JVM runner. To restore the site:

```sh
rsync -a --delete /opt/dawn/.prev-0.88.0-20261014T101500Z-site/dist/ /var/www/dawnlang/dist/
```

and then purge the CDN page cache as in "Purging the site cache" below: the
edge still holds the pages of the release you rolled back from.

## The site deploy and its cache

`site/redeploy.sh` publishes `site/dist` to `/var/www/dawnlang/dist` on
`DEPLOY_HOST` (named by the caller, as above, never the site's own host).
It needs `DAWN_SITE_CDN`, with no default: `cloudflare`, `qiniu` (the
previous CDN, through its helper on the server) or `none`. The upload runs in
an order no visitor sees half of: the new fingerprinted assets, then the
pages and every other file (each replaced by rename), then the removal of
what this release no longer ships, except the fingerprinted assets of the
release just replaced, which stay until the next deploy so that pages still
open in a browser can load them. `.dawn-manifest` in the tree records what
each release shipped; it is how the next deploy knows which assets to keep.

Prepare the native site toolchain with `./site/prepare.sh` first; unlike
`playground/deploy/redeploy.sh`, `site/redeploy.sh` runs completely without Java
and does not take `DAWN_SEED_CHAIN=jar`. With `cloudflare`, the purge runs on
the deploying machine:

```sh
./site/prepare.sh
DAWN_SITE_CDN=cloudflare DAWN_CF_ZONE_ID=<zone id> DAWN_CF_TOKEN_FILE=<path> \
  DEPLOY_USER=<server login> DEPLOY_HOST=<server> DAWN_SITE_PLAY_ORIGIN=<API origin> \
  DAWN_DEPLOY_COMMIT=$(git rev-parse HEAD) DAWN_WASM_CC=clang-20 ./site/redeploy.sh
```

The token is an API token limited to Zone, Cache Purge, on that one zone, in
a file owned by the deploying user with mode 600 (anything looser, a symlink,
or more than one token in it is refused before the build). It is read by
`scripts/site-cdn.py` and sent only in the request header; neither it nor the
zone id is an argument or a line of output. The purge covers every page and
non-fingerprinted file of the old and the new tree, and each directory's
`/` beside its `index.html`, in batches of 100 URLs, each of which must come
back `success: true`. Then the public origin is read back: the home pages
and both Playground pages must name this build's fingerprinted assets and
the Playground origin, and those assets must be served. If the purge or the
read-back fails, the deploy exits non-zero and says the files are live but
the release is not accepted; it does not print `=== done ===`.

## Purging the site cache

After a rollback, or to repeat a failed purge, list the live tree and purge
it from the deploying machine:

```sh
ssh "$DEPLOY_USER@$DEPLOY_HOST" "cd /var/www/dawnlang/dist && find . -type f -printf '%P\0'" >live.list0
python3 -B scripts/site-cdn.py urls --origin <site origin> --list live.list0 >live.urls
DAWN_CF_ZONE_ID=<zone id> DAWN_CF_TOKEN_FILE=<path> python3 -B scripts/site-cdn.py purge --urls live.urls
```

The listing names only the files that are there now; after a rollback, also
purge the URLs of pages the rolled-back release added (or the whole host
from the Cloudflare dashboard, which also empties the fingerprinted assets).

## Rollback without a copy

```sh
systemctl disable --now dawn-play-native.socket dawn-play-lsp
```

takes the dynamic endpoints down and keeps them down; the LSP service's
`ExecStopPost` cleans up per-session transient services. To repeat that cleanup
explicitly, run `sudo /opt/dawn/playground/sandbox/run-lsp-sandboxed.sh cleanup`.

`disable`, not `stop` alone: both units are enabled, so a `stop` lasts only
until the next boot and the endpoint you rolled back comes up with the
machine. Undo it with `systemctl enable --now dawn-play-native.socket
dawn-play-lsp`.

nginx keeps serving the static site. Neither service has persistent state, so
there is nothing to migrate back.
