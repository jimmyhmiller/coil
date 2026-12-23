# The tests of Coil

```sh
python3 scripts/dev.py test              # everything, against build/bin/coil-candidate
python3 scripts/dev.py test wasm docs    # the runs whose name holds one of these
cd tests && coil test --suite language --filter closures
```

Everything takes about 40 seconds, or 80 the first time after a change to the compiler or
to what `coil.jit` is built from, which `docs` and `compiler` then build. The wasm64
run needs Node 24, and the test of debug information lldb on a Mac and gdb on Linux. A
failing run prints what its failing tests said.
A run that says nothing new for ten minutes is ended, and fails naming the tests that had
not (`--stuck SECONDS`). The first Ctrl-C ends every run, and exits with 130.

## What is tested, and where

The tests are a Coil package, `tests/`, and each question about Coil is asked in one
place:

| Suite | The question | How |
|---|---|---|
| `language` | Does a program mean what the language says? | One test of dense assertions for each idea. Every way of compiling must give the same answers, so it runs on the native backend, on LLVM, each unoptimized and optimized, on wasm32 and wasm64, under AddressSanitizer, under `coil.safety`, and with its macros interpreted. Besides the ideas there are functions generated from random plans, each checked against an interpreter of its plan, and whole programs with published answers |
| `library` | Does the standard library do what it says? | Mostly properties: a collection against a simple model of it, a format there and back; and each encoding at the sizes where it changes shape |
| `compiler/refused` | Is a wrong program refused, for the right reason, at the right place? | Annotated programs, below |
| `compiler` (the rest) | Do the commands, projects, workspaces, packages compiled ahead, languages of a project's own, whole-program metaprograms, C interop, a debugger, the REPL and `coil test` work? | The compiler under test, run as a person runs it. `c_abi_test` passes structs of random shapes between C and Coil, and `region_test` has threads share the compiler's own allocator |
| `docs` | Is what the documentation shows true? | A test for each example in `docs/reference`, compared with the output it shows, one for each file of `src/examples`, held to what its first lines say it prints and returns, and one for each package of `examples` |

Meaning is tested by running programs, never by comparing the compiler's dumps, object
code or whole diagnostics with recorded ones: those change with every improvement, and
say nothing about whether it is right.

## Why it is fast

A compile costs 100 to 300 ms and a test inside a program almost nothing. A suite is
compiled once, as one program, and its tests share a process; only a crash starts
another. 1,000 tests take half a second. So a test belongs in `language` or `library`
unless a compile is what it tests. Those that do compile are in `compiler` and `docs`,
where the time goes.

A test in a shared process must not depend on another's having run. One that changes the
process itself, such as its directory, is annotated `:test/own-process true`
([TESTING.md](TESTING.md)).

## Adding to it

Extend the test of the area rather than adding one for each bug fixed.

**A refusal.** Add a line to a file of `tests/compiler/refused/`, ending in `;!` and part
of the message:

```
(defn g [] (-> i64) (nothing 1)) ;! undefined function 'nothing'
```

The compiler must report that there, and nothing on any line not marked. Some mistakes
stop the compiler before it looks at others: put one of those in a program of its own,
after a line `;; ==== what it is`. The files end in `.coil.in` so that nothing formats them.

**A command, or something only a whole project has.** `tests/compiler/driver.coil` runs
the compiler under test: `(coil ["check" path])`, or `(sh "…$COIL_EXE…")` for several
steps. Temporary files come from `write!` and `temporary`, and are removed. A place in a
file is found from its text, `(line-of source "(panic")`, never written as a number.

**C interop.** `tests/compiler/project/app` calls C and is called by it, passing a struct
of each shape the C ABIs treat differently, on both backends.

**An example.** Its first lines say how to run it and what comes of it, and the test reads
them: `coil run src/examples/x.coil   => A / B` for lines it prints, in that order and the
last at the end; after `; echo $?` the last is its status.

**Something in the library.** Say what is true of every input, as a property, and add the
values at the edges by hand: a random `i64` is almost never 65,535. To learn whether a
test would notice, break the code it covers (turn a `<` into `<=`) and run it.

**A way of compiling.** A row of `TEST_RUNS` in `scripts/dev.py`.

## The slow checks

```sh
python3 scripts/dev.py test --slow                 # all of them, one at a time
python3 scripts/dev.py test --slow c-abi memory    # those whose name holds one of these
```

Each takes minutes, or needs a tool or a machine not everyone has, and is a script of
`scripts/tests` whose first lines say what it checks and needs. Run the one that covers
what you changed: CI does not run them. One is ended when it says
nothing for an hour.

| Check | What it holds Coil to |
|---|---|
| `backend` | the native backend's own tests, from its checkout |
| `c-abi` | random signatures over random structs, called both ways between C and Coil. The script also takes other targets, C compilers and seeds |
| `elf-sections` | an ELF object with more sections than its header counts links (x86-64 Linux) |
| `extern-prototypes` | the C functions the compiler and library declare agree with the system's headers |
| `freestanding` | programs with no OS link with nothing undefined, and boot under QEMU |
| `installed` | an installed toolchain is whole, and works away from the checkout |
| `memory-repl`, `memory-scan`, `memory-units` | what a session, a project's unimported files and compiled units leave in memory |
| `wasm-emitter` | the wasm backend, itself compiled to wasm, writes the bytes the native one does |

`scripts/tests/pipeline-differential.py REFERENCE CANDIDATE` compares what two compilers
make of the tests and examples, for a change that should alter nothing.
