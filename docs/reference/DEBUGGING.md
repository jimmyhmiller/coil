# Debugging Coil programs

A debug build checks arithmetic, casts, indices and pointers as it runs; a
`--release` build does not unless you ask (`--safety`). This guide covers those checks,
the build flags that turn on the others, the debugging allocators, and what to do when
the sanitizer runtime won't link.

| You suspect | Reach for |
|---|---|
| Overflow, a bad cast, division by zero, or an index out of bounds, anywhere | nothing: a debug build says where. `--safety` for a `--release` one |
| A collection or its allocator misused | `--debug-checks` |
| A leak, double free or bad free | `--use coil.safety`, or `coil.debug-allocator` (or `--debug-checks` plus `(debug-allocator …)`) |
| Use-after-free or overrun that faults late | `--sanitize=address`, or `coil.guardalloc` |
| A data race | `--sanitize=thread` |
| A read of uninitialized memory (Linux) | `--sanitize=memory` |
| Integer overflow, division by zero, bad shifts | `--sanitize=undefined` |
| A crash with no clue where | `--debug-runtime` |
| A C function writing outside its out-parameter | `coil.checked-ffi` |
| You want to step through it in `lldb`/`gdb` | debug info: on in a debug build (the default; `--release` turns it off, `-g` back on) |

All of these flags work on `build`, `run`, `check` and `test`.

## Stepping in a debugger: debug info

A debug build (`coil build` without `--release`) emits DWARF: line
breakpoints, stepping, backtraces, parameters, locals and their types (structs,
sums, slices) in `lldb` and `gdb`. It compiles at `-O0` with the native backend.
`--release -g` adds DWARF to
an optimized build; `-g0` (or `--no-debug`) turns it off. On macOS the build
gathers `<exe>.dSYM` beside the executable. See `DEBUGINFO_DWARF.md` for how
each backend finds variables.

On Linux every build also says how each function's frame is built (`.eh_frame`), so
that a panic's trace is whole and a C++ exception can pass through Coil's functions.
`--no-unwind-tables` leaves that out, for a smaller executable: a few percent of an
optimized one.

    coil build app.coil -o app
    lldb ./app -o "breakpoint set --file app.coil --line 12" -o run -o "frame variable"

## Safety checks

A debug build has its operations checked as they run, the standard library's included, as
Zig's safe build modes do. What decides is the profile, not the `-O` level:

| | |
|---|---|
| `coil build`, `run`, `test` | checked |
| `coil build --release` | not checked |
| `coil build --release --safety` | optimized and checked |
| `coil build --no-safety` | not checked |
| `safety = true` or `false` in a `[profile.NAME]` | what the profile says; a flag is over it |

That is so for every target. What a failed check does is the program's to say ([Your own
failure handler](#your-own-failure-handler)); unless it does, on macOS and Linux the check is
reported as below, and on WebAssembly, Windows, bare metal and under `stdlib = "hermetic"`
it stops the program at a trap instruction, which needs nothing outside the program. A prebuilt
unit (`build-unit`), a module a reader generates as a unit of its own, and a JIT session are
not checked by default.

In an optimized build an ordinary program is a few percent slower for it; a tight loop over
numbers may take two to four times as long.

`--use coil.safety` (or a `use` list in Coil.toml, or an import) has the same checks and
watches the heap too, below; `--use coil.safety.operations` is what `--safety` turns on.
A failed check names the check and where it happened,
prints the stack trace, innermost first and starting in the report itself, then
aborts:

```text
$ coil run app.coil
panic: index out of bounds: index 5, len 3
  at app.coil:12:9
stack trace:
0   app   0x0000000104f2ca3c coil.fail.put-trace! + 31
1   app   0x0000000104f2c9d0 coil.fail.report! + 115
2   app   0x0000000104f2c7b4 app.lookup + 80
3   app   0x0000000104f2c80c app.handle + 44
4   app   0x0000000104f2c598 main + 80
```

The report is the one `(panic …)` writes ([the language guide](LANGUAGE_GUIDE.md#panics-and-never)),
and a check that fails while a panic is being reported aborts at once.

On Linux the trace names frames only for symbols the executable exports, and a
wasm target, which cannot walk its own stack, prints none.

It checks:

- integer `+ - *` and negation for overflow (signed and unsigned), `/` and `%` for a
  zero divisor and for the minimum signed value divided by -1, and shifts by a
  negative amount or by the width or more;
- `get`/`set!`/`at`/`subslice` on a slice or array outside its bounds, and `get`/`set!`/`at`
  on an `ArrayList`, `FixedList` or `InlineList`. A collection of your own has its
  index checked where it is called when the method says `::safety/bounds
  (safety/Bounds::Index)` (`coil.safety.checked`);
- an integer or float-to-integer `cast` whose value does not fit;
- a `cast` to a pointer type whose address is not a multiple of the pointee's
  alignment. A zero address, the null pointer, passes, and so does a cast to a byte
  pointer;
- a `load`, `store!`, `volatile-load`, `alias-load` or `.field` read through a null
  pointer, including a pointer stored in a field;
- a `load` of a `bool` whose byte is not 0 or 1, and of a sum whose tag names no
  variant, which only memory reinterpreted through a pointer cast can produce;
- pointer arithmetic, `(index p k)`, that overflows the address space, where the
  address is kept rather than read or written through at once (`coil.safety` only);
- `memcpy` ranges that overlap, and `memcpy`, `memmove`, `memset` and `memcmp` given a
  null pointer or a negative count;
- `(unreachable)` (below);
- with `coil.safety`, the heap (below).

`(unreachable)` marks a branch the program's own logic rules out. It is a hard
failure, never an optimizer hint: a panic (`coil.panic`) that reports
`entered unreachable code`, its location and a stack trace, with or without
`coil.safety`. Its type is `never`, so it stands in any position;
`(unreachable "fmt" args…)` adds a formatted message.

With `coil.safety`, `malloc-allocator` is the process-wide `coil.debug-allocator`, so a double free, an
invalid or interior free, a buffer overrun and a size or type mismatch are reported
with the stack of the allocation (and, for a double free, of the first free), a leak
is reported when the program exits, and a freed block of a page or more is made
inaccessible so a stale access faults. Fresh heap and frame storage is filled with
0xAA, so a read of memory nothing wrote is plainly wrong.

A segmentation fault or bus error, a stack overflow in particular, is reported with
its address, the diagnosis, and a stack trace instead of dying silently.

The `coil.primitive` operations are the raw machine operations and are never
checked: `primitive/iadd`, `isub` and `imul` wrap, and `primitive/cast` keeps the
low bits. Spell an intended wrap or truncation with them. (Division and shift
primitives are checked: their bad operands have no defined result.) To turn the
checks off in one function, give it `::safety/checked false`, from
`coil.safety.checked`:

```text
(import "coil.safety.checked" :as safety)
(defn hash-step ::safety/checked false [(h u64) (b u64)] (-> u64) (* (^ h b) 1099511628211))
```

Generic code is checked for each type it is used at, and a report names its line.
Naming `coil.safety` in `--use`, a `[metaprograms]`
list or a `[profile.NAME]` list also turns on `--debug-checks`, so a library
collection such as `ArrayList` checks its own invariants too. Importing
`coil.safety` from source does not: that needs `--debug-checks` or a profile with
`debug-checks = true`.

The checks are made as the program is compiled, a compare and a branch each, so
compiling takes no longer to speak of and running takes no more memory. What
`coil.safety` costs beyond them is the debug allocator, which records a stack for each
allocation, and `--debug-checks`. `--use coil.safety.operations`, in its place, has
neither: every check above but the one of pointer arithmetic, and the program's own
heap, so a double free, a write past a block and a leak go unreported.

A host that goes on after a failed check or a panic, such as one that catches the
SIGABRT of code it compiled with `coil.jit`, can ask `coil.panic` what it was:
`(last-message)`, its first 1024 bytes, and `(last-place)`, a `fail/Place`. They are the
session's own, so a function compiled in the session reads them.

## Your own failure handler

Everything a program cannot go on from ends in one call: a failed check, `panic`, an
`assert` outside a test, an allocation that could not be made, a pattern that does not fit. A
program says what that does by implementing `coil.fail`'s `Handler` and registering it:

```coil
(module example.board)
(import "coil.fail" :as fail)

(defstruct Board [])

(impl fail/Handler Board
  (failed [(self Board) (what fail/Failure) (where fail/Place)] (-> never)
    (match what
      (Index [index len] (println "index {} of {}, line {}" index len (.line where)))
      (Panic [message] (println "panic: {}" message))
      (_ (println "failed")))
    (fail/trap!)))

(fail/register-handler! Board)

(defn main [] (-> i64) 0)
```

- `what` is a `fail/Failure`, a sum with a variant for each kind, which carries its
  values. `(fail/describe what out)` says it as the stock report does, to anything that
  implements `fail/Out`, and needs no C library; `fail/describe-place` says `where`.
- A panic's or assertion's message is made before the handler is called, with no heap. It is cut
  at 4 KB, 512 bytes on bare metal.
- `where` has the `file`, `line` and `column`; they are `""` and 0 when the place is not known
  (`fail/known?`).
- `failed` is `(-> never)`: a handler that could return is a compile error.
- `(register-handler! (Board :port 3))` takes an expression, evaluated at each failure.
- The choice is made as the program is compiled. Each failure calls the handler directly, and
  nothing of the stock report, nor of the C library it uses, is in the program.
- Only the program registers one, once. A second registration, or one in a library, a prebuilt
  unit or a JIT session, is a compile error. A prebuilt unit's failures go to the handler of
  the program that links it.

`coil.fail` has two: `Report`, the stock report, and `Trap`, which stops at a trap
instruction. An object for macOS or Linux that is linked without a C library is made with
`(fail/register-handler! fail/Trap)`, and is still checked.

A handler runs in a program that is already broken. One that fails itself is called again:
give what it runs `::safety/checked false`, and do not allocate. The reports of
`coil.debug-allocator`, `--sanitize` and of a memory fault are not failures in this sense and
are written by themselves. Code that runs while the program is compiled always has the stock
report.

## Runtime checks: `--debug-checks`

```text
(defn main [] (-> i64)
  (let [xs (: [1 2 3] (slice i64))]
    (get xs 5)))
```

```sh
$ coil run oob.coil --debug-checks
coil: invalid slice header or slice index out of bounds in get (--debug-checks)
```

With the flag, the standard library checks its own invariants:

- slice reads, writes and `subslice` bounds, and `subslice` with `lo > hi`;
- slice and string headers with a negative length or a null data pointer;
- `ArrayList` length/capacity and indexed `get`/`set!`;
- `HashMap` capacity, counts, storage, allocator and key operations;
- every allocator call's allocator and function slots.

It also loads a checker that warns when a function returns a pointer to one of
its own stack locals. Without the flag, Coil emits the same code as if the
checks had never been written.

## Sanitizers

```sh
coil run app.coil --sanitize=address     # invalid addresses, use-after-free, overruns
coil run app.coil --sanitize=thread      # data races, with both threads' stacks
coil run app.coil --sanitize=memory      # uninitialized reads (Linux only)
coil run app.coil --sanitize=undefined   # overflow, division by zero, bad shifts
```

Pick one mode per build; they use incompatible runtimes and Coil rejects
combinations. `undefined` covers signed add/subtract/multiply overflow,
division or remainder by zero, signed division overflow, and negative or
oversized shift amounts:

```text
coil: undefined behavior: integer division or remainder by zero (--sanitize=undefined)
```

AddressSanitizer watches `malloc` and `free`, so an arena is invisible to it
unless the arena says what it does. Under `address`, `coil.scratch` arenas do:
each block is followed by a poisoned 16-byte gap, and what a reset, a rewind
to a mark or a recycle gives back stays poisoned and is not handed out again,
so a write past a block or a read through a stale pointer is reported. An
allocator of your own can do the same with `asan-poison!` and
`asan-unpoison!` from `coil.alloc`, which compile to nothing in any other
build.

Trust MemorySanitizer reports only when every native library the program
calls is also instrumented. Coil does not sanitize metaprograms, because they
run inside the compiler.

## When a program crashes: `--debug-runtime`

`--debug-runtime` is the development profile. It turns on `--debug-checks`,
AddressSanitizer, stack canaries and validation of indirect calls and dynamic
dispatch, and installs a crash handler. On a fatal signal the handler prints
the signal, fault address, thread, recent events and a stack trace, then
re-raises the signal:

```text
coil crash: signal=0x000000000000000b fault-address=0x0000000000000000 thread=0x00000001f80e1d80 ...
recent events:
  about to read a bad pointer
stack trace:
0   app        0x0000000100e7cb68 coil.crash.handler + 952
1   libsystem_platform.dylib  0x000000018bee3744 _sigtramp + 56
2   app        0x0000000100e7d1d0 main + 760
```

Record your own breadcrumbs with `coil.debug-runtime`; the most recent ones
appear under `recent events` in the report:

```text
(import "coil.debug-runtime" :as debug-runtime)
(debug-runtime/event! "loaded config")
(debug-runtime/set-event-capacity! 64)     ; how many recent events to keep
```

Set `COIL_CRASH_REPORT=/path/to/report` to also write the report to a file,
along with the compiler, profile, backend and target that built the program.

## Debugging allocators

Every allocator in Coil is a `(dyn Allocator)`, so you can pass a checking
allocator anywhere an ordinary one goes.

### Leaks and bad frees: `coil.debug-allocator`

```coil
(module example.leak-check)
(import "coil.alloc" :as alloc :use [malloc-allocator])
(import "coil.debug-allocator" :use [DebugAllocator])

(defn main [] (-> i64)
  (let [debug (DebugAllocator::new (malloc-allocator))
        a (view debug)
        kept (alloc/box! a i64 1)
        freed (alloc/box! a i64 2)]
    (alloc/destroy a freed)
    (let [leaks (deinit! debug)]
      (println "live allocations at exit: {}" leaks)
      0)))
```

```output
live allocations at exit: 1
```

The debug allocator wraps any backing allocator, in the manner of Zig's
`DebugAllocator`. It tracks every allocation and records its stack, checks red
zones before and after each block, and rejects frees of unknown or interior
pointers without touching them. It also catches double frees, naming where the
block was allocated and where it was first freed, and size, type or alignment
mismatches. A freed block is poisoned and held in a quarantine of at most 64 MiB
(`set-quarantine-limit!`; 0 holds every block), and a freed block of a page or
more is made inaccessible, so a stale access to it faults. `(view debug)` is the
`(dyn Allocator)` to allocate through. `report-leaks!` prints every live
allocation with its stack and returns how many there were; `deinit!` does that,
releases everything, and returns the count. Call it only after every thread has
stopped using the allocator. `(DebugAllocator::global)` is the process-wide
instance over the C heap, whose leaks are reported at exit.

To check only in debug builds, use the macro form. `(debug-allocator inner)`
is the wrapped allocator under `--debug-checks`, and exactly `inner`
otherwise.

### Faults at the bad access: `coil.guardalloc`

`(guard-allocator inner)` places each allocation next to an inaccessible page
and protects freed pages while they sit in quarantine, so an overrun or stale
read faults at the instruction that made it. It is active only under
`--debug-checks`; otherwise it is `inner`.

### Counting allocations: `coil.tracealloc`

```coil
(module example.trace-alloc)
(import "coil.alloc" :as alloc :use [malloc-allocator])
(import "coil.tracealloc" :use *)

(defn main [] (-> i64)
  (let [(mut state) (zeroed TracingAllocator)
        a (view (TracingAllocator::init (mut state) "demo" (malloc-allocator)))
        first (alloc/box! a i64 1)
        second (alloc/box! a i64 2)]
    (alloc/destroy a first)
    (let [counts (stats (mut state))]
      (println "calls={} live={} peak={}"
               (.allocation-calls counts) (.current-live-bytes counts) (.peak-live-bytes counts))
      0)))
```

```output
calls=2 live=8 peak=16
```

`TracingAllocator::init` fills the caller's storage, `view` is the allocator to
hand out, and `stats` returns an `AllocatorStats`, which holds
`allocation-calls`, `requested-bytes`, `cumulative-bytes`, `current-live-bytes`
and `peak-live-bytes`. `backing-bytes` is `-1`, because a generic wrapper cannot
see how much memory the inner allocator has reserved.

## Checking foreign out-parameters

When a C function fills a buffer you provide, `with-checked-out` from
`coil.checked-ffi` surrounds that buffer with canaries and checks them as soon
as the call returns:

```text
(import "coil.checked-ffi" :use [with-checked-out])
(with-checked-out allocator (sizeof Winsize) (alignof Winsize) out
  (ioctl fd TIOCGWINSZ out))
```

A write before or past the buffer aborts the program with a message naming
which boundary it crossed.

## Where does compile time go?

`coil build file.coil --timings` prints a table of every compiler phase at exit:
inclusive milliseconds to two places (spans are measured in microseconds), share of
wall time, call count, nested by phase. Spans under 0.01 ms are summarized, not
listed. Times are inclusive of the phases nested under them, and the parallel
backend's worker rows run concurrently, so they can exceed the wall total. Inside
`frontend.load`, `meta.readers` is the time spent reading files through a project's
`[readers]`: compiling each reader and running it. The flag works on any command that compiles. `COIL_TRACE=1` remains the raw
begin/end event stream.

## Environment variables

| Variable | Effect |
|---|---|
| `COIL_CRASH_REPORT=PATH` | Also write `--debug-runtime` crash reports to PATH |
| `COIL_CC=PATH` | C driver used to link (and to link sanitized builds) |
| `LLVM_CONFIG=PATH` | Which `llvm-config` names the clang used for sanitizer builds |
| `COIL_TRACE=1` | Compiler counts and memory events on standard error, among them `reader.kept`: for each file a project's `[readers]` read, how many more bytes the compiler's malloc holds after reading it than before, so a reader that leaks is seen at the file it leaked on |
| `COIL_PERF_MAP=1` | Append `START SIZE NAME` for every JIT-compiled function (metaprograms, `coil.jit` sessions) to `/tmp/perf-<pid>.map`, the map Linux `perf` reads |
| `COIL_META_JIT=0` | Run metaprograms from symbolized dylibs instead of in-memory code, so macOS `sample` and Instruments can name their frames |

A program that needs its own thread stack size uses
`coil.thread/Thread::spawn-configured`, which takes explicit stack and guard
sizes in a `ThreadConfig::new`.

## Troubleshooting sanitizer links

**`cannot find …/libclang_rt.asan.a`** (or `tsan`, `msan`). Sanitized builds
link with the clang beside `llvm-config --bindir`, not the `cc` on `PATH`, so
`CC=` has no effect. Run `llvm-config --bindir`:

- If it names an LLVM you did not intend, a different `llvm-config` is
  shadowing the one you want (a hand-built `/usr/local/bin/llvm-config`, for
  example). Fix which one wins, or set `LLVM_CONFIG` to the right one.
- If it names the right LLVM, that clang was built without compiler-rt. Point
  `LLVM_CONFIG` (or `COIL_CC`) at an LLVM that has the sanitizer runtimes, or
  install compiler-rt for it.

If the driver cannot be run at all, the error names the missing binary instead.
