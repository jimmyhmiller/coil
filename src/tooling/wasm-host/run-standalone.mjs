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
import { formatC, fusedMultiplyAdd, vaReader, wasmOpenFlags } from '../../../web/hostlib.js';

const argv = process.argv.slice(2);
const clibPaths = [];
const files = new Set(), opened = new Map();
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
function region(p, n) {
  const start = index(p), size = index(n);
  if (start + size > mem().length) throw new WebAssembly.RuntimeError('out of bounds memory access');
  return mem().subarray(start, start + size);
}
function copy(d, s, n) {
  region(d, n).set(region(s, n));
  return d;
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
    // Node has positioned I/O but no lseek. Keep a cursor per open file
    // description and use the host cursor only for streams.
    try {
      opened.set(fd, { position: fs.fstatSync(fd).isFile() ? 0n : null, append: f.append });
    } catch (e) {
      fs.closeSync(fd);
      throw e;
    }
    return fd;
  } catch (e) { return ioError(e.errno); }
}

function lseek(fd, offset, whence) {
  const file = opened.get(fd);
  if (!file) return BigInt(ioError(fd >= 0 && fd <= 2 ? 29 : 9));
  if (file.position === null) return BigInt(ioError(29));
  try {
    let position;
    switch (whence) {
      case 0: position = offset; break;
      case 1: position = file.position + offset; break;
      case 2: position = fs.fstatSync(fd, {bigint: true}).size + offset; break;
      default: return BigInt(ioError(22));
    }
    if (position < 0n) return BigInt(ioError(22));
    if (position > Number.MAX_SAFE_INTEGER) return BigInt(ioError(75));
    file.position = position;
    return position;
  } catch (e) { return BigInt(ioError(e.errno)); }
}

function transfer(fd, bytes, offset, n, writing) {
  const file = opened.get(fd);
  if (!file && !(writing ? fd === 1 || fd === 2 : fd === 0)) return ioError(9);
  const position = file?.position ?? null;
  if (position > Number.MAX_SAFE_INTEGER) return ioError(75);
  const append = writing && file?.append;
  const at = position === null || append ? null : Number(position);
  try {
    const moved = (writing ? fs.writeSync : fs.readSync)(fd, bytes, offset, n, at);
    if (position !== null && moved) {
      file.position = append ? fs.fstatSync(fd, {bigint: true}).size : position + BigInt(moved);
    }
    return moved;
  } catch (e) { return ioError(e.errno); }
}

// Preserve bytes, including embedded NULs from %c and non-ASCII %s.
// A precision-limited string need not be NUL-terminated.
function byteString(p, limit = null) {
  const start = index(p);
  const bytes = mem().subarray(start, limit === null ? undefined : start + limit);
  const end = bytes.indexOf(0);
  if (end < 0 && bytes.length !== limit) throw new RangeError('unterminated C string');
  return Buffer.from(bytes.subarray(0, end < 0 ? bytes.length : end)).toString('latin1');
}
function formatted(fmt, va) {
  return Buffer.from(formatC(byteString(fmt), vaReader(dv, index(va)), byteString, pointerBytes), 'latin1');
}
function dprintf(fd, fmt, va) {
  const bytes = formatted(fmt, va);
  let offset = 0;
  while (offset < bytes.length) {
    const count = transfer(fd, bytes, offset, bytes.length - offset, true);
    if (count < 0) return -1;
    if (count === 0) return ioError(5);
    offset += count;
  }
  return bytes.length;
}
function snprintf(p, size, fmt, va) {
  const bytes = formatted(fmt, va);
  const n = index(size);
  if (n) {
    const count = Math.min(n - 1, bytes.length);
    const dst = region(p, count + 1);
    dst.set(bytes.subarray(0, count));
    dst[count] = 0;
  }
  return bytes.length;
}

// Starting at truncation preserves -0 for negative inputs that round to zero.
function roundInteger(x, even) {
  if (Number.isNaN(x)) return NaN;
  const t = Math.trunc(x), d = Math.abs(x - t);
  return d > 0.5 || (d === 0.5 && (!even || t % 2 !== 0)) ? t + Math.sign(x) : t;
}

const libm = {};
for (const [name, f] of Object.entries({
  sqrt: Math.sqrt, fabs: Math.abs, floor: Math.floor, ceil: Math.ceil, trunc: Math.trunc,
  // C round: halfway cases away from zero (keeps the sign of zero)
  round: x => roundInteger(x, false),
  nearbyint: x => roundInteger(x, true),
  rint: x => roundInteger(x, true),
  // rounded once, as a fused multiply-add is (web/hostlib.js)
  fma: (x, y, z) => fusedMultiplyAdd(x, y, z, 53, -1074),
  copysign: (x, y) => (Math.sign(y) < 0 || Object.is(y, -0) ? -Math.abs(x) : Math.abs(x)),
  sin: Math.sin, cos: Math.cos, tan: Math.tan, asin: Math.asin, acos: Math.acos, atan: Math.atan,
  atan2: Math.atan2, sinh: Math.sinh, cosh: Math.cosh, tanh: Math.tanh, exp: Math.exp,
  exp2: (x) => 2 ** x, log: Math.log, log2: Math.log2, log10: Math.log10,
  // C: pow(1, y) and pow(x, ±0) are 1 even for NaN (JS says NaN)
  pow: (x, y) => (x === 1 || y === 0 || (x === -1 && Math.abs(y) === Infinity) ? 1 : Math.pow(x, y)),
  fmod: (x, y) => x % y,
})) {
  libm[name] = f;
  libm[name + 'f'] = (...a) => Math.fround(f(...a));
}
// fmaf rounds once to f32; rounding the f64 fma again could round twice.
libm.fmaf = (x, y, z) => Math.fround(fusedMultiplyAdd(x, y, z, 24, -149));

// The search scope is the main module followed by the --c-lib modules.
// Function pointers use the guest table. Preserve identity for functions
// already put there by the linker and for repeated dynamic lookups.
let loaderError, errorBuffer;
function lookupError(message) {
  loaderError = message;
  return pointer(0);
}
function dlerror() {
  if (errorBuffer) { free(errorBuffer); errorBuffer = undefined; }
  if (!loaderError) return pointer(0);
  const bytes = Buffer.from(loaderError + '\0');
  loaderError = undefined;
  errorBuffer = malloc(bytes.length);
  if (errorBuffer) mem().set(bytes, index(errorBuffer));
  return errorBuffer;
}
function dlsym(handle, p) {
  if (handle && handle !== pointer(-2)) return lookupError('only RTLD_DEFAULT is supported');
  const name = new TextDecoder().decode(mem().subarray(index(p), index(p) + Number(strlen(p))));
  for (const owner of [instance, ...clibInstances]) {
    const value = owner.exports[name];
    if (value instanceof WebAssembly.Global && typeof value.value === typeof pointer(0)) return value.value;
    if (typeof value !== 'function') continue;
    const table = instance.exports.__indirect_function_table;
    if (!table) return lookupError('no exported function table');
    for (let i = pointer(1); i < table.length; i++) if (table.get(i) === value) return i;
    try {
      return table.grow(pointer(1), value);
    } catch (e) {
      if (e instanceof RangeError) return lookupError('function table is full');
      throw e;
    }
  }
  return lookupError('symbol not found: ' + name);
}

const known = {
  __proto__: null,
  ...libm,
  __error: errnoCell,
  __errno_location: errnoCell,
  host_add: (a, b) => a + b,
  host_sub: (a, b) => a - b,
  open,
  close: fd => {
    if (!opened.delete(fd)) return ioError(9);
    try { fs.closeSync(fd); return 0; }
    catch (e) { return ioError(e.errno); }
  },
  lseek,
  read: (fd, p, n) => pointer(transfer(fd, mem(), index(p), index(n), false)),
  write: (fd, p, n) => pointer(transfer(fd, mem(), index(p), index(n), true)),
  printf: (fmt, va) => dprintf(1, fmt, va),
  vprintf: (fmt, va) => dprintf(1, fmt, va),
  dprintf, vdprintf: dprintf, snprintf, vsnprintf: snprintf,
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
  dlsym, dlerror,
  memcpy: copy,
  memmove: copy,
  memset: (d, c, n) => { region(d, n).fill(Number(c) & 255); return d; },
  memcmp: (a, b, n) => {
    const left = region(a, n), right = region(b, n);
    for (let i = 0; i < left.length; i++) if (left[i] !== right[i]) return left[i] - right[i];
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
function checkImports(module, env, path) {
  const missing = WebAssembly.Module.imports(module)
    .filter(i => i.module !== 'env' || !(i.name in env)
      || (i.kind === 'function' ? typeof env[i.name] !== 'function'
        : i.kind === 'memory' ? !(env[i.name] instanceof WebAssembly.Memory)
        : i.kind === 'table' ? !(env[i.name] instanceof WebAssembly.Table) : true))
    .map(i => i.module + '.' + i.name + ' (' + i.kind + ')');
  if (missing.length) {
    console.error('run-standalone: unsupported imports in ' + path + ': ' + missing.join(', '));
    process.exit(2);
  }
}
checkImports(module, known, path);
instance = new WebAssembly.Instance(module, { env: known });
const { wide, pointerBytes, pointer, index, storePointer, malloc, free, realloc, calloc,
        posix_memalign } = allocator(instance.exports);
for (const lib of clibs) {
  // a program with no function pointers has no table: give the library its own
  const table = instance.exports.__indirect_function_table
    ?? new WebAssembly.Table({ element: 'anyfunc', initial: pointer(1), address: wide ? 'i64' : 'i32' });
  const env = { __proto__: null, memory: instance.exports.memory, __indirect_function_table: table };
  for (const i of WebAssembly.Module.imports(lib)) {
    if (i.module === 'env' && i.kind === 'function') env[i.name] = known[i.name] ?? instance.exports[i.name];
  }
  checkImports(lib, env, clibPaths[clibInstances.length]);
  clibInstances.push(new WebAssembly.Instance(lib, { env }));
}
if (typeof instance.exports.main !== 'function') { console.error('module has no exported main'); process.exit(2); }

// main may take (argc, argv): lay argv out as C strings on the heap.
let mainArgs = [];
if (instance.exports.main.length === 2) {
  const all = [path, ...args];
  const argv = malloc(pointerBytes * (all.length + 1));
  if (!argv) throw new RangeError('not enough memory for argv');
  all.forEach((a, i) => {
    const bytes = Buffer.from(a + '\0');
    const p = malloc(bytes.length);
    if (!p) throw new RangeError('not enough memory for argument string');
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
