# The tests of Coil

```sh
python3 scripts/dev.py test              # everything, against build/bin/coil-candidate
python3 scripts/dev.py test wasm docs    # the runs whose name holds one of these
cd tests && coil test --suite language --filter closures
```

Everything takes about 13 seconds, or 40 the first time after a change to the compiler
or to what `coil.jit` is built from, which `docs` then builds. The wasm64 run needs Node 24. A failing run prints what its failing tests said.

## What is tested, and where

The tests are a Coil package, `tests/`, and each question about Coil is asked in one
place:

| Suite | The question | How |
|---|---|---|
| `language` | Does a program mean what the language says? | One test of dense assertions for each idea. Every way of compiling must give the same answers, so it runs on the native backend, on LLVM, each unoptimized and optimized, on wasm32 and wasm64, and under AddressSanitizer |
| `library` | Does the standard library do what it says? | Mostly properties: a collection against a simple model of it, a format there and back; and each encoding at the sizes where it changes shape |
| `compiler/refused` | Is a wrong program refused, for the right reason, at the right place? | Annotated programs, below |
| `compiler` (the rest) | Do the commands, projects, C interop, the REPL and `coil test` work? | The compiler under test, run as a person runs it |
| `docs` | Is what the documentation shows true? | A test for each example in `docs/reference`, compared with the output it shows, and one for each file of `src/examples` |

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

**Something in the library.** Say what is true of every input, as a property, and add the
values at the edges by hand: a random `i64` is almost never 65,535. To learn whether a
test would notice, break the code it covers (turn a `<` into `<=`) and run it.

**A way of compiling.** A row of `TEST_RUNS` in `scripts/dev.py`.
