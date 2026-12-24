# DWARF debug info

Every backend describes a program to `lldb`/`gdb` the same way: source lines,
functions, parameters and locals, and their types. A debug build (the default:
`coil build` without `--release`) emits it; `--release -g` adds it to an
optimized build, and `-g0` (or `--no-debug`) turns it off.

| Backend | How a variable is found |
|---|---|
| native (`--backend native`, a debug build's default) | parameters and mutable variables: a shadow slot, or at `-O0` the register the backend keeps one in; immutable `let`s: location lists. From `-O1`, all of them location lists |
| LLVM (`--backend llvm`) | `llvm.dbg.declare` on its storage |

To see every variable everywhere, build with `-O0 -g`: at `-O0` a debug build keeps
every function's debug frame, so a parameter stays visible after its last use. From
`-O1` the native backend's code is the same with and without debugging information, so
a variable is there while the code still has it, or has what it was worked out from;
otherwise the debugger says that it was optimized out, and never shows a wrong value
([Optimized code](#the-native-backend-optimized-code)).

    coil build src/examples/fib.coil -o /tmp/fib
    lldb /tmp/fib
    (lldb) breakpoint set --file fib.coil --line 7
    (lldb) run
    (lldb) frame variable

On macOS a build that emits DWARF gathers `<exe>.dSYM` next to the executable
(`coil run`, whose executable is temporary, does not unless asked with `-g`).

## One model, every backend

`src/compiler/src/debuginfo.logic` says what does not depend on the backend: how each
Coil type is described (`shape`), and which names a debugger is shown (`shown?`: not
the checker's `$` temporaries, nor a name a template made). `debuginfo.loom` writes it
(functions, variables, line rows, types), in the entries `debug.dwarf` declares, as `__debug_info` / `__debug_line` / `__debug_str` / `__debug_abbrev`
(and `__debug_str_offs`, `__debug_addr`, `__debug_loclists`, `__debug_rnglists`) for the
native backends: DWARF 5, whose entries name their strings and lists by number and so need no
relocation for them (its line table is version 4's); `llvmdebug.loom` writes the same
for the LLVM backend, as LLVM's metadata.

Types: integers, bools and floats are base types; pointers, references and
function pointers are pointers; slices are `{data, len}`; arrays are arrays;
structs are structs; a packed bit struct is an unsigned integer; a **sum** is a
struct of its `tag` (an enumeration of the variant names) and a `payload`
union of the variants:

    (lldb) p sh
    (app.Shape) {
      tag = app.Rect
      payload = { app.Circle = (r = …)  app.Rect = (w = 3, h = 4) }
    }

Read `tag`, then the payload member it names.

## The native backend: variables in registers

At `-O0` the native backend keeps values in registers that change, so a variable needs a
location the debugger can read without slowing the program:

- **Parameters and mutable variables** have a shadow slot in a per-function
  debug frame: binding stores the value there, and every assignment to a
  mutable variable stores again. They are visible with their current value for
  the whole scope.
- **Immutable `let`s** cost no code: as each instruction is
  written, the compiler notes where the value is (a register, its spill slot,
  or nowhere) when that changes, and the variable gets a location list. A value
  a debugger follows is always computed (never folded into what reads it) and
  kept until the end of its region.
- **A variable kept in a register for the whole function**: the
  backend gives the scalar locals used most a register of their own, and says
  so (`object-place` in its `direct/walk.pass`); such a variable is described as
  that register. The `frame` section (`.debug_frame`, from the backend's
  `native/cfi.pass`) says how each function builds its frame and where it saves
  the registers it uses, so a debugger finds the variable in every caller's
  frame too, as the caller had it.
- **Constants** are described as their value.

## The native backend: optimized code

From `-O1` the program is compiled as a whole, exactly as without debugging
information: the same calls are put in place and the code is the same, byte for byte.
What a debugger needs is only told to the optimizer, which keeps it true:

- **Where code is from.** Lowering gives each piece of a function's code an origin
  (`lower.loom`: `Trail`): its place in the source, the innermost local whose scope it
  is in, and the body it is of where lowering itself put one in place of a call. The
  backend carries the origin's number to the instructions, and says which call each
  body it put in place came from.
- **What a variable is.** As a local is bound, CIR's `SAID` says that it is a value, or
  is in memory. It is no use of the value, so it changes nothing in the code; the
  backend's passes carry it along and `backend/locate.pass` turns it into where the
  variable is, from which byte of the code to which.
- **Frames.** `.debug_frame` describes each function's frame as it is (the assembler's
  `frame-rows`), also one without a frame record, so that what a caller has in a
  register is found from inside a call.

`debuginfo.loom` makes a tree of each function's code (`write_traced`): calls put in
place are `DW_TAG_inlined_subroutine`s with their own parameters, locals and place of the
call, and code that ended up in several places has ranges. A variable the code no longer
has is described without a place, which a debugger shows as `<optimized out>`. A local of
more than 8 bytes is told of by its storage, not as a value; an `i128` kept in registers
has none, and is shown as `<optimized out>`. On x86-64 a parameter is also said to be in
the register it arrives in at the function's first byte, where gdb stops when the code
after the prologue is another file's.
Compile time: debug info is encoded on its own thread.

## Relocations (the part that makes `dsymutil` work)

On Mach-O the linker records a debug map pointing at the temporary `.o`, so a
build that emits DWARF runs **`dsymutil`** to gather `<exe>.dSYM` before that
object is removed. Every DWARF address carries a relocation — each subprogram's
`low_pc`, the two addresses of each function in `__debug_addr`, the start of each in
`__debug_frame`, and the line program's `set_address` (one per function) — as an 8-byte **unsigned section
relocation** against `__text` with the offset as the addend, clang's Mach-O
scheme. Lists of locations and of ranges are relative to their function's
address in `__debug_addr` and need none; the unit's own `low_pc` is 0, no address of
the code, and has none either. Without the relocations `dsymutil`
rejects the object ("No valid relocations found. Skipping.").

The unit's own strings (its producer, name and directory) are in place, not in the
table by number: Apple's linker reads the name for the debug map, and crashes at
a name in the form `strx`. These objects have been linked, and gathered whole, with
Apple's ld-1221.4, ld-1230.1, ld-1266.8 and ld-1267 (Xcode 26.0.1 to 26.6) and each
one's `dsymutil`, and with LLVM 20's `ld64.lld` and `dsymutil` 19 and 21. Newer
linkers of Apple's have not been tried.

On ELF (the native backend for Linux x86-64) the same addresses are
`R_X86_64_64` relocations against a symbol at the start of `.text`, and the
linker resolves them; there is no separate gathering step.

## Gaps

- Function-name breakpoints need the module-qualified name (`app.add`).
- The native backend's line rows are per line (the column is that of the line's
  first expression).
- The native backend describes a variable whose value is an address into the
  frame as that address (a pointer); `p *q` shows the value.
- No lexical blocks in the LLVM backend: every local is visible in its whole
  function.

Gated in FAST's `cli/debuginfo` step (`scripts/tests/fast/cli.sh`): a line
breakpoint from the `.dSYM` alone, and on each macOS backend (native in a debug
build, LLVM with `-g`) parameters, locals, a sum and a struct at a line
breakpoint; `-g0` gathers nothing.
