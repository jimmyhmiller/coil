# Debugging Coil programs

Coil compiles in no checks unless you ask for them. This guide covers the
build flags that turn them on, the debugging allocators, and what to do when
the sanitizer runtime won't link.

| You suspect | Reach for |
|---|---|
| Overflow, a bad cast, division by zero, or an index out of bounds, anywhere | `--use coil.safety` |
| An index, slice or collection going out of bounds | `--debug-checks` |
| A leak, double free or bad free | `coil.debug-allocator` (or `--debug-checks` plus `(debug-allocator …)`) |
| Use-after-free or overrun that faults late | `--sanitize=address`, or `coil.guardalloc` |
| A data race | `--sanitize=thread` |
| A read of uninitialized memory (Linux) | `--sanitize=memory` |
| Integer overflow, division by zero, bad shifts | `--sanitize=undefined` |
| A crash with no clue where | `--debug-runtime` |
| A C function writing outside its out-parameter | `coil.checked-ffi` |

All of these flags work on `build`, `run`, `check` and `test`.

## Safety checks: `coil.safety`

`coil.safety` is a metaprogram that checks the operations of the whole program,
the standard library included, as Zig's safe build modes do. Turn it on with
`--use coil.safety`, a `[metaprograms]` or `[profile.NAME]` `use` list in
Coil.toml, or an import. A failed check names the check and where it happened,
prints the stack trace, innermost first and starting in the report itself, then
aborts:

```text
$ coil run app.coil --use coil.safety
panic: index out of bounds: index 5, len 3
  at app.coil:12:9
stack trace:
0   app   0x0000000104f2ca3c coil.panic.finish! + 124
1   app   0x0000000104f2c9d0 coil.safety.runtime.fail-index! + 372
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
- `get`/`set!`/`subslice` on a slice or array outside its bounds;
- an integer or float-to-integer `cast` whose value does not fit;
- a `cast` to a pointer type whose address is not a multiple of the pointee's
  alignment. A zero address, the null pointer, passes, and so does a cast to a byte
  pointer;
- a `load`, `store!`, `volatile-load`, `alias-load` or `.field` read through a null
  pointer, including a pointer stored in a field;
- a `load` of a `bool` whose byte is not 0 or 1, and of a sum whose tag names no
  variant, which only memory reinterpreted through a pointer cast can produce;
- pointer arithmetic, `(index p k)`, that overflows the address space;
- `memcpy` ranges that overlap, and `memcpy`, `memmove`, `memset` and `memcmp` given a
  null pointer or a negative count;
- `(unreachable)` (below);
- the heap and unwritten storage (below).

`(unreachable)` marks a branch the program's own logic rules out. It is a hard
failure, never an optimizer hint: a panic (`coil.panic`) that reports
`entered unreachable code`, its location and a stack trace, with or without
`coil.safety`. Its type is `never`, so it stands in any position;
`(unreachable "fmt" args…)` adds a formatted message.

`malloc-allocator` is the process-wide `coil.debug-allocator`, so a double free, an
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
checks off in one function, give it `:safety/checked false`, from
`coil.safety.checked`:

```text
(import "coil.safety.checked")
(defn hash-step :safety/checked false [(h u64) (b u64)] (-> u64) (* (^ h b) 1099511628211))
```

Arithmetic on a type parameter is checked inside the integer impls, where its call
site is not known, so that report says "in generic code" instead of a location;
the report names the generic operation's own location when it can, and the stack
trace shows its caller. Naming `coil.safety` in `--use`, a `[metaprograms]`
list or a `[profile.NAME]` list also turns on `--debug-checks`, so a library
collection such as `ArrayList` checks its own invariants too. Importing
`coil.safety` from source does not: that needs `--debug-checks` or a profile with
`debug-checks = true`.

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
inclusive milliseconds, share of wall time, call count, nested by phase. Spans under
1 ms are summarized, not listed. Times are inclusive of the phases nested under them,
and the parallel backend's worker rows run concurrently, so they can exceed the wall
total. The flag works on any command that compiles. `COIL_TRACE=1` remains the raw
begin/end event stream.

## Where does compiler memory go?

`COIL_TRACE=1` also prints, at the end of every phase, how many bytes the
compilation's arena holds (`coil-profile arena.live PHASE BYTES`). To see which
code holds them, add `COIL_SEGMENT_TRACE=1`: every scratch arena initialized and
every backing segment an arena takes from or gives back to the system is written
to stderr as a `coil-segment` line, the first two followed by the stack that
caused them. `scripts/benchmarks/segments.py` reads the result:

```sh
COIL_TRACE=1 COIL_SEGMENT_TRACE=262144 coil check main.coil 2> trace.txt
python3 scripts/benchmarks/segments.py trace.txt --live --by-span
python3 scripts/benchmarks/segments.py trace.txt --span frontend.check.functions --live
```

It charges each segment to the first frame on its stack outside the allocators
and, inclusively, to every frame on it. `--live` keeps only what was still held
at the moment the most memory was (or, with `--span NAME`, what that phase left
behind when it ended), which is what makes a process large; without it the
tables count every segment ever taken. `--by-span` charges segments to the phase
that took them, `--by-arena` to the code that created their arena, and
`--caller FRAME` prints the call chains into one frame.

A segment is a sample, not an allocation: it is charged to whichever
allocation found the previous segment full. Arenas grow their segments up to
16 MiB, so with `COIL_SEGMENT_TRACE=1` a stack stands for up to 16 MiB of other
code's allocations too; a byte count instead of `1` (4096 or more, here 256 KiB)
caps segment growth there, giving finer samples at some cost in speed. The
tracer reads its variable once at startup; with it unset, arenas pay one load
per segment. Memory that is not in an arena (`malloc` directly, LLVM) is not
traced.

## Environment variables

| Variable | Effect |
|---|---|
| `COIL_CRASH_REPORT=PATH` | Also write `--debug-runtime` crash reports to PATH |
| `COIL_CC=PATH` | C driver used to link (and to link sanitized builds) |
| `LLVM_CONFIG=PATH` | Which `llvm-config` names the clang used for sanitizer builds |
| `COIL_TRACE=1` | Compiler phase timings and memory events |
| `COIL_SEGMENT_TRACE=1\|BYTES` | Write every compiler arena segment taken and released, with its stack, for `scripts/benchmarks/segments.py`; BYTES caps segment growth for finer samples |
| `COIL_TRACE_PHASES=1` | In a cross build, list each module and function left to the build machine and why every other module is in the program |
| `COIL_MTRACE=rounds\|forms\|diff\|mem` | Trace metaprogram transform rounds; `mem` prints per-metaprogram allocation |
| `COIL_META_ARENA=0\|poison` | Disable per-expansion metaprogram arenas, or fill released arena memory with `0xDD` |
| `COIL_WORKER_STACK_SIZE`, `COIL_WORKER_GUARD_SIZE` | Compiler worker-thread stack and guard size, in bytes |
| `COIL_LLVM_WORKER_STACK_SIZE` | Stack size of parallel LLVM code-generation workers, in bytes |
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
