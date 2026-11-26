# Coil rewrite handoff

The previous attempt (a staged *interpreter* for compile-time code plus
S-expression "judgment" formats) is preserved at the git tag `legacy-v1`. This
rewrite starts over with a different architecture.

## Architecture

- **Backend boundary: CIR** (`native.cir` in `../coil/src/declarative`).
  - Native: CIR → the declarative backend's direct a64 compiler → `rt/image` → Mach-O (`src/native.loom`).
  - LLVM: CIR printed as LLVM IR (`src/llvm.loom`), compiled in this process by the libLLVM the compiler links (`src/objects.logic`, `src/llvm-object.loom`; see "LLVM in process").
  - Metaprograms: CIR → the same direct compiler (its quick plan) → `rt/jit`, loaded into the compiler's process and called (`src/engine.loom`).
  - Reader providers: CIR → LLVM IR → LLVM in process at `--meta-opt` (else `-O`) → a shared library the compiler opens, cached by what it is in `~/.cache/coil/metaprog` (`src/engine.logic`).
    Code operations are host functions in `src/meta.loom`. There is no interpreter: macros, readers and derivers run as native code.
- **Languages** (`dsls/`). Each is a lang-kit grammar plus a reader written as a Coil metaprogram.
  - `dsls/langkit`: vendored lang-kit, unchanged from the upstream commit its NOTICE names. Change it upstream, then copy.
  - `dsls/expr`: the shared expression sublanguage (types, expressions, patterns, `#( )` syntax quotes, `data`/`record`). Its compiler places generated forms on their source line, so Coil errors point into DSL files.
  - `.logic` (`dsls/logic`): relations with ordered clauses.
    - Premises: joins (`x in xs`, `r(..) -> p`, `r(..) ->* p`), `every … satisfies`, `not`, `P = e`, aggregates (`n = sum e for x in xs`).
    - Modes: `-> T` (first answer), `->* T` (all answers), `best by`, `tabled by` (memoized; cycles fail inductively).
  - `.judge` (`dsls/judge`): typing rules `rule (shape) : T ~> Kind { premises }`.
    - Metavariables are solved in order. A known type is checked against; an unknown one is synthesized; a never-typed premise doesn't fix it.
    - Premises: `body... : T`, `xs* : T`, `scope`, `each … in …` (gathers lists), `require`, `forbid P = e`, `P = e`, `when`, `x : T by j(..)` (named sub-judgments).
    - The compiler derives head dispatch, fall-through between rules, and located "expected X, found Y" errors.
  - `.dataflow` (`dsls/flow`): analyses that follow control through a tree, in the order it runs. (The Stogir backend's manifest already claims `.flow`, so the extension is `.dataflow`.)
    - A flow has one rule per kind of node. It tracks items (`tracking o: T keyed K states a | b`), each in one of its states.
    - The language provides the control flow: `either … or …` and `either for` (paths that join), `loop t`/`block t` with `exit t`/`again t` (iterations and exits that must agree), `guard … leaving …` (steps run at every way out), and `stop`.
    - `for x in xs by change { … }` takes tracked items in the order they took their states, earliest first (a join keeps the first path's order): "the part moved out first".
    - Where paths meet, the stacks they bring must agree item by item, or the flow's `differing` message is the error.
    - A `start` is an entry: a fresh walk over its steps, answering `Result[bool]`.
  - `.prims` (`dsls/prims`): the primitive table (operand kinds, result rule, lowering strategy on integers and, after a comma, on floats; `primitive fadd = iadd;` another spelling of one). What each operand kind admits and what a mistake says: `src/operands.logic`.
  - `.loom` (`dsls/loom`): thin host glue (data, functions, externs). It is being drained: semantics belong in the declarative languages.
- **Compiler sources** (`src/`):
  - `names.logic`: name resolution. `traits.logic`: impl selection. `abi.logic`: AAPCS64 classes. `matching.logic`: match coverage.
  - `conversions.logic`: implicit conversions. `machine.logic`: machine code, pinned conventions, returns-twice. `layout.logic`: struct, bitfield and vector layout.
  - `wide.loom`: 128-bit operations CIR lacks, built from word operations (a candidate for a rewrite language).
  - `moves.dataflow`: static move checking, the reference's ownership pass. It reports:
    - use after move, of a binding or of a part moved out of it;
    - ownership (moved, or which parts are moved) differing between branches, match arms, loop iterations, and loop and block exits;
    - defer cleanups that move owners or read moved ones;
    - moves out of a borrow, (ref T) or bound reference, match binding or temporary;
    - a part moved out of a struct with a Drop of its own, or out of a (mut T) parameter and not given back by return;
    - owners copied out of collections (functions annotated `:collection/copies-element`).
    - elaborate.loom marks those moves (`EMoveFrom`). `ownership.logic` (`moved_from`) says where the value comes from.
    - A field moved out of an owner, or of what a (mut T) parameter refers to, is a part (`EMovePart`; `ownership.logic`: `part_moved`): a Local of its own on the binding's `parts`, tracked like a binding until `set!` gives it a value again. Lowering gives each part a drop flag, and drops a struct with parts gone field by field (`drop_left`). A use names the part moved out first (`by change`); what a (mut T) parameter refers to, moved out whole, is refused as the reference refuses it, its part "" moved out (`lent_whole`).
  - `forms.judge`: core forms (if, do, not/and/or, let*, loop, block*, break, continue, set!, mut, match). `primitives.prims`.
    - `(set! PLACE v)` takes a name or a field access for its place; a written read, `(set! (load p) v)`, is a value stored through, as the reference's parse-place reads it.
  - `conversions.logic`: `unwritten_mut_argument?`: a (mut T) parameter takes `(mut …)` written, or a pointer; a value, literal or borrow passed on as it is, is refused (check.loom: `written_mut`, at every way a call's arguments are checked but a call through a function pointer). An array lent as `(mut a)` for a `(mut (slice T))` is the slice over it (`LentSliceOf`); a trait method call whose receiver's type has a method of its own, an array its slice's, calls that (check.loom: `own_method_instead`), so `(set! xs i v)` of an array is the slice's by-value set!.
  - Loom glue: `check.loom` (calls, generics, constructors, quasiquote, primitives), `dispatch.loom`, `lower.loom`, `load.loom`, `types.loom`, `engine.loom`, `meta.loom`, `inline-ir.loom`, `llvm.loom`, `native.loom`, `main.loom`.

## Build and test

```sh
coil build                 # ~10 s; build/debug/rewrite
tests/run.sh [-q] [name]   # differential programs: the reference agrees, then the rewrite matches natively, through LLVM, and through LLVM in partitions
tests/corpus.sh [name]     # ../coil/tests/corpus: stdout and exit status vs the reference outputs
tests/examples.sh [name] [--backend llvm]   # ../coil/src/examples, built by both compilers and compared
tests/projects.sh          # tests/projects/*: Coil.toml projects (readers, modules), both compilers
tests/units.sh             # tests/units/*: a module built with build-unit, a program linking it with --unit, both compilers
tests/selfhost.sh [--quick]   # the compiler builds itself twice; the objects must match
tests/real-projects.sh [name]  # nine real projects next to this one, built by both compilers, outputs compared (about 4.5 min)
tests/test-command.sh      # `rewrite test FILE` against `coil test FILE`, tests passing, failing and panicking
tests/diag.sh [-q]         # the reference's diagnostic tests: first errors compared, accepted programs listed
tests/diag-all.sh [-q] [F] # every error of them: each round drops the function the first error names
tests/reference-programs.sh [-q] [F] # the reference's own test programs (meta, simd, stdlib, prop, readers, backend, ...): run alike, or rejected alike
tests/reference-harness.sh [SUITE...]  # the reference's own scripts/tests/fast suites (meta readers projects cli:SECTION) run with this compiler as COIL; logs in OUT_DIR
REWRITE_DUMP_TRANSFORM=module  # print what a transform made of a module
REWRITE=path               # any test script, run with another build of the compiler
REWRITE_DUMP_READER=suffix # print what a reader made of a file
build/debug/rewrite build FILE -o OUT [--backend native|llvm]   # also: run, check, emit-obj, emit-ir, emit-llvm, expand, test; the reference's flags (cli.logic)
REWRITE_TRACE=1            # prints each function as it is lowered
```

## Command line, projects, metaprograms (2026-11-19, late)

- The command line is the reference's: `src/cli.logic` holds the commands, value flags, switches, targets, backends and signal names; `src/help.logic` the reference's `--help` texts. `main.loom` parses against them (unknown flags, missing values, missing files and directories, `--`, `--release`/`--profile`, `--quiet`, `-l`, `--link-flag`). Builds write `build/PROFILE/NAME` and say `wrote PATH`; `run` reports a signal death as 128+N.
- Commands not yet written fail with "coil NAME is not implemented by this compiler yet" (`run_tool`): fmt, lint, guide, cheatsheet, doc, namespace(s), new, cheader, install, update, verify, fuzz, repl, build-unit, balance. Decided (user, 2026-11-19): each is rewritten in our DSLs, new ones as needed; the reference's tool code is not reused.
- Projects: git dependencies checked out under `.coil/deps` at their SHA; profiles and standard-library profiles (hermetic; `src/project.logic`); `[metaprograms]`, `[run]` args, `[build] out`; artifacts built in child processes; an object needs no main; workspaces (fan-out at the root, members compile inside the workspace); `[project]` pointers; `test --suite/--list`; `check` of a project checks every module, tests included; `install`; `new` (`src/scaffold.logic`). Not yet: prebuilt units (`prebuilt = true` builds from source), `build-unit`/`--unit`, verify, the `--dep-*` child flags.
- Targets (`src/target.logic`): `--target` folds target-arch/os; non-AArch64-Mach-O targets go through LLVM with clang `-target`; another platform's executable is refused with the reference's advice; wasm modules link with wasm-ld; `--lib` (ar/llvm-ar) and `--shared`. Not yet: wasm32's 4-byte pointers in layout, sanitizers, debug info.
- Readers: `[readers]`/`--use` name the module declaring the provider; `coil-module:` markers; a provider module compiled whole; errors say "reading 'PATH' with reader 'R'". Not yet: `build-provider`, the reference's COIL_TRACE counters.
- Metaprogramming: code->code `run` (Code-signed main; files of transforms), `binding-of`, `report`, `gensym`, `model-status`, `check-error`; `:phase (phase/BeforeExpand)`. Transforms on the expanded program read a checked model; a changed program is checked again from scratch (types whose forms did not change keep their identity). `coil.safety` works (30/35 of its traps).
- `cimport` with no `:use` binds the header's API, macros typed and folded in a few batched clang runs.
- Reference harness (tests/reference-harness.sh): 97 → 344 passing of 529 checks; projects 57/76, cimport 22/24, check 59/72; diag 31/32, diag-all 117/124. The biggest remaining blocks: fmt (39), lint (15), guide/doc/namespace (14), units, repl, sanitizers.

## Status (2026-11-19, night)

- **Native code generation:**
  - Default `-O2` and above: objects go through the declarative backend's `Module`, the boundary the reference compiler uses (`declarative-finish!` in its `codegen_native.coil`).
    - Every function enters the module with its `:inline` policy, and the backend's adapter does the inlining.
    - Code is compiled in waves from the roots (main, export-c entries, trampoline bodies, functions data names), so a private function whose calls were all inlined is left out.
    - Up to 8 threads; the object is the same for any count.
  - `-O0`/`-O1`: the quick direct plan, per function. The backend's module refuses levels below 2.
- **Self-hosting:** the compiler builds itself.
  - `tests/selfhost.sh`: stage 2 (built by the reference-built compiler) builds stage 3, and their objects are byte-identical, a fixpoint.
  - Stage 2 passes all 52 differential tests and all 18 corpus runs.
  - This exercises the whole pipeline: project mode (`Coil.toml` through `coil.project`, path dependencies), reader metaprograms for every DSL here and for the declarative backend's 14 languages, lang-kit, and the backend itself.
- **Real projects** (the projects next to this one that today's reference builds; five others fail with the reference itself, on removed stdlib names):
  - **difflang** (16k lines): builds. `selftest`, `fuzz 1 300`, `fuzztext 1 300` and `compile` of two programs print exactly what the reference's build prints. Our build runs `fuzztext` in 88 s against the reference build's 208 s.
  - **term-rewriting**: builds; the notebook tool behaves the same.
  - **high-level-lang** (a JavaScript bundler written in its own languages, 208k lines with generated code): builds, its reader metaprograms included. On seven bundles (lodash, d3, date-fns, rxjs, immer; minified, ESM, source maps) it writes byte-identical output to the reference's build, about twice as fast.
  - **coil-factory** (84k lines, agent orchestration with an HTTP client on the bundled libcurl): builds; `--version`, `--help` and `agent guide` print what the reference's build prints. The rest of its commands start daemons and agents, so they haven't been run.
  - **async-rust-debugger** (a Rust async debugger on LLDB, C++ bindings, many `cimport`s): builds. Its JSON protocol (`async_capabilities`, `open`, `modules`) answers as the reference's build does. LLDB lists modules in an order that varies between runs, so the answers are the same as sets.
  - **ai-markdown** (a native macOS app): builds, `cimport`s of system headers included; it's a GUI, so it hasn't been run.
  - **coil-stogir-declarative** (the declarative backend's own fuzzer): builds; 600 fuzzed programs compile and run with output identical to the reference's build. Ours runs in 0.70 s native and 0.36 s through LLVM; the reference's build takes 1.43 s.
  - **lith** (13k lines, a terminal app on AppKit and Ghostty): builds and links, including its `[native-dependencies]` provider. It's a GUI, so it hasn't been run.
- **Compatibility evidence:**
  - Corpus: **all 9 programs pass on both backends (18/18 runs)**: ownership, sums_match, memory, control_collections, types_traits, ffi_abi, machine_code, numerics, comptime.
  - `tests/diag.sh`: of the reference's 32 diagnostic programs, 30 get the same first error; none is accepted. The other 2 are names (the reference doesn't find the support modules when run this way) and a SIMD generic's constant parameter.
  - `tests/diag-all.sh`: every error of those programs, one function at a time. 112 of 124 are the same. Of the remaining 12:
    - machine-code placement and wording (3);
    - SIMD const-generic and lane checks (2);
    - names (an environment difference);
    - compile-time-helper's arm wording;
    - void as a type argument;
    - bare-break;
    - map-argument-order (a bound checked before inference);
    - an ambiguous impl;
    - the generic-field-mismatch rule.
  - Reference checks ours lacks, found by probing: an unused `def`'s value is not checked; `(cc/C)` without importing `coil.cc` is accepted.
  - The term-rewriting suite has failed once under heavy machine load (171 of 172); it passes when run alone.
  - `check` checks every module of the program's own, and every generic body once as itself (`check_generic_body`).
    - A parameter's trait methods are those its bounds give it (`traits.logic: bounded`).
    - A call through a bound is an `EBoundCall`, which is never lowered.
    - Layout is provisional meanwhile: process-wide word 1 of the Loom runtime, `types.loom: provisional_layout?`.
    - A call's bounds are met through the caller's bounds (`implements_in`).
  - `tests/real-projects.sh`: 13/13, nine real projects and the test suites of four. `rewrite test` and `coil test` print the same for each suite:
    - term-rewriting: 172 tests
    - lith: 24
    - async-rust-debugger: 61, 4 failing alike because their debug targets aren't built here
    - coil-factory: 191, 2 failing alike
  - `tests/projects.sh`: 3/3, including `[native-dependencies]` with a provider that builds an archive.
  - `tests/run.sh`: 69/69, each compared with the reference natively and through LLVM. That includes build errors, with their source positions and messages.
  - `tests/examples.sh`: the reference repo's 47 example programs; **44/45 that the reference builds pass**, natively and through LLVM. The one left, `jit_sdk`, embeds the reference compiler's own JIT (`coil.compiler.jit_api`).
- **Transforms and tests:**
  - `transform` and `transform-once` run on the expanded program before checking, until it settles. A changed module is indexed again, with what its old forms registered forgotten.
  - `--use MODULE` loads a module for what it registers.
  - `rewrite test FILE` builds the file with `coil.test-runner` (the library's transform) and runs it. `rewrite test` in a project runs its default suites from a harness module. Output matches `coil test` (tests/test-command.sh, tests/real-projects.sh).
- **Explicit "not implemented yet" errors that remain:**
  - `:phase (phase/BeforeExpand)` for transforms and checkers
  - `rewrite test` options beyond a file or a project's default suites: suite names, `--jobs`, `--list`
  - function pointers to pinned-convention functions
- **Known divergences**, each noted where it is in the code:
  - generic element indexing decides "bare type parameter" by instance type arguments
  - `Callable::call` on a function pointer is checked as `call-ptr`
  - static move checking (use after move) is not done; runtime drops are right
  - A symbol a macro builds with `code-symbol` from its own text resolves to the macro module's definitions; the reference doesn't resolve it.
  - jim-coil-rewrite needs the reference compiler's own JIT API.
  - `cimport` covers functions, structs, unions, all-bitfield structs, enums, typedefs, macros (integers, floats, pointers) and `:probe`. Not yet: `:link`, which is rejected with a clear error.
  - An out-of-range literal's error has the reference's wording but not always its column. The reference reports it at the form whose value is converted (a function's whole body, an ascription's `(:` form). We report it at the literal, because the expected type is pushed down through `do`/`let`/`if`/`block` tails.
  - For the same reason, a body whose tail call returns the wrong type is reported as `expected T, found U` at that call. The reference says `function 'f': body has type U but the declared return type is T`; we say that only when the mismatch is found at the body itself.
  - A trait object's type, as metaprograms see it: `type-of` answers `(dyn M.Trait)` where the reference answers `(ref M.Trait-dyn)` (and `code-field-type` `M.Trait-dyn`); a written `M.Trait-dyn` or `(ref M.Trait-dyn)` names no type here. `code-dyn-trait` (reflect.logic: `dyn_trait_written`) reads every one of these spellings as the reference does.
  - What is asked of the checked program in a macro at expansion: the reference answers `code-type-traits` TraitsUnknown and `code-dependencies` NoProgram there (no checker yet); we answer from what is known. `code-dyn-trait` answers `()` there, as the reference does, and model-status is ModelComplete in the checkers after expansion (engine.loom: run_checkers).

## Measurements (2026-11-19; kept apart from status)

- **Authored code:**
  - The rewrite's `src` is 14.7k lines: Loom 13.1k, logic 0.7k, judge 0.5k, prims 0.26k, lanes 0.2k.
  - The language compilers in `dsls/` are 3.9k, of which the vendored lang-kit is 1.3k.
  - The reference compiler is 197k (`../coil/src/compiler`), which also covers wasm, the CLI, lint, fmt and the test runner.
  - Both use the same declarative backend (29.5k).
- **Compile time** (debug build of the rewrite, which is what `coil build` makes; the reference's is cached):

  | program | reference | rewrite native | rewrite LLVM |
  |---|---|---|---|
  | types_traits | 0.26 s | 0.34 s | 0.75 s |
  | numerics | 0.26 s | 0.32 s | 0.96 s |
  | comptime | 11.7 s | 0.50 s | 1.14 s |

- **Generated code**, a Collatz plus ArrayList benchmark (best of 3):
  - reference: 1.32 s
  - rewrite native `-O2` (the backend's module): 1.37 s
  - rewrite native `-O1` (quick direct plan): 1.46 s
  - rewrite LLVM: 0.42 s
- **The compiler compiling itself** (`build .` at the default `-O2`):

  | compiler built by | time |
  |---|---|
  | reference (stage 1) | 14.1 s |
  | itself, `-O2` | 7.0 s |
  | itself, LLVM | 6.8 s |

  An aggregate given to a Coil function is passed where it lies, as the reference passes it: the callee cannot write a by-value parameter, and the checker rejects writes to one, as the reference does. Copying each one had made our code about 2x slower. C callees and calls through function pointers still get a copy.

  For comparison, `coil build` of this project (the reference compiling the rewrite) takes 10.8 s.

## Where things are

- **cimport:**
  - `src/ctypes.syntax` is the grammar of C type names clang prints.
  - `src/cimport.logic` maps C types to Coil.
  - `src/cimport.loom` drives it: clang's JSON tree, its macro dump, and integer folding through enum constants.
  - Values (2026-11-24, as the reference's cimport-probe routes them): every value a cimport asks for (`:probe` expressions, opaque records' size and alignment, macros by the C type clang gives them) waits until the rest is written (`settle`), then goes to the first of its tiers (`cimport.logic: tiers`, `no_value`): one enum folded in one clang AST dump (`fold_all`; lines clang refuses are dropped and the rest retried), and, for a `:probe` only, one program printing what did not fold (`print_all`; one that does not compile is `; PROBE FAILED`). A header is read once per compile per flags (probe-only or not), and keeps what it folded and typed; the predefined macros are read once per flags. async-rust-debugger's build ran 6 probe programs and now runs none.
  - Not yet: bitfield probes `(NAME :bits "struct S" "field")`, refused with a clear error.
  - `REWRITE_DUMP_CIMPORT=1` prints the bindings written.

- **Ownership:**
  - Policy as rules in `src/ownership.logic`: `needs_drop`, `affine`, `drop_steps`, `forget`/`take!`.
  - The walk that marks moves and drops: `src/elaborate.loom`.
  - Static move checking over that marked tree: `src/moves.dataflow`, run as each function is checked. Impls are filed before elaborating, since which values own something depends on every impl of Drop (before this, an owner in a body that called no method was never dropped).
  - Drop flags, cleanups and drop glue: the end of `src/lower.loom`.
- **Tail calls:** a call in tail position is a tail call when nothing is left after it: no drops, no defers, the same result type and convention, and the result in registers. `lower.loom: mark_tails` marks them.
  - The native backend makes one an ordinary call again when the frame's address escapes.
  - The LLVM printer prints `tail call` and the return, but an ordinary call when the frame escapes.
  - Test: the reference's backend/stogir-tail-calls.coil, 10 million levels deep.
- **Memory:**
  - `REWRITE_PHASES=1` prints each phase's peak memory; `REWRITE_PHASES=NAME` stops the process after that phase, for a profiler.
  - The compiler building itself (release compiler, `build .` of a copy of the package, 2026-11-24, on main 74e2425): 2.75 GB peak, 13.3 s; the reference 3.08 GB, 61.6 s; main before this 4.88 GB, 15.6 s. With `--release`: 2.85 GB, 53 s; reference 3.21 GB, 85 s; before 5.20 GB, 66 s. Building high-level-lang took over 8 GB (the reference 9 GB) when last measured. `tests/real-projects.sh` runs high-level-lang only when named, with CAP_MB raised.
  - Building the reference's compiler (release compilers, in a `git archive` copy of ../coil at 6681022a, 2026-11-24, on main 7f7fa8d; wall times on a loaded machine): `build src/compiler/main_a64.coil --release` 7.30 GB peak before, 3.67–3.82 GB now (16–20 s), the reference 4.48–4.57 GB (18–23 s); `build src/compiler/main_wasm.coil --release --target wasm64-unknown-unknown --wasm-stack-size=64` 8.68 GB before, 5.26 GB now (45–48 s), the reference 6.87 GB (71 s). The compiler's own `build --release`: 3.55 GB before, 3.28 GB now. The objects are byte for byte the same as before.
    - Match coverage (matching.logic: witness, missing, useful) makes a list of rows and of column types for each variant at each column it looks through, and none was freed: 2.85 GB of the a64 build's 3.7 GB of live sampled bytes after checking. Each match's coverage is worked out in an arena of its own, let go once answered (`check.loom: unreachable_arm, coverage_gap`), its answer copied out (an arm's index; a gap naming the sum's own variant). The check phase's peak went from 5.4 GB to 2.1 GB, and its CPU time down by a tenth.
    - Each LLVM partition's module text was kept after LLVM copied it (~160 MB for the eight): it is printed in an arena of its own on its thread and let go once copied (`llvm.loom: llvm_partition_buffer`).
    - What is left at the a64 build's peak: libLLVM's own memory for eight partitions at once (~1.2 GB), checking's diffuse garbage (about 30 million live malloc blocks, most of 48 bytes: checker records, texts, lists), the reader providers' allocations (~250 MB), source syntax (~200 MB), node maps (~150 MB), CIR (~120 MB). libLLVM's `__LINKEDIT` (~730 MB resident) counts in both compilers' RSS.
  - Where it went, and what is given back now (found with a sampling malloc interposer, live bytes by allocation site):
    - Tabled relations' keys (`tabled by` texts: type identities, versioned names) were made on every query and never freed (~350 MB). The key is made in a scratch arena of its own (`loom.rt`: key-scratch-begin!/end!/keep!/resume!, generated by `dsls/logic/relations.coil`), copied out only when an answer is to be computed and kept; `memo-key` uses one reused buffer.
    - Each evaluation of a template copied its expansion's site, macro, definition and parent into four maps (~180 MB of tables): it is now one entry in a list from the compiler's first template mark (`load.loom: template_marks`, `expansion_mark`), and readers of those maps look through it.
    - Inline LLVM IR's grammar was built again for every read of a body (~230 MB): once per compilation (`Compiler.ir_grammar`, `llvmir.loom: ir_grammar`).
    - Every path a debugger's line table or a diagnostic named looked for the prelude on disk and built its library prefix (~240 MB, debug builds): `Sources` holds them (`diag.loom: library_sources`), and each line program names a source's file once.
    - A compile-time library's LLVM IR, and the program's for an LLVM build, is printed in an arena let go once it is written (`engine.loom: library_built`, `llvm.loom: write_llvm_module`), each function in an arena of its own within it (the debugger's metadata kept outside: `llvmdebug.loom: kept_text`, `loom.rt: heap-arena-leave!`). A tabled answer kept meanwhile was the arena's, so the tables are reset when they grew (`loom.rt: memo-size`).
    - The reader's tokens and frames come from a read scratch emptied after each read (`loom.rt: read-with-scratch`, `rd/read-all-scratch`).
    - The quick plan's state, one per function and all held until the image was made, is given back on the thread that compiled it once what it made is copied out (`native.loom: Quick, kept_quick, place_quick`; `native-x64.loom: x64_kept_quick`), ~180 MB.
    - Smaller: a module's forms are copied by include-str only when an include changed one (`with_includes`); code-symbol's name is made in the expansion's scratch; a body's dependency walk notes each callee once and frees its child lists; references to one target share one text (`Compiler.target_names`); checkers' node scopes share one record per scope; a match's coverage is computed once.
  - Still held, by size: the declarative backend's language readers' own allocations (~300 MB, upstream `lang/text.coil` never frees a cursor's tokens; filed in the coil-bugs pad), macro expansions and source syntax (~500 MB), checking's per-node maps for checkers and metaprogram queries (`node_types`, `node_scopes`, `node_decls`: ~130 MB), and checked bodies and their CIR.
  - What a metaprogram builds lives in its expansion's scratch (`meta.loom`: scratch frames; `loom.rt`: syntax-heap). What it returns is promoted out (`loom.rt`: promote-syntax) before the scratch is freed.
  - Pure syntax host calls build in scratch. Host calls that do compiler work get promoted syntax, so the compiler never holds scratch.
  - Lists the walks make are freed (`loom.rt`: release; the flow language's `flow each owned`).
  - Lookup keys use a reused buffer (`lookup-key`, `decl-key`).
  - Each function is lowered into one reused CIR function, and an exact-size copy is kept (`copy-finished!`, as the reference does).
  - Loom has no general reclamation. Remaining garbage is mostly checker records and short-lived texts (callee names, argument places).
  - Every test script runs our compiler, and what it built, under `tests/capped.sh`: 4 GB and a time limit by default; `CAP_MB` and `CAP_SECONDS` change them.
  - Runaway cases stop as errors:
    - instances nested more than 64 deep;
    - a macro whose expansion is its own call;
    - more than 4096 nested expansions.
- **Stack:** the compiler runs on a thread with a 1 GB stack (`main.loom`), since its walks recurse per level of nesting, which the reader allows 2000 deep (tests/programs/core-deep-nesting).
- **Layouts:** `src/layout.logic`, with every layout mistake as a rule.
- **Bitfields, destructuring, match, defer, operators:** typing rules in `src/forms.judge`.

## coil.jit (2026-11-22, on main)

A program that imports `coil.jit` gets this compiler compiled into it. `load.loom: link_compiler` loads the package the compiler was built from (`REWRITE_SOURCE`, or `build/PROFILE/..`) as a dependency. `coil.jit` is its facade, `src/jit-api.loom`: the reference's names and types, written in Loom, which gained `impl T for X { fn … }` and `derive T for X;` for it. The linked compiler's modules count as the toolchain's, not the program's (`engine.loom: user_module?`).

- **Sessions** (`src/session.loom`, rules in `src/jit.logic`). A session keeps the compiler that checked what it accepted.
  - Each submission is checked in a copy (`load.loom: clone_compiler`), on a thread with the compiler's stack.
    - Its forms go to the modules it declares, or else to the module the session is in (`jit.session` at first).
    - Its entry is `(defn* __coil_jit_entry_N [] (-> i64) ENTRY)`.
  - Publishing lowers the code the session has not published yet.
    - `engine.loom: load_published` loads it natively. `load_published_llvm` builds it with LLVM in process into a library (linked by clang) for an Llvm session.
    - Then the entry runs on the caller's thread. A result of 0 accepts the submission, and its code becomes a generation.
  - A discarded copy gives back what it changed in shared records (`load.loom: discard_copy`).
  - Every candidate starts a new impl generation, so process-wide logic tables never answer with a discarded copy's types. The count is the process's (session.loom: `generations_word`), not each session's: two sessions that numbered alike declared the library's types alike and found each other's impls (a second session in a process refused `(len sb)` of a StrBuf).
  - A session's copies number their locals from one count (load.loom: `LocalIds`): an instance a discarded copy made of a shared generic kept its locals' numbers, and a leaf-inlined body binds its parameters by number among its caller's.
  - Its code takes the session's atexit before the runtime's routines (engine.loom: `process_address`): a rejected candidate's debug allocator (coil.safety) registered its report with the C library's, and the process crashed at exit in code let go.
- **Transforms in a session.** They see the submission's modules plus those it newly loads (`Submission`). Forms a transform gives back are checked again from a fresh copy until the transforms settle.
  - How the next round takes each module given back is jit.logic's `given_back_as` (2026-11-24): the submission's modules, one a transform made, and one it loads that a transform before expansion changed are submitted again; one it loads whose expanded program a transform after expansion changed is a replacement: the round loads it as written (its compile-time code compiled from that), then gives it its program in place (check_submission, `reindex_module`), its definitions keeping their symbols (load.loom: `release_symbols`). Before, the library's modules coil.safety rewrites were re-read with its `rt/…` calls before coil.safety was loaded ("unknown module alias rt" in coil.meta-runtime): every Jim widget's safety prelude failed. Test: `tests/jit-sessions.sh safety_prelude` (tests/jit/safety_prelude.coil).
  - Indexing before the before-expand transforms is tolerant (`Compiler.tolerant`): a mistake there is raised only if the transforms leave the form as it was.
  - `code-session-*` give the session's Code state: active, submission, state, stage!, staged-state, rejected-state, condition!.
- **Redefinition** (load.loom: `declare_name`, `retire`, `retire_impls`, `session_symbol`):
  - A function redefined without retirement is refused: "static definition … already exists".
  - An accepted alias may be pointed elsewhere, once per submission.
  - `retire-*` forms take effect in written order, whatever wrote them.
  - A function or def whose symbol the state already gave out gets `.vN`.
  - A session's structs, sums and traits carry a version, and type identity includes it (`types.loom: type_identity`; naming.logic: `versioned_name`), so tables and instances keep two types of one name apart.
- **Also built:**
  - generations, tokens and leases, reclaim, `jit-symbol-at`
  - environment values: check, save/load with header, length and digest, dependencies
  - `load-project!`, source providers with designated entries, source origins
  - repairs, the source graph, `set-environment` (the toolchain is the compiler binary's digest unless stamped), `COIL_META_MAIN`
- **Fixes that also hold outside sessions:**
  - a struct's alias constructs the struct
  - a duplicate trait impl is refused as the reference refuses it
  - an alias target is looked up by its own mark
  - a module's definitions are what has a kind
- **A program's own state** (`main.loom: build_with_state`, `session.loom: adopt`):
  - `coil build FILE --emit-state STATE` checks FILE as the first submission of a session (code session active, submission 1), lowers every definition of the program's own modules (entry module and those under its roots), links an ordinary executable, and writes the state: `program MODULE ENTRY-SYMBOL NUMBER`, `roots`, then the submissions.
  - The submission's entry returns a number of the build's own; `jit-session-adopt!` re-checks the submissions with the saved roots and entry module, calls that entry through `dlsym` and refuses (-3) a state whose number differs.
  - Then every function and def of the state that the process has is bound by `dlsym` (`bind_program`), and static cells too, at publish (`engine.loom: bind_process_cells`).
  - A function's static cells are named by its unversioned symbol (`Compiler.versioned_from`, `lower.loom: static_base`), and published, so a function defined again keeps them.
  - Instances of library generics bind to the program's (`session.loom: bind_process_instances`): a session's `type-id` is the program's.
- **Metaprogram failures in a session** end the worker thread, not the process (`meta.loom: compile_ends`, `Escape` in process word 7); the session rejects the submission with the message.
- **Retirement:** compile-time code built against a retired struct or sum is built again when next used (`load.loom: retire_types`, `engine.loom: macro?`); a macro that no longer builds is no macro, and its call says to define it again. A retired impl forgets the instances made for its type (`retire_instances`); new ones get symbols of their own (`dispatch.loom: instantiate` through `session_symbol`).
- **Dependency facts** name definitions as written (`check.loom: dependency_owner`), record struct and sum declarations, matches and const reads, are forgotten on retirement, and a transform before expansion is answered from the accepted state (`meta.loom: told_dependencies`).
- **Loom lists** iterate through the live list up to the length they had (`rt.coil: ListIter`): a loop whose body grows the list read freed memory before.
- **A saved state holds what its compilation read** (2026-11-23), as the reference's saved Env holds its loader's state: each file a module or `include-str` read, each cimport's bindings and the names they bound (`Compiler.kept`, `load.loom: kept_file`, `held_text`), and the file each module it loaded was in (jit.logic: `saved_kept_header`, `saved_kind?`). Loading or adopting the state reads them in place of the files and clang (`Compiler.held`); a module nothing finds any more is where the state's build found it (`require_module`), and one the state never loaded is found as a build finds one. Saving a loaded state gives the same bytes. `tests/jit-sessions.sh held_files` (tests/jit/held_files.coil): the imported module is changed, then removed, after the build, and the adopted state still reads it as built.
- **Tests:** `tests/jit-sessions.sh [FIXTURE…]` runs `../coil/tests/jit` as the reference's `jit-static-session.py` does, including its adopted-state, namespace-file, source-graph and jit_expose steps. Hosts compile the compiler from source, so don't edit `src/` while it runs.
  - 2026-11-22 evening: 57 of 57. 2026-11-24: 59 of 59 (with held_files and safety_prelude, this repository's tests/jit). A copy of Jim (../jim-coil-rewrite) built by this compiler passes its 187 tests.
- **Left:**
  - `coil repl` on sessions, and the jit-single-form, installed jit-sdk and repl tests
  - shipped units of `coil.jit` for an installed toolchain (an adopted state that imports coil.jit re-checks the compiler's sources)

## Parity against the reference's own tiers (2026-11-22, night)

Measured with the reference's scripts and oracle run against this compiler:
- `tests/golden.sh [compile|link|no-hang|all] [STEM…]`: the reference's diagnostic goldens through its oracle. 40 of 40.
- `tests/reference-harness.sh`: its fast-tier shell suites (meta, readers, projects, cli sections) and, as `oracle:diag:SET` / `oracle:corpus:LANE`, its oracle. Fast-tier shell checks: about 555 of 561; corpus lanes native, llvm, safety, native-debug, native-quick and opt3 all pass.
- `tests/stdlib-suites.sh`: its stdlib test suites, 8 of 8.
- Its examples workspace (`scripts/tests/fast/examples.py build|test|native|safety|fmt` with `COIL` set to a capped wrapper of this compiler): all pass.

Bugs those found and fixed (beyond diagnostics wording and placement): a list loop that grows its list read freed memory (Loom's ListIter); a store through a raw pointer dropped the old value; `cast` of a reference converted its address; a match arm's sequence pattern was refused; a re-indexed trait put its methods over same-named functions (`keep_types`; the coil.safety build); two declarations a macro named under different marks shared one symbol (`naming.logic: declared_symbol`); a borrow could be returned as a pointer; `(dyn T)` of a trait without trait objects was accepted; unused functions' signatures were never checked; impls that tie were not refused as ambiguous.

Later the same night: the reference's `simd.py full`, `generated-modules.py`, `guide-demos.py`, `aggregate-ir-scan.py` and `provider-artifacts.py` pass too.
- coil.simd on LLVM: `vector-ir.logic` gives each vector operation LLVM has instructions for as LLVM IR (a function of `Unit.ir_functions`, alwaysinline), so LLVM selects NEON's TBL, the movemask sum and vector adds; shapes of a non-power-of-two lane count and the native backend go lane by lane.
- The backend a command uses when none is named is the reference driver's: native for an unoptimized build, run, test, build-unit or check; LLVM otherwise (`cli.logic: default_backend`). `tests/selfhost.sh` compares native objects explicitly.
- Generated modules (`generated.loom`, `generated.logic`): `generated-unit!` while a reader runs registers NAME's interface (a module importers read, from `Compiler.virtual_sources`) and its owner (the implementation, its interface's types and imports, an export-c and a witness extern for each interface extern). After the program, each owner is compiled by a compiler of its own (`main.loom: owner_compiler`, `compile_owner`) into an object linked with the program's; `check` checks each; `emit-obj` combines them with `ld -r`. Tabled relations' answers are forgotten between compilations (`loom::memo_reset!`), as they hold one compilation's types.
- The logic DSL unifies: a pattern name already bound is tested (`dsls/logic/relations.coil: premises`, `dsls/expr/compiler.coil: test-pattern`).
- `--use` modules (and a project's metaprograms) are imported whole into the entry (`load.loom: with_entry_uses`).

Then the comprehensive tier: `c-abi.py`, `freestanding.py`, `declarative.py`, `compile-errors.py`, `fuzz_gate.py`, `prop.sh`, the regex reference test and `oracle.py corpus safety --all` all pass; `jit-single-form.py` passes its transcripts (its COIL_JIT_TRACE work trace is the reference's internals).
- `coil repl` is a terminal over a JIT session (repl.loom on session.loom), as the reference's is: definitions compiled into the session with coil.repl's Var policy, expressions as entries that print their values; :type, :compile, :load, :defs, :reset. About 6 times faster than the file-based one it replaces.
- LLVM path ABI: a struct result goes through `sret` (x8); addresses are `ptr` (a 32-bit target's pointers are one register); narrow arguments are `signext`/`zeroext` at calls; short-vector aggregates (HVAs) travel in SIMD registers (`abi.logic: float_leaves`, CIR `T_V128`); a scalar self-call in tail position is `musttail`.
- Bare metal (`target.logic`): ELF objects get function and data sections; a `-none` target's module defines weak memcpy/memmove/memset/memcmp and marks every definition "no-builtins"; RV32 is built rv32imc without PIC, bare-metal AArch64 with strict alignment; `defcc … :lower (cc/Reset)` makes a function the image's `_start` in `.text.entry`; inline LLVM IR that calls `asm` is given to LLVM as written (`inline-ir.loom: passed_through`); `linker-address` is implemented.
- Defaults as the reference's: `-O3` for every command but the unoptimized build family; `emit-obj` of a program with no main defines its own modules' functions, and one with export-c's keeps the rest internal.
- Integers wider than 128 bits (i256, u512, i200 …), as the reference has them: on the LLVM backend only, laid out in 16-byte steps and kept in memory like aggregates; each primitive and conversion of one is LLVM's own instruction on iN in a function of IR (`big.loom`, `big-ir.logic`); a literal is its bytes (`EBig`); the checker refuses one where the native backend would compile it (the reference's aborts there).
- `--backend wasm` (WebAssembly through LLVM, wasm32 by default) and `coil interp` refuse a function that computes with an integer wider than 64 bits, as the reference's wasm backend and bytecode interpreter do; `coil interp` refuses machine code; `COIL_META_INTERP=1` refuses compile-time code with wide integers, as the interpreted metaprogram engine does (corpus interp and meta-interp lanes pass with --all).
- Installable: `tests/install-toolchain.sh PREFIX` lays the compiler out as the reference's installation (bin/coil, bin/coil.toolchain (its identity), its tools, bin/native's bundled archives, lib/coil/stdlib, prelude.coil, the compiler SDK for coil.jit, a prebuilt lint profile, and the SDK prebuilt as units: lib/coil/units/<backend>/jit-<impl>/coil.compiler.jit_api for llvm and native). The compiler finds an installed library and SDK beside its bin, and says where it looked when there is none.
- Warmed coil.jit (units.loom: shipped_unit; units.logic): the SDK facade is module coil.compiler.jit_api, which the library's coil.jit re-exports. An installed compiler links a fresh shipped unit in place of compiling the compiler: a coil.jit program builds in under a second, against 19 s and 3.5 GB from source. A missing one is built on first use (beside the library if writable, else ~/.cache/coil/units), by build/run/test/fuzz/verify/emit-obj only. Units and lint profiles record their sources by library-relative names and their compiler by the .toolchain identity, so a copied or re-signed toolchain keeps them and writes nothing into itself. A unit's interface keeps only the imports its forms use, and names its module. The reference's installed-toolchain layout, allns, repl and jit-sdk sections pass, except "builds on its library state" (no library-state cache: below).
- The REPL reads an expression as a source of its own, `<repl>`; `code`/`codebuilder` are spelled as the reference spells them.
- Fixed: `naming_module` read hygiene marks as source ids (a `--use`d module could take over name resolution); hoisted comptime functions are module forms, so an after-expansion transform keeps them; a const's `fn*` takes its declared type; `(alloc-static … :elements … :as "sym")` keeps its symbol; a library module is the stdlib's directory or the prelude, not everything beside it; a JIT session's metaprogram reports are its diagnostics.

- Checked as the reference checks: `coil build` (every command that compiles a program) checks every function of the program's own, used or not; a generic body checked as itself takes its const parameters' values, blanket impls' traits, a Callable bound's packs and call syntax, reflection over a parameter, and lanes of a parameter's count. A file is compiled in the project of the working directory (./Coil.toml), not one above the file, and in none when COIL_NAMESPACE_ROOTS gives the namespaces (as the reference's driver applies ./Coil.toml only without it); beside a workspace that is no package, the file's directory is a root too (project.logic: file_owns_tree?), as the reference's loader indexes it. A project's namespace index reads each file for its leading (module NAME) only, as the reference's does, and lets the text go (loom rt: release-text): building a member of a workspace whose root holds a large tree peaks as a standalone build does (the reference's project-scan-memory part 1 passes; 297 MB became 74 MB). `coil check` accepts what only making code finds wrong (inline IR LLVM would not take, an extern taking a slice) and a Code program's main (cli.logic: generates_code?). The trait reflection primitives (code-trait-method-count/-name, -arity, -ret-type, -param-name, -param-type) and defdyn's marker. Every reference test file's `coil check` agrees with the reference's except those that import the reference's own compiler modules.
- externref (hostref.logic): the type, and every place that would put one in linear memory refused as the reference refuses it (a cast target, an ascription, an element, a field, a type argument, a trait call). Its code is made for a WebAssembly target (2026-11-23, branch externref):
  - CIR has a host reference type, REF (upstream ../coil 3fbe0d14: cir.ops `type REF = 6`; the direct plans refuse a function holding one, refusal 11, and the module's adapter fails on one; an undefined REF variable is the null reference). lower.loom lowers an externref as a REF value: never a slot, never shown to a debugger (debuginfo.logic: shown?), passed and returned as one (abi.logic: the Reference class).
  - The LLVM printer spells it as the LLVM that reads the module does (hostref.logic: llvm_reference_type, by the linked libLLVM's LLVMGetVersion): `target("wasm.externref")` from LLVM 23, `ptr addrspace(10)` before; its null `zeroinitializer` or `null`.
  - LLVM's wasm backend writes a select of references untyped, which engines refuse (llvm-project 206650): a module holding references is optimized and printed (llvm-object.loom: optimized_text), each select of references made a branch and a phi again (llvm.loom: branch_reference_selects, as the reference's llvm-branch-reference-selects!), and its object emitted without running the passes again.
  - For any other machine, a function that holds one is refused where it is defined (hostref.logic: codegen_mistake; the reference aborts there: "cga64: externref reached native layout").
- What else wasm.py needed, now done: isize/usize are the target's word (32 bits on wasm32, types.loom: integer_named, as the reference's parser has them); a C result narrower than a word, or an address, is typed as C has it in LLVM IR at C calls and in C entries (lower.loom: c_result_flags, Lowered.result_flags/c_results; llvm.loom: defined_result, c_result), as parameters already were, so a wasm module's imports and exports have C's signatures; a wasm module defines the reference's weak runtime (target.logic: wasm_runtime_*: memcpy/memmove/memset, the 128-bit compiler-rt functions) and exports what the reference's finalizer does (main, export-c's, __heap_base, __stack_pointer, the function table) instead of every function; an integer constant cast to a pointer of another width is laid out at that width ((cast (ptr i8) 1) on wasm32); a namespace no project or library has that the toolchain's SDK declares (native.buf, of the backend it carries) loads the SDK's packages, as the reference's bundled library has them (load.loom: load_sdk; their modules are the toolchain's, and never replace the program's modules or reader suffixes). wasm.py passes in full (wasm32 at -O0..-O3, under coil.safety, wasm64, the misuse diagnostics), also with clang 21's spelling.

- Generated-unit owners compile in the compiling process, as the reference's contract requires (an owner's compile-time code sees the compiler's own pid), each in an arena of its own (loom rt: heap-arena-open!/close!/free!: what Loom code allocates comes from it on the thread that opened it; its chunks are mapped from the system and unmapped when it is let go, as malloc kept freed small regions resident), with its metaprograms' allocations, its compile-time code (Compiler.meta_images, unmapped) and its syntax scratch given back when its object is written; a unit's CIR is released once its code is made (lower.loom: release_unit). 64 generated units peak as one does (179.9 MB against 178.6 MB on macOS, 0.5 MB more on Linux): the reference's generated-unit-memory passes at 16 and at 64 units.
- Performance (measured 2026-11-23, best of 3, aarch64-darwin, against the reference coil d25acf994981): the optimized compiler (`coil build --release`, LLVM -O3; what install-toolchain.sh installs by default) checks a trivial program in 0.050 s (reference 0.062 s) and corpus/types_traits.coil in 0.096 s (0.112 s); builds them in 0.119 s (0.117 s) and 0.194 s (0.172 s). The debug build (native backend, -O0) is about 3x slower. The release compiler passes run.sh, corpus and the stdlib suites.

- Linux x86-64 host (2026-11-23): the compiler builds with the reference on x86-64 Linux (computer.jimmyhmiller.com, ~/claude-x64: the reference bootstrapped from its seed beside this package) and self-hosts there (stage 2 and 3 objects identical). What it assumed of macOS is the machine it was built for (host.loom: built_arch, built_os; target.logic: host_triple, host_object_triple, links_here, system_link_flags (-lm), gathers_debug_map?, unit_library_name and shared_library_flags (.so)); dlsym's RTLD_DEFAULT, the main-thread test and pthread_join (through coil.thread) are each system's. Compile-time code runs on x86-64 through the declarative backend's x86-64 plans (native-x64.loom, native.logic: engine_isa), the runtime's 128-bit division and glibc's static atexit taken from this compiler's own link. The native backend writes x86-64 ELF (elf.object, from the backend's x64/elf.layout, with the writer's DWARF sections, local and weak symbols; object.rt gained a section's index and a relocation's addend), so a debug build on Linux is native as the reference's is; gdb reads its lines. C calls on x86-64 follow System V (abi.logic: sysv_class, eightbytes by the data in them, MEMORY by value on the stack, LLVM's byval), as the reference's native backend classifies them. On Linux: run.sh 124 of 126 (the 2 are files the reference itself cannot run there), corpus 18 of 18, stdlib 8 of 8, the reference's C ABI suite passes (llvm, native, and each against the other) but for its ASan variant, which needs a clang ASan runtime the host lacks. x86-64's native backend writes pinned-register trampolines (native-x64.loom: trampoline_code), refusing a convention that pins more than C's six argument registers. JIT sessions run on Linux (jit.logic: native_host?), where a program a session runs in is linked -rdynamic (target.logic: export_dynamic_flags) so a session binds the program's instances, a session's LLVM library is a -fPIC .so, and dlopen's RTLD_GLOBAL is glibc's 0x100 (host.loom: rtld_now_global; Darwin's 8 is glibc's RTLD_DEEPBIND). The JIT fixture scratch_footprint calls proc_pid_rusage, which only macOS has. On Linux: JIT sessions 56 of 57 (scratch_footprint), the reference's harness passes but for what the host cannot do (its clang has no ASan/TSan runtimes and no wasm32 or RISC-V target) and the 3 trace checks that fail on macOS too; an object a shared library holds (a unit's, --shared) reaches its symbols that are not its own alone through the GOT (native-x64.loom: x64_image's shared, x64_module_image's). cimport reads a typedef's untagged record through clang 20's ElaboratedType.
- DWARF: a local or parameter the compiler made, with no place in the source, is DW_AT_artificial with no decl_file (llvm-dwarfdump --verify found file index 0 in both Mach-O and ELF).

Left from those tiers: on the Linux host, the ASan/TSan/wasm/RISC-V checks (its toolchain lacks them). Not pursued (decided 2026-11-23): the checks that read only the reference's COIL_TRACE lines (reader units released or kept, tower generations, its library-state cache's `library-state.used`); this compiler's results there match. Not imitated, as they read the reference's internals: extern-prototypes (its dump-load tree), pipeline-differential (its dump-checked/dump-mono), jit-static-session (it builds the reference's own coil.jit unit), project-scan-memory's frontend.load arena trace.

## Native code generation: compile speed and debug builds' code (2026-11-24)

Compile speed (a program of N functions, `bench/gen.sh`; the release compiler; one hyperfine run each):
- An image named its symbols one by one with `image::symbol!`, which looks for each among those before it: 16000 functions spent most of code generation comparing names. `native.loom: unit_image` gives the image the unit's names under the unit's numbers (each is the unit's once, `symbol_id`); a runtime routine's symbol is looked up once (`routine_symbol`).
- Each DWARF row named its file by `shown_path`, which asked the file system whether a prelude exists: once per source now (`debuginfo.loom: file_of`).
- The unit's entries were written twice, the first time to learn where each type's entry would be. A type is referred to before it is written by a forward reference that the writer patches (`dsls/dwarf/rt.coil: forward!`, `resolve!`, `patch-forward!`; `debuginfo.loom: part_ref`, `place`). Same bytes.
- The object language copied code and sections a byte at a time; whole now (`dsls/object/reader.coil`, `rt.coil: add!`).
- The quick plan compiles a unit's functions on worker threads, as the reference's backend does a module's (`host.loom: spread`; `native.loom: quick_work`, `compile_quick`, `quick_compile`, x86-64's `x64_quick_compile`): each function into a state of its own, placed in the image in the unit's order, so the object is the same for any number of threads (COIL_NATIVE_SERIAL=1 gives one). At most one thread per 64 functions; one while COIL_CODEGEN_TIMINGS is on, as the reference's generation-threads.
- 16000 functions: 1.62–1.83 s before, 1.19 s after, reference 1.01 s; 8000: 0.82–0.90 s, 0.63 s, reference 0.52 s. What is left: checking is ~60 ms slower than the reference's (the front end); lowering takes ~60 ms at 16000 (the reference's ~30 ms, which it overlaps with compiling and DWARF on two more threads); dsymutil is the same for both. Lowering in a pipeline with compiling, as the reference does, needs each function's references to later functions known before it compiles (`Unit.external`), and the unit's lists not grown while a worker reads them; not done.

Generated code of a debug build (the reference's own lowering choices, codegen_native.coil):
- A `(mut x)` local read and written only by load and store! is a variable, not a frame slot (`storage.logic: cell_use`, `cell_in_register?`; `lower.loom: decide_cells`, lazily from the first let of such a local, as scan-let-lazily! does). Its address taken any other way (an argument, take!) keeps it in memory.
- A local no assignment changes is its value, not a variable (`lower.loom: hold_scalar`): a variable was carried around every loop it was live in.
- A debugger is told where the quick plan keeps such a local (a location list, DWARF 4 `.debug_loc`; `debug.dwarf: followed_local`; `debuginfo.loom: write_followed`; the plan's `track`/`loc_*`, `Lowered.follow`), or its value when it is a constant, as the reference's dbg-bind! does, instead of storing it to a frame slot at each let. Mutable locals keep their frame copy; parameters theirs. A match's bindings are not told of (the reference does not describe them) and no longer get a frame copy. ELF relocates the list offsets (`native.logic: debug_offsets_relocated?`).
- A condition that is an and, or or not branches by its parts (`lower.loom: lower_branch`) instead of making a truth value to test; a branch no path reaches ends there (`join_from`).
- An if or do whose value nothing uses makes none (`lower_statement`): a `when` carried its value through the join.
- A record or variant is built word by word (`store_parts`): a word of whole integers is made in a register and stored once, zeroes where no field is; the memzero before every construction is gone. No byte is left as the slot held it.
- hashmap 0.87 s → 0.68 s (reference 0.69 s); logscan 6.43 s → 5.19 s (5.59 s); huffman compress 0.50 s → 0.39 s (0.44 s); coil-stogir-declarative `fuzz 200 1` 0.64 s → 0.50 s (0.53 s). lldb and gdb show the followed locals; `dwarfdump --verify` passes.

## LLVM partitions: the optimized build in parallel (2026-11-24)

An optimized build through LLVM wrote the program as one module and ran one `clang -c -O3` on it; the reference lowers it into eight modules its threads compile at once. Ours does the same with processes: `main.loom: write_objects` asks `partitions.logic: partition_count`, `llvm.loom: partition_plans` makes each module's plan, each module is printed on a thread of its own (`host.loom: spread`; printing only reads the unit) and compiled there by LLVM in a context of its own (since 2026-11-24 evening, "LLVM in process" below; before, by a clang process each), and the link takes the objects.
- **Every decision is in `src/partitions.logic`:** whether a build is split (`partition_count`: an executable linked here through LLVM, not `--single-module` or a profile's `single-module = true`, no sanitizer or fuzz coverage, no `--target`, no generated modules, no debug information, at least 256 functions or COIL_PARALLEL_CODEGEN_MIN_FUNCTIONS); the order the cut takes functions in (call order from the entries, `root_first?`, `follows_user?`, source order `placed_before?` for the rest); a function's weight (`partition_weight`, CIR instructions); the cut (`partition_after`, equal weight); which functions their users draw to their module and how much a module may take (`drawn?`, `users_home`, `holds?`: what a loop runs, up to twice a share); what a module copies (`copy_limit`, decaying seven tenths a copy deep; `copied?`; `datum_copied?`: read-only data as available_externally copies); where a datum lives (`datum_home`); how a symbol is bound (`partition_binding`: a local one another module uses is promoted to hidden, as llvm-promote-local! does); the order modules are started in (`started_before?`).
- **The printer** (`llvm.loom: module_text`) prints the whole program (`llvm_module`) or one partition (`llvm_partition`) from a `Plan`: what the module defines, what it copies (available_externally), and a symbol another module defines declared with its definition's signature (`declare_program_symbol`, `signature`), hidden when promoted. Instance statics are weak (units.logic: program_binding), defined once, declared elsewhere.
- **Tests:** `tests/run.sh` and `tests/corpus.sh` have a third lane, `partitions` (`--backend llvm --release` with COIL_PARALLEL_CODEGEN_MIN_FUNCTIONS=1, so every program is split). `JIT_BUILD_FLAGS="--release --backend llvm" COIL_PARALLEL_CODEGEN_MIN_FUNCTIONS=1 tests/jit-sessions.sh` builds the hosts split: 53 of 58; the 5 left (adopted_state, held_files, host_environment, jit_expose, namespace_file) fail the same as one module and with main's compiler, a bug of release LLVM session programs that predates partitions (pad coil-rewrite-declarative-jit).
- **Measured** (release compilers, one hyperfine run per row, before = main 74e2425; seconds): corpus numerics 0.486 → 0.313 (reference 0.262), types_traits 0.444 → 0.300 (0.241), control_collections 0.561 → 0.331 (0.277), memory 0.466 → 0.297 (0.322); examples wordfreq 0.482 → 0.279 (0.440), logscan 0.651 → 0.363 (0.340), huffman 0.591 → 0.331 (0.321), pathfind 0.375 → 0.255 (0.273), kvserver 1.452 → 1.144 (0.935); difflang 2.569 → 0.912 (0.709); the compiler's own `build . --release` 61.8 → 21.8 (reference `coil build --release` 74); the generated programs (bench gen.sh) 1000: 0.250 → 0.417 (0.609), 4000: 0.635 → 2.321 (2.432) — as one module LLVM propagates main's constant argument down the whole chain and folds it; split, each module's chain is LLVM's inliner's quadratic work, as the reference's is.
- **Generated code** split vs one module: equal on collatz, sieve, hashmap, shapes, the corpus, difflang, coil-stogir-declarative; slower on huffman (+9%), logscan (+8%), wordfreq (+5%), pathfind (+6%), mandelbrot (+3%) — what a single module inlines and specializes across the whole hot path; the reference's split code of those is 2x slower (call order fixed its logscan loss: 1.84 s → 0.83 s; drawing looping functions to their users brought wordfreq from 0.236 s to 0.176 s). The compiler built split is 2–6% slower than built as one module. `--single-module` keeps the one-module code.
- Not split by the 256 threshold, as the reference's: lru (201 functions; split it builds in 0.22 s against 0.30 s, the reference 0.19 s, which counts more functions than ours).

## LLVM in process (2026-11-24, evening; branch llvm-in-process)

Every LLVM module (a whole program, a partition, a compile-time library, a session's code and its exit shim) was handed to a `clang -c` process, each paying LLVM's start-up and its IR parsing; the reference links libLLVM and runs each module on a worker thread in a context of its own (its src/compiler/main.coil: emit-lowered-object, emit-partitions!, LLVMPartitionJob). Ours now does the same.
- **Linked:** Coil.toml `[native-dependencies] llvm = { flags-command = "llvm-config --ldflags --libs --system-libs" }`, as the reference's src/compiler/Coil.toml. macOS: `/opt/homebrew/opt/llvm/lib/libLLVM.23.1.dylib` (otool -L). Linux (computer.jimmyhmiller.com): `/usr/bin/llvm-config` is LLVM 21 (`-L/usr/lib/llvm-21/lib -lLLVM-21`; ld.so finds libLLVM.so.21.1 in /lib/x86_64-linux-gnu), every target built (the PATH clang there is 20, x86 only, which now only links). The compiler's own self-build links it too (our `[native-dependencies]` runs the flags-command); the artifacts (coil-fmt, dsl-fmt, coil-balance) select no native dependency and stay without it.
- **Decisions, `src/objects.logic`:** the route (`object_route`: in process, except coil fuzz's coverage build, which stays clang's SanitizerCoverage with its ignore list, as the reference's fuzz build hands IR to clang); the target machine's triple (`object_triple`: an unversioned macOS triple gets the 11.0 floor host objects record), CPU and features as clang's driver picks them (`llvm_cpu`: apple-m1 for a Mac or simulator, Apple phones by OS version, penryn/core-avx2 on Intel Macs, x86-64, generic-rv32, generic; `llvm_features`: `+m,+c,+relax` on RV32, `+strict-align` on bare-metal AArch64), relocation (`llvm_reloc`: static on bare metal and wasm, PIC otherwise), the code generation level (`codegen_level`), the pipeline (`pipeline`: `default<On>` then `asan<use-after-scope>`, `tsan-module,tsan` or `msan<eager-checks>`, what clang's -fsanitize turns on), the pass builder options clang's driver sets (`vectorizes?`: loop and SLP vectorizing, unrolling and interleaving from -O2), ELF section groups in place of -ffunction-sections/-fdata-sections, which the C API cannot set (`groups_definitions?`, `grouped?`: each definition in a nodeduplicate comdat after optimizing, as the reference's llvm-group-definitions!), dropping local value names after parsing, but under a sanitizer, whose frame descriptions name locals (`discards_local_names?`), and the failures' wording (`object_mistake`).
- **Glue, `src/llvm-object.loom`:** the C API externs; `initialize_targets` (AArch64, X86, RISCV, WebAssembly, with their asm printers and parsers); `module_buffer` (the IR text copied into an LLVM memory buffer, so the arena it was printed in is let go first: `llvm.loom: llvm_module_buffer`); `make_object` (a context of its own with a diagnostic handler that keeps the first error and says warnings; parse, triple and data layout set from the target machine as clang's -target sets them, verify, `LLVMRunPasses`, group, emit to memory, written with write_file, so an unwritable path is `Ok(false)` as a native object's is); `optimized_text` (wasm modules holding host references: optimized and printed, then branch_reference_selects, then emitted without passes); `llvm_version_major` (LLVMGetVersion, which now spells externref, not `clang -dumpversion`).
- **Callers:** `main.loom: write_object` (one module), `write_objects`/`compile_partition` (each partition printed and compiled on its own `spread` thread), `engine.loom: host_object` (compile-time libraries, session code and exit shim; then linked by cc/clang as before). Links still go through cc/clang.
- **Same objects:** emit-obj of the corpus and bench programs is byte-identical to the clang route's at -O0..-O3, --release -g, --sanitize=thread and undefined, and --target wasm32; executables built --release (split) have identical code (llvm-objdump -d) for shapes, collatz, hashmap, numerics, kvserver, wordfreq, logscan, huffman, pathfind, mandelbrot, lru and difflang, so generated code runs as before. Differences: ELF objects (cross Linux, bare metal) group sections instead of naming them per function and lack clang's `.llvm_addrsig` (their code is the same); an ASan object's code is the same, its globals name their module `coil` (the IR's source_filename) where clang's named the temporary .ll file, and its two start-up entries are in the other order. On ELF the C API's target machine puts static constructors in .ctors, not .init_array (only a sanitizer makes one; GNU ld moves them into .init_array).
- **Measured** (release compilers, aarch64-darwin, one hyperfine run per row with all three, ms; before = main 6da3d7f): hello 154 → 126 (reference 159), collatz 179 → 145 (161), sieve 183 → 145 (158), hashmap 183 → 145 (155), shapes 207 → 172 (153); corpus control_collections 307 → 275 (266), ffi_abi 228 → 195 (188), machine_code 167 → 131 (161), memory 268 → 235 (302), numerics 284 → 257 (245), ownership 229 → 198 (209), sums_match 220 → 185 (184), types_traits 280 → 245 (235), comptime 370 → 337 (12193); examples calc 239 → 207 (268), config 338 → 310 (525), huffman 306 → 271 (304), kvserver 1060 → 1026 (891), logscan 336 → 305 (327), lru 202 → 169 (182), mandelbrot 263 → 238 (306), pathfind 233 → 203 (264), statemachine 223 → 186 (257), wordfreq 261 → 229 (432); difflang 750 → 740 (604); the compiler's own `build . --release` 19.57 s → 19.66 s (reference 70.9 s).
- **Cost:** libLLVM's load and static initializers, ~12 ms, are paid by every command now, as the reference pays them: `check hello` 62.8 → 74.6 ms (reference 62.3), a debug build of hello 136 → 150 ms (119). Loading it only when a command makes LLVM objects (dlopen, perhaps on a thread while the front end runs) would take that back; not done, as the reference links it.
- **What is left of the gap:** kvserver's step: done, see "LLVM IR size" below. difflang's heaviest partition and its check: done, see the next section. The compiler's own build is held by its heaviest partition (9.1 s of code generation either way). shapes, numerics and types_traits are behind by what their check is behind.

## difflang: partition balance and the front end (2026-11-24, night)

difflang's `build --release` took 0.74–0.79 s against the reference's 0.61–0.65 s, and its `check` 0.37–0.38 s against 0.29 s.
- **Partitions:** the cut was even (each module 4750–5061 of 39786), but drawing (`holds?`: up to twice a share) moved 5000 more into module 0: in difflang nearly every function is in reach of a loop (its command loop), so the whole command tree was "looping" and followed its callers until module 0 was full. The build then waited on that module (11293 with copies, 0.42–0.47 s in LLVM; the others 0.14–0.23 s). The reference does not draw at all (source order, equal weight). Now a module is drawn at most `drawn_excess()` (1024, ~45 ms of LLVM at -O3) past its share, as well as at most twice it (`partitions.logic: holds?`, `drawn_excess`); only programs whose share is over 1024 feel it. difflang's heaviest module is 6814, its LLVM phase 0.34 s.
  - Tried and dropped: no drawing (wordfreq +27%, huffman +25%, pathfind +13% slower); grouping drawn functions before the cut, capped at a share (pathfind +8–15%; a Pettis–Hansen-style edge merge made logscan 2.2x slower); moving a drawn function only together with the functions that would follow it (no gain).
  - The generated code of the examples, corpus, stogir and difflang runs as before (`otool -t` identical for wordfreq, pathfind, mandelbrot, collatz, sieve, hashmap, shapes, lru, kvserver). difflang's `selftest` varies by 5–7% between builds whose hot functions (eval, inline-call, canon-atom, pack-slow, canon) have identical code and only different addresses: that's code placement, not the partition decision.
- **Front end:** found by sampling `check` from the end of `transforms` (`REWRITE_PHASES=transforms` stops the process; `sample PID` then `kill -CONT`). The release compiler has no frame pointers, so `sample` sees only leaf frames. A profiling build needs `"frame-pointer"="non-leaf"` on every definition, as the reference's `cg-set-frame-pointers!` sets: this compiler does not (pad coil-rewrite-declarative).
  - Every call built its mistakes' words before checking anything: `function_callee` searched every impl's trait for a method of the callee's name (`trait_declaring`) and formatted the callee's name and hint; `trait_callee` its texts; `argument_place` "argument N to 'f'" for every argument; records "'S' field N" for every field. `check.loom: Callee` now holds what is called (`Called`), and an argument's place is a `Place`; `callee_who`, `callee_hint` and `place_text` make the words only when a mistake is said. About 25 ms of difflang's check.
  - Every number in a text or key (`loom::add_int`, `lookup_key` and `decl_key`, which every local lookup makes) went through `str/format!`, a Writer a byte at a time: `dsls/loom/rt.coil: push-decimal!` pushes digits straight onto the buffer.
  - `code-line`/`code-col` (macros ask them of many nodes) read the source from its start for each (`diag.loom: position`): a Source now keeps where its lines start, made once (`Source.lines`, `source_position`), as do diagnostics' frames and the resolved dump.
  - `load.loom: lookup_in` took every name apart (`name_parts`) to ask whether it was plain (`plain_name?` asks), and `ambiguity` formatted its key (`decl_key`).
- **Measured** (release compilers, one hyperfine run per row, macOS, another test run on the machine): `build --release` reference 0.614 s, before 0.760 s, now 0.607 s; `check` reference 0.292–0.295 s, before 0.377–0.383 s, now 0.307–0.325 s built by the reference and 0.283–0.293 s built by itself. `check hello` is the same as before (0.063 s; reference 0.064 s).

## LLVM IR size: kvserver's release build (2026-11-24, night)

kvserver's `build --release` took 1.05 s against the reference's 0.92 s: its generated HTTP parser step (coil.http.parser.generated.step, a `case` chain of 3700 states) is 78% of the program, its partition is the build's critical path, and our unoptimized IR of it was 67.6k lines against the reference's 45.2k (`emit-ir`, same function). The extra lines, by kind: 8.6k getelementptr and 2.6k `mul` (an indexed address printed as mul, gep, gep 0, and every loaded pointer renamed with a gep 0), 3.9k trunc and 4.1k zext (each `(= a b)` call's i64 result narrowed to i1, widened again and tested with `icmp ne`), and 3.8k join blocks with 3.6k phis and their branches (a value returned once at the end, where the reference returns in each branch). Changed:
- **Printer** (`llvm.loom`): a pointer is made under its own name (`pointer_name`, `pointer_made`), not renamed; a constant index is one getelementptr (`constant_index`), a scale of 1 no `mul` (`scaled_index`); a comparison, a bool kept to its bit (ZEXT of 1) and a call with a one-bit result are truths (`truth_bit`, `%cN`), tested by a branch or select as they are (`condition`), and made a word only where one is used (`note_words`, `Printer.numbered`).
- **A Coil function's bool result is LLVM's `zeroext i1`** (`abi.logic: coil_result_bit?`; `lower.loom: coil_result_flags`, `result_bit`, set on Coil definitions, their unit forwarders and Coil calls; `llvm.loom: bit_result?`, `returned`); a call of one says `zeroext` too, as a function's musttail call of itself must match its result attributes (LLVM refused it at -O0; tests/programs/bool-tail-recursion). The native backend is unchanged (it reads no result flags; its callers keep a result to its width, `emit_call: canon`). With the word, LLVM's InstCombine worked through the whole chain of inlined `(= state N)` tests: -O3 of the step function and its callees 274 ms, now 240 ms (reference 207 ms).
- **A function that weighs a share starts an LLVM partition of its own** (`partitions.logic: partition_after`, given the next function's weight): the step module had main and the 172 functions before it in call order (clang -O3 -c: 0.74 s), now the step alone with its copies (0.63 s; base 0.81 s).
- The CIR is unchanged: native objects, partition weights and every other program's cut are as before.
- `REWRITE_DUMP_PARTITIONS=DIR` writes each partition's module (`part-K.ll`, K in started order, its plan weight on the first line).
- **Measured** (aarch64-darwin, release compilers, one hyperfine run with all three, 5 runs each; base = main d7c37e7): kvserver `build --release` 1.059 s → 0.878 s (reference 0.916 s); step IR 67,565 → 44,276 lines (reference 45,165), kvserver's whole module 86,571 → 60,999 (78,883). No other `--release` build of bench/src, the corpus, the examples, difflang or coil-stogir-declarative more than 0.5% slower than base (difflang 3% faster). Generated code: instructions retired within ±0.8% of base for every bench program (collatz, sieve, hashmap, shapes, the reference's src/benchmarks, mandelbrot, huffman, wordfreq, logscan, pathfind, stogir fuzz, difflang fuzz), cycles within the noise identical binaries show (±3%).
- **Tried and dropped: returning in each branch of a body's tail** (as the reference's emit-tail). Step IR 33.4k lines, -O3 207 ms, kvserver 0.83 s; but it changes the CIR, so partition weights: coil-stogir-declarative's cut drew its whole optimizer pipeline into tests.fuzz.check's module, which LLVM then inlined (that function's -O3 94 ms → 267 ms; the build 1.93 s → 2.25 s); and for a result in two registers, inlined returns meet as a phi of structs that LLVM folded late (huffman's byte loop over SliceIter's next 12% slower). The partition weight (CIR instructions) does not track LLVM's cost: weights alike, 0.79 s against 1.34 s.

## Compile-time code: memory and libraries (2026-11-23)

As the reference's metaprogram engine routes it (`../coil/src/compiler/meta/metaengine.coil`: meta-engine-setup-mode, me-setup-jit, me-setup-native, meta-build-dylib), with the decisions in `src/engine.logic`:
- **In memory** (macros, comptime, transforms, checkers, words entries): the native backend's quick plan, one function at a time, mapped into the process, on arm64 and x86-64 alike, whatever `--meta-opt` says. The reference's in-memory route builds its object at level 1 (`cgnative-build-mobj`/`-eobj` → `tl-build-mobj … 1`); before this, ours used the optimizing module at `--meta-opt=2/3` on arm64 only.
- **In a library**: the code, whole (none of it bound to code already in memory), as LLVM IR compiled by LLVM in process at the library level (`engine.logic: library_level`: `--meta-opt` when given, else `-O`, as the reference's `meta-opt-level` follows `opt-level`) and linked as a shared library with the program's `--link-flag`/`-l` flags (`c.meta_link_flags`, the reference's meta-link flags). Host operations and quoted syntax go through slots the opener fills (`fill_library`); its own copy of the meta runtime is started with the compiler's callbacks. It is opened from a private copy, so its statics are its own.
  - Reader providers always take it (the reference's "optimized engine": pipeline.coil's source-readers-compile!, expander.coil's run-read-provider-named): `engine.loom: run_provider`, once per provider per compilation (`c.library_entries`).
  - Code that calls what the process lacks (a function only a link flag reaches) takes it instead of failing (the reference's `jit-err-undefined-external?` fallback): `load_into`, `undefined_in_process`. Test: tests/programs/meta-link-flag.coil.
  - `COIL_META_JIT` set to anything but 1 sends all compile-time code there (the reference's profiling aid); `COIL_META_INTERP=1` keeps all of it in memory.
  - The cache: `~/.cache/coil/metaprog/KEY.dylib|.so`, KEY the digest of level, link flags and the IR (`engine.logic: cache_identity`); `COIL_META_CACHE=0` keeps nothing; nothing is evicted, as in the reference. `REWRITE_DUMP_LIBRARY=DIR` writes each library's IR there by its key.
- Provider artifacts and lint profiles build their image the same way (LLVM at the library level), as the reference's `provider-emit-image` uses its metaprogram object builder; an artifact's options are that level (`artifacts.logic: options_text`), as the reference records `meta-opt-level`.
- A division by zero's site in compile-time code goes through a syntax slot in a library (`lower.loom: syntax_value`); it was baked as an address, which made a library's code differ per process (and an artifact's point into the process that built it).
- Cost: readers at the debug profile's -O0 run slower than the quick plan did. The compiler's own debug build (`build . -o`, stage 1 building stage 2): macOS 27.5 s before; after, 38.5 s with no cache, 35.2 s cached, 30.1 s cached at `--meta-opt=2`; Linux 24.6 s before, 27.5–29.1 s after (cached).

## Layout of the compiler's own languages (2026-11-23)

- `dsl-fmt` (`[artifacts.dsl-fmt]`, entry `dsls/dslfmt-entry.coil`) lays out every file in the compiler's languages by its extension, with lang-kit's formatter (`dsls/langkit`, vendored from lang-kit a511c19): `dsl-fmt [--check | --write] FILE...`. `tests/dsl-fmt.sh` checks src/ and dsls/ (`--write` lays them out). The formatter changes only whitespace the grammars' space rules matched and refuses a layout that would read differently.
- Each language's layout is a `.format` file beside its grammar: `dsls/expr/brackets.format` (rules every language uses: kept line breaks, braces indent, parentheses and brackets align, lined-up comments stay), `dsls/expr/expr.format` (the shared expression language: a statement's and a block value's continuation lines one level in, an if's or while's condition and a record's fields under where they start), `dsls/logic/relations.format` (a relation's head up to `{`, a clause's lines from `yield`, premises under the first), and `dsls/<lang>/<lang>.format` for loom, logic, judge, flow (`.dataflow`), pretty, prims, lanes, object and dwarf (object and dwarf keep the author's spacing within a line: their columns are tables of bytes).
- lang-kit gained, upstream: formats that share rules (`rules;` files, `use MODULE;`), layout pairs only between grammar tokens (a `{` in a string had opened an indent), and indentation that hangs from where each indent opened (two opened on one line count once).
- The grammars capture what the layout needs: `@cond` (an if's or while's condition), `@fields` and `@inits` (a record's fields, declared and given), `@ps` (a clause's premises, as pretty's already were); the compilers read through them.
- A block-like statement followed by `-` ends there (`dsls/expr/expr.syntax`: Op2): `while c { … }` then a line `-1` had read as `(while …) - 1`, and ten functions (digit_value, first_tagged, …) answered -1 only because the loop's value was 0.

## Tools in DSLs (2026-11-20)

- **fmt**: `coil fmt` runs `coil-fmt`, a program of its own built beside the compiler (`[artifacts.coil-fmt]`, entry `dsls/fmt-entry.coil`, glue `src/fmt.loom`). Coil's concrete syntax is `src/cst.syntax` (tokens verbatim, comments kept, the blanks before each element); the layout is `src/format.pretty`, written in the **pretty** language (`dsls/pretty/`): relations decide each form's shape, docs lay it out (`doc NAME(params) = parts;` with "text", `text E`, line/softline/hardline, `nest E { }`, `align { }`, `group [forced [if P]] { }`, `each P { }`, `if P { } else`, `first { when P => { } … otherwise => { } }`, `let x = E;`, calls of other docs). Its renderer is `dsls/pretty/doc.coil` (Wadler's algebra; a group fits when its flat width fits the rest of the line). Output is the reference's byte for byte on all 745 .coil files of the reference tree (`tests/fmt.sh`); the harness fmt section passes 51/52 (the 52nd copies the harness's wrapper script, which finds the real coil-fmt).
- **relations** are shared by logic and pretty (`dsls/logic/relations.syntax`, `dsls/logic/relations.coil`); `relation f(...) -> T otherwise E { … }` is total and answers T itself.
- **guide, cheatsheet, doc, namespace, namespaces**: `src/guide.logic` (the topic table, search ranking, excerpts), `src/docs.logic` (`;;;` documentation, definition kinds, the library's internal namespaces), glue `src/library.loom`; the text is the reference documents (`../coil/docs/reference`), embedded in the compiler when it is built (`library.loom: reference_text`, include-str), as the reference embeds them, so an installed compiler prints them. Identical to the reference on every bundled namespace; harness reference section 26/26.
- **balance**: `coil balance` runs `coil-balance` (`[artifacts.coil-balance]`, entry `dsls/balance-entry.coil`): `src/tokens.syntax` reads any text as a flat token stream; `src/balance.logic` is every decision (regions at column-0 openers, the indent rule and when a line's own closers overrule it, where a closer goes and when that is a guess, which stray closer may be deleted, the fallback, each refusal's code and sentence, the log's causes); `src/balance.loom` walks, plans, applies, verifies and logs. `tests/balance.sh` compares with the reference on the library and ~2500 damaged copies (all the same).
- **repl** (`src/repl.logic` what a submission defines and how a value prints; `src/repl.loom` the session as source, checked and run by child compiles; `check --repl-show` classifies the value), **interp** (main run in this process, its code loaded like compile-time code but compiled as a build compiles it: `engine.loom: interpret`), **cheader** (`src/cheader.logic`: C declarators inside out, describable types, reserved words, namesakes, layouts, every mistake), **stage dumps** (`src/dumps.loom`; `dump-read` byte-identical; each stage fails only on its own or an earlier stage's mistakes, `diagnostics.logic: mistake_stage`), **cimport** layout (`cimport.logic: output_rank`).
- **Done since**: the lint profile cache, build-unit/--unit, build-provider, build-library-state (says it keeps none), debug info and every program query (see Next).

## Lint (next; design)

The default profile is the library's own checkers (`coil.lint.default` → `stdlib/lints/*.coil`); `coil lint` is `check --all-files --use coil.lint.default`. Our engine loads them; what is missing:
- **program facts** (docs/design/PROGRAM_FACTS.md in the reference): `code-references-to`, `code-module-forms` (forms-headed), `code-module-imports`, `code-import-references`, `code-source-binding`, `code-source-modules`, `code-user-module`, `code-reference-form`, `code-path` (enclosing), `definition-kind`, `code-definitions-of-kind`, `code-field-qtype`, `code-macro?`, `code-doc`. Records: a reference `(TAG MODULE NODE ROLE [IMPORT EXPORTED])`, roles :call :macro :primitive :value :type :pattern; an import `(source-import MODULE NODE TARGET)`. Build them once per analysis by walking each user module's authored forms with what checking resolved (node_bindings for locals, lookup for globals) — as relations (a facts .logic).
- **suggestions**: `primitive/suggest NODE MSG REPLACEMENT`, `suggest-transaction`, `suggest-edits`, `delete`, `warn` — a warning with `help: try: …` always; `--fix` applies them: each node's span replaced by the replacement printed with the author's own spellings for author nodes (0x7f stays 0x7f), comments it cannot place moved after it on their own line, the file reformatted (format.pretty), the result checked, a round that does not compile reverted, rounds to a fixpoint; `--diff` prints the edits and writes nothing.
- Also `meta/dependencies`/`dependents` (facts recorded at each declaration lookup, the reference's method names `inherent$T$m`, `Trait$T$m`).

## Next

Reference harness 2026-11-20 (evening): 529 ok, 6 failed — wasm 1, i256 literals 2, internal-trace tests 3 (tower generations; reader.unit released/kept).
Done this day, besides the morning's (worlds, 32-bit layouts, assembly.logic, logic `join`, judge hints, per-package native inputs):
- **Object language** (`dsls/object`, `src/macho.object`): the declarative backend's `.layout` with the writer's own sections (`each x in sections { block contents { bytes x } }`, `offset(contents[x])`) and symbol binding (`symbols local first`, `s.local`, `s.weak`).
- **Debug info**: the DWARF schema language (`dsls/dwarf`, `src/debug.dwarf`), `src/debuginfo.logic` (what is described and how), `src/debuginfo.loom` (native: unit, subprograms, parameters, locals in lexical blocks, types; line program from the quick plan's rows), `src/llvmdebug.loom` (the same as LLVM metadata). The debug profile is -O0 as the reference's; `-g`, `-g0`/`--no-debug`, `--no-dsym`; a link gathers a .dSYM. Native debug info only below -O2 (the backend's module keeps no rows; the reference compiles per function with `compile-debug!` there).
- **Units** (`src/units.logic`, `src/units.loom`): build-unit, `--unit`, `prebuilt = true`, `(declare ...)` forms, forwarders for impl methods, weak instance statics (statics are named by their function), unit.key with the backend's settings and "up to date".
- An aggregate loaded and stored is moved (memmove); `COIL_CODEGEN_TIMINGS`; a returns-twice function makes no LLVM tail calls.

Done 2026-11-20 (afternoon):
- **Inline LLVM IR** as LLVM reads it: `src/llvmir.syntax` (the IR a body may hold), `src/llvmir.loom` (blocks, LLVM's dominance check), `src/llvmir.logic` (each instruction in CIR; LLVM's parse and verifier messages). Phis are CIR variables their predecessors set; each ret jumps to a join.
- **Program queries**, all of them: `src/dependencies.logic` and `src/program.logic`. Each checked body is walked once (`check.loom: note_body`) for dependencies, field uses and pointer casts; `note_target` keeps the nodes resolved to each name; `note_binder` keeps each let's binder. Where ours answers differently on purpose is in the pad (source facts outside lint, cast order, `:unknown` toolchain, module order).
- **Checking** now covers every impl method (as the reference's check does, called or not), and a code->code run checks its code base the same way. A method is named by its symbol in messages. A field mistake is the whole `(.f x)` form's. A def takes `:key value` annotations and a written type (`(def NAME :k v Type value)`), checked as the reference does; a typed const/def holds its value to the type (`const 'M.x': value has type A but declared B`), a literal fitted, `fnptr-of` (and a const's `fn`) read as the type.
- **Compile-time code ahead of time** (`src/artifacts.logic`, `src/artifacts.loom`). An image is a real dylib. Its host calls go through exported slots (`coil.host-slot.OP`) that the loader fills; its syntax goes through `coil.syntax-slot.K`, which is filled with the node re-read at its span in its source. It carries its own meta runtime, started with the compiler's callbacks.
  - `build-provider` publishes `DIR/KEY` (image + metadata), refuses semantic reflection with the reference's message, and is kept as it is when republished. `--reader-artifact` reads with it.
  - The lint profile (`$COIL.lint-profile`, built by `build-lint-profile` in a child, checked by digest) gives each analysis's checkers compiled. `lint --verbose` says each analysis.
- `--meta-opt` (2026-11-23, see "Compile-time code: memory and libraries").

Left, by size:
1. **Integers wider than 128 bits** (i256 literals, LLVM): CIR holds words and 128-bit values only.
2. **The wasm backend**; debug info at -O2 (per-function `compile-debug!`).
3. Not applicable: tests that count the reference's internal traces (`frontend.expand.round.resolve` tower generations, `reader.unit.released`/`kept`).
4. Keep draining `check.loom` into rules; lowering as a language.
