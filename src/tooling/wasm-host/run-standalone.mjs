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
import { workerData } from 'node:worker_threads';
import { errno, errorMessage, guestErrno } from './errno.mjs';
import { children } from './workers.mjs';
import { allocator } from './memory.mjs';
import { cLibrary } from '../../../web/libc.js';
import { formatC, fusedMultiplyAdd, vaReader, wasmOpenFlags } from '../../../web/hostlib.js';

const child = workerData?.coilChild ? workerData : null;
const argv = child ? [child.path, ...child.command.slice(1)] : process.argv.slice(2);
const clibPaths = child?.clibPaths || [];
const files = child?.files || new Set(), opened = new Map();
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
  if (errnoPtr === undefined) {
    const p = calloc(1, 4);
    if (!p) throw new RangeError('not enough memory for errno');
    errnoPtr = p;
  }
  return errnoPtr;
}
const exitHandlers = [];
function ioError(code) {
  const cell = errnoCell();
  dv().setInt32(index(cell), code, true);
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
  } catch (e) { return ioError(guestErrno(e)); }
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
    if (position > Number.MAX_SAFE_INTEGER) return BigInt(ioError(errno.EOVERFLOW));
    file.position = position;
    return position;
  } catch (e) { return BigInt(ioError(guestErrno(e))); }
}

function transfer(fd, bytes, offset, n, writing) {
  const file = opened.get(fd);
  if (!file && !(writing ? fd === 1 || fd === 2 : fd === 0)) return ioError(9);
  const position = file?.position ?? null;
  if (position > Number.MAX_SAFE_INTEGER) return ioError(errno.EOVERFLOW);
  const append = writing && file?.append;
  const at = position === null || append ? null : Number(position);
  try {
    const moved = (writing ? fs.writeSync : fs.readSync)(fd, bytes, offset, n, at);
    if (position !== null && moved) {
      file.position = append ? fs.fstatSync(fd, {bigint: true}).size : position + BigInt(moved);
    }
    return moved;
  } catch (e) { return ioError(guestErrno(e)); }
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

// C argv and envp are arrays of guest pointers terminated by a null.
// The guest starts with its own environment. No process.env entries are
// copied into it. Pointers returned by getenv live until their key changes.
const environment = new Map(child?.environment || []);
const envPointers = new Map();
function readCString(p) {
  const at = index(p);
  return new TextDecoder().decode(mem().subarray(at, at + index(strlen(p))));
}
function cString(value) {
  const bytes = Buffer.from(value + '\0');
  const ptr = malloc(bytes.length);
  if (!ptr) throw new RangeError('not enough memory for string');
  mem().set(bytes, index(ptr));
  return ptr;
}
// strerror owns a single buffer per instance, valid until the next call.
// Allocate its maximum size once, including for unknown signed i32 codes.
let messagePtr;
function strerror(code) {
  if (messagePtr === undefined) {
    const p = malloc(128);
    if (!p) { ioError(errno.ENOMEM); return pointer(0); }
    messagePtr = p;
  }
  const bytes = Buffer.from(errorMessage(code) + '\0');
  region(messagePtr, 128).set(bytes);
  return messagePtr;
}
function strings(values) {
  const vector = malloc(pointerBytes * (values.length + 1));
  if (!vector) throw new RangeError('not enough memory for string array');
  values.forEach((s, i) => storePointer(index(vector) + pointerBytes * i, cString(s)));
  storePointer(index(vector) + pointerBytes * values.length, 0);
  return vector;
}
function readVector(p) {
  const result = [];
  if (!p) return result;
  const view = dv();
  for (let at = index(p); ; at += pointerBytes) {
    const value = wide ? view.getBigUint64(at, true) : view.getUint32(at, true);
    if (!value) return result;
    result.push(readCString(value));
  }
}
function getenv(p) {
  const key = readCString(p);
  if (!environment.has(key)) return pointer(0);
  if (!envPointers.has(key)) envPointers.set(key, cString(environment.get(key)));
  return envPointers.get(key);
}
function unsetenv(p) {
  const key = readCString(p);
  if (!key || key.includes('=')) return ioError(22);
  if (envPointers.has(key)) free(envPointers.get(key));
  envPointers.delete(key);
  environment.delete(key);
  return 0;
}
function setenv(p, v, replace) {
  const key = readCString(p), value = readCString(v);
  if (!replace && environment.has(key)) return 0;
  if (unsetenv(p)) return -1;
  environment.set(key, value);
  return 0;
}

const jobs = children();
function posix_spawnp(pid, file, actions, attributes, av, ev) {
  if (actions || attributes || readCString(file) !== path) return errno.ENOTSUP;
  const command = readVector(av);
  if (!command.length) return 22;
  const environment = [];
  for (const entry of readVector(ev)) {
    const equal = entry.indexOf('=');
    if (equal > 0) environment.push([entry.slice(0, equal), entry.slice(equal + 1)]);
  }
  const at = index(pid);
  region(pid, 4);
  try {
    const id = jobs.spawn({ module, clibs, clibPaths, files, path, command, environment });
    dv().setInt32(at, id, true);
    return 0;
  } catch (e) {
    if (e.code === 'ERR_WORKER_INIT_FAILED') return errno.EAGAIN;
    throw e;
  }
}
function waitpid(pid, status, options) {
  if (pid === 0 || pid < -1 || (options & ~1)) return ioError(22);
  if (status) region(status, 4);
  const result = jobs.wait(pid, options & 1);
  if (!result) return ioError(10);
  if (result.id && status) dv().setInt32(index(status), result.status, true);
  return result.id;
}
let sigintHandler = 0;
function sigint() {
  if (sigintHandler !== 1) instance.exports.__indirect_function_table.get(pointer(sigintHandler))(2);
}
function signal(number, handler) {
  if (number !== 2 || child) return pointer(ioError(22));
  const previous = sigintHandler;
  if (previous) process.off('SIGINT', sigint);
  sigintHandler = index(handler);
  if (sigintHandler) process.on('SIGINT', sigint);
  return pointer(previous);
}
function clock_gettime(id, ptr) {
  if (id !== 0 && id !== 6) return ioError(22);
  const now = id === 0 ? BigInt(Date.now()) * 1000000n : process.hrtime.bigint();
  const view = dv();
  region(ptr, 16);
  view.setBigInt64(index(ptr), now / 1000000000n, true);
  view.setBigInt64(index(ptr) + 8, now % 1000000000n, true);
  return 0;
}
function nanosleep(request) {
  const view = dv();
  const sec = view.getBigInt64(index(request), true);
  const ns = view.getBigInt64(index(request) + 8, true);
  if (sec < 0n || ns < 0n || ns >= 1000000000n) return ioError(22);
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, Number(sec) * 1000 + Number(ns) / 1000000);
  return 0;
}

const directories = new Map();
function fileOperation(p, operation) {
  const name = readCString(p);
  if (!files.has(name)) return ioError(13);
  try { operation(name); return 0; }
  catch (e) { return ioError(guestErrno(e)); }
}
function opendir(p) {
  let dir;
  if (fileOperation(p, name => { dir = fs.opendirSync(name, { encoding: 'buffer' }); })) return pointer(0);
  const handle = malloc(1);
  if (!handle) { dir.closeSync(); ioError(12); return pointer(0); }
  directories.set(index(handle), { dir, entry: pointer(0) });
  return handle;
}
function readdir(handle) {
  const opened = directories.get(index(handle));
  if (!opened) { ioError(9); return pointer(0); }
  let item;
  try { item = opened.dir.readSync(); }
  catch (e) { ioError(guestErrno(e)); return pointer(0); }
  if (!item) return pointer(0);
  const name = Buffer.from(item.name);
  const size = 22 + name.length;
  const p = realloc(opened.entry, size);
  if (!p) { ioError(12); return pointer(0); }
  opened.entry = p;
  const bytes = region(p, size);
  bytes.fill(0);
  const view = dv();
  view.setUint16(index(p) + 16, size, true);
  view.setUint16(index(p) + 18, name.length, true);
  bytes[20] = item.isDirectory() ? 4 : item.isFile() ? 8 : item.isSymbolicLink() ? 10
    : item.isFIFO() ? 1 : item.isCharacterDevice() ? 2 : item.isBlockDevice() ? 6 : item.isSocket() ? 12 : 0;
  bytes.set(name, 21);
  return p;
}
function closedir(p) {
  const dir = directories.get(index(p));
  if (!dir) return ioError(9);
  directories.delete(index(p));
  free(dir.entry);
  free(p);
  try { dir.dir.closeSync(); return 0; }
  catch (e) { return ioError(guestErrno(e)); }
}

const known = {
  __proto__: null,
  ...libm,
  ...cLibrary(() => instance.exports.memory, () => instance.exports.__indirect_function_table, ioError),
  strerror,
  __error: errnoCell,
  __errno_location: errnoCell,
  host_add: (a, b) => a + b,
  host_sub: (a, b) => a - b,
  setenv, unsetenv, getenv, posix_spawnp, waitpid, signal,
  clock_gettime, nanosleep, opendir, readdir, closedir,
  unlink: p => fileOperation(p, fs.unlinkSync),
  rmdir: p => fileOperation(p, fs.rmdirSync),
  open,
  close: fd => {
    if (!opened.delete(fd)) return ioError(9);
    try { fs.closeSync(fd); return 0; }
    catch (e) { return ioError(guestErrno(e)); }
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
  memchr: (p, byte, n) => {
    const bytes = region(p, n);
    // Use Node's native byte search for large ranges. A Buffer made
    // from the ArrayBuffer shares exactly this range without copying.
    const view = bytes.length < 256 ? bytes : Buffer.from(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const at = view.indexOf(Number(byte) & 255);
    return pointer(at < 0 ? 0 : bytes.byteOffset + at);
  },
  memcmp: (a, b, n) => {
    const left = region(a, n), right = region(b, n);
    for (let i = 0; i < left.length; i++) if (left[i] !== right[i]) return left[i] - right[i];
    return 0;
  },
  strlen,
};

const module = child?.module || new WebAssembly.Module(fs.readFileSync(path));
// C libraries are instantiated after the program (they import its memory and
// table), so the program's imports of their functions forward lazily.
const clibs = child?.clibs || clibPaths.map((p) => new WebAssembly.Module(fs.readFileSync(p)));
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
// Give errno its own initialized cell before a guest can exhaust the heap.
if ([module, ...clibs].some(m => WebAssembly.Module.imports(m).some(
    i => i.name === '__error' || i.name === '__errno_location'))) errnoCell();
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

// A three-argument main also receives a null-terminated envp.
const mainArgs = [];
const arity = instance.exports.main.length;
if (arity === 2 || arity === 3) {
  const all = child?.command || [path, ...args];
  mainArgs.push(all.length, strings(all));
  if (arity === 3) mainArgs.push(strings(Array.from(environment, ([k, v]) => k + '=' + v)));
} else if (arity !== 0) {
  console.error('run-standalone: expected main(), main(argc, argv) or main(argc, argv, envp)');
  process.exit(2);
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
for (const fd of opened.keys()) fs.closeSync(fd);
for (const { dir } of directories.values()) dir.closeSync();
// Exit rather than return. A thread that returns waits until V8's background compiling, of
// every thread, is done, and that can itself wait for a thread that has returned to collect
// its garbage: two children that ended together then never end. Exiting ends the thread's
// own children, so not before they have.
jobs.ended(() => process.exit());
