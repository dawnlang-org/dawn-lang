#!/usr/bin/env python3
"""Keep the native compile-view and selection regressions anchored for preflight.

Controls build the mutated runner before requiring an assertion failure, so a
compiler error cannot masquerade as evidence that the contract sees a defect.
"""
from pathlib import Path
import sys

R = 'playground/src/play/routes.dawn'
MUTATIONS = {
    'skip-metadata-guard': ((R,
        'if (target == "c" || target == "core") && view.build == "" {',
        'if false && view.build == "" {'),),
    'c-runs-core': (('playground/src/play/job.dawn',
        'JCView(code) -> JCViewRaw(c_view_raw(code))',
        'JCView(code) -> {\n      let _ = core_view_raw(code)\n      JCViewRaw(c_view_raw(code))\n    }'),),
    'empty-diag-is-fail': (('playground/src/play/exec.dawn',
        'if diags == "" { CBroken("native C compiler failed without diagnostics") } else { CFail(CompileError(diags)) }',
        'if diags == "" { CFail(CompileError(diags)) } else { CFail(CompileError(diags)) }'),),
    'old-key': (('playground/src/play/view.dawn',
        'cache_key(schema ++ "\\n" ++ toolchain, code)',
        'cache_key(if schema == "" { "" } else { toolchain }, code)'),),
    'core-writes-c': ((R,
        'CoreShown(rest, gaps) -> shown(host, view, target, key, started, rest, gaps)',
        'CoreShown(rest, gaps) -> {\n      host.keep_put(compile_key("c", view.toolchain, "code"), kept_line(200, "S", "C poison"))\n      shown(host, view, target, key, started, rest, gaps)\n    }'),),
    'numeric-pick': (
        ('site/play-ui/src/compile-view.ts',
         'private clearActive() {\n    this.clearMarks()\n    this.picked = null',
         'private clearActive() {\n    this.clearMarks()'),
        ('site/play-ui/src/compile-view.ts',
         'private reapply() {\n    this.picked = null',
         'private reapply() {'),
        ('site/play-ui/src/compile-view.ts',
         'this.picked = matchIdentity(this.selection, a.code, a.build, m.view.calls)',
         'this.picked = this.picked !== null && m.view.calls[this.picked] ? this.picked : null'),
    ),
}


def main():
    name, root = sys.argv[1], Path(sys.argv[2])
    for rel, old, new in MUTATIONS[name]:
        path = root / rel
        text = path.read_text()
        assert text.count(old) == 1, (name, rel, text.count(old))
        path.write_text(text.replace(old, new))


if __name__ == '__main__':
    main()
