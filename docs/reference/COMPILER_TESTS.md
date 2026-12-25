# Testing the Coil compiler

Run simple checks locally while iterating. Use `--only NAME` for one step or
`--quick` for a short selection. Avoid pushing repeatedly just to run those
checks. Once you're confident in the change and expect most checks to pass,
push to main and let [CI](#ci) run its jobs. Nothing here is required locally
before a push.

There are two suites: FAST, the most that five minutes cover, and quick, the part of
it that covers the most in one. Everything slower is a separate check, a script of
its own, and [CI](#ci) is the only place that runs them all.

FAST runs several steps at a time (`--jobs`, by default the machine's cores up to
eight). Time and memory warnings do not fail a step.

The first Ctrl-C, or `work stop`, ends the running steps with everything they
started, starts no more, and exits with 130.

| Tier | Command | When | Target |
|---|---|---|---|
| FAST | `python3 scripts/dev.py test fast --compiler <coil>` | in CI or for a local end-to-end check | 5 minutes |
| quick | `python3 scripts/dev.py test fast --compiler <coil> --quick` | while iterating | 60 s |

The tests check end-to-end behaviour a user can see: programs that run, packages
that build, diagnostics a user reads, commands and their exit codes. They do not
pin internal representations, and they do not grow a test per fixed bug. When a
fix needs a test, extend the end-to-end program or golden file that covers that
area; when it needs a new kind of check, add a step to FAST, or to `ci.yml` when it
builds the compiler, needs an installed one or takes minutes.

## The loop

```sh
python3 scripts/dev.py build candidate                  # build/bin/coil-candidate, once per compiler edit
python3 scripts/dev.py test fast --compiler build/bin/coil-candidate --only corpus  # one step
python3 scripts/dev.py test fast --compiler build/bin/coil-candidate --quick   # while iterating
```

For a standard library change alone, a compiler under this checkout reads
`src/stdlib` live. Save `python3 scripts/dev.py build full` for building and
installing a release. Keep whole-compiler builds out of the inner loop.

Options after the tier go to its harness:

| Option | Meaning |
|---|---|
| `--list` | print the steps |
| `--only NAME` | run the step NAME, or every step under `NAME/` (repeatable): `--only wasm`, `--only suite/compiler` |
| `--verbose` | print each step's output, not only a failing step's |
| `--jobs N` | steps to run at a time; `1` for timings to compare |

## How a step is judged

`scripts/tests/harness.py` runs each step as a process group and prints one line:

```text
ok   #12 diag/compile                  4.1s  peak 0.41GB  at   88.3s
```

A step fails when:

- it exits non-zero, or is killed as hung after 10 minutes;
- it names or starts a whole-compiler build (`src/compiler/main*.coil`,
  `jit_api.coil`, `allns`, `dev.py build`/`install`). FAST refuses such a step
  before running anything and kills a process that tries one.

Time and memory are measured, never judged: on a shared machine both are noise
to a pass/fail gate. `peak` is the step's largest process, from polling and from
the reaped children's `ru_maxrss`; a step whose largest process passes the tier's
memory line (1.5 GB) gets a warning. At the end the tier reports its ten
slowest steps, its ten largest, their total and the wall time, with a warning when
the wall time passes the tier's target. Those are the numbers to read when a step needs
splitting, trimming or moving to CI.

Steps that run at once share only what they read: a step writes in a directory of
its own under `$COIL_TEST_SCRATCH`, never in the checkout.

Every step gets `$COIL`, the compiler under test, with `coil` first on `PATH`
as a symlink to it (a nested `coil`, or a coil.jit session, resolves the same
toolchain), and `$COIL_TEST_SCRATCH`, a directory the harness removes afterwards.

## FAST

| Steps | What they run | Where |
|---|---|---|
| `suite/language*` | what the language means: 160 dense tests, the same on the native backend at `-O0` and `-O2`, LLVM at `-O0` and `-O2`, under AddressSanitizer and `coil.safety`, and with macros interpreted | `tests/suite/language/` |
| `suite/library*` | the standard library, mostly as properties, on both backends, under AddressSanitizer and `coil.safety` | `tests/suite/library/` |
| `suite/compiler` | commands, whole projects, REPL sessions, other languages, C both ways, a debugger, metaprograms, and programs refused with their message at their line | `tests/suite/compiler/` |
| `suite/docs` | every example of the guides, every `src/examples` file and every example package does what it says | `tests/suite/docs/` |
| `stdlib/*`, `regex`, `prop`, `fuzz` | deftest suites over the library, regex against a reference matcher, the property library, `coil fuzz` on planted bugs | `tests/stdlib/`, `tests/regex/`, `tests/prop/`, `tests/fuzz/regress/` |
| `corpus/*` | self-checking programs on the native backend, LLVM and the interpreter, under `coil.safety`, and with macros interpreted | `scripts/oracle.py corpus`, `tests/corpus/` |
| `diag/*` | compile errors (many per file), link errors, compiles that must stop and say so, byte-exact | `scripts/oracle.py diag`, `tests/diag/` |
| `cli/*` | the command-line contract, one step per area; `cli/native`, `cli/cir-*` are the native backend's | `scripts/tests/fast/cli.sh`, `tests/cli/` |
| `projects/*` | one package using every `Coil.toml` feature, a workspace, a hermetic profile, prebuilt units | `scripts/tests/fast/projects.sh`, `tests/projects/` |
| `readers/*`, `meta` | reader projects, languages defined in a file, Loom, provider artifacts; code->code programs, hygiene, lint suggestions, transforms | `scripts/tests/fast/readers.sh`, `meta.sh` |
| `examples/*`, `demos` | the example packages, built, run on their data and tested; every guide demo | `scripts/tests/fast/examples.py`, `scripts/tests/guide-demos.py` |
| `c-abi*`, `cimport-records`, `extern-prototypes` | aggregates and random structs across the C ABI both ways, extern aliases, the library's C declarations against the system's headers | `scripts/tests/c-abi.py`, `c-abi-shapes.py`, `cimport-records.py`, `extern-prototypes.py` |
| `wasm/*` | direct and LLVM wasm32 and wasm64 modules, C calls, host imports, CLI run/test, prebuilt units and whole programs under Node | `scripts/tests/fast/wasm.py`, `tests/wasm/` |
| `simd` | every lane type and width against scalar code, on both backends | `scripts/tests/simd.py full`, `tests/simd/` |
| `repl-forms/*`, `memory/*`, `generated-modules` | the REPL's forms through each backend; what generated units, the namespace index and the REPL hold in memory | `scripts/tests/` |
| `installed/*`, `suite/jit` | programs with the compiler in them: `coil.jit` sessions, `coil.test.compile`, the examples of `STATEFUL_JIT.md` | `scripts/tests/jit-static-session.py`, `tests/suite/jit/` |

The last row needs an installed toolchain, whose `coil.jit` unit is built; with a
candidate, FAST prints that it did not run them, for each would compile the whole
compiler.

quick is all of these that cover something of their own for their time: the
language on the native backend and LLVM, the library, `suite/compiler`, the corpus,
the diagnostics, most of the command line, units and workspaces, readers, macros,
SIMD, the C ABI and the WebAssembly calls. FAST adds the other ways of running the
same programs, and the long steps. A step `NAME-core` is quick's short version of FAST's
`NAME`. `--list --quick` prints quick's.

A step that grows long is split, not left for the others to wait on: `cli.sh`,
`projects.sh` and `readers.sh` take the name of one part, and `wasm.py --only` one.

### tests/suite

A package of deftests, run by `coil test` with `$COIL_EXE` naming the compiler:

```sh
cd tests/suite
COIL_EXE=$COIL $COIL test --suite language --backend native --filter wide
```

A test here is one behaviour a program relies on, tried many ways in one program: a
property when the answer can be computed another way, else a table. A mistake the
compiler must refuse is a line in `compiler/refused/*.coil.in` ending in `;! TEXT`: the
error there must hold TEXT, and no other line may have one. `language` and `library`
must pass however they are compiled, so they hold nothing of one backend.

### The corpus

`tests/corpus/corpus.txt` lists the programs and their lanes. Each program prints
a line per section and returns its count of failed checks, so exit 0 means every
check held. Its reference is `tests/corpus/reference/<name>.{stdout,exit}`:

```sh
python3 scripts/oracle.py corpus native --compiler <coil> [--only types_traits]
python3 scripts/oracle.py corpus bless --compiler <coil> [--only types_traits]
```

`bless` writes a reference from the LLVM build only after checking that the
native build agrees with it. The lanes are `llvm`, `native`, `native-debug`,
`native-quick`, `native-quick-debug`, `interp`, `safety`, `meta-interp` and
`opt3`; `--all` puts every program in the `safety`
and `meta-interp` lanes. The `meta-interp` lane always includes the programs
marked `meta-interp-refused=`: only the interpreted engine refuses them, so the
refusal proves `COIL_META_INTERP=1` selected it and the lane is not silently
running the native engine. The LLVM-free and x64 bootstraps run the corpus on
the native backend (`native-quick`). The `native*` lanes compile with the native
backend (`NATIVE_BACKEND.md`): `native` at `-O3`, `native-debug` at `-O3` with
debug information, `native-quick` at `-O0`, and `native-quick-debug` as a debug
build; `llvm`, `safety` and `opt3` are release builds through LLVM. Its checks in
FAST are `cli/native`, the Stogir rows of
`scripts/tests/fast/cli.sh native`, and `scripts/tests/stogir-x86-sweep.py`
compares it with LLVM over the corpus, the demos, the stdlib suites and the
examples at -O1, -O2 and -O3. Its own tests (rewrite rules, random programs
interpreted against compiled, linking) are `scripts/tests/native-backend.py`, run by the
backend's own CI.

### Diagnostics

`tests/diag/{compile,link,no-hang}/*.coil` each have a golden in `reference/`
holding the normalized output and then `exit: N`. `compile` and `no-hang` run
`coil check`; `link` runs `coil build -o …`. A first line `; args: …` replaces
the default arguments.

```sh
python3 scripts/oracle.py diag gate all --compiler <coil>
python3 scripts/oracle.py diag bless compile --compiler <coil>   # then read every changed golden
```

A golden records each diagnostic's message and the source text it points at
(`at: …`), not a line or column, so reformatting an input or editing above a case
changes no golden. A span that runs past its line is read on to its closer, with
comments dropped and whitespace closed up. The numbers are still tested: on every
run the harness checks that the reported line and column land on that text in the
file, and otherwise prints `BAD LOCATION`, which fails the gate and refuses a bless.

## CI

`.github/workflows/ci.yml` runs on every push to main, and is the only list of the
checks beyond FAST. There is no command that runs them together, on purpose:
**nobody has to run them locally**, before a push or to finish a task. Watch the
run of what you pushed. When a step fails, run that step's command by itself.

A check runs whether or not those before it passed, so one run shows every
failure. A newer push does not end the run of the one before it. The Mac job
sometimes fails with "The job was not acquired by Runner": GitHub had no Mac to
give, and nothing was tested; run it again (`gh run rerun ID --failed`).

A job ends after 30 minutes, and is meant to take 20 to 25: a slow runner takes 1.6
times as long. A new check finds room by taking another's place, or is
[run by hand when a change touches it](#what-ci-leaves-out).

Each job builds the compiler and installs it into a private prefix, which warms the
coil.jit unit. Linux proves the self-host fixpoint with
`dev.py build full --short`: stage 2 is the object that stage 1 makes, linked, and must make
the same object again, so there is one release build in place of two. The nightly has both,
and so tests what a release build of the compiler by itself makes. The Mac's job runs
`dev.py build full --no-fixpoint`, stage 1 alone, which the seed builds: that the compiler
makes itself again on a Mac, the nightly shows, and every `dev.py build full` that installs.
The checks run against that install. By itself, a check takes a compiler as its argument or from
`$COIL`; those marked * need an installed one (`dev.py install --source
build/bin/coil --dest DIR/bin/coil`).

| Check | What it checks | Mac | Linux x86-64 |
|---|---|---|---|
| FAST | above | ✓ | its `suite/*`, `corpus/{native,llvm,safety}`, `simd`, `c-abi` and `cli/check` |
| `scripts/tests/c-abi-shapes.py` | C calls with random structs: on the machine itself in FAST, for AArch64 under QEMU on Linux, and for WebAssembly by hand | in FAST | ✓ |
| `scripts/tests/cimport-records.py` | random C records bound by `cimport` and passed both ways, against the C compiler: on the machine itself in FAST, and for AArch64 | in FAST | ✓ |
| `scripts/tests/fast/wasm.py --programs` | whole programs as wasm32 and wasm64, from both backends at O2: eight corpus programs with their exact output, nine stdlib suites, SIMD in full and against the end of memory | by hand | |
| `scripts/tests/simd.py full` | SIMD in full | in FAST | ✓ |
| `scripts/tests/installed-toolchain.sh` * | the prefix layout and PATH resolution, every stdlib namespace from the install, the REPL | ✓ | |
| `scripts/tests/installed-toolchain.sh jit-sdk` * | coil.jit linked into a user program from the install | by hand | by hand |
| `scripts/tests/installed-toolchain.sh jit-units` * | the coil.jit units a program's own options build (`--jit=native`, `--align-loops`) | by hand | |
| `scripts/tests/install-pairing.py` | a compiler is installed only with its own library | | ✓ |
| `scripts/tests/build-install.py` | `dev.py build full --no-install` installs nothing, and `dev.py install` the compiler and the tools it built; both jobs get their toolchain so | ✓ | ✓ |
| `scripts/tests/jit-single-form.py`, `jit-static-session.py` * | the REPL's forms and coil.jit sessions, through LLVM and the native backend | in FAST | ✓ |
| `scripts/tests/generated-unit-memory.py`, `project-scan-memory.py --full` | memory bounds of generated units and the namespace index at full size | ✓ | |
| `scripts/tests/aggregate-ir-scan.py` | no first-class aggregate over 64 bytes in LLVM IR | ✓ | |
| `scripts/oracle.py corpus` | every corpus program: on the Mac at `-O3`, on Linux with LLVM, the native backend and `coil.safety` | ✓ | ✓ |
| `scripts/tests/native-backend.py --pin` | that the pinned commit is on the backend's main and no job of its CI failed there (one that a time limit ended is said); runs in the seed-provenance job | ✓ | ✓ |
| `scripts/tests/native-backend.py --short` | that this Coil compiles the backend rightly: every rewrite rule and fact, and 500 random CIR programs | by hand | by hand |
| `scripts/tests/native-backend.py` | the native backend's own tests, its `tools/check.py` from its checkout (`scripts/compiler/native_backend.py`): every rewrite rule and fact against the nodes' meanings, the languages' toy client, objects linked in memory and by the system linker, calls, CIR's interpreter, and 6000 random programs each through the compile from CIR and the whole pipeline. The backend's own CI runs them on both machines for the commits of its main | by hand | by hand |
| `scripts/tests/freestanding.py` | every `src/examples/freestanding` program links bare-metal (aarch64, riscv32, armv4t and thumbv4t, by LLVM and natively, ESP32-C3) with `ld.lld --gc-sections` and no undefined symbols, then boots under QEMU; needs `brew install lld qemu` | ✓ | |
| `dev.py build nollvm` | the LLVM-free compiler from this host's seed: it links no libLLVM, passes the native corpus, writes Wasm with no tools on PATH and refuses LLVM object generation; without `--short`, it reproduces itself too | by hand | by hand |
| `scripts/tests/wasm-emitter.py` | builds Stogir’s emitter for both Wasm widths, compares the emitted modules and objects byte for byte with a native emitter, validates them and runs the modules | by hand | |
| `scripts/tests/c-abi.py`, `scripts/compiler/oracle/x64/gate-cabi.sh` | the C ABI, LLVM and native against each other, and the System V rules against gcc | in FAST | ✓ |
| `scripts/compiler/oracle/x64/gate-elf.sh`, `scripts/tests/elf-many-sections.py` | the ELF writer, and an object with more sections than its header counts | | ✓ |

## What CI leaves out

CI does not show everything about a toolchain. Of these, run by hand the one that checks what a
change touches, on the machine it touches. They are no part of finishing any other change, of a
push, or of an install: before a toolchain is installed for others, `test fast --quick` with it
on that machine and the builds of the projects that use Coil are enough.

```sh
python3 scripts/dev.py build full --no-install
python3 scripts/dev.py install --source build/bin/coil --dest DIR/bin/coil; export COIL=DIR/bin/coil
python3 scripts/tests/native-backend.py "$COIL"             # half an hour; or its own CI, green for the pinned commit
python3 scripts/dev.py build nollvm
python3 scripts/tests/wasm-emitter.py --compiler build/bin/coil-nollvm
python3 scripts/tests/fast/wasm.py --compiler "$COIL" --programs
for width in 32 64; do
  python3 scripts/tests/c-abi-shapes.py --compiler "$COIL" --target "wasm$width-unknown-unknown" --count 100
  python3 scripts/tests/cimport-records.py --compiler "$COIL" --target "wasm$width-unknown-unknown" --rounds 3
done
scripts/tests/installed-toolchain.sh jit-units
scripts/tests/installed-toolchain.sh jit-sdk
```

## Output backends

The full Wasm FAST step uses Node 24 or newer, `wasm-tools`, Clang and
LLD supporting wasm32 and wasm64, and `LLVM_CONFIG` or `llvm-config`.
For a full compiler, the following commands check target selection,
ABI interoperability and direct code generation. Run from the Coil root.

```sh
python3 scripts/tests/fast/wasm.py --compiler build/bin/coil
python3 scripts/tests/wasm-emitter.py --compiler build/bin/coil --measure
```

The first command checks the C ABI with independent callers at both widths.
It also runs the memory, numeric, FFI, serialization and trait programs
with each backend. The wide conversion tests compare signed and unsigned casts to
BigInt arithmetic, including single-precision rounding at halfway values.
They reject unexpected runtime imports.

The second command reports time to build, output bytes and median execution
time over three processes. It checks the result of 50 parses of 1,800 JSON
records on each backend at O0 and O2, including process startup. Omit
`--measure` to run the nested emitter check with an LLVM-free compiler.
Stogir's own `tools/check.py --outputs` additionally compares arbitrary CIR
against the interpreter, including mutated memory. Its `OUTPUTS.md` lists
the required tools and the cross-target checks.

For the complete portable program matrix run

```sh
python3 scripts/tests/fast/wasm.py --compiler build/bin/coil --programs --all-levels
```

This exercises 19 programs or suites at both widths, on each backend,
at O0 through O3 (304 invocations). The SIMD suites compare 40 generated
shapes and run masked operations against the end of linear memory.
Reading or writing an inactive lane would trap. Without `--all-levels`
this runs the O2 subset. Machine code, OS process
control and native threads have separate host tests.

For a real DOM and streaming compilation check, run
`node web/browsertest.mjs --compiler build/bin/coil --with-llvm`. The
[browser tests](../../web/README.md) include an LLVM-free invocation.

To compare generated programs, run the full arithmetic, calling convention,
memory, recursion, regex and JSON benchmarks from the repository root.

```sh
python3 scripts/benchmarks/outputs.py --compiler build/bin/coil --levels 0 1 2 3 --json outputs.json
```

The compiler reports its selected backend. Every launch must return the
expected full-width checksum. The tool alternates backend order, includes
linking and process startup, validates each Wasm file and writes individual
samples to the JSON report. `--programs slicesum json_tape` selects a
subset. Add `--keep DIR` with a new directory for inspecting the binaries
with `wasm-tools print` or `llvm-objdump -d`. Use `--csv outputs.csv` to
record every timing in a table, or `--wasm-strip` to compare deployment
sizes with both Wasm link paths stripped.

`--targets host --baseline-host /path/to/old/coil` also builds and runs
both host backends with a second compiler. Pass
`--baseline-wasm /path/to/old/coil` to compare its LLVM Wasm backend
with the LLVM and direct writers of `--compiler`. The script selects the
backend by name even on versions that predate `--print-backend`, and the
JSON report records whether each baseline supports the flag. Keep each compiler with its own SDK
and use the same source files for both. Choose `--builds` and `--runs`
to control the number of samples. Use `--tape-iterations` to change
how many times `json_tape` parses its input per process. Under `--keep`,
each combination gets its own directory, for example
`wasm32-llvm-O3/slicesum.wasm`. This keeps the linked module name
independent of the compiler, backend and optimization level.

## Profiling the compiler

Run workloads serially on the same checkout, with no other large build
running. The default workloads check hello, calc, statemachine and the
compiler. The compiler workload follows the entry in its `Coil.toml`.
Each sample starts a fresh compiler process. A warmup primes the disk
cache of compiled readers.

```sh
python3 scripts/dev.py benchmark frontend --warmup 1 --repeat 3 --save base.json
python3 scripts/dev.py benchmark frontend --warmup 1 --repeat 3 --compare base.json --compiler build/bin/coil-candidate --save candidate.json
python3 scripts/dev.py benchmark frontend compiler-check compiler-build compiler-native-release --meta-opt 1
```

The `-build` and `-release` workloads compile the same entries through
linking using the default backend for each profile. For optimized native
code, `-native-release` explicitly selects `--release --backend native`.
The extra `compiler-lint` workload runs without `--timings` or
`--meta-opt`. A failed compilation or a missing measurement fails the run.
Use `--help` for the workload names and options. The JSON keeps individual
samples and their medians. Use the same optimization settings, library
and cache state for both runs.

- Wall time includes startup. CPU time sums user and system time, which
  can exceed wall time when compilation uses several threads.
- The `--timings` spans are inclusive. Reader and macro time can overlap
  the surrounding phases. Adding all the rows double-counts work.
- Peak RSS comes from `/usr/bin/time` (GNU time on Linux). macOS also
  reports retired instructions and peak memory footprint when available.
  All memory columns use MiB. Each phase shows the highest RSS **so far**
  and the bytes in use according to malloc **at that boundary**. Mapped
  memory and unused allocator space can make these two numbers differ.

For a single command, use `REWRITE_PHASES=1 coil check FILE --timings`.
To inspect the live process, `REWRITE_PHASES=load` stops it after loading.
Resume it with `kill -CONT PID`. The phase lines on stderr give cumulative
CPU milliseconds. The benchmark takes successive differences.

## Manual tools

- `scripts/tests/pipeline-differential.py REFERENCE CANDIDATE` compares
  `dump-checked` and `dump-mono` over the compiler, the examples, the corpus,
  the diagnostic inputs and the stdlib suites. Both compiler binaries read
  the same checkout's manifests and stdlib, so library-only changes are
  invisible here. Use it to compare compiler changes to expansion, resolution
  or checking. Anything but `0 differ` is a behaviour change to explain.
- `scripts/tests/fuzz_targets.py` runs fuzz campaigns (`tests/fuzz`); they are
  local only.
- `scripts/native-backend/` holds the native backend's development tools: the
  compiler it builds rebuilding itself (`selfcheck.sh`), the same under far
  larger inlining limits (`stress.sh`), its run time against LLVM's
  (`runtime.sh`), bisecting a trial to the function it breaks (`bisect.sh`),
  and lldb on its `-g` builds against LLVM's (`debugger.sh`). See its README.
