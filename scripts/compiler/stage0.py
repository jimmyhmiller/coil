#!/usr/bin/env python3
"""Run a stage-zero compiler against this checkout's source and library.

The binding-macro transition needs one bounded compatibility step: compilers
that still implement public let/fn/defn in their parser must compile the current
compiler with those built-ins, before the new binary can load coil.binding.
Only their staged prelude omits the two new binding imports. Compiler sources,
including the new metaprogram ABI text embedded in the result, stay unchanged.

Stage zero runs outside the checkout, so that it never reads a manifest newer than
it understands, and is handed the source graph explicitly instead: the namespace
roots, and what the workspace's dependencies say of their own files -- the
native backend's [readers] and [modules], which make its files in its languages
Coil as they compile (`project_graph`).
"""
from __future__ import annotations

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import tomllib

sys.path.insert(0, str(Path(__file__).resolve().parent))
import native_backend  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
BINDING_IMPORTS = {
    '(import "coil.binding" :use [let fn defn] :reexport)',
    '(import "coil.binding.runtime" :as binding-runtime)',
}


def project_graph() -> tuple[dict[str, str], list[str]]:
    """The environment that configures a compile of the checkout as its
    manifests would, and the `--use` arguments naming its readers: the compiler
    and the library as roots, and each dependency of the workspace's Coil.toml
    with its roots, excludes, readers and module map, its paths absolute."""
    roots = [ROOT / "src/compiler", ROOT / "src/stdlib"]
    excludes: list[Path] = []
    readers: dict[str, str] = {}
    modules: dict[str, Path] = {}
    workspace = tomllib.loads((ROOT / "Coil.toml").read_text())
    for dependency in workspace.get("dependencies", {}).values():
        package = ROOT / dependency["path"]
        manifest = tomllib.loads((package / "Coil.toml").read_text())
        roots += [(package / r).resolve() for r in manifest["package"].get("source-roots", ["."])]
        excludes += [(package / e).resolve() for e in manifest["package"].get("exclude", [])]
        readers.update(manifest.get("readers", {}))
        modules.update({name: (package / file).resolve()
                        for name, file in manifest.get("modules", {}).items()})
    environment = {
        "COIL_NAMESPACE_ROOTS": ":".join(str(r) for r in roots),
        "COIL_NAMESPACE_EXCLUDES": "".join(f"{e}\n" for e in excludes),
        "COIL_READERS": "".join(f"{suffix}={module}\n" for suffix, module in readers.items()),
        "COIL_MODULE_MAP": "".join(f"{name}={file}\n" for name, file in modules.items()),
    }
    uses = [argument for module in sorted(set(readers.values())) for argument in ("--use", module)]
    return environment, uses


def run(compiler: Path, arguments: list[str]) -> int:
    compiler = compiler.resolve()
    build_root = ROOT / "build"
    build_root.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".coil-stage0-", dir=build_root) as directory:
        prefix = Path(directory)
        probe = prefix / "binding-probe.coil"
        probe.write_text("(defn* main [] (-> i64) (let* [x 0] x))\n")
        capability = subprocess.run(
            [str(compiler), "check", str(probe)], cwd=ROOT,
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        primitive_bindings = capability.returncode == 0

        binary = prefix / "bin/coil"
        binary.parent.mkdir()
        shutil.copy2(compiler, binary)
        # Native archives are part of the toolchain layout and are resolved beside
        # the compiler executable.  The compatibility copy must therefore carry
        # the checkout's archives just like its stdlib; running from /tmp means the
        # compiler's cwd fallback cannot see ROOT/build/bin/native.
        native = ROOT / "build/bin/native"
        if native.is_dir():
            (binary.parent / "native").symlink_to(native, target_is_directory=True)
        library = prefix / "lib/coil"
        library.mkdir(parents=True)
        (library / "stdlib").symlink_to(ROOT / "src/stdlib", target_is_directory=True)
        (library / "compiler").symlink_to(ROOT / "src/compiler", target_is_directory=True)
        (library / "native-backend").symlink_to(native_backend.checkout(), target_is_directory=True)
        prelude = ROOT / "src/compiler/prelude.coil"
        if primitive_bindings:
            (library / "prelude.coil").symlink_to(prelude)
        else:
            lines = prelude.read_text().splitlines(keepends=True)
            present = {line.rstrip("\n") for line in lines} & BINDING_IMPORTS
            if present != BINDING_IMPORTS:
                raise RuntimeError("binding bootstrap prelude imports changed; update the transition")
            (library / "prelude.coil").write_text(
                "".join(line for line in lines if line.rstrip("\n") not in BINDING_IMPORTS))
        environment = dict(os.environ)
        # The checkout's stdlib is on the roots too: a stdlib module newer than the
        # stage-zero compiler is missing from its bundled manifest, and only the
        # namespace scan can find it (COIL_STRICT_BUNDLE=0 permits that fallback;
        # every module the bundle does name still resolves through the bundle).
        graph, uses = project_graph()
        environment.update(graph)
        environment["COIL_STRICT_BUNDLE"] = "0"
        return subprocess.run([str(binary), *arguments, *uses], cwd=tempfile.gettempdir(),
                              env=environment).returncode


# Flags whose value is a path. The compiler runs in the temporary directory, so a
# relative path the caller wrote is made absolute against the caller's cwd.
PATH_FLAGS = {"-o", "--emit-header", "--emit-state", "--reader-artifact", "--root",
              "--test-roots-file", "--fuzz-dir"}


def absolute_paths(flags: list[str]) -> list[str]:
    out: list[str] = []
    for index, flag in enumerate(flags):
        if index > 0 and flags[index - 1] in PATH_FLAGS:
            flag = str(Path(flag).absolute())
        out.append(flag)
    return out


if __name__ == "__main__":
    if len(sys.argv) < 4:
        raise SystemExit("usage: stage0.py COMPILER COMMAND SOURCE [FLAGS...]")
    command, source, *flags = sys.argv[2:]
    raise SystemExit(run(Path(sys.argv[1]),
                         [command, str(Path(source).resolve()), *absolute_paths(flags)]))
