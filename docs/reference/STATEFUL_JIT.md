# The REPL and the stateful JIT

Coil can keep a compiler running inside a process. The terminal REPL is one
client of it; `coil.jit` lets your own program be another. Both use one
model: a **session** holds an accepted environment (types, functions, traits,
impls, macros, generic specializations) plus the native code compiled so far.
Each submission compiles only its new forms against that environment, and is
either accepted as a whole or rejected as a whole.

## The terminal REPL

```text
$ coil repl
coil> (defn double [(x i64)] (-> i64) (* x 2))
coil> (defn quad [(x i64)] (-> i64) (double (double x)))
coil> (quad 3)
12
coil> (defn double [(x i64)] (-> i64) (* x 10))
coil> (quad 3)
300
coil> (double :x 3)
30
```

Forms may span lines; the prompt changes until the brackets balance. A result
prints through `Debug` if its type implements it, otherwise `Display`. A type
with neither prints from its structure, the way `(derive Debug T)` would print
it, with each part that has its own `Debug` or `Display` printed through that:

```text
coil> (defstruct Point [(x i64) (y i64) (next (ptr Point))])
coil> (Point :x 1 :y 2 :next (cast (ptr Point) 0))
(Point :x 1 :y 2 :next #<(ptr Point) 0x0>)
```

`coil repl --backend native` compiles each submission with the native backend
(the default on macOS arm64), and `--backend llvm` with LLVM's ORC JIT (see
[Backends](#backends-and-optimization)).

A pointer prints its address and is not followed, and a type with no visible
structure prints as `#<T>`. Nothing is derived: the program gains no impl, so
you can still write `(derive Debug Point)` later. `coil.repl`, the REPL's
metaprogram, does this printing.

| Command | Does |
|---|---|
| `:type EXPR` | Show an expression's type without running it |
| `:load NAMESPACE` | Import a module (from the project, when run in one) |
| `:compile FORMS` | Submit arbitrary top-level forms, including metaprogram registrations |
| `:defs` | List current definitions |
| `:memory` | What the process's memory is used for (where the system says: macOS), and how much the session has |
| `:reset` | Throw away the environment and start fresh |
| `:cancel` | Abandon a half-typed multi-line form |
| `:help`, `:quit` | |

### What redefinition does

Ordinary non-generic `defn`s are live. Redefining one with the same signature
updates it everywhere, including in functions compiled earlier, like `quad`
above. Each REPL function is published through a `Var`: a stable, typed
function-pointer cell. Callers go through the cell, and a redefinition swaps
what it holds.

- A redefinition with a different signature, including different parameter
  names, is rejected, and the working definition stays.
- A failed submission changes nothing. `alloc-static` storage from accepted
  submissions survives later ones.
- A generic function can be redefined too. It has no single function pointer
  to swap, so new uses specialize the new template, while code compiled earlier
  keeps the specialization it already bound.
- An impl submitted again replaces the accepted one: a trait impl, an inherent
  impl or a generic impl with the same header. Code compiled earlier keeps the
  impl it bound.
- Types, macros, `def` bindings and `defn*` functions are static: you can't
  redefine them.
- A `(module NAME)` form switches the namespace for later input. It does not
  move existing definitions.

### A project's REPL

Run inside a project, `coil repl` reads its `Coil.toml`, so `:load app.module`
imports project sources and dependencies.

A native GUI usually has to own the main thread. For that, run
`coil repl --app package.module` and type `:run`. The module must define three
functions, each taking no arguments and returning `i64`:

| Function | Called |
|---|---|
| `repl-launch` | Once, on `:run`, on the main thread |
| `redraw` | On the UI thread after each accepted edit |
| `repl-stop` | On `:quit`, before the session is released |

You type edits on a terminal thread; the REPL compiles and publishes them on
the UI thread. It loads the frameworks the manifest lists into its own
process.

### Making an existing module live

Functions compiled in the initial build are normally bound statically, so
redefining one in the REPL does not reach callers compiled before it. To make
a module's functions live from the start, add this marker to it:

```text
(import "coil.repl")
(defn __repl_vars [] (-> Code) (coil.repl/var-module))
```

Its runtime functions then use the same `Var` publication as REPL
definitions. An ordinary ahead-of-time build leaves them at their initial
values.

## Embedding the compiler: `coil.jit`

```coil
(module example.jit-basics)
(import "coil.cc" :as cc)
(import "coil.alloc" :use [malloc-allocator])
(import "coil.jit" :use *)

(defn main [] (-> i64)
  (let [(mut session) (jit-session-new (malloc-allocator))]
    (jit-compile! (mut session)
      "(defn base [] (-> i64) 40)
       (defn answer [] (-> i64) (+ (base) 2))
       (export-c [answer :as \"demo_answer\"])")
    (let [address (jit-symbol-address (mut session) "demo_answer")
          answer (cast (fnptr (cc/NativeCc::C) [] i64) address)]
      (println "answer = {}" (call-ptr answer)))
    (jit-reset! (mut session))
    0))
```

```output
answer = 42
```

Importing `coil.jit` links the compiler into your program; a program that
doesn't import it links none of it. The installed toolchain ships it as a
prebuilt unit, so building against it is quick after the first time per
backend. `jit-session-new` finds the matching toolchain through `coil` on
`PATH`; `jit-session-new-with-toolchain` takes an explicit compiler command.

A program has the compiler of the `coil` that built it, and its sessions read the
library of the `coil` they find. When those are two builds of the compiler, code a
session compiles may not import `coil.jit` itself: the submission is refused with an
error that names both. Build the program again with the `coil` there, or run it with
the one that built it.

### Choosing the implementation: `--jit=llvm|native`

`coil.jit` has two implementations of the same interface, chosen per build:

| `--jit=` | Backends | Links |
|---|---|---|
| `llvm` (the default) | `Native` and `Llvm` | libLLVM, a shared library of about 170 MB |
| `native` | `Native` | no LLVM: only the system's own libraries |

```sh
coil build app.coil --jit=native    # or [build] jit = "native" in Coil.toml
```

The source does not change: a `--jit=native` program still imports `coil.jit`, and
asking it for `(Llvm)` gets `(Err (UnsupportedBackend (Llvm)))`. The
`src/examples/jit_sdk.coil` program is 3.3 MB at `-O3` either way; built
`--jit=native` it depends on nothing else. Each implementation has its own prebuilt
unit. The native backend publishes runtime code on macOS arm64 (as Mach-O) and
Linux x86-64 (as ELF); on any other target a `--jit=native` build has no backend and
`jit-supported?` is false.

### Session API

| Call | Returns | Does |
|---|---|---|
| `(jit-compile! s SOURCE)` | 0 or nonzero | Compile top-level forms into the session |
| `(jit-compile-with-entry! s SOURCE ENTRY)` | 0 or nonzero | Compile, then run the `i64` expression ENTRY: 0 accepts, anything else rejects |
| `(jit-evaluate! s EXPR)` | 0 or nonzero | Evaluate an expression of any type and discard its value |
| `(jit-prepare! s SOURCE)`, `(jit-prepare-with-entry! s SOURCE ENTRY)` | 0 or nonzero | Compile without publishing |
| `(jit-commit-prepared! s)`, `(jit-abort-prepared! s)` | | Publish or discard the prepared candidate |
| `(jit-symbol-address s NAME)` | `(ptr i8)` | Address of an `export-c` symbol; null if absent |
| `(jit-symbol-at s ADDRESS START)` | `String` | Name of the symbol whose code ADDRESS is in, with where it begins stored at START; `""` when the session loaded no code there. An `Llvm` session knows where a function is when its section holds a function the session exports, as every function of a Mach-O object's one code section does |
| `(jit-diagnostic s)`, `(jit-pending s)`, `(jit-status s)` | | Why the last submission failed (every located diagnostic of its compile); the pending candidate |
| `(jit-diagnostic-count s)`, `(jit-diagnostic-text s I)`, `(jit-diagnostic-error? s I)` | | The same diagnostics one by one, each as `jit-diagnostic` prints it, error or warning. Of a submission that compiled, its warnings, while `jit-diagnostic` is empty |
| `(jit-diagnostic-offset s I)` | `i64` | The byte of the raw submission diagnostic I points at, whatever its origins say; -1 when it points at nothing the submission wrote |
| `(jit-session-set-quiet! s true)` | 0 | Stop also writing diagnostics to stderr; `jit-diagnostic` still has them |
| `(jit-next-ticket s)` | `i64` | The ticket of the session's next compilation, for `jit-cancel!` (below) |
| `(jit-cancel! s TICKET)` | 0 | From any thread, stop the compilation TICKET names where its code run at compile time next checks (below) |
| `(jit-cancelled? s)` | `bool` | Whether a cancel ended the last compilation |
| `(jit-busy? s)` | `bool` | Whether the last call that compiles was refused only because another thread's was compiling (below) |
| `(jit-cancel-poll! WHERE)` | 0 | A cancel check for native code that compile-time code may call (below) |
| `(jit-session-set-source-name! s NAME)` | 0 | Name submitted source `NAME` in diagnostics instead of `<jit>` |
| `(jit-session-add-source-origin! s NAME LINE COLUMN START END)` | 0 | Say bytes `[START, END)` of each submission are file `NAME` from `LINE`:`COLUMN` (1-based) on, so each form a client puts in text of its own is reported where it sits in its file; `END` -1 is the submission's end; text in no origin keeps the submission's name; origins are added in order and do not overlap |
| `(jit-session-set-source-origin! s NAME LINE COLUMN OFFSET)` | 0 | The origins cleared, then one from `OFFSET` to the end |
| `(jit-session-clear-source-origins! s)` | 0 | Report submissions under their own name and lines again |
| `(jit-reset! s)` | 0, or -1 | Release everything and start empty; -1 while leases are held |
| `(jit-session-free! s)` | 0, or -1 | Reset, then free the session itself and null the handle; -1 while leases are held |
| `(jit-session-new-with-options a OPTIONS)` | `(Result JitSession JitOptionsError)` | Create a session with a chosen backend and optimization level (below) |

An exit handler that loaded code registers with `atexit` or `__cxa_atexit` runs
when the session releases that code (a reclaim, `jit-reset!` or
`jit-session-free!`), on either backend, as `dlclose` runs a library's.

Compile-time code can go on after `jit-reset!` or `jit-session-free!`: a thread that a
macro or a reader started, or a function it registered to run at exit. If such code
has the address of anything the session published, a static the two share for one, then
the session's code and data stay in the process for good, since nothing says when that
code is done with them. They are not the session's any more. So they do after
compile-time code that both reads such a static and calls a C function the compiler does
not verify to be a safe system C library routine (`keeps_nothing?`, `engine.logic`),
calls through an unknown function pointer, finds a symbol with `dlsym`, or makes a
pointer of a number. Standard printing (`print`/`println`/`eprint`/`eprintln`) and
`os/errno` use verified system calls and compiler host operations, so a session whose
compile-time code reads a static of the program's and prints is released. Otherwise all
of it is released.

A submission sees everything accepted before it. Never resubmit accepted
source, because definitions are not overwritten (see below). A `(module NAME)`
form selects the namespace for later submissions; it starts as `jit.session`.
A module accepted earlier, or declared earlier in the same source, can be
imported by name like one on disk.

- Compilation and publication are transactional. A rejected candidate,
  including one rejected by its entry expression, leaves the accepted
  environment and native code as they were. Coil does not roll back the
  entry's own runtime effects; undoing them is the caller's job.
- Preparing a second candidate aborts the first. There is no API to replace
  the whole source or replay it.
- Serialize compiler calls across the process: sessions share compiler state,
  including the checked prelude. Never run two at once, even on different
  sessions. The calls may all come from one worker
  thread, and other threads may run code published by any session meanwhile.
  `jit-evaluate!` and entry expressions run on the calling thread.
- A call that compiles while another thread's call compiles is refused at once,
  with the diagnostic "coil.jit: another session is compiling on another thread; …".
  It never waits, and nothing is prepared, published or accepted by it. Send it again
  when the other is done: `jit-busy?` says that this is why. A compile, prepare or publish gives 1, an environment check
  or load no environment, and adopting a state or setting a source provider -1.
  `jit-cancel!`, `jit-cancel-poll!` and the calls that only read are never refused.
- A text a call gives without taking an allocator is not yours to free. What a session
  says of its last compile (`jit-diagnostic`, `jit-diagnostic-text`, `jit-pending`) is
  there until that session is next asked to compile, whatever other sessions do. A
  state's sources and their names are there until the state is released. Copy what you
  keep for longer.
- You may nest calls synchronously. An entry may compile in any session. So may
  what code run at compile time calls, in any session but the one it runs for,
  which refuses it and says so. A thread that such code starts is another thread,
  and is refused.
- A program stripped of its exports on macOS, and any program on Linux, has two
  compilers in it once a session's code calls `coil.jit`: its own, and the one in the
  `coil.jit` unit's library, which that code reaches. Each refuses a second thread for
  itself only, and numbers its own tickets. So don't compile from the program while
  another thread runs session code that compiles, and don't hand a session to code of
  the other's: a session belongs to the compiler that made it.
- While a submission's entry runs, other calls may compile, on any thread. If one is
  compiling when the entry returns, the submission waits for it before it is accepted.
- `COIL_META_MAIN=1` asks for metaprograms on the process main thread. An
  embedding host honors it only when it compiles on its main thread; a
  submission from any other thread fails with a diagnostic saying so.
- The session does not keep the source it was given. If you need a journal,
  keep one yourself.
- Nothing limits how long a macro or `comptime` may run; cancel it instead. Each
  compile, prepare, evaluation, environment check and source provider setup is
  one compilation with its own ticket. Read `(jit-next-ticket s)` on the
  submitting thread just before submitting, and hand it to the thread that may
  cancel. `(jit-cancel! s TICKET)` is safe from any thread. Code run at compile
  time, the library code it calls included, checks for a cancel on every loop
  iteration and on entering any function a recursion can come back to. The first check after the cancel stops it: the error
  "compile-time evaluation cancelled" is at the macro use or `comptime` in the
  submission, and a second error says where it was running (that loop, or the
  function a recursion entered), wherever that is. The submission is rejected like
  any other: the accepted state is unchanged.
  `jit-cancelled?` tells this rejection from others. Tickets only grow, process
  wide: a cancel for a compilation that has ended affects no later one, and one
  for a compilation not yet started takes effect when it runs. A cancel waits for a
  C call in progress to return, and a compilation that runs no more code at
  compile time completes. Under `COIL_META_INTERP=1` the interpreter checks before
  every instruction, and its error has no location.
- Code built for a program has no such checks, and compile-time code can call it:
  a function pointer, or a live runtime's stub calling into the program. Such code
  checks with `(jit-cancel-poll! WHERE)`, WHERE its own text for its place
  (`"app.coil:9:5"`). On the thread running a compilation's compile-time code, when
  a cancel names that compilation, it stops it as compile-time code's own check
  does: the error at the macro use or `comptime`, after one saying it was running
  at WHERE. It does not return then. On any other thread, or with no such cancel,
  it returns 0, at the cost of a load while nothing is cancelled.

### Backends and optimization

A session publishes runtime code through one of two backends:

| Backend | Hosts | Compiles | Generated code |
|---|---|---|---|
| `(Native)` | macOS arm64, Linux x86-64; the default on both | fast, about 5 ms for a small submission | the native backend's straight-from-CIR compile; several times faster than LLVM `-O0`'s |
| `(Llvm)` | macOS arm64, Linux x86-64, in a `--jit=llvm` build | slower, and more so as `opt-level` rises | LLVM's `default<ON>` pipeline, like an AOT `-ON` build |

`jit-session-new` uses the host's default at level 0. To choose, pass a
`JitOptions` to `jit-session-new-with-options`, which returns a `Result`:

```coil
(module example.jit-optimized)
(import "coil.cc" :as cc)
(import "coil.alloc" :use [malloc-allocator])
(import "coil.jit" :use *)

(defn main [] (-> i64)
  (let [defaults (jit-default-options)
        options (JitOptions :toolchain (.toolchain defaults) :backend (Llvm) :opt-level 2)]
    (match (jit-session-new-with-options (malloc-allocator) options)
      (Ok [session]
        (let [(mut s) session]
          (jit-compile! (mut s)
            "(defn sum-to [(n i64)] (-> i64)
               (let [(mut total) 0]
                 (for [i (range 0 n)] (set! total (+ total i)))
                 total))
             (export-c [sum-to :as \"sum_to\"])")
          (let [sum-to (cast (fnptr (cc/NativeCc::C) [i64] i64) (jit-symbol-address (mut s) "sum_to"))]
            (println "{}" (sum-to 1000000)))
          (jit-session-free! (mut s))
          0))
      (Err [problem] (println "refused: {:?}" problem) 1))))
```

```output
499999500000
```

Metaprograms run on the host's in-memory engine whichever backend publishes the
runtime code, and the level applies only to runtime code. The session keeps its
backend and level across `jit-reset!`; `(jit-session-backend s)` reports the
backend, and `JitBackend` implements `Eq` and `Debug`. The options are refused with `(Err …)`, before anything is created,
when the host lacks the backend (`UnsupportedBackend`) or `opt-level` is
outside 0–3 or nonzero for `Native` (`InvalidOptLevel`);
`jit-options-error-message` describes either.

On an Apple M-series machine, a benchmark that generates, parses and hashes
24 MB of JSON-like text, plus an integer and a floating-point loop, gave:

| | JSON | integer | float | first compile |
|---|---|---|---|---|
| `Llvm`, level 0 | 522 ms | 2945 ms | 1344 ms | 564 ms |
| `Llvm`, level 2 | 42 ms | 599 ms | 296 ms | 651 ms |
| AOT `coil build -O3` | 46 ms | 600 ms | 296 ms | |

`Native` compiles about as fast as `Llvm` at level 0, since the front end
dominates a submission, and its code is several times faster. An integer loop
(10⁹ iterations) and a floating-point one (3·10⁸), same machine (`Native`
measured when the native backend was tpde; the compile straight from CIR that
replaced it builds a Coil compiler that runs 4% faster than tpde's on AArch64
and 10% faster on x86-64):

| | integer | float | a warm compile of both | a one-function submission |
|---|---|---|---|---|
| `Native` | 670 ms | 697 ms | 59 ms | 26 ms |
| `Llvm`, level 0 | 3005 ms | 2289 ms | | 26 ms |

Later small submissions cost about 15 ms with any backend. Pick `Llvm` at
level 2 for code whose run time matters more than its compile time.

### Calling compiled code

To call a function directly, give it a C name with `export-c`, look up its
address with `jit-symbol-address`, and cast the address only to its exact C
function-pointer type. An address stays valid while the generation that
published it is alive. To hold one beyond the current operation, take a lease:
`jit-generation-retain-current!` returns a token and
`jit-generation-release-token!` gives it back. `jit-reset!` refuses (returns
-1) while any lease is outstanding.

To lease without allocating at publication time, reserve capacity first with
`jit-generation-reserve-tokens!`, then call `jit-generation-retain-reserved!`
after acceptance. Reserving returns -1 for a bad count and -2 on allocation
failure. The reserved retain returns -1 if capacity is exhausted or there is
no current generation.

## Opting into redefinition

Plain SDK sessions are static: redefining an accepted function is an error,
and existing callers keep what they were compiled against. A metaprogram
decides whether to hot reload, and the REPL uses `coil.repl`'s policy. Opt in
by importing it and using its `publish` entry:

```coil
(module example.jit-reload)
(import "coil.alloc" :use [malloc-allocator])
(import "coil.jit" :use *)

(defn main [] (-> i64)
  (let [(mut session) (jit-session-new (malloc-allocator))]
    (println "first: {}"
             (jit-compile-with-entry! (mut session)
               "(import \"coil.repl\") (defn f [] (-> i64) 15)"
               "(coil.repl/publish)"))
    (println "replacement: {}"
             (jit-compile-with-entry! (mut session)
               "(defn f [] (-> i64) 27)"
               "(coil.repl/publish)"))
    (jit-reset! (mut session))
    0))
```

```output
first: 0
replacement: 0
```

Under this policy an impl submitted again replaces the accepted impl with the
same header, as if the submission began with the matching `retire-impl` or
`retire-inherent` (below). A plain session keeps the strict rule, and a duplicate
impl is an error there unless the submission retires the old one itself.

A `const` initializer or a `(comptime …)` form is evaluated by the compiler from
source, and a `Var` is a runtime cell that holds nothing until the program runs.
So each published function of the submission that such an expression reaches,
directly or through other published functions, also gets a plain twin with the
same body, and the expression calls the twin. The constant is folded from the
source of its own submission: redefining a function later changes what the
program runs and leaves the constant as it was. A later submission can use the
constant.

Under this policy each function gets a fresh implementation identity per
version, published through a `Var`. Compatible replacements reach existing
callers. The policy records the identities in transactional session state, so
it never resubmits earlier bodies. Because such functions are `Var`s,
`export-c` cannot name them.

A metaprogram implementing its own policy can keep state across submissions
with `primitive/code-session-state` and `primitive/code-session-stage!`. A
later stage of the same transaction reads what an earlier stage staged with
`primitive/code-session-staged-state`.

### Renaming and retiring declarations

`(defalias Name Target)` gives a declaration a second name. It works for types,
constructors, functions, variants, consts and macros, used bare, through
imports, or fully qualified. A later submission may point the alias somewhere
else. New code then binds the new target, while code accepted earlier keeps
the target it bound:

```coil
(module example.jit-alias)
(import "coil.alloc" :use [malloc-allocator])
(import "coil.jit" :use *)

(defn main [] (-> i64)
  (let [(mut session) (jit-session-new (malloc-allocator))]
    (jit-compile! (mut session)
      "(defn area-v1 [(w i64) (h i64)] (-> i64) (* w h))
       (defalias area area-v1)
       (defn old-caller [] (-> i64) (area 2 3))")
    (jit-compile! (mut session)
      "(defn area-v2 [(w i64) (h i64)] (-> i64) (+ (* w h) 1))
       (defalias area area-v2)
       (defn new-caller [] (-> i64) (area 2 3))")
    (println "old and new callers agree with their own versions: {}"
             (jit-compile-with-entry! (mut session) ""
               "(if (and (= (old-caller) 6) (= (new-caller) 7)) 0 1)"))
    (jit-reset! (mut session))
    0))
```

```output
old and new callers agree with their own versions: 0
```

A definition is never written twice: defining an accepted function, struct,
sum, constant, `def` or macro again is an error ("already exists"). A
submission can retire accepted declarations instead. A retired declaration is
gone: nothing new resolves to it, and its name may be defined again, in the
same submission or any later one:

```text
(retire-defn Name)              ; a function or macro
(retire-struct Name)            ; a struct
(retire-sum Name)               ; a sum and its variants
(retire-const Name)             ; a constant
(retire-def Name)               ; a `def`
(retire-alias Name)             ; an alias
(retire-trait Name)             ; the trait and every impl of it
(retire-impl [T…] Trait Type)   ; the trait impl with exactly this pattern
(retire-inherent [T…] Type)     ; inherent impls with exactly this pattern
```

```coil
(module example.jit-retire)
(import "coil.alloc" :use [malloc-allocator])
(import "coil.jit" :use *)

(defn main [] (-> i64)
  (let [(mut session) (jit-session-new (malloc-allocator))]
    (jit-compile! (mut session)
      "(defn area [(w i64) (h i64)] (-> i64) (* w h))
       (defn old-caller [] (-> i64) (area 2 3))")
    (println "written again: {}"
             (jit-compile! (mut session) "(defn area [(w i64)] (-> i64) (* w w))"))
    (jit-compile! (mut session)
      "(retire-defn area)
       (defn area [(w i64)] (-> i64) (* w w))
       (defn new-caller [] (-> i64) (area 4))")
    (println "each caller runs what it bound: {}"
             (jit-compile-with-entry! (mut session) ""
               "(if (and (= (old-caller) 6) (= (new-caller) 16)) 0 1)"))
    (jit-reset! (mut session))
    0))
```

```output
written again: 1
each caller runs what it bound: 0
```

The new definition may have another signature or layout. Native code already
accepted keeps what it bound, and the retired definition's code stays alive
while something accepted still calls it (`jit-reclaim-retired!` frees it once
nothing does). Retiring something that is not there has no effect. One
submission may bind a given name only once.

## Checked states as values

A session can hand out compiler states as values. A checked-only session
(`jit-checked-session-new`) serves tools like a live type checker that never run
code. A session that runs code does too: `jit-env-current` is the running
program's state, and a check against it is never compiled to native code or
published.

| Call | Does |
|---|---|
| `(jit-env-empty)` | The state to build the first one on |
| `(jit-env-check s BASE SOURCE)` | Check SOURCE against BASE; returns a new state. BASE is unchanged |
| `(jit-env-valid? E)` | False for the empty state and for a failed check (see `jit-diagnostic`) |
| `(jit-env-defines? s E NAME)` | Query a state |
| `(jit-env-definition-source s E NAME)` | A definition's own source text |
| `(jit-env-source-count s E)`, `(jit-env-source-path s E I)`, `(jit-env-source-text s E I)` | The sources E was checked from, each as the exact bytes the compile read: a built program's adopted state holds each of its files as the build compiled it |
| `(jit-env-source-library? s E I)` | Is source I a file of the standard library (`<prelude>`, `<bundled …>`)? Other names in angle brackets are texts the compiler supplied |
| `(jit-env-namespace-file s E NAME A)` | Where the program E is the state of finds namespace NAME now, as its build's loader would: a `JitNamespaceFile` with the file's `path`, or `library` true, or a `diagnostic`. The build's roots and configuration are in the state, and are scanned again, so a module file added since is found |
| `(jit-env-dependencies s E NAME A)` | What NAME depends on, as text allocated from A (below) |
| `(jit-env-dependents s E NAME A)` | The definitions that depend on NAME |
| `(jit-env-field-dependents s E STRUCT FIELD A)` | The definitions that use that field |
| `(jit-env-release! s E)` | Release a state; any order |
| `(jit-env-save s E A)` | E as bytes allocated from A; `""` when it cannot be saved (see `jit-diagnostic`) |
| `(jit-env-load s BYTES)` | The state BYTES hold, as a new hold; invalid when they are not one (see `jit-diagnostic`) |

Hold as many states as you like, such as before and after an edit, or two
edits of the same base. A definition is never written twice: a check that
redefines a function, struct, sum, constant, `def` or macro is refused with
"already exists". A client that wants a name to mean something new gives the new
definition its own name and points the name at it with `defalias`, or retires
what the name meant (`retire-defn`, `retire-struct`, `retire-alias`, and the
other retire forms above) and defines the name again. How it names its
definitions over time is up to the client.

`jit-reset!` refuses while any state is held. Source that stages session state
cannot be checked as a value.

A saved state reads back in any process running the same toolchain: the bytes
start with the toolchain's digest, the target and a hash of the rest, and
`jit-env-load` refuses bytes another build wrote and bytes cut short or altered. The loaded state is a value like the one it was
saved from: check against it, query it, save it again (the same bytes). Its
metaprograms are not in the bytes, since they are code the saving process
loaded; a check against the loaded state builds each one it calls again from
the definition the state keeps. Machine code is not saved either: build on a
loaded state with `jit-env-check`.

## What a definition depends on

A compiler state records, for each definition it checked, every declaration the
checker looked up while checking it: the functions and methods it calls, the
types it names, the variants it builds or matches, the constants it reads, the
traits it goes through, and the struct fields it reads or writes. It also
records the macros whose expansions made the definition's code. These are its
dependencies, and the compiler keeps them both ways round, so asking what
depends on a declaration is a lookup. The compiler only records and answers.
What to do when something a definition depends on changes (check it again,
compile it again, leave it alone) is the client's decision.

A host asks a state it holds:

```coil
(module example.jit-dependencies)
(import "coil.alloc" :use [malloc-allocator])
(import "coil.jit" :use *)

(defn main [] (-> i64)
  (let [a (malloc-allocator)
        (mut session) (jit-session-new a)]
    (jit-compile! (mut session)
      "(module shop)
       (defstruct Item [(price i64) (count i64)])
       (def tax i64 2)
       (defn total [(item (ptr Item))] (-> i64) (+ (.price item) tax))
       (defn twice [(item (ptr Item))] (-> i64) (+ (total item) (total item)))")
    (let [state (jit-env-current (mut session))]
      (println "total depends on  {}" (jit-env-dependencies (mut session) state "shop.total" a))
      (println "total is used by  {}" (jit-env-dependents (mut session) state "shop.total" a))
      (println "price is read by  {}" (jit-env-field-dependents (mut session) state "shop.Item" "price" a))
      (println "count is read by  {}" (jit-env-field-dependents (mut session) state "shop.Item" "count" a))
      (jit-env-release! (mut session) state))
    (jit-reset! (mut session))
    0))
```

```output
total depends on  ((trait coil.core.Add body) (function coil.core.Add$i64$+ body) (struct shop.Item declaration body) (const shop.tax body) (field shop.Item price body))
total is used by  ((shop.twice function body))
price is read by  ((shop.total field body))
count is read by  ()
```

A dependency is `(KIND NAME WHERE…)`: KIND is `function`, `struct`, `sum`,
`variant`, `const`, `trait`, `macro` or `primitive`, and a field is
`(field STRUCT FIELD WHERE…)`. A `primitive` is one the definition's code calls,
named `coil.primitive.NAME` however the call spells it. A `variant` is named by its
sum, `MODULE.SUM::VARIANT`. A `function` is also code
that runs without a call the definition writes: each impl method a conversion to
`(dyn Trait)` puts in the trait object's table, each one a generic it calls may
reach through its bounds at the types it calls it with, and the `Drop` method of
each value it drops. A `macro` is one that ran on the definition's
code, or on a call that the code came from: when the macro changes, the
definition has to be expanded again, not only checked. `(const S (comptime
(f 6)))` depends on `coil.core.comptime` and on the macro `comptime` hoisted
its body into, and that macro depends on `f`, so the hoisted macro's dependents
are the way from `f` to `S`.
WHERE says where the definition names it: `declaration` (its signature, a
struct's fields, a constant's type), `body`, or both. A dependent is
`(OWNER KIND WHERE…)`. A method is named as the function the checker makes of it
(`inherent$TYPE$method`, `TRAIT$TYPE$method`), a `def` is a `const`, and an
extern is a `function`. The operators are trait methods, so `+` on two `i64`s is
a dependency on `coil.core.Add`. A definition a metaprogram named with
`fresh-identifier` is answered as that identifier: it reads as it was spelled,
and `bound-identifier=?` tells it from another definition of the same spelling.

A metaprogram asks with `(meta/dependencies NAME)`, `(meta/dependents NAME)` and
`(meta/dependents `(STRUCT FIELD))` from `coil.meta`, which answer the same
records as Code. In a session they answer for everything the session accepted,
and a before-expand transform may ask: the program it asks about is the accepted
one, before the submission it is transforming is added. The other
program queries (`meta/definitions`, `meta/declaration`, `meta/definition-source`)
answer there too.

What the facts cover, and what they do not:

- **Direct dependencies only.** What depends on a dependent is another question
  to ask.
- **What the checker looked up, and the macros that made the code.** A name
  the resolver settles before checking leaves no fact: an alias, or a name
  that would resolve to something else if a new definition appeared.
- **By name.** After `(retire-defn f)` and a new `f`, the callers of the old `f`
  still answer as dependents of `f`: they were checked against the one that is
  gone, and they are what to check again. Retiring a definition forgets what
  that definition depended on.
- **What this session, or this build, checked.** The toolchain's prebuilt
  library keeps no facts about its own definitions, so a library function has no
  recorded dependencies, though a program's uses of the library are recorded.
- **Every check records them**, a build's as a session's. Recording costs about
  1% of a check.

The facts are saved and loaded with the state.

## The program a session runs in

A session inside a program can be given that program as its environment, so the
code it compiles calls the program's own functions, reads and writes its own
`def`s, and uses its types, generics and macros. The compiler never does this on
its own and nothing marks a definition for it. `coil.meta` offers queries about the
checked program (see [METAPROGRAMS.md](METAPROGRAMS.md)) and a helper that builds an
environment from them, and a metaprogram you write calls them and decides what to
hand over. The program gives the session the result before its first submission:

```text
(jit-session-set-environment! (mut session) text)
```

`text` is ordinary Coil source that begins with a `(toolchain :compiler … :target …)`
header (`(meta/toolchain)` is the form). The session checks that header against
its own toolchain, and compiles the rest as its first submission. It returns 0, or:
-1 once the session has started; -2 when the header is missing or another
toolchain or target made it; -4 when the text does not compile. `jit-diagnostic`
says which.

`meta/embed-environment` is the helper. Called from a transform, it adds to a host
module a function that returns the environment of some modules as text:

```text
;; app/tooling.coil -- build time
(defn embed [(modules Code)] (-> Code)
  (meta/transform-result
    (meta/embed-environment modules `app.main "environment"
      `(app.core)                                   ; the modules to describe
      (meta/answered (meta/definitions `app.core))))) ; the functions and defs to hand over

;; app/main.coil
(import "app.core" :as core)
(import "app.tooling" :use [embed])
(import "coil.jit.environment" :as env)
(import "coil.meta" :as meta)
(meta/register-transform embed)
…
(let [text (environment)]
  (jit-session-set-environment! (mut session) text)
  (env/free! text))
```

The last argument is a list of qualified names, so everything in a module is
`(meta/answered (meta/definitions M))`, and a smaller set is a list you build, or an
empty list for types only. (`meta/definitions` answers a `primitive/ProgramAnswer`,
`(Answer NAMES)` or why there is none; `meta/answered` takes NAMES or stops the
build.) What the text holds:

- A record, sum, trait, generic, macro, alias, constant and impl of a described
  module is copied as written, and the session compiles it itself.
- A function in the list becomes a `defn` with the function's own signature whose
  body calls the program's function through its address. The address is only known
  when the program runs, so the generated function builds the text then
  (`coil.jit.environment` holds the builder it calls). Naming the function in that
  generated code also keeps it in the binary at every optimization level, and the
  host module must import the modules it hands over so it can name them. A call
  goes through a pointer, so it is not inlined, and a function that takes or returns
  a record works.
  A function under a calling convention of its own is one under it in the session too,
  and between the two the call is C's: the address is of a function the program has for
  that, since LLVM and the native backend may each have compiled one side. So a call
  from one side to the other in tail position is no jump. One under a convention the
  program describes with a `defcc` is an ordinary function in the session: its registers
  are the program's matter. A function that takes any number of arguments (`...`) is
  refused.
- A pointer to a function under a convention of `cc/NativeCc` may go between the program
  and the session, either way, whichever backend compiled each: its type names the
  convention, and both backends call and return by it alike.
- A `def` of type `Var` in the list becomes a `Var` over the program's own cell, so
  `(get counter)` and `(set counter v)` in the session reach the program's storage.
  A plain `def` is not a place and cannot change, so a copy of it is the same value.
- A function or `def` not in the list is left out, and a generic or macro that calls
  one must find it handed over where the session uses it.

The program owns the text the function returns and releases it with
`coil.jit.environment/free!`. None of this is required: a metaprogram can
build the text itself from `meta/declaration`, `meta/definition-source`,
`meta/module-header`, `meta/module-impls` and `meta/source`, and `meta/source`
renders any form as text, so what it learns can be written to a file with `coil.fs`
and read in a later build, or handed on in any form it likes.
`tests/jit/host_environment.coil` is a complete host, and
`src/examples/jit_expose/` is a small demo you can run
(`COIL_NAMESPACE_ROOTS=src/examples coil run src/examples/jit_expose/demo.coil`): a
metaprogram hands an application to a session, which type checks new code against
it, calls the program's own functions, and shares one of its globals.

The handed-over definitions belong to the program: a session never reclaims or
redefines them. It may `retire-` one and define the name again, and code the program
compiled ahead of time keeps calling the original.

## A session that continues a built program

A program can also be built so that a session inside it starts where the build
stopped, with nothing compiled again:

```sh
coil build app.coil -o app --emit-state app.state
```

This compiles the program as the first submission of a session and writes the
compiler state that session then serves to `app.state`. `app` is an ordinary
executable. It differs from an ordinary build in two ways. Every definition is
kept and can be found by name in the running process, so nothing is removed as
unused and no function is private to its object. And the program is compiled
through a session, so its metaprograms see one: `primitive/code-session-active?`
is true, and what they stage with `primitive/code-session-stage!` is saved in
the state.

At run time the program reads the file and gives the bytes to a session before
that session compiles anything:

```text
(jit-session-adopt! (mut session) bytes)
```

It returns 0, -1 when the session has already compiled or adopted something, -2
when the bytes are not a state this toolchain wrote, or -3 when they are the
state of another program or of another build of this one (`jit-diagnostic` says
why). From then on the session is as if it had compiled the program itself:

- A submission is checked against the program's definitions: its types, traits,
  generics, macros and functions.
- What a submission names is linked to the definition already running in the
  process. Code the session compiles calls the program's functions and reads and
  writes its static storage, and it makes the instances of the program's generics
  that the program did not.
- A function the session retires and defines again keeps the static storage
  (`alloc-static`) the program's function of that name has, as a function
  defined again keeps the storage an earlier submission gave it. The program's
  code and the new function read and write the same cell.
- The queries answer for the program: `jit-env-dependencies`,
  `jit-env-dependents`, `jit-env-definition-source`, and `coil.meta`'s from a
  metaprogram.
- The session's metaprograms continue. Each is built again from the definition
  the state keeps, the first time a submission calls it, and it reads the state
  it had staged during the build. `primitive/code-session-submission` counts on
  from the build, which was submission 1.

Nothing about the program changes when a session adopts its state. A submission
that defines one of the program's names again is refused, as in any session;
replacing what runs is a policy a metaprogram implements with the mechanisms
above (see [Opting into redefinition](#opting-into-redefinition)).

What to know:

- **The bytes are the caller's again when the call returns**, whatever it
  answers. The session keeps nothing of them: what it needs it copies, and a
  state it refuses leaves nothing behind. Free them, or unmap them, at once: they
  are the size of the checked program, for as long as the program runs otherwise.
- **The state belongs to one build.** Each build gives the program a function
  that returns a number of its own and records both in the state, and
  `jit-session-adopt!` refuses a state whose function is not in this process
  or answers another number. A state file left from an earlier build of the
  same source is refused like any other program's.
- **It is the size of the checked program.** A program that prints one line saves
  about 9 MB, nearly all of it the library's definitions.
- **The session needs no toolchain for what the program had loaded.** The
  compiler is in the program and the checked program in its state, so it does not
  matter which `coil` is on `PATH`, or whether one is. A module of the library
  the program had not loaded is read from the toolchain that built it, where that
  was. Once that has been replaced, as by an install, or removed, such a module
  is refused, saying so: the library there now is another. Building the program
  again ends it. A session that adopts nothing finds its library from the `coil`
  on `PATH`.
- `--emit-state` applies to a native executable. It is refused with `--lib`,
  `--shared`, a wasm target, and a program read by a reader provider.

`tests/jit/adopted_state.coil` is a complete program that adopts its own state.

## Discovering a program's sources

`(jit-read-source-graph allocator ENTRY)` finds an entry's source modules using
the same namespace roots and configuration as a build, without compiling
anything. Check `jit-source-graph-ok?`, then read `jit-source-graph-entry`,
`jit-source-graph-count`, and, by index, `jit-source-graph-module`,
`jit-source-graph-path` and `jit-source-graph-text`. On failure,
`jit-source-graph-diagnostic`, `jit-source-graph-error-path` and
`jit-source-graph-error-line` describe the error. The result belongs to the
allocator you passed. Prebuilt units appear as opaque dependencies, not as
sources: as in a build, the toolchain's built `coil.jit` unit stands in for the
SDK, so a program that imports `coil.jit` lists its own files, not the
compiler's. The graph needs a session to have been created first, which tells
it where the toolchain is.

## Platforms

On macOS arm64 a session uses the native backend unless you choose `Llvm`; Coil
links the toolchain's libLLVM into a program that imports `coil.jit`
automatically, unless it is built `--jit=native`. On Linux x86-64 a session
publishes through the native backend as ELF unless you choose `Llvm`, its ORC JIT
(`jit-backend` reports `"llvm-orc"`). A `--jit=native` build has only the native one
(`jit-backend` reports `"x86_64-elf"`) and links no LLVM; otherwise a program
embedding `coil.jit` there must link LLVM:

```sh
coil build app.coil --link-flag "-L$(llvm-config --libdir)" --link-flag -lLLVM
```

The stock `coil repl` is already linked against LLVM; the LLVM-free Linux compiler's
REPL publishes through the native backend. On both platforms, old
code stays mapped for function pointers that captured it. Each new
generation's `alloc-static` storage keeps the addresses the previous
generation gave it.

## Memory and tracing

Each accepted submission keeps the memory its compilation allocated, and the
next submission builds on it directly, so a session grows with every accepted
edit. Native code is owned separately: `jit-reset!` releases both.

| Variable | Shows |
|---|---|
| `COIL_JIT_TRACE=1` | Per-submission events on stderr: parsed declarations, and checked and emitted function bodies (including nested units) |
| `COIL_TRACE=1` | Compiler phase timings |


