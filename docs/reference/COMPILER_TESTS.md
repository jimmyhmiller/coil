# Testing the Coil compiler

Coil's own tests come in two tiers. Both run their steps one after another and
report each step's time and memory. Neither ever fails a step: they are there to
show where the tiers stand, so the steps can be adjusted.

| Tier | Command | When | Target |
|---|---|---|---|
| FAST | `python3 scripts/dev.py test fast --compiler <coil>` | before every push | 5 minutes serial |
| quick | `python3 scripts/dev.py test fast --compiler <coil> --quick` | while iterating | 60 s |
| COMPREHENSIVE | `python3 scripts/dev.py test comprehensive` | before a release or a risky merge | about 25 min, plus the x64 host |

The tiers test end-to-end behaviour a user can see: programs that run, packages
that build, diagnostics a user reads, commands and their exit codes. They do not
pin internal representations, and they do not grow a test per fixed bug. When a
fix needs a test, extend the end-to-end program or golden file that covers that
area; when it needs a new kind of check, add a step.

## The loop

```sh
python3 scripts/dev.py build candidate                  # build/bin/coil-candidate, once per compiler edit
python3 scripts/dev.py test fast --compiler build/bin/coil-candidate --quick   # while iterating
python3 scripts/dev.py test fast --compiler build/bin/coil-candidate           # before pushing
python3 scripts/dev.py test comprehensive               # before a release: builds, installs privately, runs all
python3 scripts/dev.py build full                       # the release: fixpoint, then install
```

Neither `build full` nor `test comprehensive` belongs in the inner loop. A change
to the standard library alone needs no candidate: a compiler under this checkout
reads `src/stdlib` live.

Options after the tier go to its harness:

| Option | Meaning |
|---|---|
| `--list` | print the steps |
| `--only NAME` | run the step NAME, or every step under `NAME/` (repeatable) |
| `--verbose` | print each step's output, not only a failing step's |
| `--no-x64` | COMPREHENSIVE only: leave out the x86-64 Linux host |

## How a step is judged

`scripts/tests/harness.py` runs each step as a process group and prints one line:

```text
ok   #12 diag/compile                  4.1s  peak 0.41GB  cum   88.3s
```

A step fails when:

- it exits non-zero, or is killed as hung: after 10 minutes in FAST, an hour in
  COMPREHENSIVE;
- in FAST, it names or starts a whole-compiler build (`src/compiler/main*.coil`,
  `jit_api.coil`, `allns`, `dev.py build`/`install`). FAST refuses such a step
  before running anything and kills a process that tries one.

Time and memory are measured, never judged: on a shared machine both are noise
to a pass/fail gate. `peak` is the step's largest process, from polling and from
the reaped children's `ru_maxrss`; a step whose largest process passes the tier's
memory line (1.5 GB in FAST, 6 GB in COMPREHENSIVE, 16 GB for the steps that
compile the whole compiler) gets a warning. At the end the tier reports its ten
slowest steps, its ten largest, and its serial total, with a warning when the
total passes the tier's target. Those are the numbers to read when a step needs
splitting, trimming or moving to the other tier.

Every step gets `$COIL`, the compiler under test, with `coil` first on `PATH`
as a symlink to it (a nested `coil`, or a coil.jit session, resolves the same
toolchain), and `$COIL_TEST_SCRATCH`, a directory the harness removes afterwards.

## FAST

| Steps | What they run | Where |
|---|---|---|
| `examples/*` | the ten example packages: build, run six on their data, `coil test` each, native-backend tests for two, huffman under `coil.safety`, `fmt --check` | `scripts/tests/fast/examples.py`, `examples/` |
| `corpus/*` | nine self-checking programs on the native backend, LLVM and the interpreter (which refuses the machine-code one), two under `coil.safety`, three with the interpreted metaprogram engine | `scripts/oracle.py corpus`, `tests/corpus/` |
| `diag/*` | compile errors (many per file), link errors, compiles that must stop and say so, byte-exact | `scripts/oracle.py diag`, `tests/diag/` |
| `cli/*` | the command-line contract, one step per area | `scripts/tests/fast/cli.sh`, `tests/cli/` |
| `projects` | one package using every `Coil.toml` feature, a workspace, a hermetic profile, prebuilt units | `scripts/tests/fast/projects.sh`, `tests/projects/` |
| `c-abi` | aggregates across the C ABI both ways, five build configurations, extern aliases | `scripts/tests/c-abi.py`, `tests/cabi/` |
| `wasm` | direct and LLVM wasm32 and wasm64 modules, C calls, host imports, CLI run/test, features, packages, prebuilt units and errors under Node and wasm-tools | `scripts/tests/fast/wasm.py`, `tests/wasm/` |
| `memory/*` | generated units and the namespace index stay within their memory bounds; the REPL's resident set and time per submission are reported | `scripts/tests/generated-unit-memory.py`, `project-scan-memory.py`, `repl-growth.py` |
| `readers` | reader projects and provider artifacts | `scripts/tests/fast/readers.sh`, `tests/readers/` |
| `meta` | code->code programs, hygiene both ways, lint suggestions, staged entries, transforms | `scripts/tests/fast/meta.sh`, `tests/meta/` |
| `simd` | the SIMD differential on both backends and the vectorized codegen check | `scripts/tests/simd.py fast`, `tests/simd/` |
| `stdlib/*` | seven deftest suites over the standard library | `tests/stdlib/` |

The quick tier is the corpus on the native backend and LLVM, the compile diagnostics and the
compiles that must stop, `coil run` and `coil fmt`, the tests of two example
packages, the C ABI and one wasm program.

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
FAST are the Stogir rows of
`scripts/tests/fast/cli.sh objects`, and `scripts/tests/stogir-x86-sweep.py`
compares it with LLVM over the corpus, the demos, the stdlib suites and the
examples at -O1, -O2 and -O3. Its own tests (rewrite rules, random programs
interpreted against compiled, linking) are COMPREHENSIVE's `native-backend` step.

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

## COMPREHENSIVE

Without `--compiler` it runs `dev.py build full --no-install`, installs that
compiler into a private prefix (which warms its coil.jit unit), and runs every
step against that one install. Your installed `coil` is not touched. Run it when
nothing else heavy is running: the build steps peak near 10 GB.

| Step | What it checks |
|---|---|
| `build/full`, `build/install` | the self-host fixpoint, and an install that warms the coil.jit unit |
| `fast` | all of FAST, against the installed compiler |
| `compile-errors` | `coil.test.compile` suites (they link the in-process compiler) |
| `installed/*` | the prefix layout and PATH resolution, every stdlib namespace from the install, the coil.jit SDK in a user program, the REPL |
| `jit/*`, `generated/modules`, `memory/*` | coil.jit sessions, generated units, and their memory bounds at full size |
| `extern-prototypes`, `aggregates` | whole-compiler checks: C prototypes, no first-class aggregates over 64 bytes in IR |
| `install-pairing` | install pairing |
| `wasm/emitter` | builds Stogir’s emitter for both Wasm widths, compares the emitted modules and objects byte for byte with a native emitter, validates them and runs the modules (`scripts/tests/wasm-emitter.py`) |
| `wasm/programs` | Runs eight corpus programs with exact stdout, nine stdlib suites in workers and two SIMD programs on direct and LLVM Wasm at both widths and O2 |
| `compiler/check` | Checks every module of the compiler package with the installed compiler and the checkout's library, including ABI declarations of adapters that the host build doesn't use |
| `bootstrap/nollvm` | the LLVM-free compiler (`dev.py build nollvm`) from this host's seed: it links no libLLVM, reproduces itself, passes the native corpus, writes Wasm with no tools on PATH and refuses LLVM object generation |
| `corpus/*-all`, `corpus/opt3` | every corpus program under `coil.safety`, `-O3` and the interpreted engine |
| `guide-demos` | every `src/examples` demo builds and exits as `tests/demos.txt` says |
| `regex-reference`, `prop`, `fuzz`, `simd` | breadth: regex conformance, property tests, the fuzz engine, SIMD in full |
| `native-backend` | the native backend's own tests, its `tools/check.py` from its checkout (`scripts/compiler/native_backend.py`): every rewrite rule and fact against the nodes' meanings, the languages' toy client, objects linked in memory and by the system linker, calls, CIR's interpreter, and 2000 random programs each through the compile from CIR and the whole pipeline (`scripts/tests/native-backend.py`) |
| `freestanding` | every `src/examples/freestanding` program links bare-metal (aarch64, riscv32, ESP32-C3) with `ld.lld --gc-sections` and no undefined symbols, then boots under QEMU; needs `brew install lld qemu` |
| `x64/host` | on the x86-64 Linux host over ssh: the Linux bootstrap, the corpus on LLVM, the C ABI checks, the native backend's x86-64 fixpoint and gates and its own tests, the LLVM-free Linux bootstrap, and an ELF object with more sections than its header counts |

The x64 step uses `COIL_X64_HOST` (default `computer.jimmyhmiller.com`). That
host may be unreachable; the step then fails and says so, rather than passing
having run nothing. `--no-x64` leaves it out deliberately.

With `--compiler`, nothing is built. The JIT steps need an installed compiler
whose prefix holds the warmed unit; `dev.py install --source build/bin/coil
--dest <dir>/bin/coil` makes one.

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
this runs the O2 subset used by COMPREHENSIVE. Machine code, OS process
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
with today's LLVM and direct writers. The script explicitly selects the backend even on
versions that predate `--print-backend`. The JSON report records whether
each baseline supports the flag. Keep each compiler with its own SDK
and use the same source files for both. Choose `--builds` and `--runs`
to control the number of samples. Use `--tape-iterations` to change
how many times `json_tape` parses its input per process. Under `--keep`,
each combination gets its own directory, for example
`wasm32-llvm-O3/slicesum.wasm`. This keeps the linked module name
independent of the compiler, backend and optimization level.

See [Stogir output measurements](../benchmarks/STOGIR_OUTPUTS.md) for
the commands, individual samples and checked comparisons. To audit
the recorded results from the checkout, run

```sh
python3 scripts/benchmarks/outputs-report.py docs/benchmarks/stogir-outputs --details
```

## CI

The `full` job builds the compiler with `build full`, then runs FAST against it
and two COMPREHENSIVE slices with `--only`: the
JIT and generated units (after a private install), and SIMD. The
`linux` job runs the SIMD slice. The rest of COMPREHENSIVE runs locally.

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
