# Coil compiler rewrite

Coil's compiler, whose source is written in languages of its own. It
replaced the compiler written in Coil (`src/compiler` before the merge of
the rewrite, the reference). It compiles itself, builds the same programs the
reference builds, and says the same things about the programs it refuses.

Read [AGENTS.md](../../AGENTS.md) for where a change belongs,
[DESIGN.md](DESIGN.md) for the design, and [handoff.md](handoff.md) for the
state of the work, what has been measured and what is left. The handoff was
written before the merge, from a repository of the rewrite's own: its
`tests/X.sh` are `tests/rewrite/X.sh` here, its `lib/coil/stdlib` and
`lib/coil/prelude.coil` are `src/stdlib` and `src/compiler/prelude.coil`, its
`vendor/declarative` is `src/declarative`, its `vendor/coil-docs/reference` is
`docs/reference`, and its `../coil` is this repository before the merge.

## What is here

| Directory | What |
| --- | --- |
| [src/](../../src/) | The compiler: rules in `.logic` (relations), `.judge` (typing rules), `.prims` (the primitive table), `.lanes` (vector operations), `.dataflow`, `.syntax`, `.object` and `.dwarf` (the object file and debug information layouts), with `.loom` for what connects them |
| [dsls/](../../dsls/) | Each of those languages: its grammar and its reader, a Coil metaprogram; `dsls/langkit` is the vendored lang-kit |
| [src/declarative/](../../src/declarative/) | The declarative (Stogir) backend |
| [src/stdlib/](../../src/stdlib/), [src/compiler/prelude.coil](../../src/compiler/prelude.coil) | The standard library and the prelude (`coil.core`) every Coil program reads |
| [docs/reference/](../reference/) | The guides `coil guide` and `coil doc` print, embedded in the compiler |
| [scripts/native/](../../scripts/native/) | The pinned libcurl build `coil.http.client` links |
| [tests/rewrite/](../../tests/rewrite/) | The compiler's suites, each comparing it with the reference |

`src/` holds the library, the backend, the examples and the tools beside the
compiler's own files; the compiler is `src/*.loom`, `src/*.logic` and the
other languages' files directly in `src/`, and `dsls/`.

## Building

Any Coil compiler builds this package, including a build of this one:

```sh
coil build                         # build/debug/rewrite, about 1 min
coil build --release               # build/release/rewrite, optimized (LLVM), about 2 min
build/release/rewrite build        # this compiler building itself
```

The first build on a machine needs some `coil`: an installed one, a
`build/release/rewrite` from before, or the seed in `bootstrap/seeds/native`
(the reference compiler, which builds this package). After that it builds
itself (`tests/rewrite/selfhost.sh` checks that the result is a fixpoint). It needs LLVM
(`llvm-config` on PATH, for the LLVM backend it links), a C toolchain and, for
`coil.http.client`, the archives `scripts/native/build-curl.sh` builds.

## Installing it as `coil`

```sh
tests/rewrite/install-toolchain.sh PREFIX  # PREFIX/bin/coil and PREFIX/lib/coil
```

lays it out as the reference installs itself: the compiler as `bin/coil` with
its tools, the library and prelude, the compiler SDK that programs importing
`coil.jit` link, and that SDK prebuilt as units (so `coil.jit`, and
`coil.test.compile`, cost a link, not a compile of the compiler), and the
lint profile. Put `PREFIX/bin` first on PATH to use it. To replace the
reference's installation, install into the reference's prefix (`~/.cargo` for
`~/.cargo/bin/coil`); keep a copy of the reference's to go back to.

A compiler run from `build/` reads `src/stdlib` beside it, but has no prebuilt
`coil.jit` units: a program that imports `coil.jit` compiles the compiler
into itself, which takes minutes and gigabytes. Measure and use the installed
toolchain.

## Testing

Each suite runs the reference (`coil` on PATH: an installation of the
compiler before the merge) and this compiler on the same inputs and compares;
most read the inputs coil's tests have always had (`tests/corpus`,
`tests/diag`, `tests/jit`, `scripts/tests`, ...). The common ones:

```sh
tests/rewrite/run.sh -q          # differential programs, native and LLVM
tests/rewrite/golden.sh all      # diagnostics, byte for byte
tests/rewrite/corpus.sh          # tests/corpus
tests/rewrite/projects.sh        # Coil.toml projects, readers and reader artifacts
tests/rewrite/commands.sh        # command lines over several files
tests/rewrite/jit-sessions.sh    # coil.jit sessions
tests/rewrite/reference-harness.sh   # scripts/tests/fast's suites
tests/rewrite/real-projects.sh   # real projects next to this one
tests/rewrite/selfhost.sh        # the compiler building itself twice
```

Run them with `COIL_STDLIB=~/.cargo/lib/coil/stdlib` when the reference
installed there was built from another commit than `src/stdlib`'s. Every run of
this compiler in a suite is under a memory and time cap (`tests/rewrite/capped.sh`).

## Memory

Loom values live in regions ([dsls/loom/region.coil](../../dsls/loom/region.coil)).
A `region { … }` expression gives its work a region of its own. When the
region ends, what the work stored where it outlives the region is copied out,
and the rest is given back. The compiler places regions around checking a
function, lowering a function and running a metaprogram. A module's loading
suspends them, so what lasts as long as the compiler is made in the process.
The Loom compiler writes each record and data type's evacuator, and every
store into an older value is remembered (`loom/write!`, list and map stores).

`LOOM_REGION_DEBUG=1` leaves a region's memory unreadable once it is given
back, so a value it left behind faults where it is read. Run the suites with
it after a change to the regions or to where they are placed.
`LOOM_REGION_STATS=1` says what regions copied, every 200 outermost ends.
