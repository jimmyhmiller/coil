# The native backend

Coil uses [Stogir](https://github.com/jimmyhmiller/coil-stogir-declarative)
for native machine code, direct WebAssembly and the translation from CIR
to LLVM IR. Both Coil manifests pin the same commit. Its
[output guide](https://github.com/jimmyhmiller/coil-stogir-declarative/blob/main/OUTPUTS.md)
describes the module API for independent clients. Coil's compile-time
code, macros and native JIT use the native generator on the host.

## What it compiles for

With `--backend auto` the target selects the generator before type layout
and C argument classification. Use `--print-backend` to see the decision.

| Target | Automatic generator | Object |
| --- | --- | --- |
| AArch64 macOS | native, Apple AAPCS64 | Mach-O |
| x86-64 Linux, GNU or musl | native, System V | ELF |
| wasm32 and wasm64, unknown OS | direct [WebAssembly](WASM.md) | Wasm |
| AArch64 Linux, x86-64 macOS, Apple embedded, Windows x64 or ARM64, bare RISC-V 32 and other supported triples | LLVM | Target machine's format |

The frontend uses the same architecture and OS fields as Stogir before
lowering arguments and choosing record offsets. A Win32, MinGW or Cygwin
OS selects the Windows ABI. The vendor alone does not select Mach-O.
An ELF object has each function, datum and thread-local variable in a
section of its own (`.text.NAME`, `.data..NAME`, `.tdata.NAME`), so a
link with `--gc-sections` drops what nothing reaches, as `-dead_strip`
does by a Mach-O object's symbols.
For native Apple arm64, a versioned macOS or Darwin target sets the
minimum OS in the object and in a direct link, with a floor of macOS 11.
The x86-64 and AArch64 targets require 64-bit pointers in Coil. This
excludes x32, NaCl and AArch64 ILP32. Object format suffixes such as
`-coff` on `aarch64-windows-gnu-coff` preserve the OS and calling
convention. The LLVM object writer also checks pointer size and byte
order against the actual target machine before it optimizes the module.

Both native generators and the direct Wasm generator are in every
compiler. Force `--backend native` or `--backend wasm` to require one.
`--backend llvm` also accepts native and Wasm targets and needs LLVM's
`opt` and `llc` installed for object emission. A compilation error always
stops the build. A cross link needs the platform's linker, SDK and
libraries. Use `--emit obj` for a separate link, for example

```sh
coil build tests/wasm/abi.coil --target wasm32 --backend auto --emit obj --print-backend -o abi.o
```

Without a backend setting, every build, debug or release, uses Coil's own
backend for its target. LLVM is used only when you ask for it: with
`--backend llvm`, with `backend = "llvm"` in the package, or with a command
that is LLVM's to answer (LLVM IR, `--sanitize`, `coil fuzz`). For a target that
only LLVM compiles for by default, a build that names no backend is an error;
`--backend auto` uses LLVM there without being told. See [package
defaults](PROJECTS.md#build-keys) and [toolchain builds](BOOTSTRAP.md).

### Native optimization levels

- `-O0`: straight from CIR, one function at a time, in one walk: each
  instruction by the first rule that matches it, registers chosen as the code is
  written, values read in more than one region given registers of their own, and
  the scalar locals used most kept in a register for the whole function.
- `-O1`: the whole module at once, as a graph, by the backend's light plan
  (frame objects made values, stores forwarded, the graph simplified; no loop,
  range or vector passes), for about the compile time of `-O0` and most of the
  optimizer's gain in run time.
- `-O2` and `-O3` (the same): the whole module at once, as a graph, with
  inlining, copy forwarding across functions, and the whole optimizer.
- `native.logic` says which: `native_compile`, `native_light?` and `native_level`.
- With DWARF (the debug profile, or `-g`): from `-O1` the code is what it is without,
  and [says of itself](DEBUGINFO_DWARF.md#the-native-backend-optimized-code) where it is
  from and where variables are. At `-O0` functions are compiled one at a time, and
  every local a debugger follows has a location, in a register or a
  frame slot, as it changes, and the `frame` section (`.debug_frame`) says how
  to find each caller and the registers it saved, so a local kept in a register
  is found in every caller's frame too. A call in tail position is still a tail call at every
  level, so a debugger does not show its caller's frame.

## Files

The compiler files below live in `src/compiler/src/`.

- `main.loom`, `cli.logic` and `target.logic` select the backend and
  target, resolve package defaults and check compatibility.
- `lower.loom` and `abi.logic` lower a monomorphized program to CIR.
  Signatures, memory layout, static data and per-call ABI choices travel
  with it. On System V AMD64 an aggregate of up to 16 bytes can travel in
  registers by eightbyte if enough registers remain for the whole value.
  Larger arguments travel in memory and larger results use a hidden pointer.
- `native.loom` and `native-x64.loom` compile CIR for the two native targets.
  `macho.object`, `elf.object` and `debug.dwarf` describe the objects
  and debug information.
- `llvm.loom` adapts compiler data for Stogir's LLVM printer,
  `llvmdebug.loom` supplies debug metadata and `llvm-object.loom` has
  Stogir's LLVM driver (`adapter/llvm-tools.coil` there) make the object: it runs `opt`,
  which verifies and optimizes the module, and `llc`. Coil links no LLVM. The programs are
  those beside the `llvm-config` that `$LLVM_CONFIG` names, else the one on `PATH`, else
  `opt` on `PATH`, else a Homebrew or Debian LLVM's; version 21 or later.
- `unit-module.loom` makes the same CIR a module of Stogir's own, for `wasm.loom` (its Wasm module
  and object writers) and `native-arm.loom` (its ARM writer: `--target armv4t-none-eabi` or
  `thumbv4t-none-eabi` with `--backend native`, at `-O0` and `-O1`, without debug information,
  machine code or pinned conventions; `--backend llvm` has them).
- `inline-ir.loom` translates the [inline LLVM IR](#the-llvm-ir-escape-hatch)
  supported across backends.
- `native-backend` — the backend, CIR and the assembler: a package the
  workspace's `Coil.toml` and the compiler's depend on, by git at a pinned commit
  (`scripts/compiler/native_backend.py` finds its checkout), whose own `Coil.toml` gives each file type
  its language (`[readers]`) and each file its module (`[modules]`). Nothing is
  generated ahead of time: a compile that imports one of its modules runs the
  reader its extension names, as it would for any project's guest files, so an
  edit to a file here is in the next build. An installed toolchain ships it as
  `<lib>/coil/native-backend`, beside the compiler's sources, and a program that
  reads the SDK from source (one importing `coil.jit` with no unit for it) reads
  these files with the same readers, its `[readers]`:
  - `lang/` — the languages, each a reader from a file of its own to a Coil
    module: `.ir` (a node set), `.isa` (a machine's instructions and encodings),
    `.abi` (a calling convention), `.lower` (from nodes to instructions),
    `.rewrite` (rules, each checked against the nodes' meanings), `.flow`
    (facts), `.pass` (graph algorithms, or libraries with explicit arguments
    and storage schemas), `.unit` (which of them make a compiler), `.pipeline` (the order passes run in at each level), `.layout`
    (an object file format), `.ops` (CIR's operations, read from CIR itself),
    `.select` (instructions for each CIR operation, for the compile straight
    from CIR), `.numbers` (CIR's numbers, from its `.ops` file),
    `.needs` (what a machine gives to code written once for all) and
    `.instance` (one Coil file as a module for each machine). A
    file whose text is `same OTHER` stands for OTHER.
  - `backend/` — the node set and the passes all machines share; `targets/a64/`,
    `targets/x64/` — each machine's instructions, convention, lowering, rules
    and passes, for the graph route (`-O2`/`-O3`); `direct/` — the compile
    straight from CIR (`-O0`/`-O1`), written once for any machine that gives
    what `direct/machine.needs` lists, as `targets/X/direct/X.select` does;
    `cir/` — CIR's operations;
    `native/` — its storage, SSA builder, copy analysis and assembler library
    passes. Library records declare their field types and initial values;
    `construct` and `release` generate allocation and cleanup of list fields.
    A `byte-buffer` schema declares capacity and integer encodings, including
    LEB128. The Coil its language makes of it handles memory and byte order.
    `native/NOTICE` retains the
    [coil-tpde](https://github.com/jimmyhmiller/coil-tpde) provenance.
  - `rt/` — the runtime the languages' output stands on, written by hand.
  - `adapter/` — from the compiler's CIR to the backend: CIR's view and the
    targets, written by hand, and `machine.coil`, from CIR to the graph, written
    once: `machine-a64.instance` and `machine-x64.instance` make it a module for
    each machine.
  - `tests/` — the backend's own tests, a project of its own, with `toy/`, the
    languages' second client, a calculator (see [Gates](#gates)).
  - `adapter/output*.coil`, `adapter/llvm*.coil` and `adapter/wasm*.coil`
    implement the reusable output interface and generators.
  - `targets/` contains the output descriptions and Wasm helper code.

## What differs between the machines

- **x86-64 is System V AMD64.** No HFA rule; eightbyte classification as above.
  Variadic calls set `al` to the number of vector registers used.
- **x86-64 objects are ELF.** Symbols carry no leading underscore, every local
  symbol precedes every global one, and debug sections carry real relocations
  (no debug map, no `dsymutil`). The address of a symbol not local to the object
  is loaded from its GOT entry (`R_X86_64_REX_GOTPCRELX`).
- **`frem` is a libm call** (`fmod`/`fmodf`) on x86-64; the driver links `-lm`.
- **Thread-local storage** (`alloc-thread-local`) is each format's own. An AArch64
  object's access function loads the cell's Mach-O TLV descriptor (`adrp`/`ldr`
  with `ARM64_RELOC_TLVP_LOAD_PAGE21`/`PAGEOFF12`, the bytes under
  `NAME$tlv$init` in `__thread_data`) and jumps to the routine it names. An
  x86-64 object's uses ELF's general-dynamic sequence (`R_X86_64_TLSGD`, then
  `__tls_get_addr`), which a linker relaxes in an executable and keeps in a
  shared library. Code loaded into the compiler's own process has no system
  loader to set either up: its access functions call `rt/thread_local.coil`'s
  `address` with a descriptor the compiler lays out beside the cell's template.

## Settings

Read from the environment when compiling. Those that change the code are part
of a unit's key (`units.loom` and `units.logic`).

| variable | effect |
|---|---|
| `DECLARATIVE_SMALL`, `DECLARATIVE_GROWTH`, `DECLARATIVE_ONCE` | inlining limits |
| `DECLARATIVE_OFF=BITS`, `DECLARATIVE_OFF_AT=N` | turn single transformations off (numbers in the backend's `cfg.pass`) |
| `DECLARATIVE_TRIAL`, `DECLARATIVE_ONLY` | optimize or try something in only the first N functions (the rest are compiled straight from CIR) |
| `DECLARATIVE_SHOW=NAME` | print a function's CIR, graph and code; `?` names each function |
| `DECLARATIVE_TIMES` | below `-O2`, how long each step of the walk took |
| `DECLARATIVE_THREADS=N` | how many threads compile a module's functions (the object is the same for every count) |
| `COIL_NATIVE_SERIAL=1` | one thread for everything |

## What the optimizer assumes

Each of these is what LLVM assumes as well, or follows from what Coil
guarantees; a program that breaks one is undefined.

- A switch whose default only traps names every value it can be given: the
  trap is where control cannot go, as LLVM's `unreachable` is. A value no case
  names then goes to some case.
- A counter used only to make addresses is stepped as an address and the loop
  ends when the address reaches the bound's: it assumes the loop's addresses
  do not wrap around 64 bits (element sizes are at most 4096 bytes).
- A symbol named `memcpy`, `memmove`, `memset`, `memcmp`, `bcmp`, `strlen`,
  `strcmp`, `strncmp` or `memchr` (as C names it on the machine) is the C
  library's routine. Coil's own functions are named by their modules and never
  match; an `extern` with one of those names must be the C routine.
- A function whose frame does not escape (CIR's `frame-escapes`) can end in a
  tail call; and once a function has a tail call, no callee whose frame
  escapes is put in its place. Coil's compiler clears `frame-escapes`
  where it says of each call whether it wants the frame while it runs
  (`CALL-IN-FRAME`, [BY_VALUE.md](../design/BY_VALUE.md)).
- Two frame objects never overlap, and a store to a frame object nothing else
  can reach changes no memory reached another way.

A call to a C function that returns twice (`setjmp` and the rest the language
guide lists; CIR's `returns-twice` on the function) is correct because of how
values are kept, not because of anything done at the call: in a function with the
flag no two values share a frame slot at either level, a caller-saved register
holds nothing across a call, and a callee-saved one is what `longjmp` puts back. So the second return
finds every value alive over the call where the first left it. What the flag
changes is the frame's life: a tail call in the function becomes a call and a
return, a call of itself is not made a loop, and the function is not inlined.
In a function without the flag, from `-O2`, values that are never live at once
share frame slots (`share-places` in `alloc.pass`); sharing them here would break
this.

From `-O2`, a call can show values: an operand with CIR's flag `AF-SHOWN` is not
passed, but is in the caller's frame while the call runs, and the compile says
where (`shown` in `machine.coil`'s `Compiled`: how far from the frame register, or
the constant it is). It is for a JIT whose runtime must find the values of a frame
from inside a call. A shown value is stored in the frame where it is written, not
at each call, and is in the same place in every call that shows it; one that only
calls in cold blocks show is stored there instead. Below `-O2` such a call is an
error.

## Vectors

A vector operation (`coil.simd`) is lowered sixteen bytes at a time into
CIR's operations on whole vectors and, where CIR has none, the machine's
own instructions. `src/compiler/src/vector-parts.logic` says which, for
AArch64 and for x86-64 with SSE2; `vector-parts.loom` reads, combines and
writes the parts. An operation without a rule there, and a vector that is
neither 8 bytes nor a multiple of 16, goes lane by lane by its meaning in
`vectors.lanes`. On x86-64 that includes shuffles, table lookups and
ordering 64-bit integers; on both, gathers, scatters, compression and
ordered float sums.

A mask is a word with a bit for each lane in memory. A comparison's bits
(`VSIGNS8`) that become lanes again (`VLANES8`) are the comparison's own
lanes: the backend's `masks.pass` cancels the two, also where masks were
combined between them.

A vector of 16 bytes, and a mask of up to 64 lanes, that an `if`, `match`,
`block` or `loop` gives is carried to where the paths meet as a value
(`brought_type` in `lower.loom`), so `masks.pass` sees through the choice
too; any other vector is carried by its address. A shuffle by indexes
written in the program is a table lookup in CIR, which the backend's
`picked.pass` makes one instruction where the machine has it.

The direct WebAssembly backend carries every vector operation out lane by
lane.

## The `llvm-ir` escape hatch

The checker parses `primitive/llvm-ir` with `llvmir.syntax` and
`llvmir.loom`. For instructions described by `llvmir.logic`,
`inline-ir.loom` translates the body into CIR once for every backend.
A branch becomes a CIR edge. Predecessors supply phi values on the way
out. Each return supplies a value to the join after the expression.
Aggregates and vectors live in memory, with vector intrinsics lowered
lane by lane. The translation also handles integer extensions, atomics
and math intrinsics.

When a valid body needs inline assembly or an instruction without a CIR
translation, only the LLVM backend can pass it through to LLVM. Other
backends diagnose the unsupported operation. Target-specific assembly
also has to be valid for the requested machine.

## Gates

Behavioral: runtime equality with the LLVM backend, not equality of code.

- `python3 scripts/oracle.py corpus native|native-debug|native-quick|native-quick-debug`
  builds the runtime corpus at `-O3`, `-O3` with DWARF, `-O0`, and `-O0` with DWARF,
  and compares each program's output and exit status with the references the LLVM
  build blessed. FAST runs `corpus/native`; `native-quick` is run by hand.
- `scripts/tests/c-abi.py` links native and LLVM objects together and against C;
  `scripts/compiler/oracle/x64/gate-cabi.sh` checks the System V eightbyte rules
  against **gcc**, `gate-elf.sh` the ELF objects the native backend writes.
  CI's `linux` job runs all three.
- `python3 scripts/dev.py build full` reaches its stage2 == stage3 fixpoint
  through the native backend, on macOS arm64 and on x86-64 Linux.
- FAST's `cli/debuginfo` step sets a breakpoint by line in a debug build and reads
  parameters and locals; `cli/objects` runs the tail-call, wide-arithmetic and
  frame tests at `-O1` and `-O3`; `scripts/tests/native-backend-unit-settings.py`,
  `native-backend-threads.py` and `stogir-x86-sweep.py` cover settings, threads and a
  sweep against LLVM.
- `scripts/tests/native-backend-debug-code.py COIL`: the code of the runtime corpus at
  `-O1`, `-O2` and `-O3` is the same with `-g` as with `--no-debug`, for both machines.
- `scripts/tests/native-backend-debug-values.py COIL`: what LLDB or GDB shows of
  `tests/backend/debug-values.coil` and the three programs beside it (floating point, narrow
  integers, memory) from `-O1` (each function under way, its line and its variables) is what it
  shows of LLVM's unoptimized code, or that the variable is nowhere; of the first at least 35%
  must be somewhere.
- `scripts/tests/native-backend.py COIL` (CI, on both hosts): the backend's own `tools/check.py`, from its checkout: every rewrite rule and fact against
  the nodes' meanings, the toy calculator, an object linked in memory and by the
  system linker, calls with several results and every way of passing an
  argument, CIR's interpreter (made from `cir.ops`), and 2000 random programs
  each through the compile from CIR (against that interpreter) and through the
  whole graph pipeline (every transformation must fire).

## An LLVM-backend bug the x86-64 work surfaced
`codegen.coil` classified a by-value aggregate purely from its type, so a
`{double,double}` always became two separate `double` parameters. System V passes
an aggregate in registers only if enough are still free at its position, and
otherwise the whole thing goes in memory; it never half-spills. `c-signature`
now tracks integer and SSE register consumption across the parameter list and
demotes an aggregate to `byval` when either file would overflow, as clang does.
`gate-cabi.sh` covers both sides of that boundary (`c_p2_fits`/`c_f2_fits` stay
in the last free registers, `c_p2_over`/`c_mix_over` must demote).
