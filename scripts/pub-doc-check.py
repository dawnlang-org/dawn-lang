#!/usr/bin/env python3
"""Every top-level public declaration of std and of packages/* has a `##` doc.

    scripts/pub-doc-check.py                        # run ./bin/dawn doc, then check
    scripts/pub-doc-check.py --dawnc PATH \\
        [--java-signatures TARGET=MANIFEST ...]     # run native dawnc doc directly
    scripts/pub-doc-check.py --json L=F ...         # check dumps already on disk
    scripts/pub-doc-check.py --self-test

`dawn doc` already says which declarations are undocumented: a pub fn, type,
const, trait or effect with no `##` block directly above it is written with
`"doc": null`. Nothing read that field. std reached 100% by discipline alone
and packages/* sat at 96.5% (22 undocumented, research-doc-comments-report
2026-10-03 section 1.5), so the rule existed and nothing held it. This holds
it: one null `doc` on a top-level public declaration fails the run, and the
message lists each one as `<package>/<module>.<name>`.

## Why a script reading the JSON, and not a compiler lint

In Dawn a lint inside the compiler is a compile error: there is no warning
tier. `dawn run` on a draft would then refuse a file for a missing comment,
and every language with tiered diagnostics ships `missing_docs` off or as a
warning for that reason. The rule belongs to the published surface, and the
published surface is what `dawn doc` writes, so the check reads exactly that.

## What is checked, and what is not

  * Top-level pub declarations only. Members (constructors, trait methods,
    effect operations, associated types) are not checked yet; the doc
    comment ruling defers them to after the D2 rendering work.
  * selfhost/, compiler-plan/, site/ are not checked. Their `pub` is
    package-internal API (selfhost sits at 57%), and forcing a sentence onto
    each would buy filler, not documentation.
  * Module docs are not required of packages. Their modules open with the
    `#` header comment CLAUDE.md asks of every file (why the file exists),
    and only 6 of 39 package modules also open with a `##` module doc, so a
    required module doc would be a second header paragraph on 33 files
    written to satisfy a gate. std's module docs are held by the test in
    selfhost/src/doc.dawn, not here.
  * Every module in a dump is checked. `dawn doc` publishes only the
    target's own modules, never the `[deps]` ones its `use` closure reached
    (docs/doc-comments-design.md), so a dependency's gap is reported once,
    under the package that owns it. This script used to drop those modules
    itself, by the file names under each package's src/.

Cost: eleven `dawn doc` runs, up to four at once, on a toolchain already
built. The measured wall clock is in the comment above the step in gates.yml.
"""

import argparse
import base64
import concurrent.futures
import json
import os

# JVM CLI regression oracle; keep this consumer independent of the default chain.
os.environ["DAWN_SEED_CHAIN"] = "jar"
import queue
import selectors
import shlex
import signal
import subprocess
import sys
import tempfile
import uuid

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
KINDS = ("fns", "types", "consts", "traits", "effects")
# Persistent warm JVM workers keep C1-only tiering (-XX:TieredStopAtLevel=1)
# with bounded ActiveProcessorCount=2: C1 compiles the compiler once per worker
# in milliseconds without paying C2/Graal JIT CPU contention across 4 workers,
# while eliminating per-package JVM startup, classloading, and launcher hashing.
JVM_OPTS = "-Xss512m -Xmx2g -XX:+UseSerialGC -XX:TieredStopAtLevel=1 -XX:ActiveProcessorCount=2"
WORKER_JVM_OPTS = JVM_OPTS
ADD_EXPORTS_OPTS = ["--add-exports=java.base/jdk.internal.vm=ALL-UNNAMED"]

_DAWN_WORKER_SRC = """\
import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;
import java.util.Base64;

public final class DawnWorker {
  public static void main(String[] ignored) throws Exception {
    Method mainMethod = Class.forName("main").getMethod("main", String[].class);
    BufferedReader in = new BufferedReader(
        new InputStreamReader(System.in, StandardCharsets.UTF_8));
    String token;
    while ((token = in.readLine()) != null) {
      String countLine = in.readLine();
      if (countLine == null) {
        break;
      }
      int n = Integer.parseInt(countLine.trim());
      String[] argv = new String[n];
      for (int i = 0; i < n; i++) {
        String b64 = in.readLine();
        if (b64 == null) {
          return;
        }
        argv[i] = new String(Base64.getDecoder().decode(b64), StandardCharsets.UTF_8);
      }
      int code = 0;
      try {
        mainMethod.invoke(null, (Object) argv);
      } catch (InvocationTargetException e) {
        Throwable cause = e.getCause();
        if (cause != null) {
          cause.printStackTrace(System.err);
        } else {
          e.printStackTrace(System.err);
        }
        code = 1;
      }
      System.out.flush();
      System.err.flush();
      byte[] marker = (token + ":" + code + "\\n").getBytes(StandardCharsets.UTF_8);
      System.out.write(marker);
      System.out.flush();
      System.err.write(marker);
      System.err.flush();
    }
  }
}
"""


def detect_cpus():
    try:
        return max(1, len(os.sched_getaffinity(0)))
    except (AttributeError, OSError):
        return max(1, os.cpu_count() or 1)


JOBS = min(4, detect_cpus())


def package_weight(root, pkg):
    """Estimate `dawn doc` cost from source bytes so heavy packages start first."""
    src_dir = os.path.join(root, "packages", pkg, "src")
    total = 0
    if not os.path.isdir(src_dir):
        return 0
    for dirpath, _dirs, files in os.walk(src_dir):
        for name in files:
            if name.endswith(".dawn"):
                try:
                    total += os.path.getsize(os.path.join(dirpath, name))
                except OSError:
                    pass
    return total


def std_weight(root):
    """Estimate `dawn doc --stdlib` cost from std/*.dawn source bytes."""
    std_dir = os.path.join(root, "std")
    total = 0
    if not os.path.isdir(std_dir):
        return 0
    for dirpath, _dirs, files in os.walk(std_dir):
        for name in files:
            if name.endswith(".dawn"):
                try:
                    total += os.path.getsize(os.path.join(dirpath, name))
                except OSError:
                    pass
    return total


def resolve_warmed_jvm(root=ROOT):
    """Resolve the launcher's Java binary and warmed selfhost JAR once."""
    env = {**os.environ, "DAWN_LAUNCHER_PRINT_JAVA": "1", "DAWN_SEED_CHAIN": "jar"}
    probe = subprocess.run([os.path.join(root, "bin", "dawn")],
                           cwd=root, env=env, capture_output=True, text=True)
    if probe.returncode != 0:
        return None, None
    lines = [line.strip() for line in probe.stdout.splitlines() if line.strip()]
    jar = os.path.join(root, "build", "dawn-selfhost.jar")
    if not lines or not os.path.isfile(jar):
        return None, None
    return lines[-1], jar


class _DawnWorker:
    """One persistent JVM process invoking `main.main(String[])` sequentially."""

    def __init__(self, java_bin, selfhost_jar, classes_dir, jvm_opts, root, env_base):
        self._tmp = tempfile.TemporaryDirectory(prefix="pub-doc-worker-")
        env = {**env_base, "TMPDIR": self._tmp.name}
        cmd = [
            java_bin,
            *jvm_opts,
            *ADD_EXPORTS_OPTS,
            "-XX:-UsePerfData",
            f"-Djava.io.tmpdir={self._tmp.name}",
            "-cp",
            f"{selfhost_jar}{os.pathsep}{classes_dir}",
            "DawnWorker",
        ]
        self.proc = subprocess.Popen(
            cmd,
            cwd=root,
            env=env,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            bufsize=0,
            start_new_session=True,
        )
        os.set_blocking(self.proc.stdout.fileno(), False)
        os.set_blocking(self.proc.stderr.fileno(), False)
        self.alive = True

    def run(self, argv):
        token = f"__DAWN_WORKER_DONE_{uuid.uuid4().hex}__"
        token_b = (token + ":").encode("utf-8")
        lines = [token, str(len(argv))]
        for arg in argv:
            lines.append(base64.b64encode(arg.encode("utf-8")).decode("ascii"))
        payload = ("\n".join(lines) + "\n").encode("utf-8")
        self.proc.stdin.write(payload)
        self.proc.stdin.flush()

        out_fd = self.proc.stdout.fileno()
        err_fd = self.proc.stderr.fileno()
        out_buf = bytearray()
        err_buf = bytearray()
        out_code = None
        err_code = None
        out_end = None
        err_end = None

        sel = selectors.DefaultSelector()
        sel.register(out_fd, selectors.EVENT_READ, "out")
        sel.register(err_fd, selectors.EVENT_READ, "err")
        try:
            while sel.get_map() and (out_code is None or err_code is None):
                for key, _mask in sel.select():
                    fd = key.fd
                    tag = key.data
                    buf = out_buf if tag == "out" else err_buf
                    eof = False
                    while True:
                        try:
                            chunk = os.read(fd, 65536)
                        except BlockingIOError:
                            break
                        if not chunk:
                            eof = True
                            break
                        buf.extend(chunk)
                    pos = buf.find(token_b)
                    if pos != -1:
                        nl = buf.find(b"\n", pos + len(token_b))
                        if nl != -1:
                            code_val = int(buf[pos + len(token_b):nl].decode("ascii"))
                            if tag == "out":
                                out_code = code_val
                                out_end = pos
                            else:
                                err_code = code_val
                                err_end = pos
                            sel.unregister(fd)
                            continue
                    if eof:
                        sel.unregister(fd)
        finally:
            sel.close()

        if out_code is not None and err_code is not None:
            out_text = out_buf[:out_end].decode("utf-8", errors="replace")
            err_text = err_buf[:err_end].decode("utf-8", errors="replace")
            return subprocess.CompletedProcess(argv, out_code, out_text, err_text)

        self.alive = False
        rc = self.proc.wait()
        out_text = out_buf.decode("utf-8", errors="replace")
        err_text = err_buf.decode("utf-8", errors="replace")
        return subprocess.CompletedProcess(argv, rc, out_text, err_text)

    def close(self):
        self.alive = False
        try:
            if self.proc.stdin is not None:
                self.proc.stdin.close()
        except OSError:
            pass
        try:
            self.proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            try:
                os.killpg(os.getpgid(self.proc.pid), signal.SIGKILL)
            except OSError:
                self.proc.kill()
            self.proc.wait()
        for stream in (self.proc.stdout, self.proc.stderr):
            if stream is not None:
                try:
                    stream.close()
                except OSError:
                    pass
        self._tmp.cleanup()


class _DawnWorkerPool:
    """Bounded pool of warm JVM workers; amortizes classloading and C2 JIT."""

    def __init__(self, java_bin, selfhost_jar, root):
        self.java_bin = java_bin
        self.selfhost_jar = selfhost_jar
        self.root = root
        self.jvm_opts = shlex.split(os.environ.get("DAWN_JVM_OPTS", WORKER_JVM_OPTS))
        self.env_base = dict(os.environ)
        std_dir = os.path.join(root, "std")
        if not self.env_base.get("DAWN_STD") and os.path.isdir(std_dir):
            self.env_base["DAWN_STD"] = std_dir
        self._dir = None
        self._classes = None
        self._idle = queue.LifoQueue()
        self.ready = False

    def __enter__(self):
        javac = os.path.join(os.path.dirname(self.java_bin), "javac")
        if not os.path.isfile(javac) or not os.access(javac, os.X_OK):
            return self
        self._dir = tempfile.TemporaryDirectory(prefix="pub-doc-worker-cls-")
        src = os.path.join(self._dir.name, "DawnWorker.java")
        with open(src, "w", encoding="utf-8") as f:
            f.write(_DAWN_WORKER_SRC)
        built = subprocess.run([javac, "-d", self._dir.name, src],
                               capture_output=True, text=True)
        if built.returncode == 0:
            self._classes = self._dir.name
            self.ready = True
        return self

    def run(self, argv):
        worker = None
        try:
            worker = self._idle.get_nowait()
        except queue.Empty:
            worker = _DawnWorker(self.java_bin, self.selfhost_jar, self._classes,
                                 self.jvm_opts, self.root, self.env_base)
        try:
            try:
                res = worker.run(argv)
            except (BrokenPipeError, OSError):
                worker.close()
                worker = _DawnWorker(self.java_bin, self.selfhost_jar, self._classes,
                                     self.jvm_opts, self.root, self.env_base)
                res = worker.run(argv)
            if worker.alive:
                self._idle.put(worker)
                worker = None
            return res
        finally:
            if worker is not None:
                worker.close()

    def __exit__(self, *_exc):
        while True:
            try:
                worker = self._idle.get_nowait()
            except queue.Empty:
                break
            worker.close()
        if self._dir is not None:
            self._dir.cleanup()
            self._dir = None


def missing(label, dump):
    """`label/module.name` for every top-level pub declaration without a doc."""
    found = []
    modules = dump.get("modules")
    if not isinstance(modules, list):
        raise ValueError(f"{label}: no `modules` list in the dump")
    for m in modules:
        path = m["path"]
        for kind in KINDS:
            if kind not in m:
                raise ValueError(f"{label}/{path}: no `{kind}` list in the dump")
            for decl in m[kind]:
                if decl.get("doc") is None:
                    # std's module paths already read `std/gpu`
                    where = path if path.startswith(label + "/") else f"{label}/{path}"
                    found.append(f"{where}.{decl['name']}")
    return found


def packages(root=ROOT):
    base = os.path.join(root, "packages")
    return sorted(
        d for d in os.listdir(base)
        if os.path.isfile(os.path.join(base, d, "dawn.toml"))
    )


def java_signature_inputs(specs, valid_targets):
    """Parse --java-signatures TARGET=MANIFEST specs before changing cwd."""
    inputs = {}
    for spec in specs:
        target, sep, path = spec.partition("=")
        if not sep or not target or not path:
            raise ValueError("--java-signatures needs TARGET=MANIFEST")
        if target in inputs:
            raise ValueError(f"duplicate Java metadata target: {target}")
        inputs[target] = path if os.path.isabs(path) else os.path.join(os.getcwd(), path)
    unknown = sorted(set(inputs) - set(valid_targets))
    if unknown:
        raise ValueError(f"unknown Java metadata target(s): {', '.join(unknown)}")
    return inputs


def run_doc(args, *, root=ROOT, dawnc=None, java_bin=None, selfhost_jar=None,
            worker_pool=None):
    if dawnc is None and worker_pool is not None and worker_pool.ready:
        p = worker_pool.run(["doc", *args])
        if p.returncode != 0:
            raise RuntimeError(
                f"`dawn doc {' '.join(args)}` exited {p.returncode}:\n{p.stderr}")
        return json.loads(p.stdout)
    with tempfile.TemporaryDirectory(prefix="pub-doc-task-") as task_tmp:
        if dawnc is not None:
            cmd = [dawnc, "doc", *args]
            env = {**os.environ, "TMPDIR": task_tmp}
            env.pop("DAWN_SEED_CHAIN", None)
            std_dir = os.path.join(root, "std")
            if not env.get("DAWN_STD") and os.path.isdir(std_dir):
                env["DAWN_STD"] = std_dir
        elif java_bin is not None and selfhost_jar is not None:
            jvm_opts = shlex.split(os.environ.get("DAWN_JVM_OPTS", JVM_OPTS))
            cmd = [java_bin, *jvm_opts, "-XX:-UsePerfData",
                   "-jar", selfhost_jar, "doc", *args]
            env = {**os.environ, "TMPDIR": task_tmp}
            std_dir = os.path.join(root, "std")
            if not env.get("DAWN_STD") and os.path.isdir(std_dir):
                env["DAWN_STD"] = std_dir
        else:
            cmd = [os.path.join(root, "bin", "dawn"), "doc", *args]
            env = {**os.environ, "TMPDIR": task_tmp,
                   "DAWN_JVM_OPTS": os.environ.get("DAWN_JVM_OPTS", JVM_OPTS)}
        p = subprocess.run(cmd, cwd=root, capture_output=True, text=True, env=env)
        if p.returncode != 0:
            raise RuntimeError(
                f"`{' '.join(cmd)}` exited {p.returncode}:\n{p.stderr}")
        return json.loads(p.stdout)


def check(jobs, workers=JOBS, *, weights=None):
    """jobs: (label, thunk producing the dump). Reports in deterministic input order."""
    failures = []
    if not jobs:
        return failures
    workers = max(1, min(len(jobs), workers))
    if weights is None:
        order = list(range(len(jobs)))
    else:
        order = sorted(range(len(jobs)), key=lambda i: (-weights[i], i))
    futs = [None] * len(jobs)
    with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as ex:
        for idx in order:
            _label, thunk = jobs[idx]
            futs[idx] = ex.submit(thunk)
        for idx, (label, _thunk) in enumerate(jobs):
            failures += missing(label, futs[idx].result())
    return failures


def report(failures, n):
    if failures:
        print(f"FAIL {len(failures)} top-level pub declaration(s) without a `##` doc:")
        for f in failures:
            print(f"  {f}")
        print("Write a `##` block directly above each (see docs/spec.md on doc comments).")
        return 1
    print(f"ok: every top-level pub declaration in {n} doc dump(s) is documented")
    return 0


def self_test():
    documented = {"modules": [{
        "path": "m", "fns": [{"name": "f", "doc": "F."}], "types": [],
        "consts": [{"name": "C", "doc": "C."}], "traits": [], "effects": [],
    }]}
    bare = {"modules": [
        {"path": "m", "fns": [{"name": "f", "doc": None}, {"name": "g", "doc": "G."}],
         "types": [{"name": "T", "doc": None}], "consts": [], "traits": [],
         "effects": [{"name": "E", "doc": None}]},
    ]}
    fails = 0

    def expect(name, got, want):
        nonlocal fails
        if got != want:
            print(f"self-test FAIL {name}: got {got!r}, want {want!r}")
            fails += 1

    expect("documented passes", missing("p", documented), [])
    expect("missing docs are named",
           missing("p", bare), ["p/m.f", "p/m.T", "p/m.E"])
    expect("a path that already names its package is not prefixed twice",
           missing("std", {"modules": [{"path": "std/gpu", "fns": [], "types": [
               {"name": "RefFn", "doc": None}], "consts": [], "traits": [],
               "effects": []}]}), ["std/gpu.RefFn"])
    # LPT scheduling must still report failures in deterministic input order.
    import time
    lpt_jobs = [
        ("alpha", lambda: (time.sleep(0.04), bare)[1]),
        ("beta", lambda: (time.sleep(0.02), bare)[1]),
        ("gamma", lambda: bare),
    ]
    expect("LPT parallel reporting keeps deterministic input order",
           check(lpt_jobs, workers=3, weights=[10, 50, 100]),
           ["alpha/m.f", "alpha/m.T", "alpha/m.E",
            "beta/m.f", "beta/m.T", "beta/m.E",
            "gamma/m.f", "gamma/m.T", "gamma/m.E"])
    try:
        missing("p", {"modules": [{"path": "m", "fns": []}]})
        expect("a dump without a kind is refused", "accepted", "refused")
    except ValueError:
        pass

    # end to end through the CLI, the way CI calls it: a dump with a gap reds
    with tempfile.TemporaryDirectory() as d:
        good = os.path.join(d, "good.json")
        bad = os.path.join(d, "bad.json")
        with open(good, "w") as f:
            json.dump(documented, f)
        with open(bad, "w") as f:
            json.dump(bare, f)
        me = os.path.abspath(__file__)
        g = subprocess.run([sys.executable, me, "--json", f"p={good}"],
                           capture_output=True, text=True)
        b = subprocess.run([sys.executable, me, "--json", f"p={bad}"],
                           capture_output=True, text=True)
        expect("cli: documented dump exits 0", g.returncode, 0)
        expect("cli: dump with a gap exits 1", b.returncode, 1)
        expect("cli: the gap is named", "p/m.T" in b.stdout, True)

    # native --dawnc path: runs dawnc directly without bin/dawn or Java,
    # forwards --java-signatures only to matching targets, and catches gaps,
    # missing Java metadata, schema drift, and bad CLI combinations.
    with tempfile.TemporaryDirectory(prefix="pub-doc-native-") as d:
        fake_root = os.path.join(d, "repo")
        os.makedirs(os.path.join(fake_root, "std"), exist_ok=True)
        for pkg in ("plain", "web-jvm"):
            pkg_dir = os.path.join(fake_root, "packages", pkg)
            os.makedirs(pkg_dir, exist_ok=True)
            with open(os.path.join(pkg_dir, "dawn.toml"), "w", encoding="utf-8") as f:
                f.write(f'name = "{pkg}"\nversion = "1.0.0"\n')
        sentinel_home = os.path.join(d, "sentinel-jdk")
        sentinel_bin = os.path.join(sentinel_home, "bin")
        os.makedirs(sentinel_bin, exist_ok=True)
        java_log = os.path.join(d, "java.log")
        for tool in ("java", "javac", "javap", "jar", "jshell"):
            tp = os.path.join(sentinel_bin, tool)
            with open(tp, "w", encoding="utf-8") as f:
                f.write(f"#!/bin/sh\nprintf '%s\\n' \"$0 $*\" >> {shlex.quote(java_log)}\nexit 97\n")
            os.chmod(tp, 0o755)
        call_log = os.path.join(d, "dawnc.calls")
        manifest = os.path.join(d, "java-meta", "manifest=21.json")
        os.makedirs(os.path.dirname(manifest), exist_ok=True)
        with open(manifest, "w", encoding="utf-8") as f:
            f.write("{}\n")
        fake_dawnc = os.path.join(d, "fake-dawnc")
        with open(fake_dawnc, "w", encoding="utf-8") as f:
            f.write(
                f"#!{sys.executable}\n"
                "import json, os, sys\n"
                "args = sys.argv[1:]\n"
                "with open(os.environ['FAKE_DAWNC_LOG'], 'a', encoding='utf-8') as out:\n"
                "    out.write(json.dumps(args) + '\\n')\n"
                "if args[:1] != ['doc']:\n"
                "    sys.stderr.write('unexpected subcommand\\n')\n"
                "    sys.exit(2)\n"
                "rest = args[1:]\n"
                "target = rest[-1]\n"
                "if target == 'packages/web-jvm' and rest[:-1] != ['--java-signatures', os.environ['FAKE_MANIFEST']]:\n"
                "    sys.stderr.write('missing Java metadata\\n')\n"
                "    sys.exit(2)\n"
                "mode = os.environ.get('FAKE_DOC_MODE', 'ok')\n"
                "if mode == 'gap' and target == 'packages/plain':\n"
                "    dump = {'modules': [{'path': 'm', 'fns': [{'name': 'f', 'doc': None}], "
                "'types': [{'name': 'T', 'doc': None}], 'consts': [], 'traits': [], 'effects': []}]}\n"
                "elif mode == 'schema-drift' and target == 'packages/plain':\n"
                "    dump = {'modules': [{'path': 'm', 'fns': []}]}\n"
                "else:\n"
                "    dump = {'modules': [{'path': 'm', 'fns': [{'name': 'f', 'doc': 'F.'}], "
                "'types': [], 'consts': [], 'traits': [], 'effects': []}]}\n"
                "print(json.dumps(dump))\n"
            )
        os.chmod(fake_dawnc, 0o755)
        me = os.path.abspath(__file__)
        base_env = {
            **os.environ,
            "PATH": sentinel_bin + os.pathsep + os.environ.get("PATH", ""),
            "JAVA_HOME": sentinel_home,
            "FAKE_DAWNC_LOG": call_log,
            "FAKE_MANIFEST": manifest,
        }

        def run_native(extra_args, mode="ok"):
            if os.path.exists(call_log):
                os.unlink(call_log)
            if os.path.exists(java_log):
                os.unlink(java_log)
            return subprocess.run(
                [sys.executable, "-B", me, "--root", fake_root, "--dawnc", fake_dawnc, *extra_args],
                env={**base_env, "FAKE_DOC_MODE": mode},
                capture_output=True, text=True,
            )

        ok_run = run_native(["--java-signatures", f"packages/web-jvm={manifest}"])
        expect("native --dawnc clean exits 0", ok_run.returncode, 0)
        expect("native --dawnc has zero Java sentinel hits", os.path.exists(java_log), False)
        seen_calls = sorted(
            json.loads(line) for line in open(call_log, encoding="utf-8").read().splitlines()
        )
        expect("native --dawnc forwards exact doc argv", seen_calls, sorted([
            ["doc", "--stdlib"],
            ["doc", "packages/plain"],
            ["doc", "--java-signatures", manifest, "packages/web-jvm"],
        ]))

        gap_run = run_native(["--java-signatures", f"packages/web-jvm={manifest}"], mode="gap")
        expect("native --dawnc missing doc exits 1", gap_run.returncode, 1)
        expect("native --dawnc names missing type", "plain/m.T" in gap_run.stdout, True)
        expect("native --dawnc names missing fn", "plain/m.f" in gap_run.stdout, True)

        drift_run = run_native(["--java-signatures", f"packages/web-jvm={manifest}"], mode="schema-drift")
        expect("native --dawnc schema drift fails", drift_run.returncode != 0, True)

        no_meta = run_native([])
        expect("native --dawnc missing --java-signatures fails closed", no_meta.returncode != 0, True)

        for bad_spec in (["--java-signatures", "packages/web-jvm"],
                         ["--java-signatures", "=x"],
                         ["--java-signatures", "packages/web-jvm="],
                         ["--java-signatures", f"packages/web-jvm={manifest}",
                          "--java-signatures", f"packages/web-jvm={manifest}"],
                         ["--java-signatures", f"std={manifest}"],
                         ["--java-signatures", f"packages/absent={manifest}"]):
            bad_run = run_native(bad_spec)
            expect(f"native --dawnc rejects bad spec {bad_spec!r}", bad_run.returncode != 0, True)
            expect(f"native --dawnc runs zero doc calls on {bad_spec!r}", os.path.exists(call_log), False)

        mutex = subprocess.run(
            [sys.executable, "-B", me, "--dawnc", fake_dawnc, "--json", f"p={manifest}"],
            env=base_env, capture_output=True, text=True,
        )
        expect("native --dawnc with --json is refused", mutex.returncode != 0, True)

    if fails:
        return 1
    print("self-test ok: each rule refused its mutated input")
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--self-test", action="store_true")
    ap.add_argument("--dawnc", help="run native dawnc binary directly instead of ./bin/dawn")
    ap.add_argument("--root", default=ROOT, help="repository root (default: the checkout holding this script)")
    ap.add_argument("--java-signatures", action="append", default=[], metavar="TARGET=MANIFEST",
                    help="pass raw Java metadata to a package directory (repeatable, native --dawnc mode)")
    ap.add_argument("--json", action="append", default=[], metavar="LABEL=FILE",
                    help="check a dump on disk (every module in it) instead of running dawn doc")
    ap.add_argument("--jobs", type=int, default=JOBS,
                    help=f"dawn doc runs at once (default {JOBS})")
    a = ap.parse_args()
    if a.self_test:
        return self_test()
    if a.json and (a.dawnc or a.java_signatures):
        ap.error("--json cannot be combined with --dawnc or --java-signatures")
    if a.json:
        jobs = []
        for spec in a.json:
            label, _, path = spec.partition("=")
            if not path:
                ap.error(f"--json wants LABEL=FILE, got {spec!r}")
            jobs.append((label, (lambda p=path: json.load(open(p)))))
        return report(check(jobs, a.jobs), len(jobs))
    root = os.path.abspath(a.root)
    pkgs = packages(root)
    targets = [os.path.join("packages", pkg) for pkg in pkgs]
    try:
        java_sigs = java_signature_inputs(a.java_signatures, targets)
    except ValueError as exc:
        print(f"pub-doc-check: {exc}", file=sys.stderr)
        return 2
    dawnc = None
    java_bin = None
    selfhost_jar = None
    if a.dawnc is not None:
        dawnc = a.dawnc if os.path.isabs(a.dawnc) else os.path.abspath(a.dawnc)
        if not os.path.isfile(dawnc) or not os.access(dawnc, os.X_OK):
            print(f"pub-doc-check: --dawnc is not an executable file: {a.dawnc!r}", file=sys.stderr)
            return 2
    else:
        # bin/dawn rebuilds a stale toolchain before it runs anything, and four
        # launchers finding it stale at once would rebuild it four times over
        # (measured: 63s instead of 8s after a std edit). One run first, alone.
        subprocess.run([os.path.join(root, "bin", "dawn"), "--version"],
                       cwd=root, check=True, stdout=subprocess.DEVNULL)
        java_bin, selfhost_jar = resolve_warmed_jvm(root)
    try:
        pool_ctx = (
            _DawnWorkerPool(java_bin, selfhost_jar, root)
            if dawnc is None and java_bin is not None and selfhost_jar is not None
            else None
        )
        if pool_ctx is not None:
            pool_ctx.__enter__()
        try:
            jobs = [("std", lambda: run_doc(
                ["--stdlib"], root=root, dawnc=dawnc,
                java_bin=java_bin, selfhost_jar=selfhost_jar,
                worker_pool=pool_ctx))]
            weights = [std_weight(root)]
            for pkg in pkgs:
                rel = os.path.join("packages", pkg)
                doc_args = ["--java-signatures", java_sigs[rel], rel] if rel in java_sigs else [rel]
                jobs.append((pkg, (lambda doc_args=doc_args: run_doc(
                    doc_args, root=root, dawnc=dawnc,
                    java_bin=java_bin, selfhost_jar=selfhost_jar,
                    worker_pool=pool_ctx))))
                weights.append(package_weight(root, pkg))
            return report(check(jobs, a.jobs, weights=weights), len(jobs))
        finally:
            if pool_ctx is not None:
                pool_ctx.__exit__(None, None, None)
    except (RuntimeError, ValueError) as exc:
        print(f"pub-doc-check: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
