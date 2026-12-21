# Bootstrapping Coil

The Coil compiler is self-hosted: it is the package `src/compiler`, written in its own
languages (`.loom`, `.logic`, …, compiled by Coil's readers and metaprograms, with the
native backend, the repository [coil-stogir-declarative](https://github.com/jimmyhmiller/coil-stogir-declarative), which both
`Coil.toml`s pin as a git dependency). A fresh checkout rebuilds a
verified compiler from a committed seed. There are two builds:

| Build | Command | Needs | The compiler it builds |
|-------|---------|-------|------------------------|
| Full | `python3 scripts/dev.py build full` | `cc` + LLVM 21 | native, direct WebAssembly and LLVM with libLLVM |
| LLVM-free | `python3 scripts/dev.py build nollvm` | just `cc` | native and direct WebAssembly without libLLVM |

Both run on macOS arm64 and Linux x86-64, and pick that host's seed.

## Fast inner loop

Do not use a full rebootstrap to diagnose ordinary compiler-source or core-operation
changes. Build one candidate after editing compiler sources, then run the test tiers
against that candidate as often as needed:

```sh
python3 scripts/dev.py build candidate
python3 scripts/dev.py test fast --compiler build/bin/coil-candidate --quick
python3 scripts/dev.py test fast --compiler build/bin/coil-candidate
```

The candidate command builds the compiler once with the `coil` on `PATH`. It does not
run a fixpoint or install anything.

Both candidate and bootstrap builds select this checkout's `src/stdlib`
and its adjacent compiler prelude when compiling the driver. This lets an
older stage zero build a driver that reads new fields such as `backend`
in `coil.project.Manifest`. The stage zero itself must still understand
the language and dependency declarations used by these sources. A build
does not change the library of the installed compiler. To check every
module of the compiler package by hand with the same library selection,
run the following from the checkout root.

```sh
(cd src/compiler && COIL_STDLIB="$PWD/../stdlib" coil check .)
```

`--quick` is the inner loop (at most 60 s); without it, FAST is the pre-push tier.
Neither builds the compiler. `docs/reference/COMPILER_TESTS.md` describes both, and
COMPREHENSIVE, which builds once and runs everything that needs a whole-compiler build
or an installed toolchain.

Run `python3 scripts/dev.py build full` once, after FAST is green. It proves the
fixpoint and installs; it runs no tests.

## Full build with LLVM

```sh
python3 scripts/dev.py build full          # verifies, then installs locally and globally
```

`scripts/compiler/rebootstrap.sh` takes stage zero from `$STAGE0`, else the committed
seed for this host (`bootstrap/seeds/native/coil-seed` on macOS,
`coil-seed-linux-x86_64` on Linux), else the `coil` on `PATH`. Stage zero builds
stage 1, stage 1 builds stage 2, and the objects stage 1 and stage 2 make of the
compiler with the native backend must be the same bytes. The compiler links libLLVM
for its LLVM backend (`src/compiler/Coil.toml`'s `[native-dependencies]`, through
`llvm-link.sh`; `COIL_LLVM_LINK=static` links LLVM's archives, as a release does).
After the fixpoint the same artifact is installed at `build/bin/coil` and as the
user-level `coil` (an existing user-owned `coil` on `PATH`, else `~/.local/bin/coil`);
`COIL_SKIP_INSTALL=1` leaves the user-level one alone.

## LLVM-free: only a C compiler

```sh
python3 scripts/dev.py build nollvm   # verifies, then leaves build/bin/coil-nollvm
```

The compiler built with `--jit=native` links no LLVM. On supported native
targets it uses the native backend even for `--release`. It can also emit
standalone wasm32 and wasm64 programs and relocatable WebAssembly objects
directly. A Wasm object link needs LLD. See [WebAssembly](WASM.md) for
multi-unit builds, imported C code and running programs in Node.

Compile-time code runs on the native backend. A reader or a metaprogram
that needs a library uses `cc` to link it (`engine.loom`). Requesting an
LLVM object explicitly or choosing an LLVM-only target produces a
diagnostic in this build. There is no automatic fallback from a backend
error. A JIT session also refuses an LLVM backend.

Both builds are the same sources: `engine.loom`, `llvm.loom` and `main.loom` choose
`llvm-object`/`llvm-jit` or their no-LLVM counterparts with
`comptime if (primitive::jit_implementation)`, and the compiler's own package does not
link its `llvm` native dependency when built `--jit=native` (`jit.logic: sdk_links?`),
as a program that imports `coil.jit` does not.

`scripts/compiler/rebootstrap-nollvm.sh` takes stage zero from `$STAGE0`, else the
committed LLVM-free seed for this host (`coil-seed-nollvm`,
`coil-seed-nollvm-linux-x86_64`), else the `coil` on `PATH`, and proves:

1. **No LLVM**: stage 2 links no libLLVM (`otool -L`, `ldd`).
2. **Fixpoint**: the objects stage 1 and stage 2 make of the compiler are the same bytes.
3. **Corpus**: `tests/corpus` passes on the `native` and `native-quick` lanes with stage 2.
4. **WebAssembly**. Stage 2 writes a standalone wasm32 module with an empty tool
   search path. When `wasm-tools` and Node are present, it validates and runs
   the module. Both tools are required for the FAST Wasm tests.
5. **Refusal**. Stage 2 rejects a request for LLVM object generation.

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

- `bootstrap/seeds/native/coil-seed`: the full compiler, macOS arm64
  (`SEED_VERSION`).
- `bootstrap/seeds/native/coil-seed-linux-x86_64`: the full compiler, Linux x86-64
  (`SEED_VERSION_LINUX`).
- `bootstrap/seeds/native/coil-seed-nollvm`: the LLVM-free compiler, macOS arm64; links
  only libSystem (`SEED_VERSION_NOLLVM`).
- `bootstrap/seeds/native/coil-seed-nollvm-linux-x86_64`: the LLVM-free compiler, Linux
  x86-64; links only libc (`SEED_VERSION_NOLLVM_LINUX`).
- `bootstrap/seeds/native/linux-ir/`: the full compiler as LLVM IR for Linux, the escape
  hatch when the Linux seed's libLLVM does not match the host (its `NOTES.md`).

The compiler hosts compile-time native code and needs a matching native
seed. Compiling a program to WebAssembly is available from either seed.
`python3 scripts/tests/wasm-emitter.py --compiler build/bin/coil-nollvm`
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
scripts/compiler/refresh-seed.sh          # this host's full seed
scripts/compiler/refresh-seed.sh nollvm   # this host's LLVM-free seed
git add bootstrap/seeds/native/ && git commit -m 'Refresh the self-host seeds'
```

Run both on macOS and on Linux (`computer.jimmyhmiller.com`), and refresh the Linux IR
with `scripts/compiler/emit-linux-ir.sh`. `refresh-seed.sh` updates a seed only after
its rebootstrap passes, so a broken seed is never written. If a seed is too old to
build the tree, give it a stage zero that can: `STAGE0=/path/to/coil
scripts/compiler/refresh-seed.sh [nollvm]`.
