# Coil compiler rewrite

A Coil compiler whose source is written in languages of its own, built to
replace the reference compiler (`../coil/src/compiler`). It compiles itself,
builds the same programs the reference builds, and says the same things about
the programs it refuses.

Read [AGENTS.md](AGENTS.md) for where a change belongs, [DESIGN.md](DESIGN.md)
for the design, and [handoff.md](handoff.md) for the state of the work, what
has been measured and what is left.

## What is here

| Directory | What |
| --- | --- |
| [src/](src/) | The compiler: rules in `.logic` (relations), `.judge` (typing rules), `.prims` (the primitive table), `.lanes` (vector operations), `.dataflow`, `.syntax`, `.object` and `.dwarf` (the object file and debug information layouts), with `.loom` for what connects them |
| [dsls/](dsls/) | Each of those languages: its grammar and its reader, a Coil metaprogram; `dsls/langkit` is the vendored lang-kit |
| [vendor/](vendor/) | The declarative (Stogir) backend and the reference docs, copied from the reference repository ([vendor/PROVENANCE.md](vendor/PROVENANCE.md)) |
| [lib/coil/](lib/coil/) | The standard library and the prelude (`coil.core`) every Coil program reads, laid out as an installation's `lib/coil` |
| [scripts/native/](scripts/native/) | The pinned libcurl build `coil.http.client` links |
| [tests/](tests/) | The suites, each comparing this compiler with the reference |

Nothing is read from `../coil` to build or run the compiler: the reference
repository is the oracle the tests compare against, and where the vendored
copies came from.

## Building

Any Coil compiler builds this package, including a build of this one:

```sh
coil build                         # build/debug/rewrite, about 1 min
coil build --release               # build/release/rewrite, optimized (LLVM), about 2 min
build/release/rewrite build        # this compiler building itself
```

The first build on a machine needs some `coil`: the reference, or a
`build/release/rewrite` from before. After that it builds itself
(`tests/selfhost.sh` checks that the result is a fixpoint). It needs LLVM
(`llvm-config` on PATH, for the LLVM backend it links), a C toolchain and, for
`coil.http.client`, the archives `scripts/native/build-curl.sh` builds.

## Installing it as `coil`

```sh
tests/install-toolchain.sh PREFIX  # PREFIX/bin/coil and PREFIX/lib/coil
```

lays it out as the reference installs itself: the compiler as `bin/coil` with
its tools, the library and prelude, the compiler SDK that programs importing
`coil.jit` link, and that SDK prebuilt as units (so `coil.jit`, and
`coil.test.compile`, cost a link, not a compile of the compiler), and the
lint profile. Put `PREFIX/bin` first on PATH to use it. To replace the
reference's installation, install into the reference's prefix (`~/.cargo` for
`~/.cargo/bin/coil`); keep a copy of the reference's to go back to.

A compiler run from `build/` reads `lib/coil` beside it, but has no prebuilt
`coil.jit` units: a program that imports `coil.jit` compiles the compiler
into itself, which takes minutes and gigabytes. Measure and use the installed
toolchain.

## Testing

Each suite runs the reference (`coil` on PATH) and this compiler on the same
inputs and compares; most read the reference repository's tests from
`../coil`. The common ones:

```sh
tests/run.sh -q          # differential programs, native and LLVM
tests/golden.sh all      # diagnostics, byte for byte
tests/corpus.sh          # the reference's corpus
tests/projects.sh        # Coil.toml projects, readers and reader artifacts
tests/commands.sh        # command lines over several files
tests/jit-sessions.sh    # coil.jit sessions
tests/reference-harness.sh   # the reference's own scripts/tests/fast suites
tests/real-projects.sh   # real projects next to this one
tests/selfhost.sh        # the compiler building itself twice
```

Run them with `COIL_STDLIB=~/.cargo/lib/coil/stdlib` when the reference
installed there was built from another commit than `lib/coil`'s. Every run of
this compiler in a suite is under a memory and time cap (`tests/capped.sh`).

## Memory

Loom values live in regions ([dsls/loom/region.coil](dsls/loom/region.coil)).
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
