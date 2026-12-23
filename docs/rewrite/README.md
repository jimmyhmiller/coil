# Coil compiler rewrite

Coil's compiler, whose source is written in languages of its own. It
replaced the compiler written in Coil (`src/compiler` before the merge of
the rewrite, the reference). It compiles itself, builds the same programs the
reference builds, and says the same things about the programs it refuses.

Read [AGENTS.md](../../AGENTS.md) for where a change belongs,
[DESIGN.md](DESIGN.md) for the design, [memory-tool.md](memory-tool.md) for a program that grows, and [handoff.md](handoff.md) for the
state of the work, what has been measured and what is left. The handoff was
written before the merge, from a repository of the rewrite's own: its
`tests/X.sh` were the suites that compared the rewrite with the reference,
deleted once it had replaced it (in git history as `compiler-tests/`), its root (Coil.toml, `src/`,
`dsls/`, `build/`) is `src/compiler`, its `lib/coil/stdlib` and
`lib/coil/prelude.coil` are `src/stdlib` and `src/compiler/prelude.coil`, its
`vendor/declarative` is `src/native-backend`, its `vendor/coil-docs/reference` is
`docs/reference`, and its `../coil` is this repository before the merge.

## What is here

| Directory | What |
| --- | --- |
| [src/compiler/](../../src/compiler/) | The compiler's package: [Coil.toml](../../src/compiler/Coil.toml), the prelude, and in `src/compiler/src/` the compiler: rules in `.logic` (relations), `.judge` (typing rules), `.prims` (the primitive table), `.lanes` (vector operations), `.dataflow`, `.syntax`, `.object` and `.dwarf` (the object file and debug information layouts), with `.loom` for what connects them |
| [src/compiler/dsls/](../../src/compiler/dsls/) | Each of those languages: its grammar and its reader, a Coil metaprogram; the vendored lang-kit, `coil.langkit`, is in the standard library (`src/stdlib/langkit`) |
| [coil-stogir-declarative](https://github.com/jimmyhmiller/coil-stogir-declarative) | The native backend (Stogir's declarative backend), pinned in `Coil.toml` |
| [src/stdlib/](../../src/stdlib/), [src/compiler/prelude.coil](../../src/compiler/prelude.coil) | The standard library and the prelude (`coil.core`) every Coil program reads |
| [docs/reference/](../reference/) | The guides `coil guide` and `coil doc` print, embedded in the compiler |
| [scripts/native/](../../scripts/native/) | The pinned libcurl build `coil.http.client` links |
| [tests/](../../tests/), [scripts/tests/](../../scripts/tests/) | What the two test tiers run ([COMPILER_TESTS.md](../reference/COMPILER_TESTS.md)) |

The repository's Coil.toml is coil's workspace, as before, with no members:
the compiler is a package of its own (a workspace member's modules are named
`coil.<member>.*`; the compiler's are named by its languages), and files
outside a package (`tests/`, `src/examples`, ...) compile
beside the workspace, against its `tests` directory.

## Building

Any Coil compiler builds the package, including a build of this one. In
`src/compiler`:

```sh
coil build                         # build/debug/rewrite, about 1 min
coil build --release               # build/release/rewrite, optimized (LLVM), about 2 min
build/release/rewrite build        # this compiler building itself
```

`python3 scripts/dev.py build candidate` does the release build with the
`coil` on PATH and puts it at `build/bin/coil-candidate` with its tools;
`python3 scripts/dev.py build full` (scripts/compiler/rebootstrap.sh) builds
it from a stage zero twice, checks the fixpoint and installs it.

The first build on a machine needs some `coil`: an installed one, a
`build/release/rewrite` from before, or the seed in `bootstrap/seeds/native`.
After that it builds itself (`python3 scripts/dev.py build full` checks that
the result is a fixpoint). It needs LLVM
(`llvm-config` on PATH, for the LLVM backend it links), a C toolchain and, for
`coil.http.client`, the archives `scripts/native/build-curl.sh` builds.

## Installing it as `coil`

```sh
python3 scripts/dev.py install --source build/bin/coil --dest PREFIX/bin/coil  # and PREFIX/lib/coil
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

The compiler is tested by the two tiers every change to Coil is, FAST and
COMPREHENSIVE: [COMPILER_TESTS.md](../reference/COMPILER_TESTS.md) says what each
runs and how to run one step of it. To compare two compilers over the same
programs, `scripts/tests/pipeline-differential.py REFERENCE CANDIDATE --jobs 1`.

## Memory

Loom values live in regions ([src/compiler/dsls/loom/region.coil](../../src/compiler/dsls/loom/region.coil)).
A `region { … }` expression gives its work a region of its own. When the
region ends, what the work stored where it outlives the region is copied out,
and the rest is given back. The compiler places regions around checking a
function, lowering a function and running a metaprogram. A module's loading
suspends them, so what lasts as long as the compiler is made in the process.
The Loom compiler writes each record and data type's evacuator, and every
store into an older value is remembered (`loom/write!`, list and map stores).

What must go before its region does, or is a library's, has one owner:
`own T`, lent to a call as `lent T` or `mut T`, and ended with its owner's scope
([LOOM_MEMORY.md](../design/LOOM_MEMORY.md): owners and loans).

`LOOM_REGION_DEBUG=1` leaves a region's memory unreadable once it is given
back, so a value it left behind faults where it is read. Run the suites with
it after a change to the regions or to where they are placed.
`LOOM_REGION_STATS=1` says what regions copied, every 200 outermost ends.
