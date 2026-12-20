// Run a Coil wasm32 or wasm64 program in Node. Use a runtime with memory64
// and table64 for 64-bit programs. The host follows the pointer width for
// argv, libc pointers and size_t. Unknown imports fail before instantiation.
//
//   node run-standalone.mjs [--c-lib <lib.wasm>]... [--file PATH]... <file.wasm> [args...]
//
// Compile C libraries for the same target with --import-memory and
// --import-table. They can call back through a Coil
// function pointer.
import fs from 'node:fs';
import { allocator } from './memory.mjs';
import { fusedMultiplyAdd, wasmOpenFlags } from '../../../web/hostlib.js';

const argv = process.argv.slice(2);
const clibPaths = [];
const files = new Set(), opened = new Set();
while (argv[0] === '--c-lib' || argv[0] === '--file') {
  if (argv[0] === '--file') files.add(argv[1]);
  else clibPaths.push(argv[1]);
  argv.splice(0, 2);
}
const [path, ...args] = argv;
if (!path) { console.error('usage: node run-standalone.mjs [--c-lib <lib.wasm>]... [--file PATH]... <file.wasm> [args...]'); process.exit(2); }

let instance = null;
const mem = () => new Uint8Array(instance.exports.memory.buffer);
const dv = () => new DataView(instance.exports.memory.buffer);
class ExitSignal {
  constructor(code, immediate = false) { this.code = Number(code); this.immediate = immediate; }
}
function strlen(p) {
  const start = index(p), end = mem().indexOf(0, start);
  if (end === -1) throw new RangeError('unterminated C string');
  return pointer(end - start);
}
let errnoPtr;
function errnoCell() {
  if (errnoPtr === undefined) errnoPtr = malloc(4);
  return errnoPtr;
}
const exitHandlers = [];
function ioError(errno) {
  const cell = errnoCell();
  dv().setInt32(index(cell), Math.abs(errno) || 5, true);
  return -1;
}

// File access is opt-in. Use the exact path given to the host, with the
// Wasm open flag numbering and the mode in the first variadic slot.
function open(p, flags, va) {
  const f = wasmOpenFlags(flags);
  if (!f) return ioError(22);
  const bytes = mem().subarray(index(p), index(p) + Number(strlen(p)));
  const name = new TextDecoder().decode(bytes);
  if (!files.has(name)) return ioError(13);
  const c = fs.constants;
  let native = f.access === 'read' ? c.O_RDONLY : f.access === 'write' ? c.O_WRONLY : c.O_RDWR;
  if (f.append) native |= c.O_APPEND;
  if (f.nofollow) native |= c.O_NOFOLLOW;
  if (f.create) native |= c.O_CREAT;
  if (f.truncate) native |= c.O_TRUNC;
  if (f.exclusive) native |= c.O_EXCL;
  if (f.directory) native |= c.O_DIRECTORY;
  if (f.create && !index(va)) return ioError(22);
  try {
    const fd = fs.openSync(name, native, f.create ? dv().getUint32(index(va), true) : 0o666);
    opened.add(fd);
    return fd;
  } catch (e) { return ioError(e.errno); }
}

const libm = {};
for (const [name, f] of Object.entries({
  sqrt: Math.sqrt, fabs: Math.abs, floor: Math.floor, ceil: Math.ceil, trunc: Math.trunc,
  // C round: halfway cases away from zero (keeps the sign of zero)
  round: (x) => { const t = Math.trunc(x); return Math.abs(x - t) >= 0.5 ? t + Math.sign(x) : t; },
  // nearbyint in the default rounding mode: halfway cases to even
  nearbyint: (x) => { const f = Math.floor(x); const d = x - f; return d > 0.5 || (d === 0.5 && f % 2 !== 0) ? f + 1 : (d === 0 ? x : f); },
  // rounded once, as a fused multiply-add is (web/hostlib.js)
  fma: (x, y, z) => fusedMultiplyAdd(x, y, z, 53, -1074),
  copysign: (x, y) => (Math.sign(y) < 0 || Object.is(y, -0) ? -Math.abs(x) : Math.abs(x)),
  sin: Math.sin, cos: Math.cos, tan: Math.tan, asin: Math.asin, acos: Math.acos, atan: Math.atan,
  atan2: Math.atan2, sinh: Math.sinh, cosh: Math.cosh, tanh: Math.tanh, exp: Math.exp,
  exp2: (x) => 2 ** x, log: Math.log, log2: Math.log2, log10: Math.log10,
  // C: pow(1, y) and pow(x, ±0) are 1 even for NaN (JS says NaN)
  pow: (x, y) => (x === 1 || y === 0 ? 1 : Math.pow(x, y)),
  fmod: (x, y) => x % y,
})) {
  libm[name] = f;
  libm[name + 'f'] = (...a) => Math.fround(f(...a));
}
// fmaf rounds once to f32; rounding the f64 fma again could round twice.
libm.fmaf = (x, y, z) => Math.fround(fusedMultiplyAdd(x, y, z, 24, -149));

const known = {
  ...libm,
  __error: errnoCell,
  host_add: (a, b) => a + b,
  host_sub: (a, b) => a - b,
  open,
  close: fd => {
    if (!opened.delete(fd)) return ioError(9);
    try { fs.closeSync(fd); return 0; }
    catch (e) { return ioError(e.errno); }
  },
  read: (fd, p, n) => {
    if (fd !== 0 && !opened.has(fd)) return pointer(ioError(9));
    try { return pointer(fs.readSync(fd, mem(), index(p), index(n), null)); }
    catch (e) { return pointer(ioError(e.errno)); }
  },
  write: (fd, p, n) => {
    if (fd !== 1 && fd !== 2 && !opened.has(fd)) return pointer(ioError(9));
    try { return pointer(fs.writeSync(fd, mem(), index(p), index(n))); }
    catch (e) { return pointer(ioError(e.errno)); }
  },
  putchar: (c) => { fs.writeSync(1, Uint8Array.of(Number(c) & 255)); return c; },
  puts: (p) => { fs.writeSync(1, mem().slice(index(p), index(p) + index(strlen(p)))); fs.writeSync(1, '\n'); return 0; },
  exit: (c) => { throw new ExitSignal(c); },
  _exit: (c) => { throw new ExitSignal(c, true); },
  abort: () => { throw new ExitSignal(134, true); },
  atexit: (f) => { exitHandlers.push(f); return 0; },
  malloc: n => malloc(n),
  free: p => free(p),
  realloc: (p, n) => realloc(p, n),
  calloc: (n, k) => calloc(n, k),
  posix_memalign: (p, a, n) => posix_memalign(p, a, n),
  dlsym: (_handle, _name) => pointer(0),
  memcpy: (d, s, n) => { mem().copyWithin(index(d), index(s), index(s) + index(n)); return d; },
  memmove: (d, s, n) => { mem().copyWithin(index(d), index(s), index(s) + index(n)); return d; },
  memset: (d, c, n) => { mem().fill(Number(c) & 255, index(d), index(d) + index(n)); return d; },
  memcmp: (a, b, n) => {
    const m = mem();
    for (let i = 0; i < Number(n); i++) { const x = m[index(a) + i], y = m[index(b) + i]; if (x !== y) return x - y; }
    return 0;
  },
  strlen,
};

const module = new WebAssembly.Module(fs.readFileSync(path));
// C libraries are instantiated after the program (they import its memory and
// table), so the program's imports of their functions forward lazily.
const clibs = clibPaths.map((p) => new WebAssembly.Module(fs.readFileSync(p)));
const clibInstances = [];
for (const lib of clibs) {
  for (const e of WebAssembly.Module.exports(lib)) {
    if (e.kind === 'function' && !(e.name in known)) {
      known[e.name] = (...a) => {
        for (const inst of clibInstances) if (e.name in inst.exports) return inst.exports[e.name](...a);
        throw new Error(`c-lib export ${e.name} called before instantiation`);
      };
    }
  }
}
const missing = WebAssembly.Module.imports(module)
  .filter((i) => i.module === 'env' && i.kind === 'function' && !(i.name in known))
  .map((i) => i.name);
if (missing.length) {
  console.error(`run-standalone: the module imports env functions this host does not provide: ${missing.join(', ')}`);
  process.exit(2);
}
instance = new WebAssembly.Instance(module, { env: known });
const { wide, pointerBytes, pointer, index, storePointer, malloc, free, realloc, calloc,
        posix_memalign } = allocator(instance.exports);
for (const lib of clibs) {
  // a program with no function pointers has no table: give the library its own
  const table = instance.exports.__indirect_function_table
    ?? new WebAssembly.Table({ element: 'anyfunc', initial: pointer(1), address: wide ? 'i64' : 'i32' });
  const env = { memory: instance.exports.memory, __indirect_function_table: table };
  for (const i of WebAssembly.Module.imports(lib)) {
    if (i.module === 'env' && i.kind === 'function') env[i.name] = known[i.name] ?? instance.exports[i.name];
  }
  clibInstances.push(new WebAssembly.Instance(lib, { env }));
}
if (typeof instance.exports.main !== 'function') { console.error('module has no exported main'); process.exit(2); }

// main may take (argc, argv): lay argv out as C strings on the heap.
let mainArgs = [];
if (instance.exports.main.length === 2) {
  const all = [path, ...args];
  const argv = malloc(pointerBytes * (all.length + 1));
  all.forEach((a, i) => {
    const bytes = Buffer.from(a + '\0');
    const p = malloc(BigInt(bytes.length));
    mem().set(bytes, index(p));
    storePointer(index(argv) + pointerBytes * i, p);
  });
  storePointer(index(argv) + pointerBytes * all.length, 0);
  mainArgs = [all.length, argv];
}
try {
  process.exitCode = Number(BigInt.asUintN(8, BigInt(instance.exports.main(...mainArgs))));
} catch (e) {
  if (e instanceof ExitSignal) {
    process.exitCode = e.code & 255;
    if (e.immediate) exitHandlers.length = 0;
  }
  else throw e;
}
while (exitHandlers.length) {
  const handler = instance.exports.__indirect_function_table.get(exitHandlers.pop());
  handler();
}
for (const fd of opened) fs.closeSync(fd);
