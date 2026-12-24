# Agent guide to this repo

## Stopping points and delivery

Run simple checks locally while iterating. Avoid repeated pushes just to run
those checks in CI. Once you're confident in the change and expect most
checks to pass, push to main and let CI run its jobs. None of its checks is a
step you owe before a push, and work is not unfinished
because one has not run locally. Watch the CI run of what you pushed, and fix
what it finds.

Whenever a problem is solved, or work reaches a stopping point with changes in
this repository, install the resulting Coil toolchain globally, commit the
changes, and push the commit. Do not leave completed or stopping-point work only
in the working tree.

If work is still incomplete when stopping, explicitly tell the user whether the
current changes have been installed globally, committed, and pushed. Report each
of those three states separately; never leave their status implicit.

**Writing Coil? Run `coil guide`** (or read [`docs/reference/LANGUAGE_GUIDE.md`](docs/reference/LANGUAGE_GUIDE.md)).
It's an example-first language reference, and its `Gotchas` section lists what
trips agents up (float `=` is IEEE, so NaN ≠ NaN; no unary minus; `if` branches
must share a type; `primitive/` needs an import). Read it before writing Coil.

## The compiler: where a change goes

The compiler is written in languages of its own (the rewrite, merged into this
repository; [docs/rewrite/README.md](docs/rewrite/README.md) says how to build,
install and test it, [docs/rewrite/DESIGN.md](docs/rewrite/DESIGN.md) why it
is shaped as it is, [docs/rewrite/handoff.md](docs/rewrite/handoff.md) what
has been measured). It is the package `src/compiler`, a package of its own
beside the workspace (whose member modules would be named `coil.<member>.*`):
its `Coil.toml`, its sources in `src/compiler/src/` (`.loom`, `.logic`,
`.judge`, `.prims`, `.syntax`, `.pretty`, `.object`, `.dwarf`, ...) and the
languages' compilers in `src/compiler/dsls/`, beside the prelude
(`src/compiler/prelude.coil`). `src/stdlib` and the rest of `src/` are the library, examples and tools, as
before; the native backend is a repository of its own (below).

- Put every decision about the behavior of Coil in `src/compiler/src/`, expressed in one of
  those languages: the entry point, command behavior, package loading, reader
  dispatch, scope, macro expansion, type checking, specialization,
  diagnostics, lowering, backend selection and phase order. A contributor
  reading `src/compiler/src/` should be able to explain why the compiler accepts, rejects
  or emits something. A rule a language cannot express is a reason to extend
  the language (in `src/compiler/dsls/`), not to hardcode it in Loom or in a reader.
- `.loom` is the glue between rules; a judgment, a relation or a rewrite goes
  in the language for it.
- `coil build` builds the compiler through Coil's readers and metaprograms
  (Coil.toml's `[readers]` and `[modules]`): no generator, no generated
  checkout, no Python in the build.
- Check a change through the built compiler on real Coil input, accepted and
  refused, with source locations: `tests/corpus` and `tests/diag` are where
  such cases go.

## Live code: the JIT produces code, nothing else

The compiler and the JIT never replace code. They compile forms against what is
already accepted and expose mechanism: dependency queries (what depends on
what, what is now dead), `Var` cells, `defalias`, the retire forms, session
state, addresses, allocation and release of code. Defining a name twice is an
error to the compiler, in a session as anywhere else.

Replacing running code is a policy, and a policy lives in a metaprogram.
`coil.repl` is the stock one: a transform that publishes each REPL `defn`
through a `Var` and `set`s it when a definition with the same signature is
submitted again. `coil repl` uses it.

- Never add replacement, migration or rebinding to the compiler or the JIT.
- `coil.repl`'s policy is deliberately limited. A report asking it, or the JIT,
  to handle more kinds of edits (a changed signature, an added or removed
  parameter, a retyped global, a migrated value, deleting a definition) is
  **not a bug**. Do not fix it, file it, or review it toward a merge; close a
  pull request that adds such behaviour.
- A crash, wrong output or missing diagnostic in what the JIT or `coil.repl`
  already supports is an ordinary bug.

## Bug reports

Record every bug discovered while working in this repository in the `coil-bugs`
pad. This section defines the required report format.

**The pad holds open bugs only.** When you fix a bug, delete its cell
(`pad rm -n coil-bugs <id>`) as part of delivering the fix. Do not retitle it
FIXED or RESOLVED, or append an "update", and leave it there; the commit message
is the record. A cell that turns out not to be a bug is deleted too.

Give each report its own descriptive Markdown title and put the report's supporting
information inside an HTML `<details>` block. Include enough information to
reproduce and investigate the problem: observed behavior, expected behavior,
reproduction steps or command, relevant output, and affected files when known.
Use this format:

```markdown
### Short, specific bug title

<details>
<summary>Details</summary>

- **Observed:** What happened.
- **Expected:** What should have happened.
- **Reproduction:** The smallest reliable reproduction or command.
- **Relevant output:** The exact diagnostic or other useful evidence.
- **Affected files:** Known files or components, if any.

</details>
```

## Build & test

- `coil build file.coil -o out` / `coil run file.coil` — single file.
- `coil guide` — print the language guide.
- ⚠ **For a sanitizer build the compiler takes its C driver from `llvm-config
  --bindir`, not `PATH`, and `CC=` does not override it. `COIL_CC` and
  `LLVM_CONFIG` do.** `COIL_CC` replaces the driver outright; `LLVM_CONFIG` picks
  which `llvm-config` names the bindir. Ordinary (non-sanitizer) builds just use
  `cc`.
  Two different things produce the same `cannot find …/libclang_rt.asan.a`:
  - **A shadowing `llvm-config`** (a hand-built `/usr/local/bin/llvm-config` beats
    apt's), so you link against a *different* clang's runtime, under a path naming
    an LLVM version you never chose. Diagnose with `llvm-config --bindir`: if that
    is not the LLVM you meant, the shadowing binary is the bug. Prefer fixing which
    one wins (rename the shadow, or `update-alternatives --set llvm-config`) over
    prepending to `PATH` at every call site.
  - **A clang with no compiler-rt beside it at all** — common for a hand-built
    clang, where the sibling apt/brew versions have runtimes and yours does not.
    Nothing about the toolchain is shadowed; that clang simply cannot link a
    sanitized binary. This is per-box and shows up only at sanitizer link time.
    Point `LLVM_CONFIG` (or `COIL_CC`) at a version that has the runtimes, or
    install compiler-rt for the one you built.
  If the driver cannot be *executed* at all you get a different message naming it
  — that used to be reported as `exit status: 127`, which read as a missing
  library rather than a missing binary.
- `coil doc file.coil --documented` — markdown for that module's `;;;`-documented definitions
  (a `;;` block directly above a definition is its doc; a single `;` is not).
- The compiler is **self-hosted** (written in Coil, in `src/compiler/`). Its tests
  are FAST, for iterating, and separate checks that CI runs after a push;
  `docs/reference/COMPILER_TESTS.md` describes them all.
  - **During iteration**, build a candidate after compiler edits with
    `python3 scripts/dev.py build candidate`. Run one relevant step with
    `python3 scripts/dev.py test fast --compiler build/bin/coil-candidate --only NAME`
    or use `--quick` for a short selection (aiming for 60 s).
  - **FAST** runs in CI. To run it locally, use
    `python3 scripts/dev.py test fast --compiler <candidate>`. It warns after
    5 minutes or when a process exceeds 1.5 GB. It never builds the compiler.
  - **Never run CI's other checks as a routine**: not before a push, not to finish
    a task, not on another machine instead. They are the steps of
    `.github/workflows/ci.yml`, the only list of them: JIT, installed toolchain,
    LLVM-free build, fuzzing, bare metal, memory. When CI fails
    in one, run that step's command by itself to find the cause. Do not make
    a script or a tier that runs them together.
  - **CI's jobs end after 30 minutes**, so some checks are not in it: the native
    backend's own tests (its own CI has them), whole programs and the C ABI as
    WebAssembly in full, the LLVM-free compiler's fixpoint and on a Mac all of it,
    and the coil.jit units of a program's own options. They run by hand on a Mac and
    on Linux **before a toolchain is installed for others**, never otherwise:
    "Before an install" in `docs/reference/COMPILER_TESTS.md`. A new check in CI
    takes another's place.
  - **The release**: `python3 scripts/dev.py build full` builds the fixpoint and
    installs. **Do not run it while diagnosing or iterating.**
- **Adding a test.** Do not add a test per fixed bug. Extend the end-to-end
  program that covers the area: a section of a `tests/corpus` program (rebless
  with `python3 scripts/oracle.py corpus bless --only NAME`), a case in a
  `tests/diag` file (`python3 scripts/oracle.py diag bless …`, then read the
  golden), a check in `scripts/tests/fast/cli.sh`, a deftest in a `tests/stdlib`
  suite. A check that builds the compiler, or needs an installed one, is a script
  of its own and a step of `.github/workflows/ci.yml`.
- **Never pin a line number of a file on disk in an expectation.** Reformatting
  or editing that file must not break the test. Name the source text and derive
  the line from it, as the `safety-traps` table in `cli.sh` and the `tests/diag`
  goldens do. A file that must stay unformatted is not named `*.coil`
  (`tests/cli/fmt/*_input.coil.in`).
- ⚠ **`build full` peaks near 10.3 GB of memory.** Compiling the compiler once
  costs about 5.2 GB (measured 2026-11-24: the largest single process of `build
  candidate`), and the fixpoint step in `scripts/compiler/rebootstrap.sh`
  deliberately emits the stage 2 and stage 3 objects at the same time, so two such
  compiles are live at once (10.27 GB for the whole process tree, install
  included). It was 5.33 GB on 2026-10-24, when one compile cost 2.7 GB. Of one
  compile's 3.5 GB of frontend memory, expansion holds 1.5 GB (0.6 GB then), the
  final check 1.3 GB (0.85 GB) and mono 0.46 GB (0.3 GB). Expansion keeps what
  each of its ten generations resolved (35 MB apiece) and what each of its three
  whole-program expansions made (210 MB apiece) until the compilation ends. The
  install step that follows (`build full` without
  `--no-install`, or `dev.py install`) warms the `coil.jit` unit with
  `coil build-unit jit_api.coil`, which compiles the whole compiler at -O3 in a
  single process; it stayed under that same peak. Do not run anything
  else heavy beside either, and give them a memory cap when you run them in the
  background. A candidate built by `build candidate` is heavier still per
  compile than the installed compiler (the all-namespaces check needs about 10 GB
  with a candidate and 3.3 GB with the installed one), so size parallel gates and
  searches accordingly. The causes inside a single compile are tracked in the
  `coil-bugs` pad: the self-build frontend re-parses and re-checks the expanded
  program, and expansion re-resolves it several times.
- **Changing expansion, resolution or checking without meaning to change meaning?**
  Build a reference compiler from the commit before your change and run
  `python3 scripts/tests/pipeline-differential.py <reference> <candidate> --jobs 1`.
  It compares `dump-checked` and `dump-mono` over the compiler, `src/examples`,
  `tests/corpus`, `tests/diag` and `tests/stdlib`; anything but `0 differ` is a
  behaviour change to explain. It is a manual pre-merge check, not a gate.
- ⚠ **Two ways a shell gate reports a result it never established.** Both were
  found live in shell gates since deleted, in checks that had been green
  or red for months without meaning anything:
  - **`grep -q` in a pipeline.** `grep -q` exits at its first match and closes the
    pipe; a producer still writing (`nm`, `find`, `objdump`) takes SIGPIPE, and
    under `set -o pipefail` the pipeline reports 141. Capture into a variable and
    match with `case`. The failure is loud in a positive check (`… && ok || bad`)
    and **silent in a negative one** (`… && bad || ok`), where "the pipe died"
    reads identically to "the thing is absent" — such a check can never fail.
  - **Absence tests with no haystack.** Before concluding a string is missing,
    prove the output exists: `coil build --emit llvm-ir` writes diagnostics to **stdout** and
    exits non-zero, so a failed build yields a few hundred bytes that trivially
    lack whatever you grepped for. Check the exit status, and sniff for something
    that must be present (e.g. `target datalayout`).

## Where things live

- `docs/reference/LANGUAGE_GUIDE.md` — the language reference. Tooling lives in the task
  guides beside it: `PROJECTS.md`, `TESTING.md`, `DEBUGGING.md`, `STATEFUL_JIT.md`,
  `WASM.md`. `coil guide` prints them as the compiler was built with them
  (`src/compiler/src/library.loom` includes each with `include-str`). Every
  ```` ```coil ```` example must pass `python3 scripts/docs/check-guide-examples.py
  --compiler <candidate> docs/reference/<FILE>.md`; run it after editing one.
- `src/stdlib/*.coil` — the standard library (the real API surface). It is not
  embedded in the compiler: compiler and library are one toolchain, installed
  together by `python3 scripts/dev.py install` into `<prefix>/bin/coil` +
  `<prefix>/lib/coil/stdlib`, and a compiler finds its library by walking up from
  its own location (then from the working directory, which is why a stage compiler
  in `/tmp` still uses this checkout). Compilation reports where it searched if the library is missing; there is no
  environment variable that redirects it. A file here is
  the library's module it declares, `coil.X`: the compiler reads the directory
  (`coil namespaces` lists it), so adding or renaming one needs no table.
- `src/tools/*.coil` — commands that are programs of their own. `coil NAME` runs the
  `coil-NAME` beside the running compiler, then on `PATH`, the way `git NAME` does; dev.py
  builds them beside every compiler it builds. They import only the standard library, so
  the code they share lives there: `coil.source.*` (the formatter and delimiter repair),
  `coil.project` (Coil.toml and a project's files) and `coil.path`.
- `src/examples/*.coil` — one idea each (`sums`, `hashmap`, `references`, `lisp`, …).
- Dialects (Scheme, Brainfuck), applications (clox, CHIP-8, Space Invaders, Wasm),
  and research transforms (GC dialects, httptap) live in the separate
  **coil-experiments** repository, not here. Anything that is a program written
  *in* Coil rather than part of the language belongs there — keeping them out is
  what stops them from being mistaken for the API surface. `src/examples/*.coil`
  is the exception: those are feature demos the language guide points at.
  **coil-experiments is out of scope.** It is a grab bag, not a consumer Coil
  must keep building: a change here never migrates, fixes or pushes it, even
  when the change breaks it. Work there only when explicitly asked.
- `src/compiler/` — the compiler itself. Entry points sit at its root (`main*.coil`,
  `driver.coil`, which dispatches commands, `jit_api.coil` for `coil.jit`, `prelude.coil`
  for `coil.core`), with `pipeline.coil`, what compiling a program takes, shared by every
  command; the rest is grouped by stage: `frontend/` (parser, loader, resolve, expander, check,
  mono), `meta/` (the metaprogram engine, the code operations and the bytecode
  interpreter), `backend/` (LLVM, wasm and native codegen; the native backend itself,
  with its IR and assembler, is the package `native-backend`, below),
  `object/` (instruction encoders, Mach-O/ELF/DWARF/wasm writers), `jit/` (with `session.coil`,
  a live session, and `terminal.coil`, the terminal REPL over one), `artifact/` (units and
  artifact identity), `cli/` (one module per command
  family, with `project.coil` and `base.coil` beneath them; a command imports nothing above
  it, and nothing imports a command but `driver.coil`), `support/` and `selftest/`.
  Module names do not follow the folders: a module is found by its declared
  `(module coil.compiler.NAME)`, so moving a file changes no import.
- `native-backend` — the native backend, CIR and the assembler: the repository
  coil-stogir-declarative (https://github.com/jimmyhmiller/coil-stogir-declarative), where it is developed. `Coil.toml` and
  `src/compiler/Coil.toml` both name it under `[dependencies]` as a git repository
  at a pinned commit (`{ git = …, sha = … }`), the same one in both; Coil fetches
  it when it compiles, and `scripts/compiler/native_backend.py` checks it out under
  `build/native-backend/<sha>` for the scripts that need its files (install, stage
  0, the toolchain stamp, its tests). To change the backend, change it there, push,
  and move both pins here to the new commit; to work on the two together, name a
  checkout of it in both manifests instead (`{ path = "../coil-stogir-declarative" }`
  from the root, `"../../coil-stogir-declarative"` from src/compiler). The
  languages it is written in (`lang/`), the files written in them (`backend/`,
  `targets/`, `direct/`, `cir/`, `native/`), the runtime (`rt/`) and the adapter
  from CIR (`adapter/`). Its `[readers]` make each file in a language Coil as the
  compiler compiles; nothing is generated. Its tests are its `tests/`, which its
  `tools/check.py` runs (`scripts/tests/native-backend.py` runs that). See
  `docs/reference/NATIVE_BACKEND.md`.
- `tests/` — what FAST and CI's checks run: `corpus` (the runtime programs), `diag`
  (diagnostic goldens), `cli`, `projects`, `stdlib`, `meta`, `readers`, `cabi`,
  `wasm`, `simd`, `jit`, `http`, `compile-errors`, `regex`, plus `prop` and `fuzz` (property
  and fuzz targets) and `bootstrap` (the portable bootstrap's runtime). The
  scripts are `scripts/tests/`; `docs/reference/COMPILER_TESTS.md` maps them.

## Workspaces

A repository with several packages declares a `[workspace]` root instead of a
`[package]`:

```toml
[workspace]
name    = "experiments"
members = ["src/apps/*", "src/experiments/*"]
```

Each member directory has its own `Coil.toml` with a `[package] name`, and the
member's namespace is the workspace name plus the package name. **Every module in
a package is the package name plus at least one more segment** — package `scheme`
in workspace `experiments` owns `experiments.scheme.eval`, and a module named
exactly `experiments.scheme` is an error. The rule is checked as the namespace
index is built, so a stray module is reported by path.

Members compile together and refer to each other with no dependency declaration
between them; the member directories are the source roots. A workspace-level
`tests/` directory is also on the roots and is not a package. `check` and `build`
at the root fan out over members that declare an `entry`; a member without one is
a library and is compiled through whoever imports it.

`[package] casefold = "<module>"` marks one module whose import ASCII-folds the
importing file's identifiers, for case-insensitive guest languages. This replaced
a hardcoded `coil.scheme` test in `loader.coil`.
