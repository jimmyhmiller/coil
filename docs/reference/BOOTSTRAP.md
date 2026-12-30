# Bootstrapping Coil

The Coil compiler is self-hosted: it is the package `src/compiler`, written in its own
languages (`.loom`, `.logic`, …, compiled by Coil's readers and metaprograms, with the
native backend, the repository [coil-stogir-declarative](https://github.com/jimmyhmiller/coil-stogir-declarative), which both
`Coil.toml`s pin as a git dependency). A fresh checkout rebuilds a
verified compiler from a committed seed, and needs a C compiler (`cc`) for it and
nothing else:

```sh
python3 scripts/dev.py build full
```

It runs on macOS arm64 and Linux x86-64, and picks that host's seed. The compiler links
no LLVM. Its `llvm` backend, which sanitizers and some targets need, runs LLVM's own
`opt` and `llc` (version 21 or later) from the LLVM on the machine that asks for it; see
[the native backend](NATIVE_BACKEND.md#files).

## Fast inner loop

Do not use a full rebootstrap to diagnose ordinary compiler-source or core-operation
changes. Build one candidate after editing compiler sources, then choose a
focused check or the quick suite.

```sh
python3 scripts/dev.py build candidate
python3 scripts/dev.py test fast --compiler build/bin/coil-candidate --only corpus
python3 scripts/dev.py test fast --compiler build/bin/coil-candidate --quick
```

The candidate command builds the compiler once with the `coil` on `PATH`. It does not
run a fixpoint or install anything.

CI runs FAST. Once you're confident in the change, push without waiting for
a full local suite. See [Compiler tests](COMPILER_TESTS.md) for CI coverage
and optional local checks.

To prove the fixpoint and install the compiler, run `python3 scripts/dev.py build full`.
This command does not run the test suites.

Candidate builds and the bootstrap compile the package against this
checkout's standard library, even when stage zero comes from an older
installation. The bootstrap creates its own temporary prefix for the stage
compilers, library, prelude, Wasm host and native archives. A test outside
the checkout sees the same inputs as the build.

## The full build

```sh
python3 scripts/dev.py build full          # verifies, then installs locally and globally
```

`scripts/compiler/rebootstrap.sh` takes stage zero from `$STAGE0`, else the committed
seed for this host (`bootstrap/seeds/native/coil-seed` on macOS,
`coil-seed-linux-x86_64` on Linux), else the `coil` on `PATH`. Stage zero builds
stage 1, stage 1 builds stage 2, and the objects stage 1 and stage 2 make of the
compiler with the native backend must be the same bytes. What the result links is
looked at too: no LLVM (`otool -L`, `ldd`).
After the fixpoint the same artifact is put at `build/bin/coil`. `build full` then
builds the `coil-NAME` tools with it and installs them all as the user-level `coil`
(an existing user-owned `coil` on `PATH`, else `~/.local/bin/coil`);
`--no-install` or `COIL_SKIP_INSTALL=1` leaves the user-level one alone.

Compile-time code runs on the native backend. A reader or a metaprogram
that needs a library uses `cc` to link it (`engine.loom`).

## Install globally

To reinstall an existing compiler artifact without rerunning the full bootstrap,
install `build/bin/coil` as the user-level `coil` command with:

```sh
python3 scripts/dev.py install
```

The command updates the existing user-level `coil` found on `PATH` (such as
`~/.cargo/bin/coil`), or installs to `~/.local/bin/coil`. Use `--dest PATH` for an
explicit location. Installation does not rerun the bootstrap gates; use
`python3 scripts/dev.py install --build` when rebuilding and verification are part of
the requested operation.

## The seeds

- `bootstrap/seeds/native/coil-seed`: macOS arm64; links only libSystem
  (`SEED_VERSION`).
- `bootstrap/seeds/native/coil-seed-linux-x86_64`: Linux x86-64; links only libc
  (`SEED_VERSION_LINUX`).

The compiler hosts compile-time native code and needs a matching native
seed. `python3 scripts/tests/wasm-emitter.py --compiler build/bin/coil`
compiles Stogir's emitter to both Wasm widths, runs each emitter and compares
its modules and relocatable objects byte for byte with a native build.

No seed is trusted: every rebootstrap rebuilds the compiler from source and checks the
fixpoint, so a stale or tampered seed cannot slip through. Each `SEED_VERSION*` names
the commit its seed was built from, which `scripts/compiler/oracle/gate-seed-provenance.sh`
(a CI job) checks is in this history.

## Refreshing the seeds

When a change to `src/compiler` needs something the current seed does not accept (the
language the compiler is written in changed), refresh the seeds after committing the
source, so each stamp names that commit:

```sh
scripts/compiler/refresh-seed.sh          # this host's seed
git add bootstrap/seeds/native/ && git commit -m 'Refresh the self-host seeds'
```

Run it on macOS and on Linux (`computer.jimmyhmiller.com`). `refresh-seed.sh` updates a seed only after
its rebootstrap passes, so a broken seed is never written. If a seed is too old to
build the tree, give it a stage zero that can: `STAGE0=/path/to/coil
scripts/compiler/refresh-seed.sh`.
