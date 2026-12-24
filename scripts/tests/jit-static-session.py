#!/usr/bin/env python3
"""The coil.jit session API: retained environments, lifetime, policy and projects.

    jit-static-session.py [COMPILER] [--jit=llvm|native]        (default: $COIL)

Each fixture in tests/jit/ is an SDK host program whose `main` returns 0 on
success. They are grouped into a few host programs, each of which imports its
group's fixtures as modules and calls their `main`s in turn, so the suite pays
for eight links of the coil.jit unit rather than sixty. A host prints `== NAME`
to stderr before each fixture, so a crash names the fixture it happened in.

The unit comes from COIL_TEST_JIT_UNIT (CI passes the installed
toolchain's warmed one); without it this builds one, which compiles
the whole compiler.

`--jit=native` builds the unit and every host with coil.jit's native-only
implementation: no LLVM is linked, every session publishes through the native backend (as
Mach-O on macOS, as ELF on Linux), and the fixture that exercises the LLVM
backend is left out.
"""
from __future__ import annotations

import os
import shlex
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FIXTURES = ROOT / "tests" / "jit"
sys.path.insert(0, str(Path(__file__).resolve().parent))
import cleanup_on_signal  # noqa: E402
import limits  # noqa: E402
cleanup_on_signal.install()

ARGS = [arg for arg in sys.argv[1:] if not arg.startswith("--jit=")]
JIT = next((arg.split("=", 1)[1] for arg in sys.argv[1:] if arg.startswith("--jit=")), "llvm")
if JIT not in ("llvm", "native"):
    raise SystemExit(f"--jit must be llvm or native, not {JIT}")
raw_compiler = ARGS[0] if ARGS else os.environ.get("COIL")
if not raw_compiler:
    raise SystemExit("usage: jit-static-session.py COMPILER [--jit=llvm|native] (or set $COIL)")
COMPILER = Path(raw_compiler).resolve()
TOOLCHAIN_ENV = os.environ.copy()
TOOLCHAIN_ENV.pop("COIL_NAMESPACE_ROOTS", None)

# Groups of fixtures that share one host process. Order matters only in
# "lifetime": scratch_footprint measures the process footprint after its first
# compile, so it runs before any other session exists.
GROUPS: dict[str, list[str]] = {
    "lifetime": ["scratch_footprint", "static_lifetime", "generation_tokens",
                 "retire_declarations", "retire_definitions", "session_free",
                 "shared_prelude", "retained_code_state"],
    "sessions": ["static_session", "static_policy", "static_dynamic", "static_isolation",
                 "single_form_proof", "retained_declarations",
                 "deferred_publication", "repair_diagnostics", "redefined_signature",
                 "qualified_names", "session_imports", "session_import_meta",
                 "import_tolerant_helper"],
    "replacement": ["repl_policy", "repl_reclaim", "repl_second_submission", "repl_inline_edit",
                    "repl_impl_replace", "const_across_submissions", "repl_const_eval", "compile_cancel",
                    "const_generic_trait_method", "generic_replacement", "defalias_rebind",
                    "before_expand_const_replacement", "before_expand_sum_replacement",
                    "entry_compile_time_code", "variant_names", "export_apart"],
    "environment": ["deep_source", "env_values", "dependency_facts", "host_environment", "meta_pipeline",
                    "meta_accepted_impl",
                    "meta_generator_later", "frontend_policy", "llvm_backend",
                    "cimport_header_change"],
    # Run with the project below as the working directory.
    "project": ["repl_import_var", "project_context", "project_free", "defalias_imports"],
    # Run in a project with a prebuilt dependency.
    "prebuilt-project": ["project_prebuilt"],
    # Run in a project whose reader shares statics with the program.
    "reader-project": ["reader_statics", "session_outlived", "session_released"],
    # Run in a directory whose Coil.toml has an unknown key.
    "broken-project": ["project_manifest_error"],
    # Run with the scratch directory as the namespace root, for its source providers.
    "providers": ["static_no_replay", "static_reader", "designated_entry_revisions"],
    # COIL_META_MAIN=1 changes how every compile in the process runs metaprograms.
    "meta-main": ["meta_main"],
}
# Fixtures whose main takes (argc argv): the host passes its own through.
TAKES_ARGV = {"static_no_replay", "project_prebuilt"}
# The import a session in this fixture submits resolves through tests/jit.
SESSION_ROOTS = {"sessions": str(FIXTURES)}


def run(*args, env=None, cwd=ROOT, cpu=900):
    result = limits.run(args, cwd=cwd, cpu=cpu, env=env or TOOLCHAIN_ENV)
    assert result.returncode == 0, (args, result.returncode, result.stdout[-4000:], result.stderr[-4000:])
    return result


def module_name(fixture: str) -> str:
    first = (FIXTURES / f"{fixture}.coil").read_text().split("(module ", 1)
    assert len(first) == 2, f"tests/jit/{fixture}.coil has no (module …)"
    return first[1].split(")", 1)[0].strip()


def host_source(group: str, fixtures: list[str]) -> str:
    argv = any(f in TAKES_ARGV for f in fixtures)
    lines = [f"(module jit-host.{group})"]
    lines += [f'(import "{module_name(f)}" :as f{i})' for i, f in enumerate(fixtures)]
    lines.append("(defn report [(name (slice u8)) (status i64)] (-> i64)")
    lines.append('  (if (= status 0) (do (println "PASS: {}" name) 0)')
    lines.append('      (do (println "FAIL: {} returned {}" name status) 1)))')
    lines.append("(defn main [(argc i32) (argv (ptr (ptr i8)))] (-> i64)" if argv
                 else "(defn main [] (-> i64)")
    lines.append("  (let [(mut failed) 0]")
    for i, fixture in enumerate(fixtures):
        # A fixture's main may return any integer width.
        call = f"(cast i64 (f{i}/main argc argv))" if fixture in TAKES_ARGV else f"(cast i64 (f{i}/main))"
        lines.append(f'    (eprintln "== {fixture}")')
        lines.append(f'    (set! failed (+ failed (report "{fixture}" {call})))')
    lines.append("    failed))")
    return "\n".join(lines) + "\n"


def terminal_repl_checks(project: Path) -> None:
    terminal = limits.run([COMPILER, "repl"], cwd=project,
        input=":load project-dependency.values\n(answer)\n:quit\n", cpu=300, env=TOOLCHAIN_ENV)
    assert terminal.returncode == 0, (terminal.returncode, terminal.stdout, terminal.stderr)
    assert "42" in terminal.stdout, (terminal.stdout, terminal.stderr)
    print("PASS: terminal REPL uses the current project manifest", flush=True)
    if sys.platform == "darwin":
        app = limits.run([COMPILER, "repl", "--app", "project-host.app"],
            cwd=project, input=":run\n", cpu=300, env=TOOLCHAIN_ENV)
        assert app.returncode == 0, (app.returncode, app.stdout, app.stderr)
        assert "Type :run" in app.stdout, (app.stdout, app.stderr)
        print("PASS: project app REPL compiles and launches in one JIT session", flush=True)


def make_project(work: Path) -> Path:
    project = work / "project"
    dep = project / "dependency"
    (dep / "src").mkdir(parents=True)
    (project / "src").mkdir()
    (project / "Coil.toml").write_text(
        '[package]\nname = "project-host"\nsource-roots = ["src"]\n'
        '[dependencies]\nproject-dependency = { path = "dependency" }\n')
    (dep / "Coil.toml").write_text('[package]\nname = "project-dependency"\nsource-roots = ["src"]\n')
    (dep / "src/values.coil").write_text('(module project-dependency.values)\n(defn answer [] (-> i64) 42)\n')
    (project / "src/app.coil").write_text(
        '(module project-host.app)\n(export repl-launch redraw repl-stop)\n'
        '(defn repl-launch [] (-> i64) 0)\n(defn redraw [] (-> i64) 0)\n(defn repl-stop [] (-> i64) 0)\n')
    (dep / "src/live_color.coil").write_text(
        '(module project-dependency.live-color)\n(import "coil.repl")\n(export value)\n'
        '(defn value [] (-> i64) 41)\n(defn __repl_vars [] (-> Code) (coil.repl/var-module))\n')
    (project / "src/aot.coil").write_text(
        '(module project-host.aot)\n(import "project-dependency.live-color" :as color)\n'
        '(defn main [] (-> i64) (- (color/value) 41))\n')
    # Rebinding an alias in a module loaded from disk reaches `:as` and `:use`
    # importers without changing their import declarations.
    (dep / "src/shapes.coil").write_text(
        '(module project-dependency.shapes)\n(defstruct P-v1 [(x i64)])\n(defalias P P-v1)\n'
        '(defn get-v1 [(p P)] (-> i64) (.x p))\n(defalias get get-v1)\n')
    (project / "src/user.coil").write_text(
        '(module project-host.user)\n(import "project-dependency.shapes" :as shapes)\n'
        '(import "project-dependency.shapes" :use [P])\n(defn old [] (-> i64) (shapes/get (P :x 41)))\n')
    return project


def make_prebuilt_project(work: Path) -> Path:
    project = work / "prebuilt-project"
    ready = work / "ready"
    project.mkdir()
    (ready / "src").mkdir(parents=True)
    (project / "Coil.toml").write_text(
        '[package]\nname = "prebuilt-host"\n[dependencies]\nready = { path = "../ready", prebuilt = true }\n')
    (ready / "Coil.toml").write_text('[package]\nname = "ready"\nentry = "src/values.coil"\n')
    (ready / "src/values.coil").write_text(
        '(module ready.values)\n(export answer)\n(defn answer [] (-> i64) 42)\n')
    return project


def make_reader_project(work: Path) -> Path:
    """A project whose .tal files are read by a reader that shares a static, a def,
    thread-local storage and coil.fs with the program, asks for files on several threads
    at once, and has statics of its own."""
    project = work / "reader-project"
    (project / "src").mkdir(parents=True)
    (project / "Coil.toml").write_text(
        '[package]\nname = "tallies"\nsource-roots = ["src"]\n\n[readers]\n".tal" = "tallies.read/reader"\n".late" = "tallies.late-read/reader"\n')
    (project / "src/shared.coil").write_text(
        '(module tallies.shared)\n(import "coil.primitive" :as primitive)\n(import "coil.cc" :as cc)\n'
        '(export tally mine ask said? say-how begins-at)\n'
        '(defn tally [] (-> (ptr i64)) (primitive/alloc-static i64))\n'
        '(defn mine [] (-> (ptr i64)) (primitive/alloc-thread-local i64))\n'
        '(defn mine-now :cc (cc/NativeCc::Tail) [(n i64)] (-> i64) (* n (load (mine))))\n'
        '(defn ask [] (-> (ptr (fnptr (cc/NativeCc::Tail) [i64] i64))) (primitive/alloc-static (fnptr (cc/NativeCc::Tail) [i64] i64)))\n'
        '(defn said? [] (-> (ptr bool)) (primitive/alloc-static bool))\n'
        '(defn say-how [] (-> i64) (store! (ask) (primitive/fnptr-of mine-now)) (store! (said?) true) 0)\n'
        '(def begins-at i64 1000)\n')
    (project / "src/read.coil").write_text('''(module tallies.read)
(import "coil.primitive" :as primitive)
(import "coil.alloc" :use [malloc-allocator box!])
(import "coil.cc" :as cc)
(import "coil.fs" :as fs)
(import "coil.meta" :as meta)
(import "coil.readers" :as readers)
(import "coil.thread" :use [Thread])
(import "tallies.shared" :as shared)

(defn look :cc (cc/NativeCc::C) [(found (ptr i8))] (-> (ptr i8))
  (for [_ (range 0 50)]
    (match (fs/exists? (malloc-allocator) "no-such-file.tal")
      (Ok [there] (when (not there) (store! (primitive/cast (ptr i64) found) 1)))
      (Err [_] 0)))
  found)

(defn looked [] (-> i64)
  (let [threads (primitive/alloc-stack (array Thread 4))
        found (primitive/alloc-stack (array i64 4))
        (mut total) 0]
    (for [i (range 0 4)]
      (store! (primitive/index found i) 0)
      (Thread::spawn (primitive/index threads i) (primitive/fnptr-of look) (primitive/cast (ptr i8) (primitive/index found i))))
    (for [i (range 0 4)]
      (Thread::join (primitive/index threads i))
      (set! total (+ total (load (primitive/index found i)))))
    total))

; What it keeps from file to file: how many it read, and of those how many for the
; compile, a session's submission, that it read the last for. In memory of its own.
(defstruct Kept [(files i64) (build i64) (within i64)])
(defn kept [] (-> (ptr Kept))
  (let [cell (primitive/alloc-static (ptr Kept))]
    (when (= (primitive/cast i64 (load cell)) 0)
      (store! cell (box! (malloc-allocator) Kept (Kept :files 0 :build 0 :within 0))))
    (load cell)))

; The thread-local the program has, as the program finds it on this thread, which is not
; the program's own, once this has set the one it has itself; 0 before the program says
; how to ask. Asked a thousand times, by a pointer under (Tail): the reader's library and
; the program agree on what a call leaves on the stack.
(defn asked [] (-> i64)
  (if (load (shared/said?))
      (let [(mut total) 0 f (load (shared/ask))]
        (store! (shared/mine) 2)
        (for [i (range 0 1000)] (set! total (+ total (primitive/call-ptr f i))))
        (/ total 499500))
      0))

; What the file defines says the tally it found, which it then adds one to.
(defstruct Tal [])
(impl readers/Reader Tal
  (read [(self Tal) (input readers/Input)] (-> readers/Read)
    (let [k (kept) build (meta/read-context-build (.context input))]
      (when (!= build (.build k)) (set! (.build k) build) (set! (.within k) 0))
      (set! (.files k) (+ (.files k) 1))
      (set! (.within k) (+ (.within k) 1))
      (let [found (+ shared/begins-at (+ (* 10 (load (shared/tally))) (looked)))
            n (+ (* 100000 (.files k)) (+ (* 10000 (asked)) found))
            name (primitive/datum->syntax (.context input) "total")
            files (primitive/datum->syntax (.context input) "within")
            within (.within k)]
        (store! (shared/tally) (+ (load (shared/tally)) 1))
        (readers/read-all input `(do (defn ~name [] (-> i64) ~n) (defn ~files [] (-> i64) ~within)))))))
(const reader (Tal))
''')
    for name in ("a", "b", "c"):
        (project / f"src/{name}.tal").write_text("")
    # What outlives the session that ran it (tests/jit/session_outlived.coil): a thread,
    # started by a reader or by a function a constant calls, that adds to the static the
    # program has, until told to stop; and a function that runs as the process ends, which
    # ends it with 9 unless the static is still 77. The rest leaves no address in truth,
    # but does what may, as far as the compiler can tell.
    (project / "src/late.coil").write_text('''(module tallies.late)
(import "coil.primitive" :as primitive)
(import "coil.alloc" :use [malloc-allocator box!])
(import "coil.cc" :as cc)
(import "coil.os" :as os)
(import "coil.thread" :use [Thread])
(import "tallies.shared" :as shared)
(extern usleep :cc (cc/NativeCc::C) [u32] (-> i32))
(extern atexit :cc (cc/NativeCc::C) [(fnptr (cc/NativeCc::C) [] void)] (-> i32))
(extern _exit :cc (cc/NativeCc::C) [i32] (-> void))

(defn at-end :cc (cc/NativeCc::C) [] (-> void) (if (= (load (shared/tally)) 77) (do) (_exit 9)))
(defn end-later [] (-> i64) (atexit (primitive/fnptr-of at-end)) 7)
(extern __cxa_atexit :cc (cc/NativeCc::C) [(fnptr (cc/NativeCc::C) [(ptr i8)] void) (ptr i8) (ptr i8)] (-> i32))
(defn at-end-of :cc (cc/NativeCc::C) [(nothing (ptr i8))] (-> void) (at-end))
(defn end-later-as-c++ [] (-> i64)
  (__cxa_atexit (primitive/fnptr-of at-end-of) (primitive/cast (ptr i8) 0) (primitive/cast (ptr i8) 0))
  7)
; Where the process keeps an address: its environment, and what a C function returns.
(extern localeconv :cc (cc/NativeCc::C) [] (-> (ptr (ptr i8))))
(defn leave-at [(at (ptr (ptr i64)))] (-> i64)
  (let [was (load at)] (store! at (shared/tally)) (store! at was) 7))
(defn leave-in-environment [] (-> i64) (leave-at (primitive/cast (ptr (ptr i64)) (os/environment))))
(defn leave-in-result [] (-> i64) (leave-at (primitive/cast (ptr (ptr i64)) (localeconv))))
; A C function that is not known is given one in parts for all that its declaration says,
; or as of another type; and an address is a step from 1.
(extern dup2 :cc (cc/NativeCc::C) [i32 i32] (-> i32))
(defn leave-in-parts [] (-> i64) (dup2 -1 -1) (+ 7 (* 0 (load (shared/tally)))))
(defn leave-as-number [] (-> i64)
  (primitive/call-ptr (primitive/cast (fnptr (cc/NativeCc::C) [(ptr i8)] i32) (primitive/fnptr-of usleep)) (primitive/cast (ptr i8) 0))
  (+ 7 (* 0 (load (shared/tally)))))
(defn leave-by-step [] (-> i64)
  (primitive/cast i64 (primitive/index (primitive/cast (ptr i8) 1) (load (shared/tally))))
  7)
(defn add :cc (cc/NativeCc::C) [(nothing (ptr i8))] (-> (ptr i8))
  (do (while (>= (load (shared/tally)) 0)
        (store! (shared/tally) (+ (load (shared/tally)) 1))
        (usleep 1000)
        0))
  nothing)
(defn start [] (-> i64)
  (Thread::spawn (box! (malloc-allocator) Thread (zeroed Thread)) (primitive/fnptr-of add) (primitive/cast (ptr i8) 0))
  7)
''')
    (project / "src/late-read.coil").write_text('''(module tallies.late-read)
(import "coil.primitive" :as primitive)
(import "coil.readers" :as readers)
(import "tallies.late" :as late)
(defstruct Late [])
(impl readers/Reader Late
  (read [(self Late) (input readers/Input)] (-> readers/Read)
    (let [name (primitive/datum->syntax (.context input) "total") n (late/start)]
      (readers/read-all input `(do (defn ~name [] (-> i64) ~n))))))
(const reader (Late))
''')
    (project / "src/d.late").write_text("")
    # What a session that ends gives back though compile-time code read it, printed, and
    # looked for a file (tests/jit/session_released.coil).
    (project / "src/large.coil").write_text('''(module tallies.large)
(import "coil.primitive" :as primitive)
(defn table [] (-> (ptr (array i64 500000))) (primitive/alloc-static (array i64 500000)))
(defn at [(i i64)] (-> (ptr i64)) (primitive/index (primitive/cast (ptr i64) (table)) i))
(defn fill [(n i64)] (-> i64) (for [i (range 0 500000)] (store! (at i) n)) 0)
(defn read-back [] (-> i64) (load (at 3)))
''')
    return project


def make_broken_project(work: Path) -> Path:
    project = work / "broken-project"
    project.mkdir()
    (project / "Coil.toml").write_text('[package]\nname = "broken"\nentrypoint = "main.coil"\n')
    return project


def broken_manifest_checks(project: Path) -> None:
    terminal = limits.run([COMPILER, "repl"], cwd=project, input=":quit\n", cpu=300, env=TOOLCHAIN_ENV)
    assert terminal.returncode == 1, (terminal.returncode, terminal.stdout, terminal.stderr)
    assert "error: Coil.toml:3: unknown key 'entrypoint'" in terminal.stderr, (terminal.stdout, terminal.stderr)
    print("PASS: the terminal REPL reports a malformed manifest and exits 1", flush=True)


def make_providers(work: Path) -> Path:
    providers = work / "providers"
    providers.mkdir()
    (providers / "dependency.coil").write_text(
        '(module retained.dependency)\n(defstruct Point [(x i64)])\n'
        '(defn point [] (-> Point) (Point :x 42))\n')
    (providers / "provider.coil").write_text(
        '(module retained.provider)\n(import "coil.primitive" :as p)\n'
        '(defn read-source [(context Code)] (-> Code)\n'
        '  (p/code-read (p/code-str (p/code-nth context 2)) context))\n')
    (providers / "entry_provider2.coil").write_text('''(module entry.provider2)
(import "coil.primitive" :as p)
(import "coil.slice" :use [subslice])

;; Each submission is one `(defn NAME …)`. It gets a fresh identity that is not
;; retained after publication, NAME is bound to it, and the submission supplies
;; its own entry.
(defn read-source [(context Code)] (-> Code)
  (let [path (p/code-str (p/code-nth context 1))
        digits (subslice path 5 (- (len path) 1))
        entry (p/syntax->datum (p/code-symbol `__coil_session_entry_s digits))
        read (p/code-read (p/code-str (p/code-nth context 2)) context)
        f (if (and (p/code-list? read) (= (get read 0) `do)) (get read 1) read)
        name (get f 1)
        version (p/syntax->datum (p/code-symbol name (p/code-str (p/code-symbol `_v digits))))
        ; A session calls the entry as C does, so one under (Tail) is refused.
        convention (if (= (p/code-str name) "under-tail") `(:cc (coil.cc.NativeCc::Tail)) `())
        (mut rest) (p/code-list-new)]
    (for [i (range 2 (len f))] (push! (mut rest) (get f i)))
    `(do (defn ~version ~@(p/code-list-done (load rest)))
         (defalias ~name ~version)
         (defn ~entry ~@convention [] (-> i64) 0))))
''')
    return providers


def main() -> None:
    started = time.monotonic()
    with tempfile.TemporaryDirectory(prefix="coil-jit-sessions-", dir=os.environ.get("COIL_TEST_SCRATCH")) as raw:
        work = Path(raw)
        # SDK sessions using the default "coil" toolchain must initialize from the
        # compiler under test and its library, not an unrelated installation.
        toolbin = work / "bin"
        toolbin.mkdir()
        # A symlink, not a wrapper script: the SDK finds the library from where
        # the `coil` it resolves on PATH really lives.
        (toolbin / "coil").symlink_to(COMPILER)
        TOOLCHAIN_ENV["PATH"] = str(toolbin) + os.pathsep + os.environ["PATH"]

        # the warmed unit is the default implementation's; another builds its own
        given = os.environ.get("COIL_TEST_JIT_UNIT") if JIT == "llvm" else None
        unit = Path(given) if given else work / "sdk"
        if not given:
            # from the compiler's own library: an installed toolchain ships the
            # SDK's package beside it, and a checkout's compiler has the
            # checkout's; built in that package, whose readers read the
            # compiler's languages, as dev.py's warm_jit_units builds it
            shipped = COMPILER.parent.parent / "lib/coil/compiler"
            sdk = shipped if (shipped / "src/jit-api.loom").exists() else ROOT / "src/compiler"
            run(COMPILER, "build-unit", "src/jit-api.loom", "-o", unit.resolve(),
                "--backend", "llvm", f"--jit={JIT}", "-O3", "--quiet", cwd=sdk, cpu=1800)
        # The unit depends on the compiler and library files it read, each recorded
        # by its library-relative name so a copied or moved toolchain keeps the unit.
        sources = (unit / "unit.sources").read_text()
        recorded = {line.split(" ", 1)[1] for line in sources.splitlines() if " " in line}
        for name in ("compiler/src/check.loom", "compiler/src/load.loom", "stdlib/var.coil"):
            assert name in recorded, (name, sources)
        # Hosts are a few lines around calls into the -O3 unit, which does all the
        # JIT work, so they are built at -O0.
        flags = ["--unit", unit, "--backend", "llvm", f"--jit={JIT}", "-O0"]
        if sys.platform.startswith("linux") and JIT == "llvm":
            for flag in shlex.split(run(os.environ.get("LLVM_CONFIG", "llvm-config"),
                                       "--ldflags", "--libs", "--system-libs").stdout):
                flags += ["--link-flag", flag]
        build_env = dict(TOOLCHAIN_ENV, COIL_NAMESPACE_ROOTS=str(FIXTURES))

        project = make_project(work)
        reader_project = make_reader_project(work)
        broken = make_broken_project(work)
        prebuilt = make_prebuilt_project(work)
        providers = make_providers(work)
        terminal_repl_checks(project)
        broken_manifest_checks(broken)
        # A module that opts into the REPL's Var lowering builds ahead of time too.
        aot_binary = work / "repl-var-module-aot"
        run(COMPILER, "build", project / "src/aot.coil", "-o", aot_binary, *flags, cwd=project)
        run(aot_binary, cwd=project)
        print("PASS: an AOT build of a module using REPL Var lowering", flush=True)

        failures = []
        for group, fixtures in GROUPS.items():
            if sys.platform != "darwin":
                fixtures = [f for f in fixtures if f != "scratch_footprint"]
            if JIT == "native":
                fixtures = [f for f in fixtures if f != "llvm_backend"]
            source = work / f"host_{group.replace('-', '_')}.coil"
            source.write_text(host_source(group, fixtures))
            binary = work / f"host-{group}"
            begin = time.monotonic()
            run(COMPILER, "build", source, "-o", binary, *flags, env=build_env)
            built = time.monotonic() - begin
            env, cwd, args = dict(TOOLCHAIN_ENV), ROOT, []
            if group in SESSION_ROOTS:
                env["COIL_NAMESPACE_ROOTS"] = SESSION_ROOTS[group]
            if group == "project":
                cwd = project
            if group == "reader-project":
                cwd = reader_project
            if group == "prebuilt-project":
                cwd = prebuilt
            if group == "broken-project":
                cwd = broken
            if group == "providers":
                env["COIL_NAMESPACE_ROOTS"] = str(providers)
                args = [providers / "dependency.coil"]
            if group == "meta-main":
                env["COIL_META_MAIN"] = "1"
            result = limits.run([binary, *args], cwd=cwd, env=env, cpu=1200)
            print(result.stdout, end="", flush=True)
            ran = time.monotonic() - begin - built
            if result.returncode != 0:
                last = [line for line in result.stderr.splitlines() if line.startswith("== ")]
                failures.append(group)
                print(f"FAIL: host {group} exited {result.returncode}"
                      f" (last fixture started: {last[-1][3:] if last else 'none'})\n"
                      + result.stderr[-3000:], flush=True)
            print(f"   host {group}: {len(fixtures)} fixtures, build {built:.1f}s, run {ran:.1f}s", flush=True)
            if group == "providers" and (providers / "dependency.coil").exists():
                failures.append("static_no_replay did not remove its input")

        # Public SDK source graph: discovery follows module identity, the prebuilt
        # ABI stays opaque, read failures keep their diagnostics.
        graph = work / "graph-test"
        run(COMPILER, "build", FIXTURES / "source_graph.coil", "-o", graph, *flags)
        consumer = work / "consumer"
        consumer.mkdir()
        entry = consumer / "entry.coil"
        dependency = consumer / "arbitrary-file-name.coil"
        # It imports coil.jit, which the toolchain's unit serves, as in a build:
        # the SDK's sources are not the program's, and are not read.
        entry.write_text('(module graph.entry)\n(import "coil.jit" :as jit)\n'
                         '(import "graph.dependency" :as dep)\n'
                         '(defn main [] (-> i64) (dep/value))\n')
        dependency.write_text('(module graph.dependency)\n(defn value [] (-> i64) 42)\n')
        graph_env = dict(TOOLCHAIN_ENV, COIL_NAMESPACE_ROOTS=str(consumer))
        run(graph, entry, cwd=Path("/"), env=graph_env)
        dependency.write_text('(module graph.dependency)\n(defn value [\n')
        run(graph, entry, "invalid", cwd=Path("/"), env=graph_env)
        run(graph, consumer / "missing.coil", "invalid", cwd=Path("/"), env=graph_env)
        print("PASS: SDK source graph follows module identity and keeps read diagnostics", flush=True)

        # A program built with --emit-state is a session's first submission: it
        # gives the saved state to a session of its own, which continues from it.
        adopted, state = work / "adopted-state", work / "adopted.state"
        run(COMPILER, "build", FIXTURES / "adopted_state.coil", "-o", adopted,
            "--emit-state", state, *flags)
        # Freed memory is overwritten (macOS and glibc each have a switch), so a
        # state that still points into storage an earlier state owned is found.
        scribbled = dict(TOOLCHAIN_ENV, MallocScribble="1", MallocPreScribble="1",
                         MALLOC_PERTURB_="85")
        run(adopted, state, env=scribbled)
        if JIT == "llvm":
            run(adopted, state, "llvm", env=scribbled)
        # the state of another build of the same source is another program's
        other, other_state = work / "adopted-state-2", work / "adopted-2.state"
        run(COMPILER, "build", FIXTURES / "adopted_state.coil", "-o", other,
            "--emit-state", other_state, *flags)
        run(adopted, other_state, "foreign")
        print("PASS: a program's session adopts the state the program was built with", flush=True)

        # A state finds a namespace where its build's loader did: in the roots
        # the build scanned, under its configuration. The program runs from
        # another directory with no project environment, and finds a module file
        # written into its project after the build.
        ns_project = work / "ns-project"
        ns_project.mkdir()
        (ns_project / "app.coil").write_text((FIXTURES / "namespace_file.coil").read_text())
        ns_binary, ns_state = work / "ns-app", work / "ns-app.state"
        run(COMPILER, "build", ns_project / "app.coil", "-o", ns_binary,
            "--emit-state", ns_state, *flags,
            env=dict(TOOLCHAIN_ENV, COIL_NAMESPACE_ROOTS=str(ns_project)))
        helper = ns_project / "helper.coil"
        helper.write_text("(module ns.helper)\n(defn value [] (-> i64) 1)\n")
        run(ns_binary, ns_state, helper.resolve(), cwd=Path("/"))
        print("PASS: a program's state finds a module file added under its build's roots", flush=True)

        # The demo in src/examples/jit_expose: a metaprogram hands an application to a
        # session, which type checks new code against it. Its output is its contract.
        demo = work / "jit-expose-demo"
        run(COMPILER, "build", ROOT / "src/examples/jit_expose/demo.coil", "-o", demo, *flags,
            env=dict(TOOLCHAIN_ENV, COIL_NAMESPACE_ROOTS="src/examples"))
        out = run(demo).stdout
        for line in ("status 0", "calls = 1", "expects a reference to example.jit-expose.app.Point, got i64",
                     "call to undefined function 'no-such-function'", "the program reads 41"):
            assert line in out, (line, out)
        print("PASS: jit_expose demo", flush=True)

    if failures:
        raise SystemExit(f"jit sessions: FAILED ({', '.join(failures)}) in {time.monotonic() - started:.1f}s")
    print(f"jit sessions: passed in {time.monotonic() - started:.1f}s")


if __name__ == "__main__":
    main()
