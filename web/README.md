# Coil in a browser

## Current compiler

The [WebAssembly guide](../docs/reference/WASM.md) shows how to build a
module with Coil and call it from JavaScript. Run that same example in
headless Chromium from the repository root. Set `CHROME` to the executable
path if it differs from the default macOS location.

```sh
node web/browsertest.mjs --compiler build/bin/coil-nollvm
node web/browsertest.mjs --compiler build/bin/coil --with-llvm
```

The test uses a temporary directory and a loopback server. It compiles the
guide source at O0–O3, checks which backend ran and loads each module in
its own page with `instantiateStreaming`. The module receives a real DOM
document through `externref`, changes its title and exports an addition
function. The checks cover wasm32 and wasm64. `--with-llvm` adds a second
pass through LLVM for each target and level.

## Archived playground

The playground runs a **compiler** as a wasm64 guest. This is the compiler
from before the rewrite, with a bytecode interpreter for compile-time code
and the historical `codegen_wasm.coil` emitter. The current compiler runs
compile-time code natively. Use the instructions above to test current
Stogir output.

Package the archived module and its matching prelude and library together.
These commands read them from the same Git revision without changing the
checked-out source.

```sh
seed=2bf6a116582bad626e340d5b1e06f29bac5624e0
work=$(mktemp -d)
git show "$seed:bootstrap/seeds/wasm/coilc.wasm" > "$work/coilc.wasm"
git archive "$seed" src/stdlib src/compiler/prelude.coil | tar -xf - -C "$work"
python3 web/build.py --wasm "$work/coilc.wasm" --source-root "$work" --out "$work/dist"
node web/selftest.mjs "$work/dist"
node web/browsertest.mjs --dir "$work/dist"
python3 web/serve.py --dir "$work/dist"
```

Open `http://127.0.0.1:8000/`. Compilation happens inside the worker.
`build.py` reports sizes and writes precompressed gzip files and, when
the `brotli` command is available, Brotli files. The server chooses an
encoding supported by the browser and sets the Wasm MIME type.

## Worker and runtime

The worker compiles the guest once and instantiates it for each request.
A fresh instance starts with clean static data and a new heap. The
allocator reuses guest allocations, including the interpreter's large
frames. `vfs.js` supplies the installed layout the archive expects.

```text
/coil/bin/coil
/coil/lib/coil/prelude.coil
/coil/lib/coil/stdlib/*.coil
/work/main.coil
```

The guest sees a single-threaded Darwin arm64 environment for its native
ABI queries, including the five 256-byte fields returned by `uname`.
This is a virtual machine description independent of the browser's CPU.
The compile target of the page is wasm64. The host tracks the lifecycle
of each mutex and rejects recursive locking. Process creation, waiting on
another thread, native linking and native execution are unsupported.

The worker shares formatting and fused multiply-add in `hostlib.js` with
the Node hosts in `src/tooling/wasm-host`. Their `libc.js` functions read
C strings as bytes. Numeric parsing returns the address of the first
unparsed byte, as the Coil reader expects.

## Playground controls

**Run** uses the archived compiler's `interp` command. **Compile to wasm**
uses its historical emitter and runs a self-contained module in the page.
The archived emitter has limitations including floats and trait objects.
The playground requires a browser with memory64 support.
