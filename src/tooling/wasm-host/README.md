# Running Coil WebAssembly programs in Node

From the repository root, with Node 24 or newer on PATH, run

```sh
coil run tests/bootstrap/errno.coil --backend wasm
coil test tests/stdlib/string_test.coil --target wasm64 --jobs 3
coil build src/benchmarks/json_tape.coil --target wasm32 -O2 -o parser.wasm
printf '[1,2,3]\n' > input.json
node src/tooling/wasm-host/run-standalone.mjs --file input.json parser.wasm input.json 3
```

The last command prints `12`. The compiler uses the same host for `run`
and `test`. `scripts/dev.py install` copies it and the shared
[formatter](../../../web/hostlib.js) and [C functions](../../../web/libc.js) under `lib/coil/wasm`. Building a
module does not require Node. See the [Wasm reference](../../../docs/reference/WASM.md)
for the generated ABI and browser use.

## Host contract

`run-standalone.mjs [--file PATH]... [--c-lib FILE]... PROGRAM [ARG]...`
loads a wasm32 or wasm64 module. Use a runtime with memory64 and table64
for the 64-bit target. The program must export `memory`, `__heap_base`,
and `main`. The host accepts `main()`, `main(argc, argv)` or
`main(argc, argv, envp)`. The argument and environment arrays are
null-terminated. The guest environment starts empty. The low byte of
the return value or `exit` code is the process exit status. The host lists
missing imports and exits with status 2 before invoking the entry point.

- The allocator grows memory above `__heap_base`, coalesces free blocks and
  handles `calloc`, `realloc` and aligned allocations. Pointers, size types
  and varargs use the guest width. The host provides standard I/O, memory
  operations, formatted output, C-locale parsing, math, clocks and errno.
  `qsort` and `bsearch` call a C comparator in the exported function table.
  Both operate directly on guest records, including across memory growth. See
  [the import map](run-standalone.mjs) for the exact set.
- The [guest errno table](errno.mjs) uses Darwin numbers. Node file errors
  are translated by symbolic code, with `EIO` for an unrecognized error.
  `__error` and `__errno_location` point to the same guest cell. Each
  instance owns one `strerror` buffer, reused on the next call. Looking up
  a message preserves the current error number.
- File operations require the **exact path** supplied with `--file`.
  In `coil run` and `coil test` use `--wasm-file PATH`. A path can be
  read, created, changed or removed by the program, subject to host OS
  permissions. Listing a directory does not grant access to its children.
  Standard input, output and error are available without flags.
- `posix_spawnp` can restart the same program in a worker with its own
  instance. `waitpid` collects its status. This runs the standard test
  harness with isolation, filters, listing and parallel jobs. Spawning
  other executables, process groups and arbitrary signal handling are
  outside the host interface.
- `dlsym` searches exports of the main module and side modules in order.
  Function pointers are indices in the exported function table.
  `--c-lib` loads a same-width Wasm library importing `env.memory` and
  `env.__indirect_function_table`. It must avoid overlapping data, stack
  and table ranges. For arbitrary C libraries link the objects together
  with `coil build --link-flag LIB.o` so the linker lays out those ranges.
  [The C fixture](../../../tests/wasm/host.c) exercises both directions.

Run `python3 scripts/tests/fast/wasm.py --compiler build/bin/coil` for
the integration suite. The older `run-coil-wasm.mjs`, `run-sidemodule.mjs`
and `b1-*` files are experiments for a previous compiler. The current
compiler executes compile-time code on the host. The Stogir emitter
itself runs in both Wasm widths in
[the nested compilation test](../../../scripts/tests/wasm-emitter.py).
