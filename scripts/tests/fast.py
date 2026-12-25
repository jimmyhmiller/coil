#!/usr/bin/env python3
"""FAST runs end-to-end tests in CI or against a local compiler, several at a time.

    python3 scripts/dev.py test fast --compiler <coil>           # every step, aiming for 5 minutes
    python3 scripts/dev.py test fast --compiler <coil> --jobs 1   # one at a time, for timings to compare
    python3 scripts/dev.py test fast --compiler <coil> --quick   # inner loop, aiming for 60 s

It never builds, checks or installs the compiler: a step that runs a whole-compiler
command is refused before anything runs, and a process that tries one at run time
is killed. Each step's time and largest process are reported; a run past its target
time, or a step whose largest process passes 1.5 GB, gets a warning, never a
failure. Run `--list` to see the steps.

A step shares nothing it writes with another: each makes its own directory under
$COIL_TEST_SCRATCH, and nothing is written in the checkout.

Everything here takes the compiler from $COIL (also first on PATH as `coil`) and
writes temporary files under $COIL_TEST_SCRATCH, which the harness removes.
"""

from __future__ import annotations

import argparse
import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import harness  # noqa: E402
from harness import Step  # noqa: E402

PY = sys.executable
FAST = "scripts/tests/fast"
MEMORY_LINE_GB = 1.5
TARGET_SECONDS = 300
QUICK_TARGET_SECONDS = 60
HANG_SECONDS = 600
# A step's processes run mostly one after another and stay well under the memory line.
JOBS = min(8, os.cpu_count() or 1)


CLI = ("run", "repl", "usage", "reference", "new-project", "check", "fmt", "lint", "objects", "native", "cir-ownership",
       "cir-copies", "cross", "cimport", "cexport", "debuginfo", "sanitizers", "safety-traps", "debug-checks",
       "debug-allocator", "crash", "test-runner", "fuzz")
# The sections the one-minute suite leaves to the other.
SLOWER_CLI = ("repl", "native", "cir-ownership", "cir-copies")


def stdlib_suites() -> list[str]:
    return sorted(p.name for p in (harness.ROOT / "tests" / "stdlib").glob("*_test.coil"))


def suite(name: str, *flags: str, only: str | None = None, **options) -> Step:
    """A run of a suite of tests/suite, a package of deftests: NAME is SUITE or SUITE-HOW."""
    chosen = ["--filter", only] if only else []
    return Step(f"suite/{name}", ["coil", "test", "--suite", name.split("-")[0], *flags, "--jobs", "4", *chosen],
                cwd=harness.ROOT / "tests/suite", **options)


def jit_unit(compiler: str) -> Path | None:
    """The coil.jit unit of COMPILER: what $COIL_TEST_JIT_UNIT names, as CI sets it, or the
    one installed beside it, which a candidate has not."""
    named = os.environ.get("COIL_TEST_JIT_UNIT")
    unit = Path(named or Path(compiler).parent.parent / "lib/coil/units/llvm/jit-llvm/coil.compiler.jit_api")
    if (unit / "unit.o").is_file():
        return unit
    if named:
        raise SystemExit(f"COIL_TEST_JIT_UNIT names no coil.jit unit: {unit}")
    return None


def installed_steps(unit: Path) -> list[Step]:
    """The checks that link the in-process compiler: with UNIT they need not build it."""
    return [
        # coil.jit sessions: replacement, lifetime, policy, projects.
        Step("installed/jit-sessions", [PY, "scripts/tests/jit-static-session.py"],
             env={"COIL_TEST_JIT_UNIT": str(unit)}, long=True),
        # coil.test.compile, code compiled while a test runs.
        # A program with the compiler in it, and the examples of docs/reference/STATEFUL_JIT.md.
        suite("jit"),
        # A package that names its coil.jit, and a constant that compiles in a session.
        Step("installed/projects-jit", [f"{FAST}/projects.sh", "jit"]),
        Step("installed/compile-errors", [PY, "scripts/tests/compile-errors.py"]),
    ]


def steps(quick: bool) -> list[Step]:
    cli = f"{FAST}/cli.sh"
    corpus = [PY, "scripts/oracle.py", "corpus"]
    diag = [PY, "scripts/oracle.py", "diag", "gate"]
    wasm = [PY, f"{FAST}/wasm.py", "--only"]
    result = [
        # What the language means, the same however it is compiled (tests/suite/language).
        suite("language", "--backend", "native", quick=True),
        suite("language-O2", "--backend", "native", "-O2", quick=True),
        suite("language-llvm", "--backend", "llvm", "-O0", quick=True),
        suite("language-llvm-O2", "--backend", "llvm", "-O2"),
        suite("language-asan", "--sanitize", "address"),
        suite("language-interpreted", "--backend", "native", env={"COIL_META_INTERP": "1"}),
        suite("language-safety", "--use", "coil.safety"),
        # The standard library, mostly as properties.
        suite("library", "--backend", "native", quick=True),
        suite("library-llvm-O2", "--backend", "llvm", "-O2"),
        suite("library-asan", "--sanitize", "address"),
        suite("library-safety", "--use", "coil.safety"),
        # Whole projects, sessions, languages, C, a debugger, and programs refused.
        suite("compiler", quick=True, long=True),
        # What the documentation shows, and the examples, do what they say.
        suite("docs", long=True),
        # The examples workspace: ten real packages a user would write.
        Step("examples/build", [PY, f"{FAST}/examples.py", "build"], quick=True),
        Step("examples/test", [PY, f"{FAST}/examples.py", "test"]),
        Step("examples/test-core", [PY, f"{FAST}/examples.py", "test", "calc", "huffman"], quick=True),
        Step("examples/native", [PY, f"{FAST}/examples.py", "native"]),
        Step("examples/safety", [PY, f"{FAST}/examples.py", "safety"], quick=True),
        Step("examples/fmt", [PY, f"{FAST}/examples.py", "fmt"], quick=True),
        # The consolidated runtime corpus, one lane per way of running a program.
        Step("corpus/native", [*corpus, "native"], quick=True),
        Step("corpus/llvm", [*corpus, "llvm"]),
        Step("corpus/interp", [*corpus, "interp"], quick=True),
        Step("corpus/native-quick-debug", [*corpus, "native-quick-debug"]),
        Step("corpus/safety", [*corpus, "safety", "--all"]),
        Step("corpus/meta-interp", [*corpus, "meta-interp", "--all"]),
        # Compile and build diagnostics against byte-exact goldens.
        Step("diag/compile", [*diag, "compile"], quick=True),
        Step("diag/link", [*diag, "link"], quick=True),
        Step("diag/no-hang", [*diag, "no-hang"], quick=True),
        # The command-line contract.
        *[Step(f"cli/{name}", [cli, name], quick=name not in SLOWER_CLI, long=name in ("lint", "check", "cir-ownership", "cir-copies"))
          for name in CLI],
        # One package using every Coil.toml feature, workspaces, prebuilt units.
        *[Step(f"projects/{part}", [f"{FAST}/projects.sh", part], quick=part in ("app", "units", "workspace"), long=part in ("app", "prebuilt"))
          for part in ("app", "packages", "units", "workspace", "prebuilt")],
        # The C ABI in both directions, and extern aliases.
        Step("c-abi", [PY, "scripts/tests/c-abi.py"], quick=True),
        Step("c-abi-shapes", [PY, "scripts/tests/c-abi-shapes.py", "--count", "140"]),
        Step("c-abi-shapes-core", [PY, "scripts/tests/c-abi-shapes.py", "--count", "30"], quick=True),
        # What cimport binds of a header's records, passed both ways.
        Step("cimport-records", [PY, "scripts/tests/cimport-records.py"], quick=True),
        # The C functions the compiler and library declare agree with the system's headers.
        Step("extern-prototypes", ["sh", "-c", f'{PY} scripts/tests/extern-prototypes.py "$COIL"']),
        # WebAssembly programs run under node.
        *[Step(f"wasm/{part}", [*wasm, part], quick=part in ("abi", "programs-wasm32-wasm"), long=True)
          for part in ("abi", "host", "recursion", "programs-wasm32-wasm", "programs-wasm32-llvm",
                       "programs-wasm64-wasm", "programs-wasm64-llvm")],
        # The first Ctrl-C ends a tier and all it started.
        Step("harness/interrupt", [PY, "scripts/tests/interrupt-test.py"]),
        # What hangs is ended, and what a busy machine runs slowly is not.
        Step("harness/limits", [PY, "scripts/tests/limits-test.py"]),
        # Generated units, the namespace index and reader providers stay bounded.
        Step("memory/generated-units", [PY, "scripts/tests/generated-unit-memory.py", "--units", "16", "--no-baseline"], quick=True),
        Step("generated-modules", [PY, "scripts/tests/generated-modules.py"]),
        Step("memory/project-scan", [PY, "scripts/tests/project-scan-memory.py"], quick=True),
        # What the REPL keeps of a submission: every other one defines a function.
        Step("memory/repl-growth", [PY, "scripts/tests/repl-growth.py", "--submissions", "200", "--max-rss-slope-kb", "50"]),
        # The REPL's forms, through each backend.
        Step("repl-forms/llvm", [PY, "scripts/tests/jit-single-form.py"], quick=True),
        Step("repl-forms/native", [PY, "scripts/tests/jit-single-form.py", "--backend", "native"], quick=True),
        *[Step(f"readers/{part}", [f"{FAST}/readers.sh", part], quick=part != "loom") for part in ("files", "languages", "loom")],
        # Macros, transforms, checkers and hygiene.
        Step("meta", [f"{FAST}/meta.sh"], quick=True),
        Step("simd", [PY, "scripts/tests/simd.py", "full"], quick=True, long=True),
        # The property-testing library and coil fuzz.
        Step("prop", ["sh", "scripts/tests/prop.sh"]),
        Step("fuzz", ["sh", "-c", f'{PY} scripts/tests/fuzz_gate.py --compiler "$COIL"'], long=True),
        Step("regex", ["coil", "test", "tests/regex/regex_reference_test.coil"]),
        Step("demos", [PY, "scripts/tests/guide-demos.py"]),
    ]
    result += [Step(f"stdlib/{name.removesuffix('_test.coil')}", ["coil", "test", f"tests/stdlib/{name}"], quick=True)
               for name in stdlib_suites()]
    if quick:
        return [s for s in result if s.quick]
    # A step NAME-core is quick's cut-down version of FAST's NAME.
    return [s for s in result if not s.name.endswith("-core")]


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    harness.common_arguments(parser)
    parser.add_argument("--quick", action="store_true", help="the <= 60 s inner-loop subset")
    parser.add_argument("--jobs", type=int, default=JOBS, help=f"steps to run at a time (default here: {JOBS})")
    args = parser.parse_args(argv)
    if args.jobs < 1:
        parser.error("--jobs is at least 1")
    tier = "quick" if args.quick else "fast"
    selected = steps(args.quick)
    if args.list:
        # With the ones that only an installed compiler has.
        harness.list_steps(selected + ([] if args.quick else installed_steps(Path("UNIT"))))
        return 0
    compiler = harness.resolve_compiler(args.compiler)
    not_run: list[Step] = []
    if not args.quick:
        unit = jit_unit(compiler)
        if unit:
            selected += installed_steps(unit)
        else:
            not_run = installed_steps(Path("UNIT"))
    return harness.run_tier(
        tier, selected, compiler,
        target_seconds=QUICK_TARGET_SECONDS if args.quick else TARGET_SECONDS,
        memory_gb=MEMORY_LINE_GB, hang_seconds=HANG_SECONDS,
        refuse_whole_compiler=True, only=args.only, verbose=args.verbose, jobs=args.jobs,
        not_run=not_run, not_run_because="this compiler has no coil.jit unit beside it; dev.py install makes one")


if __name__ == "__main__":
    raise SystemExit(main())
