# Changelog

What changes for programs written in Coil. The newest is first.

## Unreleased

### A program says what its failures do

`coil.fail` has a trait, `Handler`: `(failed [(self H) (what fail/Failure) (where fail/Place)] (->
never))`. `(fail/register-handler! H)` in one of the program's own modules makes that what a failed
check, a panic, a failed assertion, an allocation that could not be made and every other failure of
the library does. `Failure` is a sum with each kind's values. The choice is made while compiling: a
program with its own handler has nothing of the stock report in it, nor of the C library it uses.
`fail/Trap` stops at a trap instruction. This replaces `coil.fail/set-handler!`, which was for bare
metal only and is gone.

- Debug builds are checked on every target, not macOS and Linux alone: on WebAssembly, Windows, bare
  metal and under `stdlib = "hermetic"` a failed check traps unless the program has a handler.
- An object linked without a C library no longer needs `--no-safety`: register `fail/Trap`.
- Every failure of the library is reported as a panic is, `panic: …` with a stack trace: out of
  memory, misuse of an allocator and a failed assertion outside `coil test` had formats of their own
  and most had no trace. A pattern that takes more elements than its slice has said nothing at all.
- A panic's message is made whole before the handler is given it, in 4 KB (512 bytes on bare metal,
  64 KB under `coil test`); a longer one is cut and says so.
- `coil.panic`'s `(last-place)` is a `fail/Place` (`file`, `line`, `column`), not a string.

### A debug build checks its arithmetic, casts, indices and pointers

On macOS and Linux, `coil build`, `run` and `test` without `--release` stop a program at an
integer overflow, a cast that loses bits, an index out of bounds, a null pointer and the rest of
what `coil.safety.operations` checks, and say where. Debug runs of three command-line tools take
5 to 7% longer. A `--release` build is as it was; `--release --safety` is an optimized build with
the checks, `--no-safety` turns them off, and `safety = true` or `false` in a `[profile.NAME]`
does either. Arithmetic that is meant to wrap, and a cast that is meant to drop bits, are written
`primitive/iadd`, `isub`, `imul` and `primitive/cast`, or the function is given
`::safety/checked false`. An object that is linked without a C library needs `--no-safety`: a check
reports through it. Where several threads compile a program its strings are numbered as one
thread numbers them, so the object is the same.

### A cross build no longer leaves out a drop now and then

Since 2026-12-25 several threads lower a program, and they made the keys they look names up by in
one buffer. Building for another system or machine, which looks more names up as it lowers, one
thread's key could be written over by another's, and a declaration that is there was not found:
about one build in a thousand of one test program had other code than the rest, a value's `Drop`
not called in some. Each thread has a buffer of its own. What was built for another target with
a Coil of those days is best built again.

### A cached reader's templates mean what they meant

A name in a reader's template that only the reader's own module imports (`cc/NativeCc::C`) was
unknown once the reader had been compiled and cached, if the program did not load that module.

### `coil.safety` costs next to nothing to compile, and far less to run

Its checks are made by the compiler where it makes each operation; the program is no longer
rewritten and checked a second time. `--use coil.safety.operations` compiles in the time and
memory of a build without it. It no longer turns on `--debug-checks`, and does not check
pointer arithmetic; `coil.safety` does both as before. A bad index of an `ArrayList`,
`FixedList` or `InlineList` is reported with the line of the call, and generic code with its
own line. A cast to an integer of an odd width, such as `u3`, is checked as the rest are. A
method of your own collection has its index checked at each call when it says
`::safety/bounds (safety/Bounds::Index)`, of `coil.safety.checked`. The module
`coil.safety.rewrite` is gone.

### `coil.safety`: a cast of a literal keeps its bits, and an element's access is checked once

`(cast u64 0xFFFFFFFFFFFFFFFF)` and `(cast u8 -1)` stopped a program built with `coil.safety`.
A cast of an integer literal keeps its low bits, there as without it. An element of a slice or
an `ArrayList` read or written there is no longer checked for null and address overflow again
after its index was: four small loops over slices take a fifth to two thirds less time in a release build.

### A compiler with no stamp beside it no longer reads itself for every file

A compiler that was only built, not installed, took the digest of its own bytes for each file
it read with a cached reader. Building the compiler with such a one takes 20 seconds, not 45.

### A mistake in a reader's module is said every time

`coil run` and `coil build` said a mistake in the modules of a reader once, and then used the
reader they had cached: the next command, with nothing changed, succeeded.

### A reader is told when a compile's files are read

A reader that keeps what it made of one file for the next (`read-context-build`) had it until
the compiler's process ended. `(readers/when-ended! f)` of `coil.readers` has the compiler call
`f` once the files are read, to give it back.

### A syntax node is 64 bytes, not 96

The fields `lo`, `hi`, `source`, `ctxt`, `hyg`, `horigin` and `hflags` of `coil.reader`'s `Sexp`
are `i32`, and `node-id` is `u32`. Code that reads one as an `i64` casts it,
`(primitive/cast i64 (.lo node))`; code that sets one from an `i64` writes `(reader/half n)`, or
`(reader/numbered n)` for `node-id`, which stop the program if the number does not fit. Shift or
multiply one only after the cast. `Sexp::new` and `Diag` take `i64`s as before.

## 0.3.0 (2026-12-30)

### `--release` uses Coil's own backend; LLVM is opt-in

A release build was compiled by LLVM unless told otherwise. It is compiled by the native
backend, as a debug build is, and needs no LLVM. `--backend llvm`, or `backend = "llvm"` under
`[build]`, asks for LLVM; some programs, mostly tight loops LLVM vectorizes, are still faster
with it. A target only LLVM compiles for by default (iOS, Windows, bare metal, RISC-V,
ARMv4T) has to name it: with no backend named it is an error, where LLVM was used unasked.

### Coil links no LLVM

Neither `coil` nor a program that imports `coil.jit` links libLLVM. `--backend llvm`, the sanitizers and an `(Llvm)` JIT session run LLVM's own `opt` and `llc`, version 21 or
later, which have to be installed: Coil looks beside the `llvm-config` that `LLVM_CONFIG`
names or that is on `PATH`, then on `PATH`, then where Homebrew and Debian put them.

`--jit=llvm` and `jit = "llvm"` are errors, since there is nothing to choose:
`--jit=native` and `jit = "native"` are still taken and change nothing. A package that linked libLLVM
only for `coil.jit` (`--link-flag -lLLVM`) can stop. `(primitive/jit-implementation)` is gone.

### gdb shows the frames tail calls gave up

In optimized code built with `-g`, gdb shows a function whose last call replaced it, as lldb did.

### A macro is a type wherever a type is written

A macro written as a parameter's, a field's or a variant's type is the type it expands to, as
one written as a result was: `(defstruct Path [(ends (Twice i64))])`, with
`(defn Twice [(t Code)] (-> Code) \`(array ~t 2))`.

### `(Callable Args… R)` is held to its types

A value given for `(F (Callable i64 i64))` whose type is called with a `bool` is an error where
it is given, which names both types. It was one inside the function given it, or none if that
never called it. A result nothing reads, `(Callable i64 void)`, still takes any.
A bound may take its arguments as a pack, `(F (Callable Args... R))`, and `(f args...)` hands
on a `(mut T)` among them.

### An annotation belongs to its module, and keywords can name one

`defannotation` takes a name, not a keyword, and the annotation is its module's. A keyword
can be qualified as in Clojure: `::name` is `:this.module/name`, and `::alias/name` is
`:the.module/name` for the module imported `:as alias`.

| Before | now |
|---|---|
| `(defannotation :http/route Route)` | `(defannotation route Route)` |
| `(defn f :http/route …)` | `(defn f ::http/route …)`, with `(import "my.http" :as http)` |
| `:safety/checked false` | `::safety/checked false`, with `(import "coil.safety.checked" :as safety)` |
| `:collection/copies-element "…"` | `::slice/copies-element "…"`, with `(import "coil.slice" :as slice)` |

The old form is an error, as is declaring an annotation twice in a module; two modules can
each have one of the same name. `::x` used to be a keyword named `:x`. A metaprogram that
compares keywords writes `::alias/name` in its quoted code, and reads the full name,
`"the.module/name"`, from `code-keyword-name`. The compiler's own annotations, `:inline`,
`:cc` and `:params`, are written as before.

### A cast that nothing vouches for makes a `(raw T)`, and `claim` makes it a `(ptr T)`

A `(ptr T)`, `(nonnull T)`, `(mut T)` or `(ref T)` says that a `T` is there. A cast to one
from an integer, from bytes or from a pointer to another type can't know that, so it now
gives a `(raw T)`. That one can be read, written, indexed and compared like any pointer, but
giving it where a `(ptr T)` is wanted is an error until the program says that it is true:

| Where you have | write |
|---|---|
| memory of your own, `(cast (ptr Node) (malloc n))` | `(claim (ptr Node) (malloc n))` |
| what a callback is given, `(cast (ptr Context) arg)` | `(claim (ptr Context) arg)` |
| a null pointer, `(cast (ptr T) 0)`, or bytes, `(cast (ptr u8) p)` | the same as before |
| a field that shares its bytes with one of another type (a C union's) | the same, but `(field u x)` is a `(raw T)` |

Optimized LLVM builds rely on it: a store of one kind of value through trusted pointers is
taken not to change a value of another kind (TBAA), so a loop over a list in a struct reads
the list's address and length once. A `claim` that is not true can therefore give wrong
results. The native backend makes the same code as before. See "Raw pointers" in
`coil guide`.

### A `String` is no longer taken for a `(slice u8)`

A string literal has been a `String` for a while, but a `String` still served wherever
bytes were wanted, and bytes wherever text was. That has ended: they are two types, and
giving one for the other is an error that names the cast. Nothing about how either is
stored has changed, and a cast copies nothing.

| Where you have | and need | write |
|---|---|---|
| a `String` `s` | its bytes, to read | `(cast (slice u8) s)` |
| bytes `b`, a `(slice u8)` | text | `(cast String b)`, or `(String::from-utf8 b)`, which checks them |
| an array of bytes `a` | text | `(cast String (: a (slice u8)))` |
| a `String` `s` | a loop over it | `(for [b (bytes s)] …)` for bytes, `(for [r (runes s)] …)` for characters |
| a `String` `s` | a part of it | `(String::sub s from to)`, not `subslice` |

Most code needs no cast but the right type in a declaration: a parameter, result or field
that holds text and says `(slice u8)` should say `String`.

- `(let [(mut s) "ab"] …)` makes `s` a `String`. It was a `(slice u8)`. Where it is to hold
  other bytes, start it with `(cast (slice u8) "ab")`.
- `(hash s)` of such an `s` gives another number than before, since the two types hash
  differently. Hash `(cast (slice u8) s)` where a stored number must stay the same.
- A text pattern matches a `String` only. For bytes inside a variant, name them and test
  them: `(Some [b] :when (= b (cast (slice u8) "ab")) …)`.
- `~x` in a macro's template gives back the type `x` had: of a `(slice u8)` it is bytes,
  where it was a `String`. Write `~(cast String x)` for a string literal.
- `coil.lint.string`, the lint that moved code, is gone with `primitive/migrate-text!`. The
  Coil before this one still has both: `coil lint --rule coil.lint.string --fix FILE`.
