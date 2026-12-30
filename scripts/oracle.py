#!/usr/bin/env python3
"""The runtime corpus and the diagnostic goldens.

corpus: tests/corpus/*.coil are a handful of large, self-checking programs, each
covering one area of the language. Every lane builds or runs each program its own
way and compares stdout and the exit status with tests/corpus/reference/:

    python3 scripts/oracle.py corpus llvm|native|native-debug|native-quick|native-quick-debug|interp|safety|meta-interp|opt3 [--all] [--compiler C]
    python3 scripts/oracle.py corpus bless [--compiler C]     # rewrite the references (LLVM lane)

tests/corpus/corpus.txt lists the programs. After the file name come options:
`safety` and `meta-interp` put a program in those lanes (`--all` runs every
program there), `interp-refused=TEXT` and `meta-interp-refused=TEXT` say that
lane must refuse it (by design) with a diagnostic containing TEXT. The meta-interp lane always runs the programs it must
refuse, even under --only: only the interpreted engine refuses them, so that
refusal is what proves COIL_META_INTERP=1 selected it rather than the native
engine, which runs every program and would pass the lane while testing nothing.
`safety-fails=TEXT` records a known compiler bug that
makes its coil.safety build fail with TEXT (the lane checks the failure is still
that one, so fixing the bug turns it red until the marker goes), and everything
after `--` is the program's argv.

diag: tests/diag/{compile,link,no-hang}/*.coil and their goldens in reference/.
`compile` and `no-hang` run `coil check`; `link` runs `coil build`. A golden holds
the combined output, then `exit: N`. An input whose first line is `; args: …` uses
those arguments instead of the default (`-o {out}` for link).

A golden names the source a diagnostic points at, never its line or column, so
reformatting an input or editing above a case changes no golden. The numbers are
still tested: each run checks that the reported line and column land on that text
in the file (see locate_frames).

    python3 scripts/oracle.py diag gate|bless [compile|link|no-hang|all]
"""

from __future__ import annotations

import argparse
import os
import re
import shlex
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "compiler"))
import project_config  # noqa: E402

project_config.clear()

ROOT = Path(__file__).resolve().parent.parent
CORPUS = ROOT / "tests" / "corpus"
DIAG = ROOT / "tests" / "diag"
DIAG_SETS = ("compile", "link", "no-hang")
LANES = ("llvm", "native", "native-debug", "native-quick", "native-quick-debug", "interp", "safety",
         "meta-interp", "opt3")
BUILD_TIMEOUT = 120
RUN_TIMEOUT = 30
# How many diagnostic inputs are compiled at a time.
AT_ONCE = min(4, os.cpu_count() or 1)


@dataclass
class Program:
    source: str
    safety: bool = False
    meta_interp: bool = False
    refused: dict[str, str] = field(default_factory=dict)  # lane -> the refusal's text
    safety_fails: str | None = None
    args: list[str] = field(default_factory=list)

    @property
    def stem(self) -> str:
        return Path(self.source).stem


def read_corpus() -> list[Program]:
    programs = []
    for raw in (CORPUS / "corpus.txt").read_text().splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        words = shlex.split(line)
        program = Program(str((CORPUS / words[0]).relative_to(ROOT)))
        options, args = (words[1:], []) if "--" not in words else (
            words[1:words.index("--")], words[words.index("--") + 1:])
        program.args = args
        for option in options:
            if option == "safety":
                program.safety = True
            elif option == "meta-interp":
                program.meta_interp = True
            elif option.startswith(("interp-refused=", "meta-interp-refused=")):
                lane, text = option.split("=", 1)
                program.refused[lane.removesuffix("-refused")] = text
            elif option.startswith("safety-fails="):
                program.safety_fails = option.split("=", 1)[1]
            else:
                raise SystemExit(f"corpus.txt: unknown option {option!r} for {words[0]}")
        if not (ROOT / program.source).is_file():
            raise SystemExit(f"corpus.txt names a missing program: {program.source}")
        programs.append(program)
    return programs


def lane_build_flags(lane: str) -> list[str]:
    # A build with no profile named is a debug build (-O0, DWARF, the native
    # backend where it compiles); each lane names what it tests.
    return {
        "meta-interp": ["--backend", "native"],
        # -O3, the whole module at once.
        "native": ["--backend", "native", "--release"],
        # -O3 with debug information: functions compiled one at a time.
        "native-debug": ["--backend", "native", "-O3"],
        # -O0: the quick compile, straight from CIR.
        "native-quick": ["--backend", "native", "-O0", "--no-debug"],
        # the debug profile itself.
        "native-quick-debug": ["--backend", "native"],
        "llvm": ["--backend", "llvm", "--release"],
        "safety": ["--release", "--use", "coil.safety"],
        "opt3": ["--backend", "llvm", "--release", "-O3"],
    }[lane]


def lane_env(lane: str) -> dict[str, str]:
    env = os.environ.copy()
    env.pop("COIL_META_INTERP", None)
    if lane == "meta-interp":
        env["COIL_META_INTERP"] = "1"
    return env


def reference(program: Program) -> tuple[bytes, int]:
    base = CORPUS / "reference" / program.stem
    stdout = Path(f"{base}.stdout")
    exit_file = Path(f"{base}.exit")
    if not stdout.is_file() or not exit_file.is_file():
        raise FileNotFoundError(f"no reference for {program.source}; run `oracle.py corpus bless`")
    return stdout.read_bytes(), int(exit_file.read_text())


def first_difference(want: bytes, got: bytes) -> str:
    want_lines = want.decode(errors="replace").splitlines()
    got_lines = got.decode(errors="replace").splitlines()
    for number, (a, b) in enumerate(zip(want_lines, got_lines), 1):
        if a != b:
            return f"line {number}: expected {a!r}, got {b!r}"
    return f"expected {len(want_lines)} lines, got {len(got_lines)}"


def run_program(compiler: str, program: Program, lane: str, scratch: Path) -> tuple[bytes, bytes, int] | str:
    """The program's stdout, stderr and exit status in this lane, or why it failed."""
    env = lane_env(lane)
    if lane == "interp":
        command = [compiler, "interp", program.source, *program.args]
    else:
        executable = scratch / f"{program.stem}-{lane}"
        build = [compiler, "build", program.source, *lane_build_flags(lane), "-o", str(executable)]
        try:
            built = subprocess.run(build, cwd=ROOT, env=env, capture_output=True, timeout=BUILD_TIMEOUT)
        except subprocess.TimeoutExpired:
            return f"build did not finish in {BUILD_TIMEOUT}s"
        if built.returncode:
            return "build failed:\n" + (built.stdout + built.stderr).decode(errors="replace")[-3000:]
        command = [str(executable), *program.args]
    # `coil interp` compiles the program and then runs it, so it gets the time of both.
    limit = BUILD_TIMEOUT + RUN_TIMEOUT if lane == "interp" else RUN_TIMEOUT
    try:
        ran = subprocess.run(command, cwd=ROOT, env=env, stdin=subprocess.DEVNULL,
                             capture_output=True, timeout=limit)
    except subprocess.TimeoutExpired:
        return f"did not finish in {limit}s"
    return ran.stdout, ran.stderr, ran.returncode


def corpus(compiler: str, lane: str, everything: bool, only: list[str] | None) -> int:
    programs = read_corpus()
    proofs = [p for p in programs if lane in p.refused] if lane == "meta-interp" else []
    if lane == "meta-interp" and not proofs:
        raise SystemExit("corpus.txt: the meta-interp lane needs a program marked meta-interp-refused=, "
                         "or nothing shows that COIL_META_INTERP=1 ran the interpreter")
    if only:
        programs = [p for p in programs if p.stem in only or p in proofs]
    if lane == "safety" and not everything:
        programs = [p for p in programs if p.safety]
    if lane == "meta-interp" and not everything:
        programs = [p for p in programs if p.meta_interp or p in proofs]
    failures = 0
    with tempfile.TemporaryDirectory(prefix="coil-corpus-", dir=os.environ.get("COIL_TEST_SCRATCH")) as raw:
        scratch = Path(raw)
        for program in programs:
            if lane in program.refused:
                outcome = run_program(compiler, program, lane, scratch)
                text = program.refused[lane]
                if isinstance(outcome, str):
                    refused = text in outcome
                else:
                    refused = outcome[2] != 0 and text.encode() in outcome[1]
                if refused:
                    print(f"ok   {program.stem} [{lane}] refused, as it must be")
                else:
                    failures += 1
                    detail = outcome if isinstance(outcome, str) else outcome[1].decode(errors="replace")
                    print(f"FAIL {program.stem} [{lane}]: must be refused with {text!r}\n{detail[-1500:]}")
                continue
            if lane == "safety" and program.safety_fails is not None:
                outcome = run_program(compiler, program, lane, scratch)
                if isinstance(outcome, str) and program.safety_fails in outcome:
                    print(f"ok   {program.stem} [safety] still fails with the known bug: "
                          f"{program.safety_fails!r}")
                else:
                    failures += 1
                    print(f"FAIL {program.stem} [safety]: corpus.txt says its coil.safety build fails "
                          f"with {program.safety_fails!r}, and it no longer does; if the bug is fixed, "
                          "remove the safety-fails marker\n" + (outcome if isinstance(outcome, str) else ""))
                continue
            outcome = run_program(compiler, program, lane, scratch)
            if isinstance(outcome, str):
                failures += 1
                print(f"FAIL {program.stem} [{lane}]: {outcome}")
                continue
            stdout, stderr, code = outcome
            want_stdout, want_code = reference(program)
            if stdout == want_stdout and code == want_code:
                print(f"ok   {program.stem} [{lane}]")
                continue
            failures += 1
            detail = first_difference(want_stdout, stdout) if stdout != want_stdout else "stdout matches"
            print(f"FAIL {program.stem} [{lane}]: exit {code} (want {want_code}); {detail}")
            tail = stderr.decode(errors="replace")[-2000:]
            if tail:
                print("  stderr:\n" + "\n".join("    " + line for line in tail.splitlines()))
    print(f"corpus {lane}: {len(programs) - failures} passed, {failures} failed")
    return 1 if failures else 0


def bless(compiler: str, only: list[str] | None) -> int:
    """Write each program's reference from the LLVM lane, after checking that the
    native lane agrees with it, so a reference never records one backend's bug."""
    (CORPUS / "reference").mkdir(exist_ok=True)
    failures = 0
    with tempfile.TemporaryDirectory(prefix="coil-corpus-bless-") as raw:
        for program in read_corpus():
            if only and program.stem not in only:
                continue
            llvm = run_program(compiler, program, "llvm", Path(raw))
            native = run_program(compiler, program, "native", Path(raw))
            if isinstance(llvm, str) or isinstance(native, str):
                failures += 1
                print(f"FAIL {program.stem}: {llvm if isinstance(llvm, str) else native}")
                continue
            if llvm[0] != native[0] or llvm[2] != native[2]:
                failures += 1
                print(f"FAIL {program.stem}: native and LLVM disagree "
                      f"(exit {native[2]} vs {llvm[2]}; {first_difference(llvm[0], native[0])})")
                continue
            base = CORPUS / "reference" / program.stem
            Path(f"{base}.stdout").write_bytes(llvm[0])
            Path(f"{base}.exit").write_text(f"{llvm[2]}\n")
            print(f"blessed {program.stem} (exit {llvm[2]}, {len(llvm[0])} bytes)")
    return 1 if failures else 0


def normalize(output: bytes, scratch: Path) -> bytes:
    text = output.decode(errors="replace")
    text = text.replace(f"{scratch}/", "{tmp}/").replace(str(scratch), "{tmp}")
    text = text.replace(f"{ROOT}/", "")
    # A diagnostic inside the library names wherever this toolchain keeps it.
    text = re.sub(r"\S*/lib/coil/stdlib/", "<stdlib>/", text)
    text = text.replace("src/stdlib/", "<stdlib>/")
    # An inline-IR function is numbered by how many the build emitted before it,
    # which follows the library, not the program under test.
    text = re.sub(r"__coil_llvm_ir_\d+", "__coil_llvm_ir_N", text)
    # The platform linker's own prose varies; Coil's line about it does not.
    marker = "error: linker/ar failed with exit status:"
    at = text.find(marker)
    if at >= 0:
        text = text[at:]
    return text.encode()


# One located frame as coil.compiler.frontend.diag renders it.
FRAME = re.compile(rb"^ *(-->|:::) (\S[^\n]*?):(\d+):(\d+)\n *\|\n *\d+ \| ?([^\n]*)\n *\| ( *)(\^+)$", re.M)
BAD_LOCATION = b"BAD LOCATION: "
SPAN_TEXT_WIDTH = 72


def span_text(source: bytes, start: int, end: int) -> bytes:
    """The span's text, the same however the form is laid out. The renderer stops a
    span at the end of its line, so one left open there runs on to its closer.
    Comments go, and whitespace outside strings closes up."""
    out = bytearray()
    depth = 0
    i = start
    open_at_line_end = source[end:end + 1] in (b"\n", b"")
    while i < len(source) and (i < end or (open_at_line_end and depth > 0)):
        c = source[i:i + 1]
        if c == b'"':
            close = i + 1
            while close < len(source) and source[close:close + 1] != b'"':
                close += 2 if source[close:close + 1] == b"\\" else 1
            out += source[i:close + 1]
            i = close + 1
        elif c == b";":
            newline = source.find(b"\n", i)
            i = len(source) if newline < 0 else newline
        elif c == b"\\" or source[i:i + 2] == b"#\\":
            width = 2 if c == b"\\" else 3
            out += source[i:i + width]
            i += width
        elif c.isspace():
            if out and out[-1:] not in (b" ", b"(", b"["):
                out += b" "
            i += 1
        else:
            if c in (b")", b"]"):
                depth -= 1
                if out[-1:] == b" ":
                    del out[-1]
            elif c in (b"(", b"["):
                depth += 1
            out += c
            i += 1
    text = bytes(out).rstrip()
    return text if len(text) <= SPAN_TEXT_WIDTH else text[:SPAN_TEXT_WIDTH] + b"..."


def frame_file(name: bytes, scratch: Path) -> Path | None:
    text = name.decode(errors="replace")
    if text.startswith("{tmp}/"):
        path = scratch / text[len("{tmp}/"):]
    elif text.startswith("<stdlib>/"):
        path = ROOT / "src" / "stdlib" / text[len("<stdlib>/"):]
    elif text == "<prelude>":
        # the toolchain's own names for the library files it reads
        path = ROOT / "src" / "compiler" / "prelude.coil"
    elif text.startswith("<bundled ") and text.endswith(">"):
        path = ROOT / "src" / "stdlib" / text[len("<bundled "):-1]
    else:
        path = ROOT / text
    return path if path.is_file() else None


def locate_frames(output: bytes, scratch: Path) -> bytes:
    """Replace each frame's line, column and quoted line by the text it points at,
    after checking the line and column do point there. A frame that does not is
    reported in the output, so the gate fails on it and bless refuses it. A frame
    in no file (generated source) is left as it is: nothing can move it."""

    def located(frame: re.Match[bytes]) -> bytes:
        arrow, name, line, column, shown, pad, carets = frame.groups()
        path = frame_file(name, scratch)
        if path is None:
            return frame.group(0)
        source = path.read_bytes()
        lines = source.split(b"\n")
        line_number, column_number = int(line), int(column)
        where = name + b":" + line + b":" + column
        if not 1 <= line_number <= len(lines):
            return BAD_LOCATION + where + b" is past the end of the file"
        text = lines[line_number - 1]
        windowed = shown != text
        body = shown.removeprefix(b"...").removesuffix(b"...") if windowed else shown
        start = column_number - 1
        pointed = shown[len(pad):len(pad) + len(carets)]
        if body not in text or text[start:start + len(pointed)] != pointed:
            return BAD_LOCATION + where + b" holds " + text[start:start + len(pointed)] + b", not " + pointed
        at = sum(len(previous) + 1 for previous in lines[:line_number - 1]) + start
        return b"  " + arrow + b" " + name + b"\n  at: " + span_text(source, at, at + len(pointed))

    return FRAME.sub(located, output)


# The first line of a snippet that shows several places (diag.loom: detailed).
SNIPPET_ARROW = re.compile(rb"^( +)(-->|:::) (\S[^\n]*?):(\d+):(\d+)$")
NUMBERED = re.compile(rb"^ *(\d+) \|(?: (.*))?$")


def locate_snippets(output: bytes, scratch: Path) -> bytes:
    """Free each snippet that frames several places of its line numbers, after
    checking them: each numbered line must be that line of its file, and the
    arrow's line one the file has. The gutter, as wide as the largest number,
    becomes two spaces, so a line added above a case changes nothing."""
    lines = output.split(b"\n")
    out = []
    i = 0
    while i < len(lines):
        arrow = SNIPPET_ARROW.match(lines[i])
        path = frame_file(arrow.group(3), scratch) if arrow else None
        if arrow is None or path is None:
            out.append(lines[i])
            i += 1
            continue
        gutter = len(arrow.group(1)) - 1
        source = path.read_bytes().split(b"\n")
        where = arrow.group(3) + b":" + arrow.group(4) + b":" + arrow.group(5)
        if not 1 <= int(arrow.group(4)) <= len(source):
            out.append(BAD_LOCATION + where + b" is past the end of the file")
        else:
            out.append(b"  " + arrow.group(2) + b" " + arrow.group(3))
        i += 1
        while i < len(lines) and (lines[i] == b"..." or (len(lines[i]) > gutter and lines[i][:gutter].strip(b" ").isdigit()
                                                         or lines[i][:gutter + 2] in (b" " * gutter + b" |", b" " * gutter + b" =")
                                                         or lines[i][:gutter + 2] == b" " * (gutter + 2))):
            row = lines[i]
            numbered = NUMBERED.match(row)
            if row == b"...":
                out.append(row)
            elif numbered:
                n, shown = int(numbered.group(1)), numbered.group(2) or b""
                body = shown.removeprefix(b"...").removesuffix(b"...")
                if not 1 <= n <= len(source) or body not in source[n - 1]:
                    out.append(BAD_LOCATION + arrow.group(3) + b":" + numbered.group(1) + b" is not " + shown)
                else:
                    out.append(b"  " + row[gutter:])
            else:
                out.append(b"  " + row[gutter:])
            i += 1
    return b"\n".join(out)


def diag_inputs(which: str) -> list[Path]:
    sets = DIAG_SETS if which == "all" else (which,)
    inputs = []
    for name in sets:
        inputs += sorted((DIAG / name).glob("*.coil"))
    return inputs


def diag_command(compiler: str, source: Path, scratch: Path) -> list[str]:
    kind = source.parent.name
    relative = str(source.relative_to(ROOT))
    first = source.read_text().splitlines()[:1]
    out = scratch / source.stem
    if first and first[0].startswith("; args:"):
        extra = [a.replace("{out}", str(out)).replace("{tmp}", str(scratch))
                 for a in shlex.split(first[0][len("; args:"):])]
    else:
        extra = ["-o", str(out)] if kind == "link" else []
    return [compiler, "build" if kind == "link" else "check", relative, *extra]


def diag_output(compiler: str, source: Path, scratch: Path) -> bytes:
    command = diag_command(compiler, source, scratch)
    timeout = 60 if source.parent.name == "no-hang" else BUILD_TIMEOUT
    try:
        result = subprocess.run(command, cwd=ROOT, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=timeout)
    except subprocess.TimeoutExpired:
        return f"TIMEOUT: did not finish in {timeout}s\n".encode()
    located = locate_snippets(locate_frames(normalize(result.stdout, scratch), scratch), scratch)
    return located + f"exit: {result.returncode}\n".encode()


def diag(compiler: str, action: str, which: str, only: list[str] | None) -> int:
    failures = 0
    inputs = [p for p in diag_inputs(which) if not only or p.stem in only]
    if not inputs:
        raise SystemExit(f"diag {which}: no inputs")
    with tempfile.TemporaryDirectory(prefix="coil-diag-", dir=os.environ.get("COIL_TEST_SCRATCH")) as raw:
        scratch = Path(raw)

        # Each input has a directory of its own, for two may name one output.
        def output(source: Path) -> bytes:
            own = scratch / f"{source.parent.name}-{source.stem}"
            own.mkdir()
            return diag_output(compiler, source, own)

        with ThreadPoolExecutor(AT_ONCE) as pool:
            outputs = list(pool.map(output, inputs))
        for source, got in zip(inputs, outputs):
            golden = source.parent / "reference" / f"{source.stem}.diag"
            if action == "bless":
                if BAD_LOCATION in got:
                    failures += 1
                    print(f"FAIL {source.relative_to(ROOT)}: not blessed\n{got.decode(errors='replace')}")
                    continue
                golden.parent.mkdir(exist_ok=True)
                golden.write_bytes(got)
                print(f"blessed {golden.relative_to(ROOT)}")
                continue
            if not golden.is_file():
                failures += 1
                print(f"FAIL {source.relative_to(ROOT)}: no golden; run `oracle.py diag bless`")
                continue
            want = golden.read_bytes()
            if got == want:
                print(f"ok   {source.relative_to(ROOT)}")
                continue
            failures += 1
            print(f"FAIL {source.relative_to(ROOT)}: {first_difference(want, got)}")
            print("  got:\n" + "\n".join("    " + line for line in got.decode(errors="replace").splitlines()[:60]))
    if action == "gate":
        print(f"diag {which}: {len(inputs) - failures} passed, {failures} failed")
    return 1 if failures else 0


def default_compiler() -> str:
    return os.environ.get("COIL") or str(ROOT / "build" / "bin" / "coil")


def main() -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(line_buffering=True)
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="action", required=True)
    command = sub.add_parser("corpus")
    command.add_argument("lane", choices=(*LANES, "bless"))
    command.add_argument("--all", action="store_true", help="every program, not only the lane's own")
    command.add_argument("--only", action="append", help="one program by stem (repeatable)")
    command.add_argument("--compiler", default=default_compiler())
    command = sub.add_parser("diag")
    command.add_argument("operation", choices=("gate", "bless"))
    command.add_argument("set", choices=(*DIAG_SETS, "all"), nargs="?", default="all")
    command.add_argument("--only", action="append", help="one input by stem (repeatable)")
    command.add_argument("--compiler", default=default_compiler())
    args = parser.parse_args()
    os.chdir(ROOT)
    compiler = str(Path(args.compiler).resolve()) if os.sep in args.compiler else args.compiler
    if args.action == "corpus":
        if args.lane == "bless":
            return bless(compiler, args.only)
        return corpus(compiler, args.lane, args.all, args.only)
    return diag(compiler, args.operation, args.set, args.only)


if __name__ == "__main__":
    raise SystemExit(main())
