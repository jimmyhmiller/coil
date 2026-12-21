# WebAssembly

Build a browser module from the `page.coil` example below with

```sh
coil build page.coil --target wasm32-unknown-unknown --print-backend -O2 -o page.wasm
wasm-tools validate page.wasm
```

The diagnostic `backend wasm target wasm32-unknown-unknown` confirms that
Stogir wrote the module directly from CIR. The compiler needs neither LLVM
nor a linker for this single-module build. Both the full and LLVM-free
toolchains include the emitter. See [Bootstrapping](BOOTSTRAP.md) for builds.

To check a standalone source without any build tools on the search path,
use the absolute path to an LLVM-free compiler. In a directory containing
only `page.coil` run

```sh
PATH=/nonexistent LLVM_CONFIG=/nonexistent /absolute/path/to/coil-nollvm \
  build page.coil --target wasm32 --print-backend -O2 -o page.wasm
```

The package manager can still need Git to resolve dependencies declared
in an enclosing `Coil.toml`. Run validation and the host with their usual
search path.

## Selecting a target

| Request | Result |
| --- | --- |
| `--backend wasm` alone | Direct Wasm with `wasm32-unknown-unknown` as the default target |
| `--target wasm32` or `--target wasm64` | Direct Wasm, including release profiles |
| `--backend auto --target wasm64` | Direct memory64 and table64 output |
| `--backend llvm --target wasm32` | LLVM object and external link, useful for comparison |
| `--emit obj` with either Wasm backend | A relocatable Wasm object |
| `--lib` with either Wasm backend | A static archive of Wasm objects, using `llvm-ar` |

`wasm32` and `wasm64` also accept the full `-unknown-unknown` triples.
Coil's C interface uses functions in the host's `env` module. A WASI
triple is rejected. The compiler selects the target before laying out
pointers, classifying C arguments or running target-dependent macros.
A failure in one backend never triggers a retry in another.

A package can set the same defaults in `Coil.toml`. Command-line flags take
precedence. See [Build keys](PROJECTS.md#build-keys).

```toml
[build]
target = "wasm32-unknown-unknown"
backend = "auto"
wasm-stack-size = 16
wasm-features = "-tail-call"
```

### Smaller modules

Add `--wasm-strip` to a Wasm `build`, `run` or `test` to remove private
function names and unused code from the final module. A direct build
still needs no LLVM tools. LLVM builds and builds linking several
objects pass `--strip-all` to the Wasm linker. Object and archive
outputs need their symbols and reject this flag.

At O2 and O3, the direct emitter already removes private functions
unreachable from exports and static data. Stripping also removes a
callable body when every call expanded inline and no address escapes.
The direct emitter keeps explicit imports, export names, references
in data and the feature declaration. A smaller file can change the
engine's inlining decisions and make stack traces harder to read.
Compare both forms when choosing a distribution build.

```sh
coil build page.coil --target wasm32 -O2 --wasm-strip -o small.wasm
wasm-tools validate small.wasm
```

## A complete page

Save this as `page.coil`.

```coil
(module page)
(import "coil.cc" :as cc)

(extern js_log :cc (cc/NativeCc::C) [(ptr u8) i32] (-> void))
(extern js_document :cc (cc/NativeCc::C) [] (-> externref))
(extern js_set_title :cc (cc/NativeCc::C) [externref (ptr u8) i32] (-> void))

(defn text-len [(s String)] (-> i32) (cast i32 (len s)))

(defn log [(s String)] (-> void)
  (js_log (data s) (text-len s)))

(defn add [(a i32) (b i32)] (-> i32) (+ a b))
(export-c [add :as "add"])

(defn start-page [] (-> i64)
  (log "hello from coil")
  (let [title "Coil page"]
    (js_set_title (js_document) (data title) (text-len title)))
  0)
(export-c [start-page :as "start_page"])
```

Serve `page.wasm` as `application/wasm`. In a JavaScript module, write

```js
const text = (ptr, len) => new TextDecoder().decode(
  new Uint8Array(instance.exports.memory.buffer, Number(ptr), Number(len))
);

const { instance } = await WebAssembly.instantiateStreaming(fetch("page.wasm"), {
  env: {
    js_log: (ptr, len) => console.log(text(ptr, len)),
    js_document: () => document,
    js_set_title: (doc, ptr, len) => { doc.title = text(ptr, len); },
  },
});

instance.exports.start_page();                 // Returns 0n, an i64.
console.log(instance.exports.add(2, 3)); // 5
```

The module exports `memory`, its entry `main` if it defines one, and the
functions named by `export-c`. A library of exports can omit `main`.
Instantiation initializes static data. The host calls the desired export explicitly. This example uses `start_page`.
The exported `__heap_base` is the first address available to a host
allocator. The mutable `__stack_pointer` tracks the linear stack. The
direct emitter also exports `__indirect_function_table` for callbacks.
A linked module can omit an unused table.

Read a new `memory.buffer` after growth. A string literal is a sequence of
UTF-8 bytes and can contain zero bytes. Pass `data` and the byte length
when a function accepts a string. Keep buffers alive while the host uses
them. Convert Wasm pointers to JavaScript indices only within the safe
integer range.

## Host references

An `externref` holds an opaque host value such as a DOM node, promise or
callback. Pass or return it directly and keep it in a `let` binding,
including a mutable local. The engine traces the reference. Fields,
arrays, linear-memory storage, pointers and type arguments cannot contain
it. To keep handles in a data structure, implement two imports in the host.

```js
const handles = [];
const env = {
  js_retain: ref => handles.push(ref) - 1,
  js_handle: i => handles[i],
};
```

Use an `i32` handle on the Coil side and arrange to release long-lived
entries in the host when the program no longer needs them.

## Running from the command line

`coil run` and `coil test` load the module with the bundled
[Node host](../../src/tooling/wasm-host/README.md). Use Node 24 or newer,
with memory64 and table64 enabled for wasm64. From a checkout run

```sh
printf '[1,2,3]\n' > input.json
coil run src/benchmarks/json_tape.coil --target wasm32 --wasm-file input.json -- input.json 3
coil test tests/stdlib/string_test.coil --target wasm64 --jobs 3
```

The parser prints `12` for three passes over four tokens. The guest gets
standard I/O, its own initially empty environment and explicit access to
each exact path allowed with `--wasm-file`. The guest can modify or remove
such paths. Tests run in fresh worker instances. An unknown import is
reported by module and name. For custom imports, instantiate the binary
with your own host as in the page example.

The Node host translates system error names to the guest's Darwin errno
numbers on every platform. For example, `EAGAIN` is 35, `ENOTEMPTY` is
66 and `EOVERFLOW` is 84. Both `__error` and `__errno_location` return the
same zero-initialized cell in the instance. `strerror` returns a borrowed,
NUL-terminated string that remains valid until the next call. Copy it to
keep the message. Unknown numbers produce `Unknown error N`.

## Objects and linking

The direct emitter can write an object without any LLVM tools. When a build
uses prebuilt units, generated modules, or explicit linker inputs, Coil emits
objects and invokes `wasm-ld` or `lld -flavor wasm`. The full compiler also
uses that link path for LLVM-generated Wasm. Install LLD and put it on
`PATH` or beside the LLVM selected by `LLVM_CONFIG`. Use a linker that
supports the chosen memory and table width. Mismatched signatures fail the
link. Undefined functions become host imports.

To link the C interoperability test in a checkout, use

```sh
clang --target=wasm32-unknown-unknown -ffreestanding -O2 -c tests/wasm/abi.c -o caller.o
coil build tests/wasm/abi.coil --backend wasm --link-flag caller.o \
  --link-flag=--export=check_abi -o abi.wasm
wasm-tools validate abi.wasm
node -e 'const m = new WebAssembly.Module(require("fs").readFileSync("abi.wasm"))
         process.exit(new WebAssembly.Instance(m).exports.check_abi())'
```

Use `coil build FILE --target wasm64 --emit obj -o file.o` to link by hand.
Pass `-mwasm64` to `wasm-ld` for 64-bit objects. The linker controls stack
size, memory, table and exports. Use `--no-entry` for a module that the host
calls. Wasm shared libraries and native object files are unsupported. A
prebuilt dependency must have the same target width as its consumer.

## ABI and runtime imports

Coil uses the WebAssembly C ABI. `cimport` reads the selected target's
header layout. Provide target headers or a target sysroot where necessary.
JavaScript sees `i32`, `f32` and `f64` as numbers, `i64` as BigInt and
`externref` as the host value. Use C-compatible wrappers when transferring
records, vectors or 128-bit values from JavaScript.

| C value | wasm32 | wasm64 |
| --- | --- | --- |
| Pointer, function-table index, `size_t`, `long` | i32 | i64 |
| `int`, promoted narrow integer | i32 | i32 |
| `long long` | i64 | i64 |
| `float`, `double` | f32, f64 | f32, f64 |

Both the internal Coil signature and its C entry use the target width
for data and function pointers, including nullable results. LLVM IR
keeps these as pointers. A null result is allowed unless the declaration
promises a nonnull pointer.

A function taking or returning a fixed-width `i8`, `u8`, `i16` or `u16`
uses a physical `i32`. At a JavaScript boundary, Coil reads the low bits
of that value and sends sign-extended or zero-extended results according
to the declared type. A C boolean result uses bit zero. Return `0` or
`1` for that result from a host function. A required tail call transfers
the return ABI directly to the callee, so hosts must also extend narrow
results according to their signature.

The declarations in `coil.libc` use `isize` for pointer-width counts.
Match any declaration that binds the same C symbol. A 64-bit count
in the middle of a wasm32 argument list changes the function type.
Use `long long` for a fixed 64-bit C integer.

Both backends implement casts between 128-bit integers and `f32` or `f64`
in the module. Float to integer discards the fractional part, saturates
at the signed or unsigned 128-bit limits and maps NaN to zero. A cast to
a narrower integer of 65–127 bits then keeps the low bits. Integer to
float rounds to the nearest representable value with ties to even.

A C variadic function receives one additional pointer after its fixed
parameters. It points to a buffer of naturally aligned arguments with C
default promotions. A narrow integer occupies four bytes and a `float`
becomes a `double`. The mode for `open` is the first variadic argument
when `O_CREAT` is set. The shared
[formatter](../../web/hostlib.js) reads both layouts.

The module can import C functions such as `write` or `malloc`. Inspect
imports with `wasm-tools print` or `WebAssembly.Module.imports`. Provide
each import in the host or link its definition. The standard library
uses Darwin numbering at the Wasm interface, independent of the host OS.

| Import | Interface |
| --- | --- |
| `open` | `O_RDONLY` 0, `O_WRONLY` 1, `O_RDWR` 2, `O_APPEND` 0x8, `O_NOFOLLOW` 0x100, `O_CREAT` 0x200, `O_TRUNC` 0x400, `O_EXCL` 0x800, `O_DIRECTORY` 0x100000, `O_CLOEXEC` 0x1000000 |
| `clock_gettime` | 0 for wall time, 6 for monotonic time |
| `readdir` | Type at byte 20, name at byte 21 |

The [shared C functions](../../web/libc.js) implement C-locale numeric
conversion. `strtof` and `strtod` accept decimal and hexadecimal input,
infinities and NaNs. They round directly to the destination precision.
The `strtol` family supports bases 2–36 and base zero, including the C23
binary prefix. End pointers refer to the first unconsumed byte. The
host also provides `qsort` and `bsearch` with guest comparators. Pass a C
function pointer and export `__indirect_function_table` for the callbacks.

### Calls that never return

A host import declared with `(-> never)` must leave the call by throwing
or terminating execution. The call itself remains observable. For example,
[the diverging import test](../../tests/wasm/diverging.coil) checks a
returning branch and a branch that passes its argument to the host and
propagates the host exception. A normal return from that import violates
its signature. Use `(-> void)` when the host may return without a value.

A return restores the linear stack pointer. Throwing a JavaScript
exception through guest frames or trapping skips those return paths in
both backends. The engine unwinds its own call stack, but guest frames
can remain allocated and earlier stores remain visible. Prefer a normal
error result for recoverable failures. If a call aborts, discard the
instance unless the application explicitly knows how to recover its
state. Restoring only `__stack_pointer` does not undo other changes.

## Features and memory

`--wasm-stack-size=N` reserves N MiB for the linear stack, 16 by default.
An oversized stack is rejected. The engine also limits its own call stack.
Use `--wasm-features=+simd128,-tail-call` to control direct emission.
Names are comma-separated. Unknown names are errors.

The LLVM comparison route requests `+simd128,+tail-call,+bulk-memory`
on both Wasm widths. Those features also appear on functions in the
saved IR. The LLVM module gets Stogir's weak memory and wide integer
routines so generated calls can link without a target libc. Eligible
tail calls with matching signatures can thus run in constant stack
space even at `-O0`. This includes indirect calls returning data pointers,
references and callbacks. Both emitters can lower a recursive call that
forwards read-only, private by-value parameters to a loop. Updates to
multiple arguments are simultaneous. A call requiring new copies
keeps them live until the callee returns. For engines without tail
calls, select direct output
with `--wasm-features=-tail-call`. The direct backend can turn self
recursion into a loop at every level with that setting.

| Feature | Default and behavior |
| --- | --- |
| `memory64` | Follows the target, including the width of table indices |
| `reference-types` and `simd128` | Enabled. Disabling either rejects operations requiring it |
| `multivalue` | Enabled. Required where a Wasm signature has multiple results |
| `tail-call` | Enabled. Return-position hints can use call and return when disabled. An explicit required tail transfer needs the feature and a compatible frame |
| `bulk-memory`, `nontrapping-fptoint` and `sign-ext` | Enabled. Turning them off selects equivalent instruction sequences |
| `atomics` | Disabled. A private instance permits single-threaded lowering. Enable for shared linear memory and atomic instructions |

`alloc-thread-local` uses instance-local storage with private memory.
Shared builds reject this operation. When deploying multiple instances
over shared memory, provide disjoint stacks and coordinate initialization.
A shared object link requires bulk memory. The bundled Node host runs
each test with separate memory.

`-O0` uses distinct locals. `-O1` reuses local slots, and `-O2` and `-O3`
also fold expressions, eliminate dead computations and keep single-use
expressions on the operand stack. The emitter uses structured branches for
reducible control flow and a dispatcher for multi-entry loops. A request
for raw LLVM IR, an incompatible inline machine operation or an unsupported
feature is diagnosed. See [Compiler tests](COMPILER_TESTS.md) for the
end-to-end checks and performance comparison.
