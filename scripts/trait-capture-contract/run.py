#!/usr/bin/env python3
"""Require each broken static contract to fail its owning executed test.

Each mutant compiler must build and start successfully. A parse, bootstrap
or test-compilation failure is not a semantic kill. Compile whitebox tests
with the unmutated driver so the mutation executes inside its owning test,
rather than altering the driver that admits the test program and its std.
Source strings keep new syntax outside the compiler's seed-readable
bootstrap inputs.

Disjoint control shards bound each gate's wall time. Source selectors retain
each complete check and run case, and native cases share one compiler build.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import importlib.util
import json
import os

# JVM C emitter and independent native oracle; keep this consumer independent of the default chain.
os.environ["DAWN_SEED_CHAIN"] = "jar"
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time

# mutate.py owns every exactly-once source edit below.
from mutate import MUTATIONS, apply
from summary_cases import matrix, observe

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from native_driver_contract import verify_native_dawnc
TEST = "selfhost/src/check/trait_capture_test.dawn"
PROBE = Path(__file__).with_name("subwitness.dawn")
CALLS = Path(__file__).with_name("calls.dawn")
OWNERS = {
    'drop-staged-method-application': 'staged applications solve callback Scope equations before finalizing Item',
    'erase-staged-callback-environment': 'staged associated outputs and callback rows retain their declared application',
    'skip-staged-scope-equation': 'staged applications solve callback Scope equations before finalizing Item',
    'forget-local-value-edge': 'local value edges retain unknown origins and real resources without a type projection',
    'reuse-template-module-owner': 'shared prelude templates keep call identities and module declarations independent',
    'reuse-template-scope-identities': 'shared prelude templates keep call identities and module declarations independent',
    'reuse-template-capture-identities': 'shared prelude templates keep call identities and module declarations independent',
    'value-bound-is-full-support': 'ordinary value bounds cannot prove complete support without a witness premise',
    'forget-support-premise': 'ordinary value bounds cannot prove complete support without a witness premise',
    'skip-type-application-obligations': 'explicit data and alias bounds apply before expansion on every kind path',
    'skip-call-type-bounds': 'computation defaults reject values while explicit capture bounds remain open',
    'skip-constructor-type-bounds': 'constructor introduction inherits bounds and all parent axes when used as a value',
    'erase-parent-constructor-axes': 'constructor introduction inherits bounds and all parent axes when used as a value',
    'block-opaque-function-conversion': 'opaque owner conversion checks the full function representation contract',
    "erase-call-value-bounds": "concrete calls infer declared value Capture bounds before selecting witnesses",
    "erase-item-scope-instantiation": "concrete Item reduction substitutes the witness Scope before comparing results",
    "erase-effect-scope-instantiation": "associated Mem bindings retain the impl Scope in exported metadata",
    "erase-dictionary-argument-support": "dictionary support includes Scope arguments outside the subject",
    "erase-scoped-bridge-evidence": "associated Mem bridge selects its scoped evidence from the projection pack",
    "erase-trait-binders": "trait Capture syntax retains arguments bounds and formatting",
    "erase-bound-arguments": "complete trait applications survive interface export and reload",
    "erase-projection-upper": "associated Item upper bounds are independent of subject captures",
    "erase-forwarded-application": "trait default forwards the declared complete application",
    "erase-default-environment": "trait default checks rigid environments at the definition",
    "ignore-subject-support": "impl application support and private Scope checks precede members",
    "ignore-item-upper": "associated Item upper bounds are independent of subject captures",
    "widen-invariant-arguments": "witness checking keeps Capture arguments invariant",
    "erase-associated-scope": "associated Mem bindings retain the impl Scope in exported metadata",
    "ignore-subwitness-support": "impl dependency checks retain subwitness and member type support",
}
MODULES = {'value-bound-is-full-support': 'check/data_capture', 'forget-support-premise': 'check/data_capture', 'skip-type-application-obligations': 'check/data_capture_test', 'skip-call-type-bounds': 'check/data_capture_test', 'skip-constructor-type-bounds': 'check/data_capture_test', 'erase-parent-constructor-axes': 'check/data_capture_test', 'block-opaque-function-conversion': 'check/data_capture_test'}
CASE_OWNERS = {'env-use-S': [('closure_phantom', 1, 'escapes its scoped callback'), ('closed_bind_phantom', 1, 'cannot prove the captured value environment')], 'function-args-in-env': [('wrapped_function', 1, 'capture bound')], 'effect-in-env': [('uncalled_effect_function', 1, 'capture bound')], 'exit-use-V': [('direct_phantom', 0, '')], 'arrow-free-empty': [('direct_function', 0, '')], 'phantom-is-capability': [('phantom_recreate', 1, 'capture')], 'scope-id-collapse': [('function_relabel_buffer', 0, '')], 'dictionary-drop-W': [('dictionary_forwarded', 0, '')], 'eta-drop-W': [('dictionary_eta', 0, '')], 'direct-drop-W': [('dictionary_direct_phantom', 0, '')], 'operation-drop-env': [('handler_store_buffer', 0, '')], 'empty-list-value': [('aggregate_list', 0, '')], 'skip-synthetic-env': [('staged_defer_buffer', 0, '')]}
OWNERS['erase-value-parameter'] = 'data summaries distinguish phantom support from reachable values'
MODULES['erase-value-parameter'] = 'check/data_capture'
OWNERS['erase-support-parameter'] = 'data summaries distinguish phantom support from reachable values'
MODULES['erase-support-parameter'] = 'check/data_capture'
OWNERS['stop-before-fixed-point'] = 'mutual summaries retain growing arguments through their least fixed point'
MODULES['stop-before-fixed-point'] = 'check/data_capture'
OWNERS['client-open-target'] = 'opaque value contracts use the public head instead of its hidden target'
MODULES['client-open-target'] = 'check/data_capture'
OWNERS['empty-unrestricted-data-parameter'] = 'data summaries distinguish phantom support from reachable values'
MODULES['empty-unrestricted-data-parameter'] = 'check/data_capture'
OWNERS['empty-missing-summary'] = 'a missing nominal summary remains unknown rather than empty'
MODULES['empty-missing-summary'] = 'check/data_capture'
OWNERS['erase-function-parameter-support'] = 'function fields separate empty environments from parameter and row support'
MODULES['erase-function-parameter-support'] = 'check/data_capture'
OWNERS['erase-scope-substitution'] = 'mutual summaries retain growing arguments through their least fixed point'
MODULES['erase-scope-substitution'] = 'check/data_capture'
OWNERS['drop-latent-effect'] = 'function_regain_mem'
CASE_OWNERS['drop-latent-effect'] = [('function_regain_mem', 0, ''),
    ('function_regain_mem_without_witness', 0, ''),
    ('phantom_regain_mem', 0, ''),
    ('phantom_regain_mem_without_witness', 0, '')]
MODULES['drop-latent-effect'] = 'check/data_capture'
OWNERS['abstract-effect-is-support'] = 'an abstract calling row is not a complete support proof'
MODULES['abstract-effect-is-support'] = 'check/data_capture'
OWNERS['forget-header-premise'] = 'complete witness premises validate header obligations across an interface'
MODULES['forget-header-premise'] = 'check/data_capture_test'
OWNERS['drop-recursive-value-edges'] = 'recursive value components retain the resource behind a late edge'
MODULES['drop-recursive-value-edges'] = 'check/environment'
OWNERS['missing-envelope-empty'] = 'opaque imports refuse a missing declaration envelope'
MODULES['missing-envelope-empty'] = 'check/data_capture_test'
OWNERS['env-use-S'] = 'closure_phantom'
OWNERS['function-args-in-env'] = 'wrapped_function'
OWNERS['effect-in-env'] = 'uncalled_effect_function'
OWNERS['exit-use-V'] = 'direct_phantom'
OWNERS['arrow-free-empty'] = 'direct_function'
OWNERS['phantom-is-capability'] = 'phantom_recreate'
OWNERS['scope-id-collapse'] = 'function_relabel_buffer'
OWNERS['dictionary-drop-W'] = 'dictionary_forwarded'
OWNERS['eta-drop-W'] = 'dictionary_eta'
OWNERS['direct-drop-W'] = 'dictionary_direct_phantom'
OWNERS['operation-drop-env'] = 'handler_store_buffer'
OWNERS['cell-content-V-only'] = 'staged_var_phantom'
OWNERS['empty-list-value'] = 'aggregate_list'
OWNERS['skip-synthetic-env'] = 'staged_defer_buffer'

OWNERS['skip-opaque-representation-proof'] = 'opaque definitions prove both components against their public head'
MODULES['skip-opaque-representation-proof'] = 'check/data_capture'

OWNERS['ignore-installation-support'] = 'storage writes retain the original lifetime through aliases'
MODULES['ignore-installation-support'] = 'check/value_capture'

OWNERS['erase-constructor-context'] = 'constructor contexts retain complete Capture equations before field inference'
MODULES['erase-constructor-context'] = 'check/data_capture_test'

# The retained CLI source owns its complete witness and Scope refusal.
# Value flow executes the production checker without loading std bodies.
BASELINE_CASES = {'forget-value-bound-flow': ['k3_generic']}
OWNERS['forget-value-bound-flow'] = 'k3_generic'
CASE_OWNERS['erase-passed-environment'] = [('k3_stored_effect', 0, '')]
OWNERS['erase-passed-environment'] = 'k3_stored_effect'
EXTRA_CASES = {'erase-default-environment': [
    'k3_direct', 'k3_list', 'k3_record', 'k3_repro', 'k3_stored', 'k3_len_capture']}

CASE_OWNERS['close-list-map-environment'] = [('list_map_buffer', 1, 'argument type mismatch')]
OWNERS['close-list-map-environment'] = 'list_map_buffer'
EXTRA_CASES['erase-default-environment'].append('list_map_escape')

CASE_OWNERS['close-list-filter-environment'] = [('list_filter_buffer', 1, 'argument type mismatch')]
OWNERS['close-list-filter-environment'] = 'list_filter_buffer'

CASE_OWNERS['erase-scalar-subject-contract'] = [('staged_closed_witness', 1, 'cannot prove the captured value environment')]
OWNERS['erase-scalar-subject-contract'] = 'staged_closed_witness'
MODULES['cell-content-V-only'] = 'check/checker'
EXTRA_ASSERTIONS = {'forget-support-premise': [
    ('staged_closed_witness', 1, 'cannot prove the captured value environment')],
    'ignore-item-upper': [('n9_item', 0, '')],
    'erase-forwarded-application': [('p0_iter', 1, '`measure` requires `Measure[T]`')],
    'direct-drop-W': [('function_regain_mem', 1, 'argument type mismatch: expected fn[@s_0]() -> (fn() -> Int) !Mem[s_0] ^{}, got fn[@s]() -> fn() -> Int !Mem[s]')]}
# These retained sources now refuse at protocol admission. Their refusal
# must not substitute for the whitebox content-support ownership assertions.
EXTRA_ASSERTIONS['cell-content-V-only'] = [
    ('staged_var_phantom', 1, 'impl subject support is not covered by its trait Capture arguments'),
    ('staged_result_phantom', 1, 'impl subject support is not covered by its trait Capture arguments'),
    ('staged_value_bound_only', 1, 'trait witness does not cover its subject support'),
]
EXTRA_ASSERTIONS['direct-drop-W'].append(
    ('phantom_regain_mem_without_witness', 1, 'argument type mismatch'))
CASE_OWNERS['empty-list-value'].append(('aggregate_list_without_witness', 0, ''))
EXTRA_ASSERTIONS['direct-drop-W'].extend([
    ('aggregate_list', 1, 'declares return type fn() -> Int'),
    ('aggregate_list_without_witness', 1, 'declares return type fn() -> Int'),
])
CASE_OWNERS['operation-drop-env'].append(('n6_park', 0, ''))
CASE_OWNERS['scope-id-collapse'].append(('n11_generic_relabel', 0, ''))

OWNERS['erase-unknown-support-origin'] = 'unknown support explanations follow finite value dependencies'
MODULES['erase-unknown-support-origin'] = 'check/environment'

OWNERS.update({
    'skip-quantified-scope-renaming': 'Mem scope substitution renames a binder before capturing a replacement',
    'skip-function-defaults': 'ordinary function defaults reject domain values without changing data introduction',
    'skip-impl-defaults': 'impl Type defaults constrain application arguments independently of witness support',
    'skip-trait-defaults': 'trait subject defaults stay empty when the witness Capture axis is open',
})
for name in ['skip-function-defaults', 'skip-impl-defaults', 'skip-trait-defaults']:
    MODULES[name] = 'check/data_capture_test'
EXTRA_CASES['skip-function-defaults'] = ['default_function_closed']
EXTRA_CASES['skip-impl-defaults'] = ['default_impl_closed']
EXTRA_CASES['skip-trait-defaults'] = ['default_trait_closed']

MODULES['skip-quantified-scope-renaming'] = 'check/mem_scope_test'
MODULES['forget-local-value-edge'] = 'check/value_capture'
MODULES['reuse-template-module-owner'] = 'check/checker'
MODULES['reuse-template-scope-identities'] = 'check/checker'
MODULES['reuse-template-capture-identities'] = 'check/checker'

for name in ['drop-staged-method-application', 'erase-staged-callback-environment', 'skip-staged-scope-equation']:
    MODULES[name] = 'check/staged_capture_test'

for name, owner in {
    'drop-staged-runtime-witness-use': 'staged calls retain runtime dictionaries of conditional cell witnesses',
    'erase-exported-application': 'staged interfaces retain complete applications across module boundaries',
    'erase-staged-associated-upper': 'staged associated outputs and callback rows retain their declared application',
    'select-staged-first-arm': 'staged condition applications combine both arm environments',
    'widen-fixed-staged-application': 'fixed staged applications cannot widen to callback support',
}.items():
    OWNERS[name] = owner
    MODULES[name] = 'check/staged_capture_test'

LOWER_OWNERS = {"erase-dictionary-argument-support", "erase-scoped-bridge-evidence"}


def std_embedded_matches():
    """Return True iff the embedded stdsrc module matches ROOT/std byte-for-byte.

    When true, compiler invocations that omit --std and unset DAWN_STD load the
    exact same std bytes through the pruned embedded path, avoiding re-parsing
    unused std modules on every small capture case.
    """
    std_dir = ROOT / "std"
    embed_path = ROOT / "selfhost" / "src" / "embed" / "stdsrc.dawn"
    gen_path = ROOT / "scripts" / "gen-stdsrc.py"
    if not (std_dir / "modules.txt").is_file() or not embed_path.is_file() or not gen_path.is_file():
        return False
    spec = importlib.util.spec_from_file_location("_trait_capture_gen_stdsrc", gen_path)
    gen = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(gen)
    gen.STD = std_dir
    idx_text = (std_dir / "modules.txt").read_text(encoding="utf-8")
    names = gen.index_names(idx_text)
    files = ["modules.txt"] + [n + ".dawn" for n in names]
    embed_text = embed_path.read_text(encoding="utf-8")
    for fname in files:
        fpath = std_dir / fname
        if not fpath.is_file():
            return False
        snippet = f'name == "{fname}" {{\n    Some("{gen.esc(fpath.read_text(encoding="utf-8"))}")'
        if snippet not in embed_text:
            return False
    if f'"{gen.esc(gen.moved_rows(names))}"' not in embed_text:
        return False
    return True


def embedded_env(extra=None):
    env = {k: v for k, v in os.environ.items() if k != "DAWN_STD"}
    if extra:
        env.update(extra)
    return env


def compiler_jvm_args(java, tmpdir=None):
    args = [java, "-XX:-UsePerfData", "-Xss512m", "-Xmx2g", "-XX:+UseSerialGC",
            "-XX:TieredStopAtLevel=1"]
    if tmpdir is not None:
        args.append(f"-Djava.io.tmpdir={tmpdir}")
    args.append("-jar")
    return args


def strip_java_deps(manifest):
    out = []
    skipping = False
    for line in manifest.read_text(encoding="utf-8").splitlines(True):
        s = line.strip()
        if s.startswith("["):
            skipping = (s == "[java-deps]")
        if not skipping:
            out.append(line)
    manifest.write_text("".join(out), encoding="utf-8")


def _decode_dawn_string(raw):
    """Decode the inside of a Dawn double-quoted string literal (no interpolation)."""
    out = []
    i = 0
    n = len(raw)
    escapes = {"n": "\n", "r": "\r", "t": "\t", "\\": "\\", '"': '"', "$": "$"}
    while i < n:
        ch = raw[i]
        if ch == "\\" and i + 1 < n:
            nxt = raw[i + 1]
            if nxt in escapes:
                out.append(escapes[nxt])
                i += 2
                continue
        out.append(ch)
        i += 1
    return "".join(out)


def _scan_dawn_char(src, i):
    """Advance past a Dawn char literal starting at `i` (at opening `'`)."""
    n = len(src)
    j = i + 1
    while j < n:
        if src[j] == "\\":
            j += 2
            continue
        if src[j] == "'":
            return j + 1
        j += 1
    return n


def _scan_dawn_string(src, i):
    """Advance past a Dawn string starting at `i` (at opening `"`); collect code slices inside `${...}`."""
    n = len(src)
    interp_slices = []
    if src[i:i + 3] == '"""':
        j = i + 3
        while j < n:
            if src[j] == "\\":
                j += 2
                continue
            if src[j:j + 3] == '"""':
                return j + 3, interp_slices
            j += 1
        return n, interp_slices
    j = i + 1
    while j < n:
        ch = src[j]
        if ch == "\\":
            j += 2
            continue
        if ch == "$" and j + 1 < n and src[j + 1] == "{":
            k = j + 2
            depth = 1
            while k < n and depth > 0:
                c = src[k]
                if c == '"':
                    k, nested = _scan_dawn_string(src, k)
                    interp_slices.extend(nested)
                    continue
                if c == "'":
                    k = _scan_dawn_char(src, k)
                    continue
                if c == "#":
                    nl = src.find("\n", k)
                    k = n if nl < 0 else nl + 1
                    continue
                if c == "{":
                    depth += 1
                elif c == "}":
                    depth -= 1
                    if depth == 0:
                        interp_slices.append(src[j + 2:k])
                        k += 1
                        break
                k += 1
            j = k
            continue
        if ch == '"':
            return j + 1, interp_slices
        j += 1
    return n, interp_slices


def _collect_code_idents(src):
    """Collect identifier tokens in Dawn code, skipping comments and literal text.

    Returns (bare_idents, qualified_mod_idents), where `qualified_mod_idents`
    contains identifiers not preceded by `.` that are immediately followed by a
    single `.` (the only way Dawn uses a plain `use a/b` or `use a/b as c`
    module qualifier, avoiding false matches against prelude functions like
    `map(...)`).
    """
    bare_idents = set()
    qualified_mod_idents = set()
    queue = [src]
    while queue:
        text = queue.pop()
        i = 0
        n = len(text)
        prev_tok = ""
        while i < n:
            ch = text[i]
            if ch in " \t\r\n":
                i += 1
                continue
            if ch == "#":
                nl = text.find("\n", i)
                i = n if nl < 0 else nl + 1
                continue
            if ch == '"':
                i, interps = _scan_dawn_string(text, i)
                queue.extend(interps)
                prev_tok = "STR"
                continue
            if ch == "'":
                i = _scan_dawn_char(text, i)
                prev_tok = "CHR"
                continue
            if ch == "." and i + 1 < n and text[i + 1] == ".":
                prev_tok = ".."
                i += 2
                continue
            if ch.isalpha() or ch == "_":
                j = i + 1
                while j < n and (text[j].isalnum() or text[j] == "_"):
                    j += 1
                tok = text[i:j]
                if prev_tok != ".":
                    bare_idents.add(tok)
                    k = j
                    while k < n and text[k] in " \t":
                        k += 1
                    if k < n and text[k] == "." and not (k + 1 < n and text[k + 1] == "."):
                        qualified_mod_idents.add(tok)
                prev_tok = tok
                i = j
                continue
            prev_tok = ch
            i += 1
    return bare_idents, qualified_mod_idents


def _extract_top_level_uses_and_tests(src, test_names):
    """Extract top-level `use` declarations and each exact `test "<name>" { ... }` block."""
    wanted = set(test_names)
    uses = []
    matches = {name: [] for name in test_names}
    i = 0
    n = len(src)
    depth = 0
    while i < n:
        ch = src[i]
        if ch in " \t\r\n":
            i += 1
            continue
        if ch == "#":
            nl = src.find("\n", i)
            i = n if nl < 0 else nl + 1
            continue
        if ch == '"':
            i, _ = _scan_dawn_string(src, i)
            continue
        if ch == "'":
            i = _scan_dawn_char(src, i)
            continue
        if depth == 0 and (i == 0 or src[i - 1] == "\n"):
            if src.startswith("use ", i) or src.startswith("pub use ", i):
                start = i
                j = i
                u_depth = 0
                while j < n:
                    c = src[j]
                    if c == "#":
                        nl = src.find("\n", j)
                        j = n if nl < 0 else nl + 1
                        if u_depth == 0:
                            break
                        continue
                    if c == "{":
                        u_depth += 1
                    elif c == "}":
                        u_depth = max(0, u_depth - 1)
                    elif c == "\n" and u_depth == 0:
                        j += 1
                        break
                    j += 1
                uses.append(src[start:j].strip())
                i = j
                continue
            if src.startswith("test ", i):
                j = i + 5
                while j < n and src[j] in " \t":
                    j += 1
                if j < n and src[j] == '"':
                    str_end, _ = _scan_dawn_string(src, j)
                    found_name = _decode_dawn_string(src[j + 1:str_end - 1])
                    k = str_end
                    while k < n and src[k] in " \t\r\n":
                        k += 1
                    if k < n and src[k] == "{":
                        block_end = k + 1
                        b_depth = 1
                        while block_end < n and b_depth > 0:
                            c = src[block_end]
                            if c == "#":
                                nl = src.find("\n", block_end)
                                block_end = n if nl < 0 else nl + 1
                                continue
                            if c == '"':
                                block_end, _ = _scan_dawn_string(src, block_end)
                                continue
                            if c == "'":
                                block_end = _scan_dawn_char(src, block_end)
                                continue
                            if c == "{":
                                b_depth += 1
                            elif c == "}":
                                b_depth -= 1
                            block_end += 1
                        if found_name in wanted:
                            matches[found_name].append(src[i:block_end])
                        i = block_end
                        continue
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth = max(0, depth - 1)
        i += 1
    blocks = []
    for name in test_names:
        if len(matches[name]) != 1:
            raise RuntimeError(
                f"expected 1 test block named {name!r}, found {len(matches[name])}"
            )
        blocks.append(matches[name][0])
    return uses, blocks


def _filter_use_decl(use_decl, bare_idents, qualified_mod_idents):
    """Keep only imports from `use_decl` referenced in the extracted tests."""
    stmt = re.sub(r"#[^\n]*", "", use_decl).strip()
    if stmt.startswith("pub "):
        stmt = stmt[4:].strip()
    m = re.match(r"^use\s+([A-Za-z0-9_/]+)\.\{(.*)\}$", stmt, re.DOTALL)
    if m:
        mod_path, inner = m.group(1), m.group(2)
        kept = []
        for raw_item in inner.split(","):
            item = raw_item.strip()
            if not item:
                continue
            as_m = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)\s+as\s+([A-Za-z_][A-Za-z0-9_]*)$", item)
            local = as_m.group(2) if as_m else item
            if local in bare_idents:
                kept.append(item)
        if not kept:
            return None
        return f"use {mod_path}.{{{', '.join(kept)}}}"
    if re.match(r"^use\s+([A-Za-z0-9_/]+)\.\*$", stmt):
        return stmt
    m_as = re.match(r"^use\s+([A-Za-z0-9_/]+)\s+as\s+([A-Za-z_][A-Za-z0-9_]*)$", stmt)
    if m_as:
        return stmt if m_as.group(2) in qualified_mod_idents else None
    m_plain = re.match(r"^use\s+([A-Za-z0-9_/]+)$", stmt)
    if m_plain:
        local = m_plain.group(1).rsplit("/", 1)[-1]
        return stmt if local in qualified_mod_idents else None
    return stmt


def extract_owning_tests_companion(mod_path, test_names):
    """Build a `.test.dawn` companion file holding only `test_names` from `mod_path`.

    `dawn test <module>.test.dawn` sets `only_companion = true` (both native
    `nmain.dawn` and JVM `main.dawn`), so the compiler builds and executes only
    the selected owning test block(s) with full white-box visibility into
    `<module>.dawn` instead of compiling and running all transitive tests.
    """
    src = Path(mod_path).read_text(encoding="utf-8")
    uses, blocks = _extract_top_level_uses_and_tests(src, test_names)
    bare_idents = set()
    qualified_mod_idents = set()
    for block in blocks:
        b, q = _collect_code_idents(block)
        bare_idents.update(b)
        qualified_mod_idents.update(q)
    kept_uses = []
    for u in uses:
        filtered = _filter_use_decl(u, bare_idents, qualified_mod_idents)
        if filtered:
            kept_uses.append(filtered)
    parts = kept_uses + [""]
    for block in blocks:
        parts.append(block)
        parts.append("")
    return "\n".join(parts)


def _filter_companion_to_tests(src, test_names):
    """Keep helper decls, only `test_names`, and the `use` imports they reference."""
    wanted = set(test_names)
    found_counts = {name: 0 for name in test_names}
    uses = []
    out = []
    i = 0
    n = len(src)
    depth = 0
    while i < n:
        ch = src[i]
        if ch == "#":
            nl = src.find("\n", i)
            end = n if nl < 0 else nl + 1
            out.append(src[i:end])
            i = end
            continue
        if ch == '"':
            end, _ = _scan_dawn_string(src, i)
            out.append(src[i:end])
            i = end
            continue
        if ch == "'":
            end = _scan_dawn_char(src, i)
            out.append(src[i:end])
            i = end
            continue
        if depth == 0 and (i == 0 or src[i - 1] == "\n"):
            if src.startswith("use ", i) or src.startswith("pub use ", i):
                start = i
                j = i
                u_depth = 0
                while j < n:
                    c = src[j]
                    if c == "#":
                        nl = src.find("\n", j)
                        j = n if nl < 0 else nl + 1
                        if u_depth == 0:
                            break
                        continue
                    if c == "{":
                        u_depth += 1
                    elif c == "}":
                        u_depth = max(0, u_depth - 1)
                    elif c == "\n" and u_depth == 0:
                        j += 1
                        break
                    j += 1
                uses.append(src[start:j].strip())
                i = j
                continue
            if src.startswith("test ", i):
                j = i + 5
                while j < n and src[j] in " \t":
                    j += 1
                if j < n and src[j] == '"':
                    str_end, _ = _scan_dawn_string(src, j)
                    found_name = _decode_dawn_string(src[j + 1:str_end - 1])
                    k = str_end
                    while k < n and src[k] in " \t\r\n":
                        k += 1
                    if k < n and src[k] == "{":
                        block_end = k + 1
                        b_depth = 1
                        while block_end < n and b_depth > 0:
                            c = src[block_end]
                            if c == "#":
                                nl = src.find("\n", block_end)
                                block_end = n if nl < 0 else nl + 1
                                continue
                            if c == '"':
                                block_end, _ = _scan_dawn_string(src, block_end)
                                continue
                            if c == "'":
                                block_end = _scan_dawn_char(src, block_end)
                                continue
                            if c == "{":
                                b_depth += 1
                            elif c == "}":
                                b_depth -= 1
                            block_end += 1
                        if found_name in wanted:
                            found_counts[found_name] += 1
                            out.append(src[i:block_end])
                        i = block_end
                        continue
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth = max(0, depth - 1)
        out.append(ch)
        i += 1
    for name in test_names:
        if found_counts[name] != 1:
            raise RuntimeError(
                f"expected 1 test block named {name!r}, found {found_counts[name]}"
            )
    body_src = "".join(out)
    bare_idents, qualified_mod_idents = _collect_code_idents(body_src)
    kept_uses = []
    for u in uses:
        filtered = _filter_use_decl(u, bare_idents, qualified_mod_idents)
        if filtered:
            kept_uses.append(filtered)
    if kept_uses:
        return "\n".join(kept_uses) + "\n\n" + body_src.lstrip("\n")
    return body_src


def write_owning_tests_companion(tree, module, test_names, mutant_name):
    """Write a throwaway `<module>.test.dawn` companion holding only `test_names`."""
    mod_file = tree / "selfhost/src" / (module + ".dawn")
    companion_file = tree / "selfhost/src" / (module + ".test.dawn")
    if companion_file.exists():
        mod_src = mod_file.read_text(encoding="utf-8")
        if re.search(r'^test\s+"', mod_src, re.M):
            raise RuntimeError(f"{mutant_name}: companion file already exists: {companion_file}")
        comp_src = companion_file.read_text(encoding="utf-8")
        companion_file.write_text(_filter_companion_to_tests(comp_src, test_names), encoding="utf-8")
        return companion_file
    companion_src = extract_owning_tests_companion(mod_file, test_names)
    companion_file.write_text(companion_src, encoding="utf-8")
    return companion_file


def _test_status_present(stdout, status, module, test_name):
    return (
        f"{status}  {test_name}" in stdout
        or f"{status}  {module} :: {test_name}" in stdout
        or f"{status}  {module}$test :: {test_name}" in stdout
    )


def _native_clean_env(extra=None):
    env = dict(os.environ)
    env.pop("DAWN_SEED_CHAIN", None)
    env.pop("DAWN_SEED", None)
    if extra:
        env.update(extra)
    return env


def _owning_test_names(name):
    tests = [OWNERS[name]]
    if name == "cell-content-V-only":
        tests.extend([
            "staged_result_phantom",
            "staged_value_bound_only",
            "carried contents preserve ordinary scalars and real resource support",
        ])
    elif name == "widen-invariant-arguments":
        tests.append("parameterized witness checking keeps Capture arguments invariant")
    return tests


def prepare_native_mutant_cache(out):
    cache_dir = out / "obj-cache"
    rt_obj = out / "dawn_rt_o0.o"
    cache_dir.mkdir(parents=True, exist_ok=True)
    res = subprocess.run(
        [
            sys.executable, "-B",
            str(ROOT / "scripts/cc-mutant-units.py"),
            "--opt", "O0",
            "--compile-rt-obj", str(rt_obj),
        ],
        cwd=ROOT, env=_native_clean_env(),
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=180,
    )
    if res.returncode != 0:
        raise RuntimeError(f"failed to precompile runtime/c/dawn_rt.c:\n{res.stdout}")
    return cache_dir, rt_obj


def build_native_mutant(dawnc, tree, out_bin, cache_dir, rt_obj, cc_jobs, build_log):
    start = time.monotonic()
    strip_java_deps(tree / "selfhost/dawn.toml")
    units = out_bin.with_suffix(".units")
    if units.exists():
        shutil.rmtree(units)
    native_env = _native_clean_env()
    emit, _ = run([dawnc, "emitc", tree / "selfhost/src/nmain.dawn",
                   "--split", units, "--std", ROOT / "std"], build_log, env=native_env)
    cc_res = subprocess.run(
        [
            sys.executable, "-B",
            str(ROOT / "scripts/cc-mutant-units.py"),
            "--opt", "O0",
            "--cache-dir", str(cache_dir),
            "--rt-obj", str(rt_obj),
            "--jobs", str(cc_jobs),
            "-o", str(out_bin),
            str(units),
        ],
        cwd=ROOT, env=native_env,
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=180,
    )
    if cc_res.returncode != 0:
        raise RuntimeError(f"native mutant C compile/link failed:\n{cc_res.stdout}")
    shutil.rmtree(units, ignore_errors=True)
    return emit, time.monotonic() - start


def run(args, output, expected=0, env=None):
    start = time.monotonic()
    result = subprocess.run(list(map(str, args)), cwd=ROOT, env=env,
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=180)
    output.write_text(result.stdout)
    if expected is not None and result.returncode != expected:
        raise RuntimeError(f"command exited {result.returncode}: {args}\n{result.stdout[-6000:]}")
    return result, time.monotonic() - start


def controls(out, names, jobs, dawnc=""):
    cpus = len(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else (os.cpu_count() or 1)
    cc_jobs = max(1, min(8, cpus // max(1, jobs)))
    test_cache_dir = out / "test-cc-cache"
    use_embedded = std_embedded_matches()
    if dawnc:
        cache_dir, rt_obj = prepare_native_mutant_cache(out)
        test_cache_dir.mkdir(parents=True, exist_ok=True)
        java = None
        jvm = None
        host_jar = None
    else:
        cache_dir, rt_obj = None, None
        # Warm the shared launcher before workers build independent compiler trees.
        run([ROOT / "bin/dawn", "--version"], out / "compiler-version.log")
        env = {**os.environ, "DAWN_LAUNCHER_PRINT_JAVA": "1"}
        java = subprocess.check_output([ROOT / "bin/dawn"], cwd=ROOT, env=env, text=True).strip()
        jvm = compiler_jvm_args(java)
        host_jar = ROOT / "build/dawn-selfhost.jar"

    def jvm_host_env(tmpdir, embedded_std):
        extra = {"DAWN_SELFHOST_CP": "", "TMPDIR": str(tmpdir)}
        if embedded_std:
            return embedded_env(extra)
        return {**os.environ, "DAWN_STD": str(ROOT / "std"), **extra}

    def control(name):
        started = time.monotonic()
        work = out / name
        work.mkdir()
        task_tmp = work / "tmp"
        task_tmp.mkdir()
        tree = work / "tree"
        for part in ["selfhost", "compiler-plan", "std"]:
            shutil.copytree(ROOT / part, tree / part,
                ignore=shutil.ignore_patterns("build", ".dawn", "__pycache__"))
        run(
            [sys.executable, "-B", ROOT / "scripts/native-source-tree.py", "--link-compiler-packages", tree],
            work / "link-packages.log",
        )
        apply(name, tree)
        # Compiler faults use the ordinary embedded std path, which prunes
        # unrelated modules. A std source fault needs its edited directory.
        embedded = not any(path.startswith("std/") for path, _, _ in MUTATIONS[name])
        is_whitebox = name not in CASE_OWNERS
        overlap_whitebox = is_whitebox and not dawnc and cpus >= max(2, jobs * 2)
        if is_whitebox:
            module = MODULES.get(name, "ir/lower" if name in LOWER_OWNERS else "check/trait_capture_test")
            owning_tests = _owning_test_names(name)
            companion_file = write_owning_tests_companion(tree, module, owning_tests, name)

        def run_build_and_version():
            if dawnc:
                m_bin = work / "dawnc"
                _, b_time = build_native_mutant(dawnc, tree, m_bin, cache_dir, rt_obj, cc_jobs, work / "build.log")
                m_cmd = [m_bin]
                c_env = _native_clean_env({"TMPDIR": str(task_tmp)})
                if embedded:
                    c_env.pop("DAWN_STD", None)
            else:
                jar = work / "compiler.jar"
                task_jvm = compiler_jvm_args(java, tmpdir=task_tmp)
                # Keep build single-JVM (C1 + SerialGC) by skipping Maven re-exec
                # and vendoring ASM + Coursier directly from the warmed host jar.
                _, b_time = run(
                    [*task_jvm, host_jar, "build", "--vendor", "org/objectweb/asm",
                     "--vendor", "coursierapi", tree / "selfhost", "-o", jar],
                    work / "build.log",
                    env=jvm_host_env(task_tmp, use_embedded),
                )
                m_bin = None
                m_cmd = [*task_jvm, jar]
                c_env = jvm_host_env(task_tmp, embedded)
            run([*m_cmd, "--version"], work / "version.log", env=c_env)
            if name == "ignore-subwitness-support":
                # This declaration has no other refusal. Removing the support
                # check must actually admit it, independently of diagnostic text.
                run([*m_cmd, "check", "--std", tree / "std", PROBE], work / "subwitness.log", env=c_env)
            return m_bin, m_cmd, c_env, b_time

        def run_whitebox_test():
            # The test program imports the mutated implementation. Keep its
            # compilation independent of that implementation's fault; all CLI
            # controls above and below still use the built mutant compiler.
            test_tmp = work / "test-tmp"
            test_tmp.mkdir()
            if dawnc:
                test_cmd = [dawnc, "test", "-O0", "--std", tree / "std", companion_file]
                test_env = _native_clean_env({
                    "DAWN_CC_CACHE_DIR": str(test_cache_dir),
                    "DAWN_CC_JOBS": str(cc_jobs),
                    "TMPDIR": str(test_tmp),
                })
                return run(test_cmd, work / "test.log", expected=None, env=test_env)
            test_use_embedded = embedded and use_embedded
            std_args = [] if test_use_embedded else ["--std", tree / "std"]
            test_jvm = compiler_jvm_args(java, tmpdir=test_tmp)
            test_cmd = [*test_jvm, host_jar, "test", *std_args, companion_file]
            return run(
                test_cmd, work / "test.log", expected=None,
                env=jvm_host_env(test_tmp, test_use_embedded),
            )

        if overlap_whitebox:
            # `dawn build` ignores `*.test.dawn` companion files, and the
            # whitebox test compiles with the unmutated host jar, so overlapping
            # them fills 4 vCPUs cleanly under `--jobs 2`.
            with ThreadPoolExecutor(max_workers=2) as pair:
                build_fut = pair.submit(run_build_and_version)
                test_fut = pair.submit(run_whitebox_test)
                mutant_bin, mutant_cmd, case_env, build_time = build_fut.result()
                result, test_time = test_fut.result()
        else:
            mutant_bin, mutant_cmd, case_env, build_time = run_build_and_version()
            if is_whitebox:
                result, test_time = run_whitebox_test()

        if name in CASE_OWNERS:
            test_time = 0
            for case, expected, diagnostic in CASE_OWNERS[name]:
                begin = time.monotonic()
                observe(run, mutant_cmd, case, work / (case + ".log"),
                        expected=expected, diagnostic=diagnostic, std=tree / "std",
                        embedded=embedded, env=case_env)
                test_time += time.monotonic() - begin
        else:
            expected_count = f"{len(owning_tests)} test(s)"
            if (result.returncode != 1 or expected_count not in result.stdout or
                    not _test_status_present(result.stdout, "FAIL", module, OWNERS[name])):
                raise RuntimeError(f"{name}: owning executed test did not fail:\n{result.stdout[-6000:]}")
            if name == "cell-content-V-only":
                for companion in ["staged_result_phantom", "staged_value_bound_only"]:
                    if not _test_status_present(result.stdout, "FAIL", "check/checker", companion):
                        raise RuntimeError("the content mutation must fail both cell paths and the unknown-support oracle")
                if not _test_status_present(
                    result.stdout, "PASS", "check/checker",
                    "carried contents preserve ordinary scalars and real resource support",
                ):
                    raise RuntimeError("the content mutation must retain the ordinary and resource controls")
            if name == "widen-invariant-arguments":
                if not _test_status_present(
                    result.stdout, "FAIL", "check/trait_capture_test",
                    "parameterized witness checking keeps Capture arguments invariant",
                ):
                    raise RuntimeError("the invariant mutation must fail both constant and parameterized witness tests")
        for case in EXTRA_CASES.get(name, []):
            observe(run, mutant_cmd, case, work / (case + ".log"), expected=0,
                    std=tree / "std", embedded=embedded, env=case_env)
        for case, expected, diagnostic in EXTRA_ASSERTIONS.get(name, []):
            observe(run, mutant_cmd, case, work / (case + ".log"), expected=expected,
                    diagnostic=diagnostic, std=tree / "std", embedded=embedded, env=case_env)
        shutil.rmtree(tree)
        if dawnc:
            mutant_bin.unlink(missing_ok=True)
        return dict(name=name, compiler_built=True, owning_test_failed=True,
            build_seconds=build_time, test_seconds=test_time,
            started=started, ended=time.monotonic())

    # Each worker owns its source tree, compiler and logs. Publish results in
    # declaration order only after its owning executed test has failed.
    rows = []
    telemetry_seconds = 0.0
    with ThreadPoolExecutor(max_workers=jobs) as workers:
        for row in workers.map(control, names):
            telemetry_start = time.monotonic()
            rows.append(row)
            (out / "results.json").write_text(json.dumps(rows, indent=2) + "\n")
            print("CAPTURE_TASK " + json.dumps(row, sort_keys=True), flush=True)
            print(f"PASS mutant {row['name']}: compiler built, owning test red", flush=True)
            telemetry_seconds += time.monotonic() - telemetry_start
    print("CAPTURE_TELEMETRY " + json.dumps(dict(phase="private_results", seconds=telemetry_seconds)), flush=True)
    # Check the unmutated implementation after proving that the oracles fail.
    common_start = time.monotonic()
    completed_tests = [
        TEST,
        "selfhost/src/check/data_capture_test.dawn",
        "selfhost/src/ir/lower.dawn",
    ]
    base_tmp_root = out / "baseline-tmp"
    base_tmp_root.mkdir()
    baseline_workers = max(jobs, min(cpus, 4)) if not dawnc else jobs
    if dawnc:
        entry = Path(subprocess.check_output([
            sys.executable, ROOT / "scripts/native-source-tree.py", out / "baseline-native-source"
        ], text=True).strip())
        src_root = entry.parent
        baseline_specs = [
            ("trait", [dawnc, "test", "-O0", "--std", ROOT / "std", src_root / "check/trait_capture_test.dawn"],
             out / "baseline.log", 0),
            ("data", [dawnc, "test", "-O0", "--std", ROOT / "std", src_root / "check/data_capture_test.dawn"],
             out / "data-baseline.log", 0),
            ("lower", [dawnc, "test", "-O0", "--std", ROOT / "std", src_root / "ir/lower.dawn"],
             out / "lower-baseline.log", 0),
            ("subwitness", [dawnc, "check", "--std", ROOT / "std", PROBE],
             out / "subwitness-baseline.log", 1),
        ]

        def run_baseline_spec(spec):
            tag, cmd, log_path, exp = spec
            tdir = base_tmp_root / tag
            tdir.mkdir()
            benv = _native_clean_env({
                "DAWN_CC_CACHE_DIR": str(test_cache_dir),
                "DAWN_CC_JOBS": str(cc_jobs),
                "TMPDIR": str(tdir),
            })
            return tag, run(cmd, log_path, expected=exp, env=benv)[0]

        with ThreadPoolExecutor(max_workers=jobs) as pool:
            base_results = dict(pool.map(run_baseline_spec, baseline_specs))
        result = base_results["subwitness"]
        baseline_cmd = [dawnc]
    else:
        std_args = [] if use_embedded else ["--std", ROOT / "std"]
        baseline_specs = [
            ("trait", ["test", *std_args, ROOT / TEST], out / "baseline.log", 0),
            ("data", ["test", *std_args, ROOT / "selfhost/src/check/data_capture_test.dawn"],
             out / "data-baseline.log", 0),
            ("lower", ["test", *std_args, ROOT / "selfhost/src/ir/lower.dawn"],
             out / "lower-baseline.log", 0),
            ("subwitness", ["check", *std_args, PROBE], out / "subwitness-baseline.log", 1),
        ]

        def run_baseline_spec(spec):
            tag, tail, log_path, exp = spec
            tdir = base_tmp_root / tag
            tdir.mkdir()
            cmd = [*compiler_jvm_args(java, tmpdir=tdir), host_jar, *tail]
            return tag, run(cmd, log_path, expected=exp, env=jvm_host_env(tdir, use_embedded))[0]

        with ThreadPoolExecutor(max_workers=baseline_workers) as pool:
            base_results = dict(pool.map(run_baseline_spec, baseline_specs))
        result = base_results["subwitness"]
        baseline_cmd = [*jvm, host_jar]
    if result.stdout.count("error:") != 1 or "impl subwitness support is not covered" not in result.stdout:
        raise RuntimeError("the subwitness probe must isolate exactly one contract refusal")
    print("CAPTURE_BASELINE " + json.dumps(dict(phase="common", seconds=time.monotonic() - common_start)), flush=True)
    cases_start = time.monotonic()
    cases = set()
    for name in names:
        cases.update(BASELINE_CASES.get(name, []))
        cases.update(case for case, _, _ in CASE_OWNERS.get(name, []))
        cases.update(EXTRA_CASES.get(name, []))
        cases.update(case for case, _, _ in EXTRA_ASSERTIONS.get(name, []))
    original = out / "case-baseline"
    original.mkdir()
    completed_cases = sorted(cases)
    embedded_cases = set()
    for name in names:
        cases.update(BASELINE_CASES.get(name, []))
        if not any(path.startswith("std/") for path, _, _ in MUTATIONS[name]):
            embedded_cases.update(BASELINE_CASES.get(name, []))
            embedded_cases.update(case for case, _, _ in CASE_OWNERS.get(name, []))
            embedded_cases.update(EXTRA_CASES.get(name, []))
            embedded_cases.update(case for case, _, _ in EXTRA_ASSERTIONS.get(name, []))
    completed_embedded = sorted(embedded_cases)
    baseline_case_work = (
        [(case, False) for case in completed_cases]
        + [(case, True) for case in completed_embedded]
    )

    def run_baseline_case(item):
        case, is_embedded = item
        suffix = "-embedded.log" if is_embedded else ".log"
        tdir = original / (case + ("-embedded-tmp" if is_embedded else "-tmp"))
        tdir.mkdir()
        if dawnc:
            benv = _native_clean_env({"TMPDIR": str(tdir)})
            if is_embedded:
                benv.pop("DAWN_STD", None)
            cmd = baseline_cmd
        else:
            benv = jvm_host_env(tdir, is_embedded)
            cmd = [*compiler_jvm_args(java, tmpdir=tdir), host_jar]
        observe(run, cmd, case, original / (case + suffix), embedded=is_embedded, env=benv)

    with ThreadPoolExecutor(max_workers=baseline_workers) as pool:
        list(pool.map(run_baseline_case, baseline_case_work))
    print("PASS trait Capture contracts: unmutated tests green", flush=True)
    print("CAPTURE_BASELINE " + json.dumps(dict(phase="cases", seconds=time.monotonic() - cases_start)), flush=True)
    return dict(mutants=[{key: row[key] for key in
                         ("name", "compiler_built", "owning_test_failed")} for row in rows],
                tests=completed_tests, subwitness=True,
                cases=completed_cases, embedded=completed_embedded)


def calls(out, backend=None, jobs=1, names=None, dawnc=""):
    """Build this tree's native compiler before using its checker and runner."""
    compilers = []
    use_embedded = std_embedded_matches()
    native_cc_cache = out / "native-cc-cache"
    case_extra = {"DAWN_SELFHOST_CP": ""}
    if backend != "jvm":
        native_cc_cache.mkdir(parents=True, exist_ok=True)
        case_extra["DAWN_CC_CACHE_DIR"] = str(native_cc_cache)
    case_env = embedded_env(case_extra) if use_embedded else {**os.environ, **case_extra}
    prelude_task = None
    if not dawnc and backend != "native":
        baseline_start = time.monotonic()
        for action in ("check", "run"):
            result, _ = run([ROOT / "bin/dawn", action, CALLS], out / f"calls-jvm-{action}.log")
            if action == "run" and result.stdout != "trait capture calls\n":
                raise RuntimeError("the JVM call fixture did not execute every assertion")
        java = subprocess.check_output([ROOT / "bin/dawn"], cwd=ROOT,
            env={**os.environ, "DAWN_LAUNCHER_PRINT_JAVA": "1"}, text=True).strip()
        jvm = [*compiler_jvm_args(java), ROOT / "build/dawn-selfhost.jar"]
        compilers.append(("jvm", jvm))
        print("CAPTURE_BASELINE " + json.dumps(dict(phase="jvm_calls", seconds=time.monotonic() - baseline_start)), flush=True)
    if backend != "jvm":
        if dawnc:
            native = Path(dawnc)
        else:
            cpus = len(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else (os.cpu_count() or 1)
            cc_jobs = max(1, min(8, cpus))
            run([ROOT / "bin/dawn", "--version"], out / "native-host-version.log")
            java = subprocess.check_output([ROOT / "bin/dawn"], cwd=ROOT,
                env={**os.environ, "DAWN_LAUNCHER_PRINT_JAVA": "1"}, text=True).strip()
            emit_env = embedded_env({"DAWN_SELFHOST_CP": ""}) if use_embedded else {
                **os.environ, "DAWN_STD": str(ROOT / "std"), "DAWN_SELFHOST_CP": ""
            }
            units = out / "native-units"
            native = out / "dawnc"
            run([*compiler_jvm_args(java), ROOT / "build/dawn-selfhost.jar",
                 "__emitc", ROOT / "selfhost/src/nmain.dawn", "--split", units],
                out / "native-emit.log", env=emit_env)
            # Compile the throwaway native oracle binary at -O1 via the shared
            # unit compiler instead of -O2: much faster build on 4 vCPUs while
            # keeping all small capture fixture runs fast and bit-identical.
            run([
                sys.executable, "-B", ROOT / "scripts/cc-mutant-units.py",
                "--opt", "O1", "--jobs", str(cc_jobs),
                "-o", native, units,
            ], out / "native-build.log")
        std_args = [] if use_embedded else ["--std", ROOT / "std"]
        for action in ("check", "run"):
            cmd = [native, action]
            if action == "run":
                cmd.append("-O0")
            cmd.extend([*std_args, CALLS])
            result, _ = run(cmd, out / f"calls-native-{action}.log", env=case_env)
            if action == "run" and result.stdout != "trait capture calls\n":
                raise RuntimeError("the native call fixture did not execute every assertion")
        entry = Path(subprocess.check_output([
            sys.executable, ROOT / "scripts/native-source-tree.py", out / "native-source"
        ], text=True).strip())
        native_test = entry.parent / Path(TEST).relative_to("selfhost/src")

        def run_native_trait_tests():
            run([native, "test", "-O0", *std_args, native_test],
                out / "native-trait-tests.log", env=case_env)

        if jobs > 1:
            prelude_task = run_native_trait_tests
        else:
            run_native_trait_tests()
        compilers.append(("native", [native]))
    rows = matrix(run, compilers, out, jobs=jobs, names=names,
                  embedded=use_embedded, native_opt="-O0",
                  run_env=case_env, prelude_task=prelude_task)
    label = "PASS trait Capture calls" + (" selector" if names is not None else "")
    print(label + ": " + " and ".join(name for name, _ in compilers) + " check and run", flush=True)
    return rows


def main():
    parser = argparse.ArgumentParser()
    selection = parser.add_mutually_exclusive_group()
    selection.add_argument("--only", choices=tuple(MUTATIONS))
    selection.add_argument("--controls-shard", metavar="I/N",
                           help="run one disjoint shard of the mutation controls")
    selection.add_argument("--calls-only", action="store_true",
                           help="run the complete JVM and native source matrix")
    selection.add_argument("--calls-backend", choices=("jvm", "native"),
                           help="run the complete source matrix on one frontend")
    parser.add_argument("--calls-shard", metavar="I/N",
                        help="run one of two complete JVM source case selectors")
    parser.add_argument("--out", type=Path)
    parser.add_argument("--coverage-dir", type=Path,
                        help="record a complete selector after input verification and cleanup")
    parser.add_argument("--jobs", type=int, choices=(1, 2, 4),
                        help="bounded workers (default: two for mutants, one for source cases)")
    parser.add_argument("--dawnc", default=None,
                        help="path to native ELF dawnc binary (also DAWNC_BIN)")
    args = parser.parse_args()
    dawnc = ""
    if args.dawnc is not None:
        if not args.dawnc:
            print("error: --dawnc requires a non-empty path", file=sys.stderr)
            raise SystemExit(2)
        dawnc = args.dawnc
    else:
        dawnc = os.environ.get("DAWNC_BIN", "")
    if dawnc:
        if args.calls_backend == "jvm":
            parser.error("--dawnc cannot be combined with --calls-backend jvm")
        try:
            dawnc, _banner = verify_native_dawnc(dawnc)
        except ValueError as exc:
            print(f"error: {exc}", file=sys.stderr)
            raise SystemExit(2)
        os.environ.pop("DAWN_SEED_CHAIN", None)
        os.environ.pop("DAWN_SEED", None)
    if set(OWNERS) != set(MUTATIONS):
        raise RuntimeError("each mutation must have exactly one owning test")
    names = [args.only] if args.only else list(MUTATIONS)
    if args.controls_shard:
        try:
            index, total = map(int, args.controls_shard.split("/"))
            if not 1 <= index <= total <= len(names):
                raise ValueError()
        except ValueError:
            parser.error("--controls-shard must be I/N with 1 <= I <= N <= the mutation count")
        names = names[index - 1::total]
    call_index, call_names = None, None
    if args.calls_shard:
        if args.calls_backend != "jvm":
            parser.error("--calls-shard requires --calls-backend jvm")
        try:
            call_index, count = map(int, args.calls_shard.split("/"))
            if count != 2 or not 1 <= call_index <= count:
                raise ValueError()
        except ValueError:
            parser.error("--calls-shard must select 1/2 or 2/2")
        import controls_shards
        call_names = controls_shards.calls_plan()[call_index - 1]
    if args.coverage_dir is not None and not (
            (args.controls_shard and total == 3) or call_index is not None):
        parser.error("--coverage-dir requires a complete control or JVM source selector")
    if args.coverage_dir is not None:
        start = time.monotonic()
        import controls_shards
        identity = controls_shards.input_identity()
        print("CAPTURE_CONTROL " + json.dumps(dict(phase="prepare", seconds=time.monotonic() - start)), flush=True)
    with tempfile.TemporaryDirectory(prefix="trait-capture-contract-") as temporary:
        out = (args.out or Path(temporary)).resolve()
        out.mkdir(parents=True, exist_ok=True)
        timings = {}
        if not args.calls_only and args.calls_backend is None:
            start = time.monotonic()
            if dawnc:
                completed = controls(out, names, args.jobs or 2, dawnc=dawnc)
            else:
                completed = controls(out, names, args.jobs or 2)
            timings["controls_seconds"] = time.monotonic() - start
        if args.only is None and args.controls_shard is None:
            start = time.monotonic()
            if dawnc:
                rows = calls(out, args.calls_backend, args.jobs or 1, names=call_names, dawnc=dawnc)
            else:
                rows = calls(out, args.calls_backend, args.jobs or 1, names=call_names)
            if call_index is not None:
                completed_calls = dict(baseline_checked=True, baseline_ran=True,
                    cases=[{key: row[key] for key in ('case', 'checked', 'ran', 'exit')} for row in rows])
            timings["calls_seconds"] = time.monotonic() - start
        (out / "timings.json").write_text(json.dumps(timings, indent=2) + "\n")
    if args.coverage_dir is not None:
        start = time.monotonic()
        if call_index is not None:
            controls_shards.record_calls(args.coverage_dir, call_index, completed_calls, identity)
        else:
            controls_shards.record(args.coverage_dir, index, completed, identity)
        print("CAPTURE_CONTROL " + json.dumps(dict(phase="receipt", seconds=time.monotonic() - start)), flush=True)


if __name__ == "__main__":
    main()
