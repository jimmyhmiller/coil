#!/usr/bin/env python3
"""Regenerate the stdlib manifest tables in src/compiler/frontend/stdlib_manifest.coil.

The three tables (`stdlib-namespaces`, `stdlib-file-for-namespace`,
`stdlib-manifest-file?`) are three views of ONE fact: which files under
src/stdlib/ make up the standard library. Maintaining them by hand meant a new
stdlib file had to be registered in three places, and forgetting was invisible
in-repo -- the loader silently falls back to scanning the source tree, so only
an installed compiler would report the namespace as missing. That is exactly how
coil.socket/sync/region/signals/cancellation went unreachable.

So the tables are derived here from the directory itself, and a gate runs this
with --check.

Only the manifest is generated; the library TEXT is not in the
compiler at all -- it is installed as files beside the binary and read from
there (loader.coil), which is what keeps compiler and library one version.

This mirrors scripts/docs/gen-guide.py, which generates src/compiler/cli/guide.coil
from the language reference the same way.

Usage:
    gen-stdlib-manifest.py                     # rewrite the generated region in place
    gen-stdlib-manifest.py --check             # exit 1 if the region is out of date
    gen-stdlib-manifest.py --print-namespaces  # the list `coil namespaces` should print
"""

from __future__ import annotations

import argparse
import re
import shutil
import subprocess
import sys
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
STDLIB = ROOT / "src" / "stdlib"
SDK = ROOT / "src" / "compiler"
PRELUDE = ROOT / "src" / "compiler" / "prelude.coil"
# The native backend, a package beside the SDK and shipped with it, whose modules
# are mostly files in its own languages: its [modules] names them and its
# [readers] reads them.
BACKEND = ROOT / "src" / "native-backend"
# The backend's own tests, a project of their own that the SDK does not ship.
BACKEND_TESTS = BACKEND / "tests"
TARGET = ROOT / "src" / "compiler" / "frontend" / "stdlib_manifest.coil"

BEGIN = ";; BEGIN GENERATED -- regenerate with scripts/compiler/gen-stdlib-manifest.py"
END = ";; END GENERATED"

# Namespaces that are part of the library and importable but deliberately NOT
# advertised by `coil namespaces`: implementation detail modules of a public
# namespace. They still get a file-set entry and a file mapping; they are just
# absent from the discovery list. This is the ONLY hand-maintained knob in the manifest --
# everything else follows from src/stdlib/.
INTERNAL_NAMESPACES = {
    # Profile-selected implementation of the ambient assertion surface.
    "coil.assert.hermetic",
    "coil.http.parser.types",
    # The formatter's internal tree and document algebra.
    "coil.source.cst",
    "coil.source.doc",
    # Shared by the compiler and the source tools; their APIs are not settled.
    "coil.path",
    "coil.project",
    "coil.source.cli",
    "coil.source.diagnostic",
    "coil.source.edit",
    "coil.text",
    "coil.http.parser.generated",
    "coil.meta-runtime",
    # coil.prop's engine room. Importable, but `coil.prop` re-exports everything a
    # user needs, so listing the internals would triple the size of what `coil
    # namespaces` prints for one feature.
    "coil.prop.rng",
    "coil.prop.runner",
    "coil.prop.shrink",
}

# The first transitively closed allocation/environment-free profile. Grow this
# only after the admitted module's complete import/runtime capability closure has
# been audited. `coil.core` is the separate prelude and has no file mapping here.
HERMETIC_NAMESPACES = {
    "coil.assert.hermetic",
    "coil.async",
    "coil.atomic",
    "coil.cc",
    "coil.control",
    "coil.derive",
    "coil.dyn",
    "coil.fail",
    "coil.iter",
    "coil.match",
    "coil.primitive",
    "coil.result",
    "coil.simd",
    "coil.try",
    "coil.var",
}


def declared_module(text: str) -> str | None:
    """The file's `(module NAME)` header.

    Mirrors `namespace-declared-module` in src/compiler/frontend/loader.coil: a module
    declaration may follow an arbitrarily long license/design comment, so skip
    `;` comments and whitespace rather than reading a fixed prefix.
    """
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if c == ";":
            nl = text.find("\n", i)
            i = n if nl < 0 else nl + 1
            continue
        if c.isspace():
            i += 1
            continue
        m = re.compile(r"\(module\s+([^\s)]+)\s*\)").match(text, i)
        return m.group(1) if m else None
    return None


def collect() -> list[tuple[str, str]]:
    """(namespace, relative path) for every stdlib module, sorted by namespace."""
    out: dict[str, str] = {}
    for path in sorted(STDLIB.rglob("*.coil")):
        relative = path.relative_to(STDLIB).as_posix()
        name = declared_module(path.read_text())
        if name is None:
            sys.exit(f"error: {path.relative_to(ROOT)} declares no (module ...) header")
        if name in out:
            sys.exit(f"error: namespace '{name}' declared by both {out[name]} and {relative}")
        out[name] = relative
    return sorted(out.items())


def backend_manifest() -> dict:
    return tomllib.loads((BACKEND / "Coil.toml").read_text())


def bundled_name(path: Path) -> str:
    """A shipped SDK file's name: `compiler/…` or `native-backend/…` (bundled-path in
    loader.coil)."""
    return path.relative_to(SDK.parent).as_posix()


def sdk_sources() -> list[Path]:
    """The SDK's Coil files: the compiler's and the backend's, its tests left out."""
    return [p for p in sorted([*SDK.rglob("*.coil"), *BACKEND.rglob("*.coil")])
            if not p.is_relative_to(BACKEND_TESTS)]


def backend_modules() -> list[tuple[str, str]]:
    """(namespace, bundled name) of every backend module its [modules] maps to a
    file in one of its languages."""
    return sorted((name, bundled_name(BACKEND / file))
                  for name, file in backend_manifest()["modules"].items())


def sdk_readers() -> list[tuple[str, str]]:
    """(suffix, reader module) for the SDK's files in the backend's languages."""
    return sorted(backend_manifest()["readers"].items())


def collect_sdk() -> list[tuple[str, str]]:
    """Compiler implementation modules shipped for opt-in source linking."""
    out: dict[str, str] = dict(backend_modules())
    for path in sdk_sources():
        # Host-specific replacement with the same logical namespace.
        if path.name == "metashim_wasm.coil":
            continue
        name = declared_module(path.read_text())
        if name is None:
            continue
        # Standalone compiler utilities occasionally reuse a generic module name
        # such as `app`; they are shipped as include assets but are not imported by
        # the SDK facade. Keep the first namespace mapping deterministically.
        if name not in out:
            out[name] = bundled_name(path)
    return sorted(out.items())


def sdk_file_list() -> list[str]:
    """The bundled name of every module file shipped under <lib>/compiler/ and
    <lib>/native-backend/: the compiler's Coil, and the backend's Coil and files in
    its languages."""
    return sorted([bundled_name(p) for p in sdk_sources()]
                  + [file for _, file in backend_modules()])


def public_namespaces(entries: list[tuple[str, str]]) -> list[str]:
    """What `coil namespaces` should print.

    `coil.core` lives in the prelude (src/compiler/prelude.coil), not src/stdlib;
    it is advertised but has no file mapping of its own (and is auto-referred, so
    it is never explicitly imported).
    """
    core = declared_module(PRELUDE.read_text())
    if core is None:
        sys.exit("error: src/compiler/prelude.coil declares no (module ...) header")
    return sorted([core] + [ns for ns, _ in entries if ns not in INTERNAL_NAMESPACES])


def render(entries: list[tuple[str, str]], sdk_entries: list[tuple[str, str]]) -> str:
    public = public_namespaces(entries)
    lines: list[str] = []
    add = lines.append

    add(BEGIN)
    add("")
    add("; Public namespace discovery for the library: what `coil namespaces`")
    add("; prints. Internal implementation-detail namespaces are importable but omitted")
    add("; here on purpose (see INTERNAL_NAMESPACES in the generator).")
    add("(defn stdlib-namespaces [] (-> (slice u8))")
    add('  "' + "".join(ns + "\\n" for ns in public) + '")')
    add("")
    add("; Namespace -> the library filename that declares it.")
    add("(defn stdlib-file-for-namespace [(name (slice u8))] (-> (slice u8))")
    body = [f'(= name "{ns}") "{fn}"' for ns, fn in entries]
    add("  (cond " + "\n        ".join(body))
    add('        ""))')
    add("")
    add("; Is this namespace admitted by the allocation/environment-free profile?")
    add("(defn stdlib-hermetic-namespace? [(name (slice u8))] (-> bool)")
    body = [f'(= name "{ns}") true' for ns in sorted(HERMETIC_NAMESPACES)]
    add("  (cond " + "\n        ".join(body))
    add("        false))")
    add("")
    add("; Is this filename a module of the standard library? `bundled?` in loader.coil")
    add("; is this question: it decides whether a name is resolved from the installed")
    add("; library or from the project being compiled.")
    add("(defn stdlib-manifest-file? [(name (slice u8))] (-> bool)")
    body = [f'(= name "{fn}") true' for fn in sorted(fn for _, fn in entries)]
    add("  (cond " + "\n        ".join(body))
    add("        false))")
    add("")
    add("; Compiler SDK modules live beside, but not inside, the ordinary stdlib.")
    add("; They enter a program's module graph only through an explicit coil.jit import.")
    add("(defn sdk-file-for-namespace [(name (slice u8))] (-> (slice u8))")
    body = [f'(= name "{ns}") "{fn}"' for ns, fn in sdk_entries]
    add("  (cond " + "\n        ".join(body))
    add('        ""))')
    add("")
    add("(defn sdk-manifest-file? [(name (slice u8))] (-> bool)")
    sdk_files = sdk_file_list()
    body = [f'(= name "{fn}") true' for fn in sdk_files]
    add("  (cond " + "\n        ".join(body))
    add("        false))")
    add("")
    add("; The reader of an SDK file in one of the native backend's languages, by its")
    add("; suffix: src/native-backend/Coil.toml's [readers], which reads them for")
    add("; any build of the compiler as a project. A program that imports coil.jit")
    add("; reads the SDK from the toolchain instead, through these.")
    add("(defn sdk-reader-for-suffix [(suffix (slice u8))] (-> (slice u8))")
    body = [f'(= suffix "{sfx}") "{mod}"' for sfx, mod in sdk_readers()]
    add("  (cond " + "\n        ".join(body))
    add('        ""))')
    add("")
    add(END)
    return "\n".join(lines)


def read_forms(text: str, where: str) -> list:
    """The top-level forms of a Coil source, as nested lists.

    Only as much of the reader as finding `module`, `export` and `import` forms
    needs: a list or vector is a Python list, a string is ("str", text), and any
    other token is its spelling. Comments, strings and `\\c` / `#\\c` character
    literals are skipped so that a bracket inside one is not counted.
    """
    forms: list = []
    stack: list[list] = []
    i, n = 0, len(text)

    def emit(item) -> None:
        (stack[-1] if stack else forms).append(item)

    while i < n:
        c = text[i]
        if c.isspace() or c == ",":
            i += 1
        elif c == ";":
            nl = text.find("\n", i)
            i = n if nl < 0 else nl + 1
        elif c in "([{":
            stack.append([])
            i += 1
        elif c in ")]}":
            if not stack:
                sys.exit(f"error: {where}: unbalanced '{c}'")
            done = stack.pop()
            emit(done)
            i += 1
        elif c == '"':
            j = i + 1
            out = []
            while j < n and text[j] != '"':
                if text[j] == "\\":
                    out.append(text[j : j + 2])
                    j += 2
                else:
                    out.append(text[j])
                    j += 1
            if j >= n:
                sys.exit(f"error: {where}: unterminated string")
            emit(("str", "".join(out)))
            i = j + 1
        else:
            # `\(` and `#\(` are characters: the character after the backslash is
            # part of the token whatever it is.
            if c == "\\":
                j = i + 2
            elif text.startswith("#\\", i):
                j = i + 3
            else:
                j = i
            while j < n and not (text[j].isspace() or text[j] in '()[]{}";'):
                j += 1
            emit(text[i:j])
            i = j
    if stack:
        sys.exit(f"error: {where}: unclosed form")
    return forms


def splice(current: str, generated: str, target: Path = TARGET, begin: str = BEGIN, end: str = END) -> str:
    start = current.find(begin)
    stop = current.find(end)
    if start < 0 or stop < 0:
        sys.exit(
            f"error: {target.relative_to(ROOT)} is missing the generated-region markers\n"
            f"  expected a line '{begin}'\n"
            f"  and a line '{end}'"
        )
    return current[:start] + generated + current[stop + len(end) :]


# A string, a comment, or layout. Only the last is removed.
_LAYOUT = re.compile(r'"(?:\\.|[^"\\])*"|;[^\n]*|\s+')


def same_tables(before: str, after: str) -> bool:
    """Do these texts differ only in layout? `coil fmt` owns the tree's layout, so the
    generator's own line breaks are not a fact about the library, and a table it would
    only lay out differently is up to date."""
    def strip(text: str) -> str:
        return _LAYOUT.sub(lambda m: "" if m.group().isspace() else m.group(), text)
    return strip(before) == strip(after)


def write_formatted(path: Path, text: str) -> None:
    """Write a regenerated file as the tree's formatter lays it out."""
    coil = shutil.which("coil")
    if coil is None:
        sys.exit(f"error: regenerating {path.relative_to(ROOT)} needs `coil` on PATH to format it")
    path.write_text(text)
    result = subprocess.run([coil, "fmt", "--write", str(path)], capture_output=True, text=True)
    if result.returncode != 0:
        sys.exit(f"error: `coil fmt --write {path.relative_to(ROOT)}` failed:\n{result.stderr}")
    print(f"wrote {path.relative_to(ROOT)}")


def generated_names(text: str, table: str) -> set[str]:
    """The quoted names a generated `(= name "...")` cond table in TEXT lists."""
    start = text.find(f"(defn {table} ")
    if start < 0:
        return set()
    stop = text.find("\n(defn ", start + 1)
    body = text[start:stop if stop >= 0 else len(text)]
    return set(re.findall(r'\(= name "([^"]*)"\)', body))


def stale_tables(current: str,
                 entries: list[tuple[str, str]],
                 sdk_entries: list[tuple[str, str]]) -> list[str]:
    """What differs between the manifest in CURRENT and the trees it describes."""
    lines: list[str] = []
    checks = (
        ("src/stdlib/ file", "stdlib-manifest-file?", {fn for _, fn in entries}),
        ("src/stdlib/ namespace", "stdlib-file-for-namespace", {ns for ns, _ in entries}),
        ("src/compiler/ (SDK) file", "sdk-manifest-file?", set(sdk_file_list())),
        ("src/compiler/ (SDK) namespace", "sdk-file-for-namespace", {ns for ns, _ in sdk_entries}),
    )
    for what, table, wanted in checks:
        listed = generated_names(current, table)
        for name in sorted(wanted - listed):
            lines.append(f"{what} not in the manifest: {name}")
        for name in sorted(listed - wanted):
            lines.append(f"{what} in the manifest but gone: {name}")
    if not lines:
        lines.append("the generated text differs from what the generator renders "
                     "(a declared module or the generator itself changed)")
    return lines


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--check", action="store_true", help="exit 1 if out of date; write nothing")
    ap.add_argument(
        "--print-namespaces",
        action="store_true",
        help="print the namespace list derived from src/stdlib/, for diffing against `coil namespaces`",
    )
    args = ap.parse_args()

    if args.print_namespaces:
        for ns in public_namespaces(collect()):
            print(ns)
        return 0

    entries = collect()
    current = TARGET.read_text()
    updated = splice(current, render(entries, collect_sdk()))

    manifest_stale = not same_tables(current, updated)

    if not manifest_stale:
        if args.check:
            print(f"ok: {TARGET.relative_to(ROOT)} manifest is up to date")
        return 0

    if args.check:
        if manifest_stale:
            rel = TARGET.relative_to(ROOT)
            print(f"error: {rel} is out of date", file=sys.stderr)
            # Say which tree changed: the region lists the standard library AND the
            # compiler SDK modules, and blaming src/stdlib/ for a new compiler module
            # sends the reader looking for a change that is not there.
            for line in stale_tables(current, entries, collect_sdk()):
                print(f"  {line}", file=sys.stderr)
            print(
                "  Left unfixed, the namespace is unreachable from an installed compiler (in-repo\n"
                "  it still resolves via the source-tree scan, which is why this needs a gate).\n"
                "  Fix with:\n"
                "      python3 scripts/compiler/gen-stdlib-manifest.py",
                file=sys.stderr,
            )
        return 1

    if manifest_stale:
        write_formatted(TARGET, updated)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
