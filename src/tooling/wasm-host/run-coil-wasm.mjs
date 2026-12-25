// Host harness to RUN the wasm64 Coil compiler (coilc.wasm) in Node.
// Provides the compiler's env.* imports: bump allocator over the module's own linear
// memory (starting at exported __heap_base), real-filesystem I/O, and LOUD TRAPS
// for the Wall-1 comptime imports (mmap/dlopen/... ) so a comptime-needing compile
// fails with a clear message instead of silent garbage.
//
// Usage:  node --experimental-wasm-memory64 run-coil-wasm.mjs <wasm> <coil-args...>
//   e.g.  node ... run-coil-wasm.mjs /tmp/coilc.wasm check /tmp/wtest.coil
import fs from 'node:fs';
import { execSync } from 'node:child_process';
import { formatC, fusedMultiplyAdd, vaReader, wasmOpenFlags } from '../../../web/hostlib.js';
import { cLibrary, compilerRuntime } from '../../../web/libc.js';
import { guestErrno } from './errno.mjs';

const [wasmPath, ...coilArgs] = process.argv.slice(2);
if (!wasmPath) { console.error('usage: run-coil-wasm.mjs <wasm> <coil-args...>'); process.exit(2); }

const bytes = fs.readFileSync(wasmPath);
let instance = null;                              // set after instantiate; closures capture it
const mem   = () => instance.exports.memory;
const buf   = () => mem().buffer;
const u8    = () => new Uint8Array(buf());
const dv    = () => new DataView(buf());
const PAGE  = 65536;

// ---- reclaiming allocator over linear memory --------------------------------
// A plain bump allocator LEAKS catastrophically here: the in-process bytecode
// interpreter mallocs a 1 MiB frame buffer (+ operand stack) PER vm-exec call and
// frees it on return, so with thousands of macro expansions a no-op free exhausts
// memory. Reclaim by a per-size free list: sizes are rounded up so the interpreter's
// repeated fixed-size frame allocations reuse the same blocks, bounding memory to the
// peak concurrent live set rather than the cumulative churn.
let heap = 0n;                                    // next free offset (BigInt)
const freeBins = new Map();                       // size(string) -> [ptr,…] reusable
const alignUp = (v, a) => (v + (a - 1n)) & ~(a - 1n);
function ensure(end) {                            // grow memory to cover byte `end`
  const have = BigInt(buf().byteLength);
  if (end <= have) return;
  const need = (end - have + BigInt(PAGE) - 1n) / BigInt(PAGE);
  mem().grow(need);                                // memory64: grow takes a BigInt page count
}
function malloc(size) {
  size = BigInt(size);
  if (size <= 0n) size = 1n;
  size = alignUp(size, 16n);                       // bin by 16-byte-rounded size
  const bin = freeBins.get(size.toString());
  if (bin && bin.length) {
    const p = bin.pop();
    dv().setBigUint64(Number(p - 8n), size, true);
    return p;
  }
  // Store allocation size immediately before the aligned user pointer. A JS Map
  // entry per allocation exceeded V8's maximum while compiling the compiler itself.
  const p = alignUp(heap, 16n) + 16n;
  heap = p + size;
  ensure(heap);
  dv().setBigUint64(Number(p - 8n), size, true);
  return p;                                       // BigInt (i64)
}
function hostPosixMemalign(out, alignment, size) {
  alignment = BigInt(alignment); size = BigInt(size);
  if (alignment < 8n || (alignment & (alignment - 1n)) !== 0n) return 22;
  let p;
  if (alignment <= 16n) {
    p = malloc(size);
  } else {
    if (size <= 0n) size = 1n;
    size = alignUp(size, 16n);
    p = alignUp(heap + 16n, alignment);
    heap = p + size;
    ensure(heap);
    dv().setBigUint64(Number(p - 8n), size, true);
  }
  dv().setBigUint64(Number(out), p, true);
  return 0;
}
function hostFree(ptr) {
  ptr = BigInt(ptr);
  if (ptr < 16n || ptr >= heap) return;
  const s = dv().getBigUint64(Number(ptr - 8n), true);
  if (s === 0n || ptr + s > heap) return;           // unknown/double free: ignore
  dv().setBigUint64(Number(ptr - 8n), 0n, true);
  const k = s.toString();
  let bin = freeBins.get(k);
  if (!bin) { bin = []; freeBins.set(k, bin); }
  bin.push(ptr);
}
let errnoPtr = 0n;
function hostErrno() {
  if (errnoPtr === 0n) errnoPtr = malloc(4n);
  return errnoPtr;
}
// Report a failed fs call the way libc does: store errno, in the guest's
// numbering, and return -1.
function hostFail(e) {
  dv().setInt32(Number(hostErrno()), guestErrno(e), true);
  return -1;
}
function realloc(ptr, size) {
  ptr = BigInt(ptr); size = BigInt(size);
  if (ptr === 0n) return malloc(size);
  const old = ptr >= 16n && ptr < heap ? dv().getBigUint64(Number(ptr - 8n), true) : 0n;
  if (old >= alignUp(size <= 0n ? 1n : size, 16n)) return ptr;   // fits in place
  const np = malloc(size);
  const n = Number(old < size ? old : size);
  u8().copyWithin(Number(np), Number(ptr), Number(ptr) + n);
  hostFree(ptr);
  return np;
}

// ---- string / memory helpers -----------------------------------------------
function cstr(ptr) {                              // read NUL-terminated string
  const m = u8(); let e = Number(ptr);
  while (m[e] !== 0) e++;
  return Buffer.from(m.slice(Number(ptr), e)).toString('utf8');
}
function writeBytes(ptr, data) { u8().set(data, Number(ptr)); }
// mkstemp(3): the template's trailing XXXXXX is replaced IN PLACE with the name that
// was actually created, and the call returns an open fd for it. metaengine.coil uses
// it to stage a dylib; under the sandbox the dlopen that follows traps, but the file
// still has to be creatable for the call site to reach that point.
function hostMkstemp(templatePtr) {
  const template = cstr(templatePtr);
  if (!template.endsWith('XXXXXX')) return -1;
  const stem = template.slice(0, -6);
  for (let attempt = 0; attempt < 64; attempt++) {
    const path = stem + Math.random().toString(36).slice(2, 8).padEnd(6, '0');
    try {
      const fd = fs.openSync(path, 'wx+', 0o600);        // wx+: fail if it already exists
      writeBytes(templatePtr, Buffer.from(path + '\0'));
      return fd;
    } catch (e) {
      if (e && e.code === 'EEXIST') continue;
      return -1;
    }
  }
  return -1;
}

// This host cannot run the guest's atexit handlers, so coil.temp inside the guest
// cannot clean up. The host removes every directory the guest made when node exits
// instead.
const madeDirectories = [];
process.on('exit', () => {
  for (const d of madeDirectories) { try { fs.rmSync(d, { recursive: true, force: true }); } catch {} }
});

// opendir/readdir/closedir over the real filesystem. A handle is a small integer
// naming the listing taken at opendir; readdir hands back one `struct dirent` per
// entry in a buffer owned by the handle, in the layout coil.fs reads for a target
// that is not Linux (the wasm targets): `d_type` at byte 20, `d_name` from byte 21.
const DIRENT_TYPE_OFFSET = 20, DIRENT_NAME_OFFSET = 21, DT_DIR = 4, DT_REG = 8;
const dirHandles = new Map();
let nextDirHandle = 1n;
function hostOpendir(p) {
  try {
    const entries = fs.readdirSync(cstr(p), { withFileTypes: true });
    const handle = nextDirHandle++;
    dirHandles.set(handle, { entries, next: 0, buf: 0n });
    return handle;
  } catch (e) { hostFail(e); return 0n; }
}
function hostReaddir(handle) {
  const d = dirHandles.get(BigInt(handle));
  if (!d || d.next >= d.entries.length) return 0n;
  const entry = d.entries[d.next++];
  const name = Buffer.from(entry.name + '\0');
  if (d.buf !== 0n) hostFree(d.buf);
  d.buf = malloc(BigInt(DIRENT_NAME_OFFSET + name.length));
  u8().fill(0, Number(d.buf), Number(d.buf) + DIRENT_NAME_OFFSET);
  u8()[Number(d.buf) + DIRENT_TYPE_OFFSET] = entry.isDirectory() ? DT_DIR : entry.isFile() ? DT_REG : 0;
  writeBytes(d.buf + BigInt(DIRENT_NAME_OFFSET), name);
  return d.buf;
}
function hostClosedir(handle) {
  const d = dirHandles.get(BigInt(handle));
  if (!d) return -1;
  if (d.buf !== 0n) hostFree(d.buf);
  dirHandles.delete(BigInt(handle));
  return 0;
}

function hostMkdtemp(templatePtr) {
  const template = cstr(templatePtr);
  if (!template.endsWith('XXXXXX')) return 0n;
  try {
    const path = fs.mkdtempSync(template.slice(0, -6));
    madeDirectories.push(path);
    writeBytes(templatePtr, Buffer.from(path + '\0'));
    return templatePtr;
  } catch {
    return 0n;
  }
}

// libc environment bridge. Keep returned strings alive for the process lifetime,
// matching getenv's contract closely enough for the compiler's namespace setup.
const hostEnv = new Map(Object.entries(process.env));
const hostEnvPtrs = new Map();
function hostGetenv(namePtr) {
  const name = cstr(namePtr);
  const value = hostEnv.get(name);
  if (value === undefined) return 0n;
  const cached = hostEnvPtrs.get(name);
  if (cached !== undefined) return cached;
  const bytes = Buffer.from(value + '\0');
  const ptr = malloc(BigInt(bytes.length));
  writeBytes(ptr, bytes);
  hostEnvPtrs.set(name, ptr);
  return ptr;
}
function hostSetenv(namePtr, valuePtr, overwrite) {
  const name = cstr(namePtr);
  if (!name || name.includes('=')) return -1;
  if (!overwrite && hostEnv.has(name)) return 0;
  hostEnv.set(name, cstr(valuePtr));
  hostEnvPtrs.delete(name);
  return 0;
}
function hostUnsetenv(namePtr) {
  const name = cstr(namePtr);
  if (!name || name.includes('=')) return -1;
  hostEnv.delete(name);
  hostEnvPtrs.delete(name);
  return 0;
}

// ---- file descriptors ------------------------------------------------------
// Node fds are small ints; use them directly. 0/1/2 are std streams.
// open(2): the flags in the host interface's numbering (docs/reference/WASM.md),
// translated to this host's; the mode is the variadic argument, read only when
// the flags create a file, as libc's open reads it.
function doOpen(pathPtr, flags, va) {
  const f = wasmOpenFlags(flags);
  if (f === null) { dv().setInt32(Number(hostErrno()), 22, true); return -1; }   // EINVAL
  const c = fs.constants;
  let native = f.access === 'read' ? c.O_RDONLY : f.access === 'write' ? c.O_WRONLY : c.O_RDWR;
  if (f.append) native |= c.O_APPEND;
  if (f.nofollow) native |= c.O_NOFOLLOW;
  if (f.create) native |= c.O_CREAT;
  if (f.truncate) native |= c.O_TRUNC;
  if (f.exclusive) native |= c.O_EXCL;
  if (f.directory) native |= c.O_DIRECTORY;
  // Node opens every descriptor close-on-exec, so O_CLOEXEC needs no bit.
  const mode = f.create ? Number(vaReader(dv, va)(4)) : 0o666;
  try { return fs.openSync(cstr(pathPtr), native, mode); }
  catch (e) { return hostFail(e); }
}
function doRead(fd, ptr, len) {
  len = Number(len);
  const b = Buffer.alloc(len);
  let n;
  try { n = fs.readSync(fd, b, 0, len, null); } catch { return -1n; }
  writeBytes(ptr, b.subarray(0, n));
  return BigInt(n);
}
function doWrite(fd, ptr, len) {
  len = Number(len);
  const b = Buffer.from(u8().slice(Number(ptr), Number(ptr) + len));
  if (fd === 1) { process.stdout.write(b); return BigInt(len); }
  if (fd === 2) { process.stderr.write(b); return BigInt(len); }
  try { return BigInt(fs.writeSync(fd, b, 0, len)); } catch { return -1n; }
}

const WALL1 = new Set();
function trap(name) { return (...a) => { throw new Error(`WALL1: env.${name} — native execution (JIT/dlopen/subprocess) is not available in the wasm sandbox`); }; }

// ---- meta_run_wasm: run a metaprogram side-module IN the sandbox ------------
// The compiler (metaengine.coil, wasm meta path) compiled the metaprogram to a wasm
// SIDE-MODULE (codegen_wasm --wasm-side-module) whose bytes live in the compiler's
// linear memory. It hands us those bytes, the coil_mp_<k> entry symbol, and up to 8
// boxed Sexp arg pointers. We instantiate the side-module SHARING the compiler's
// memory: its static data is placed at a fresh __memory_base region we carve from the
// compiler heap, its shadow stack in another, and every `env.mh_*` import is bridged
// to the COMPILER instance's exported mh_* — so the metaprogram's callbacks build
// Sexps in the same memory the compiler reads. No pthread, no dlopen: synchronous.
//
// Parse the side-module's single active data segment length so __memory_base gets a
// region exactly large enough for the module's static data (blob written at base+0).
function sideDataSize(bytes) {
  let p = 8, max = 0;                              // skip magic+version
  const uleb = () => { let x = 0n, s = 0n, b; do { b = bytes[p++]; x |= BigInt(b & 0x7f) << s; s += 7n; } while (b & 0x80); return Number(x); };
  while (p < bytes.length) {
    const id = bytes[p++]; const size = uleb(); const end = p + size;
    if (id === 11) {                               // data section
      const count = uleb();
      for (let i = 0; i < count; i++) {
        const flags = uleb();
        if ((flags & 1) === 0) { if (flags & 2) uleb(); while (bytes[p++] !== 0x0b); } // active: skip memidx?, offset expr to `end`
        const n = uleb(); p += n;                  // segment payload
        if (n > max) max = n;
      }
    }
    p = end;
  }
  return max;
}

let compilerExports = null;                        // set after instantiate
let nextThreadKey = 1;
const threadKeys = new Map();
const sideModules = [];
const sideFunctions = [null];
const sideExports = new Map();
let hostNameBuf = 0n;
let hostNameCap = 0;

function readUtf8(ptr, len) {
  const n = Number(len), p = Number(ptr);
  return Buffer.from(u8().subarray(p, p + n)).toString('utf8');
}

function lookupCompilerHostFn(opName) {
  const bytes = Buffer.from(opName, 'utf8');
  if (bytes.length > hostNameCap) {
    hostNameCap = Math.max(bytes.length, 256);
    hostNameBuf = malloc(BigInt(hostNameCap));
  }
  writeBytes(hostNameBuf, bytes);
  const idx = BigInt(compilerExports.coil_wasm_host_address(hostNameBuf, BigInt(bytes.length)));
  if (idx <= 0n) throw new Error(`side-module: unknown compiler host op coil.host.${opName}`);
  const fn = compilerExports.__indirect_function_table.get(idx);
  if (typeof fn !== 'function') throw new Error(`side-module: invalid host table index ${idx} for coil.host.${opName}`);
  return fn;
}

function coil_wasm_meta_load(bytesPtr, bytesLen) {
  const modBytes = Uint8Array.prototype.slice.call(u8(), Number(bytesPtr), Number(bytesPtr) + Number(bytesLen));
  const mod = new WebAssembly.Module(modBytes);
  const sideEnv = { memory: mem() };
  for (const imp of WebAssembly.Module.imports(mod)) {
    if (imp.module !== 'env' || imp.name in sideEnv) continue;
    if (imp.name.startsWith('coil.host.')) {
      sideEnv[imp.name] = lookupCompilerHostFn(imp.name.slice('coil.host.'.length));
    } else if (sideExports.has(imp.name)) {
      sideEnv[imp.name] = sideExports.get(imp.name);
    } else if (imp.name in env) {
      sideEnv[imp.name] = env[imp.name];
    } else {
      sideEnv[imp.name] = trap(`side:${imp.name}`);
    }
  }
  const inst = new WebAssembly.Instance(mod, { env: sideEnv });
  for (const [k, v] of Object.entries(inst.exports)) {
    if (typeof v === 'function') sideExports.set(k, v);
  }
  sideModules.push(inst);
  return BigInt(sideModules.length);
}

function coil_wasm_meta_export(handle, namePtr, nameLen) {
  const inst = sideModules[Number(handle) - 1];
  if (!inst) return 0n;
  const name = readUtf8(namePtr, nameLen);
  const fn = inst.exports[name];
  if (typeof fn !== 'function') return 0n;
  sideFunctions.push(fn);
  return BigInt(sideFunctions.length - 1);
}

function coil_wasm_meta_call(fnId, a0, a1, a2, a3, a4, a5, a6, a7) {
  const fn = sideFunctions[Number(fnId)];
  if (typeof fn !== 'function') throw new Error(`coil_wasm_meta_call: invalid fn id ${fnId}`);
  const all = [a0, a1, a2, a3, a4, a5, a6, a7];
  const r = fn(...all.slice(0, fn.length));
  return r === undefined ? 0n : BigInt(r);
}

// instantiate a metaprogram/comptime side-module sharing the compiler's memory: its
// static data lands in a fresh __memory_base region, its shadow stack in another, and
// every env.mh_* / libc import is bridged to the compiler instance (or host libc).
function instantiateSide(bytesPtr, len) {
  const modBytes = Uint8Array.prototype.slice.call(u8(), Number(bytesPtr), Number(bytesPtr) + Number(len));
  const mod = new WebAssembly.Module(modBytes);
  const dataSize = Math.max(sideDataSize(modBytes), 64);
  const memBase = malloc(BigInt(dataSize));
  const STACK = 1n << 23n;                          // 8 MiB shadow stack
  const stackTop = malloc(STACK) + STACK;
  const sideEnv = {
    memory: mem(),
    __memory_base: new WebAssembly.Global({ value: 'i64', mutable: false }, memBase),
    __stack_pointer: new WebAssembly.Global({ value: 'i64', mutable: true }, stackTop),
  };
  for (const imp of WebAssembly.Module.imports(mod)) {
    if (imp.module !== 'env' || imp.name in sideEnv) continue;
    if (imp.name.startsWith('mh_')) {
      const f = compilerExports[imp.name];
      if (typeof f !== 'function') throw new Error(`side-module: compiler does not export ${imp.name}`);
      sideEnv[imp.name] = f;                        // bridge callback → compiler instance
    } else if (imp.name in env) {
      sideEnv[imp.name] = env[imp.name];             // reuse host libc (malloc/free/mem*)
    } else {
      sideEnv[imp.name] = trap(`side:${imp.name}`);  // loud on anything unexpected
    }
  }
  return new WebAssembly.Instance(mod, { env: sideEnv });
}

function meta_run_wasm(bytesPtr, len, symPtr, argc, ...args) {
  const sym = cstr(symPtr);
  const side = instantiateSide(bytesPtr, len);
  const init = side.exports.coil_mp_init;
  if (typeof init !== 'function') throw new Error('meta_run_wasm: side-module has no export coil_mp_init');
  init(0n, 0n);
  const entry = side.exports[sym];
  if (typeof entry !== 'function') throw new Error(`meta_run_wasm: side-module has no export ${sym}`);
  const callArgs = args.slice(0, Number(argc)).map((x) => BigInt(x));
  let ret;
  try { ret = entry(...callArgs); }                  // synchronous; returns Sexp ptr (i64)
  catch (e) {
    if (e instanceof MetaHalt) {                     // (error …)/bad op: diag already recorded
      if (process.env.COIL_WASM_META_TRACE) console.error(`[meta_run_wasm] ${sym} halted (metaprogram error)`);
      return 0n;                                      // → compiler reads meta-host-err and reports it
    }
    throw e;
  }
  if (process.env.COIL_WASM_META_TRACE) console.error(`[meta_run_wasm] ran ${sym}(argc=${argc}) → ${ret}`);
  return BigInt(ret);
}

// run a COMPTIME fold side-module: coil_ct_thunk yields the folded value; write its
// bits into `cell` (or, for an aggregate, kind 0, the thunk writes through cell as a
// buf pointer). coil_ct_status (if present) reports div-by-zero (1=div, 2=rem). We
// return that status; the compiler discards the value and errors when it is nonzero.
function meta_run_ct(bytesPtr, len, thunkSymPtr, statusSymPtr, kind, cell) {
  const side = instantiateSide(bytesPtr, len);
  const thunkSym = cstr(thunkSymPtr);
  const thunk = side.exports[thunkSym];
  if (typeof thunk !== 'function') throw new Error(`meta_run_ct: side-module has no export ${thunkSym}`);
  kind = Number(kind);
  if (kind === 0) {
    thunk(BigInt(cell));                             // aggregate write-through into shared memory
  } else if (kind === 3 || kind === 4) {
    dv().setFloat64(Number(cell), Number(thunk()), true);
  } else {
    dv().setBigInt64(Number(cell), BigInt(thunk()), true);
  }
  let st = 0n;
  const statusSym = statusSymPtr && Number(statusSymPtr) !== 0 ? cstr(statusSymPtr) : null;
  if (statusSym) { const s = side.exports[statusSym]; if (typeof s === 'function') st = BigInt(s()); }
  if (process.env.COIL_WASM_META_TRACE) console.error(`[meta_run_ct] ran ${thunkSym}(kind=${kind}) status=${st}`);
  return st;
}

// ---- printf family: over the guest's va_list buffer (web/hostlib.js) --------
function byteString(ptr) {                        // a C string as bytes, one char each
  const m = u8(); let e = Number(ptr), text = '';
  while (m[e] !== 0) e++;
  for (let i = Number(ptr); i < e; i++) text += String.fromCharCode(m[i]);
  return text;
}
function formatted(fmtPtr, va) {
  return Buffer.from(formatC(byteString(fmtPtr), vaReader(dv, va), byteString), 'latin1');
}
function snprintf(bufPtr, size, fmtPtr, va) {
  const out = formatted(fmtPtr, va);
  const n = Number(size);
  if (n > 0) {
    const w = Math.min(out.length, n - 1);
    writeBytes(bufPtr, out.subarray(0, w));
    u8()[Number(bufPtr) + w] = 0;
  }
  return out.length;
}

const env = {
  // allocation
  malloc, realloc, free: (p)=>{ hostFree(p); return 0n; }, memset:(s,c,n)=>{u8().fill(Number(c)&0xff,Number(s),Number(s)+Number(n));return s;},
  posix_memalign:hostPosixMemalign,
  ...compilerRuntime(mem),
  memcmp:(a,b,n)=>{const m=u8();a=Number(a);b=Number(b);n=Number(n);for(let i=0;i<n;i++){const d=m[a+i]-m[b+i];if(d)return Math.sign(d);}return 0;},
  // file io
  open: doOpen, read: doRead, write: doWrite, close:(fd)=>{ if(fd>2){try{fs.closeSync(fd);}catch{}} return 0; },
  creat:(p,mode)=>{ try{return BigInt(fs.openSync(cstr(p),'w'));}catch{return -1n;} },
  access:(p,m)=>{ try{fs.accessSync(cstr(p));return 0;}catch{return -1;} },
  mkdtemp:hostMkdtemp, mkstemp:hostMkstemp,
  unlink:(p)=>{ try{fs.unlinkSync(cstr(p));return 0;}catch{return -1;} },
  remove:(p)=>{ try{fs.rmSync(cstr(p));return 0;}catch{return -1;} },
  // artifact_provider.coil removes its scratch directories; without this the module
  // will not instantiate at all ("import requires a callable"), which is how the
  // whole wasm gate went red on one added extern.
  rmdir:(p)=>{ try{fs.rmdirSync(cstr(p));return 0;}catch{return -1;} },
  // The driver creates build and unit output directories, and changes into a
  // project directory, through these.
  mkdir:(p,mode)=>{ try{fs.mkdirSync(cstr(p),{mode:Number(mode)});return 0;}catch(e){return hostFail(e);} },
  chdir:(p)=>{ try{process.chdir(cstr(p));return 0;}catch(e){return hostFail(e);} },
  rename:(a,b)=>{ try{fs.renameSync(cstr(a),cstr(b));return 0;}catch{return -1;} },
  realpath:(p,out)=>{ try{const r=Buffer.from(fs.realpathSync(cstr(p))+'\0');const dst=out===0n?malloc(BigInt(r.length)):out;writeBytes(dst,r);return dst;}catch{return 0n;} },
  fopen:(p,mode)=>{ try{return BigInt(fs.openSync(cstr(p), cstr(mode).includes('w')?'w':'r'));}catch{return 0n;} },
  fclose:(f)=>{ if(Number(f)>2){try{fs.closeSync(Number(f));}catch{}} return 0; },
  fread:(ptr,sz,nm,f)=>{
    const s = Number(sz), c = Number(nm), total = s * c;
    if (total === 0) return 0n;
    const b = Buffer.alloc(total);
    try { const n = fs.readSync(Number(f), b, 0, total, null); writeBytes(ptr, b.subarray(0, n)); return BigInt(Math.floor(n / s)); }
    catch { return 0n; }
  },
  fwrite:(ptr,sz,nm,f)=>{ const n=Number(sz)*Number(nm); doWrite(Number(f),ptr,BigInt(n)); return BigInt(nm); },
  fileno:(f)=>Number(f),
  lseek:(fd,off,whence)=>{
    try {
      if (Number(whence) === 2) return BigInt(fs.fstatSync(Number(fd)).size) + BigInt(off);
      if (Number(whence) === 0 && BigInt(off) === 0n) return 0n;
      return -1n;
    } catch (e) { hostFail(e); return -1n; }
  },
  readlink:(p,buf,sz)=>{
    try {
      const r = Buffer.from(fs.readlinkSync(cstr(p)));
      const n = Math.min(r.length, Number(sz));
      writeBytes(buf, r.subarray(0, n));
      return BigInt(n);
    } catch (e) { hostFail(e); return -1n; }
  },
  memmem:(hay,hayLen,needle,needleLen)=>{
    const h = Number(hay), hl = Number(hayLen), n = Number(needle), nl = Number(needleLen);
    if (nl === 0) return BigInt(h);
    if (nl > hl) return 0n;
    const m = u8();
    const idx = Buffer.from(m.buffer, m.byteOffset + h, hl).indexOf(Buffer.from(m.buffer, m.byteOffset + n, nl));
    return idx < 0 ? 0n : BigInt(h + idx);
  },
  strerror:(err)=>{
    const b = Buffer.from(`errno ${Number(err)}\0`);
    const p = malloc(BigInt(b.length));
    writeBytes(p, b);
    return p;
  },
  sysconf:(name)=>Number(name)===29||Number(name)===30?65536n:1n,
  getrusage:(_who,out)=>{ u8().fill(0,Number(out),Number(out)+144); return 0; },
  nanosleep:()=>0,
  flock:()=>0, fcntl:()=>0, sigemptyset:()=>0, madvise:()=>0,
  backtrace:()=>0, backtrace_symbols_fd:()=>{},
  opendir:hostOpendir, readdir:hostReaddir, closedir:hostClosedir,
  getcwd:(b,sz)=>{ const r=Buffer.from(process.cwd()+'\0'); writeBytes(b,r); return b; },
  getenv:hostGetenv, setenv:hostSetenv, unsetenv:hostUnsetenv,
  isatty:()=>0,
  atexit:()=>0,
  getpid:()=>Number(process.pid), realpath_stub:()=>0n, __error:hostErrno,
  // coil.temp: its root is per user, and is used only if this user owns it; a
  // directory is swept when kill(pid, 0) says its owner is gone.
  getuid:()=>process.getuid(),
  fchmod:(fd,mode)=>{ try{fs.fchmodSync(Number(fd),Number(mode));return 0;}catch(e){return hostFail(e);} },
  kill:(pid,sig)=>{ try{process.kill(Number(pid),Number(sig));return 0;}catch(e){return hostFail(e);} },
  // Coil's wasm64 Timespec uses two i64 fields. Date.now is wall-clock rather than
  // monotonic, but it preserves the libc ABI and is sufficient for compiler timing.
  // The native code generator's stage timing (clock(3), microseconds of
  // processor time) and its wait between pipeline hand-overs.
  clock:()=>BigInt(Math.round(process.cpuUsage().user+process.cpuUsage().system)),
  sched_yield:()=>0,
  clock_gettime:(_clockId,out)=>{
    const ms=Date.now(), sec=Math.floor(ms/1000), nsec=(ms%1000)*1000000;
    dv().setBigInt64(Number(out),BigInt(sec),true);
    dv().setBigInt64(Number(out)+8,BigInt(nsec),true);
    return 0;
  },
  // uname(2), in the layout of the host's struct utsname,
  // hands it over: five fields of 256 bytes on Darwin and 65 on Linux.
  uname:(p)=>{
    const width=process.platform==='darwin'?256:65, m=u8(), at=Number(p);
    const fields=[process.platform==='darwin'?'Darwin':'Linux','','','',process.arch==='x64'?'x86_64':process.arch];
    m.fill(0,at,at+width*5);
    fields.forEach((text,i)=>{ for(let k=0;k<text.length;k++) m[at+i*width+k]=text.charCodeAt(k); });
    return 0;
  },
  pthread_mutex_destroy:()=>0,
  strlen:(p)=>{ const m=u8(); let e=Number(p); while(m[e]!==0)e++; return BigInt(e-Number(p)); },
  snprintf,
  ...cLibrary(mem, () => instance.exports.__indirect_function_table, error => {
    const cell = hostErrno();
    dv().setInt32(Number(cell), error, true);
  }),
  // libc used by the in-process bytecode interpreter's FFI table (interp.coil). During
  // a compile these are imported but only called if a metaprogram/comptime thunk uses
  // them (macros build Code, folds compute — so mostly unused); implemented for real so
  // a metaprogram that does print/math behaves correctly.
  putchar:(c)=>{ process.stdout.write(Buffer.from([Number(c)&0xff])); return Number(c)&0xff; },
  putc:(c,_s)=>{ process.stdout.write(Buffer.from([Number(c)&0xff])); return Number(c)&0xff; },
  puts:(p)=>{ process.stdout.write(cstr(p)+'\n'); return 1; },
  printf:(fmtPtr,va)=>{ const out=formatted(fmtPtr,va); process.stdout.write(out); return out.length; },
  dprintf:(fd,fmtPtr,va)=>{ const out=formatted(fmtPtr,va); fd=Number(fd);
    if (fd===1) process.stdout.write(out); else if (fd===2) process.stderr.write(out);
    else { try { fs.writeSync(fd, out); } catch (e) { return hostFail(e); } }
    return out.length; },
  calloc:(n,sz)=>{ const total=BigInt(n)*BigInt(sz); const p=malloc(total===0n?1n:total); u8().fill(0,Number(p),Number(p)+Number(total)); return p; },
  sqrt:(x)=>Math.sqrt(x), pow:(x,y)=>Math.pow(x,y),
  sqrtf:(x)=>Math.fround(Math.sqrt(x)), floorf:(x)=>Math.fround(Math.floor(x)),
  ceilf:(x)=>Math.fround(Math.ceil(x)), truncf:(x)=>Math.fround(Math.trunc(x)),
  fma:(a,b,c)=>fusedMultiplyAdd(a,b,c,53,-1074),
  fmaf:(a,b,c)=>Math.fround(fusedMultiplyAdd(a,b,c,24,-149)),
  fmod:(x,y)=>x%y, fmodf:(x,y)=>Math.fround(Math.fround(x)%Math.fround(y)),
  // coil.math's libm functions (interp.coil's host externs). JS has no f32
  // transcendentals, so the f32 forms round the f64 result.
  round:(x)=>(x<0?-Math.round(-x):Math.round(x)),
  nearbyint:(x)=>{ const r=Math.round(x); return (Math.abs(x%1)===0.5&&r%2!==0)?r-1:r; },
  copysign:(x,y)=>{ const d=new DataView(new ArrayBuffer(8)); d.setFloat64(0,y); return (d.getUint8(0)&0x80)?-Math.abs(x):Math.abs(x); },
  roundf:(x)=>Math.fround(x<0?-Math.round(-x):Math.round(x)),
  nearbyintf:(x)=>{ const r=Math.round(x); return Math.fround((Math.abs(x%1)===0.5&&r%2!==0)?r-1:r); },
  copysignf:(x,y)=>{ const d=new DataView(new ArrayBuffer(4)); d.setFloat32(0,y); return Math.fround((d.getUint8(0)&0x80)?-Math.abs(x):Math.abs(x)); },
  fabsf:(x)=>Math.fround(Math.abs(x)),
  sin:Math.sin, cos:Math.cos, tan:Math.tan, asin:Math.asin, acos:Math.acos, atan:Math.atan,
  atan2:Math.atan2, sinh:Math.sinh, cosh:Math.cosh, tanh:Math.tanh, exp:Math.exp,
  exp2:(x)=>Math.pow(2,x), log:Math.log, log2:Math.log2, log10:Math.log10,
  sinf:(x)=>Math.fround(Math.sin(x)), cosf:(x)=>Math.fround(Math.cos(x)),
  tanf:(x)=>Math.fround(Math.tan(x)), asinf:(x)=>Math.fround(Math.asin(x)),
  acosf:(x)=>Math.fround(Math.acos(x)), atanf:(x)=>Math.fround(Math.atan(x)),
  atan2f:(y,x)=>Math.fround(Math.atan2(y,x)), sinhf:(x)=>Math.fround(Math.sinh(x)),
  coshf:(x)=>Math.fround(Math.cosh(x)), tanhf:(x)=>Math.fround(Math.tanh(x)),
  expf:(x)=>Math.fround(Math.exp(x)), exp2f:(x)=>Math.fround(Math.pow(2,x)),
  logf:(x)=>Math.fround(Math.log(x)), log2f:(x)=>Math.fround(Math.log2(x)),
  log10f:(x)=>Math.fround(Math.log10(x)), powf:(x,y)=>Math.fround(Math.pow(x,y)),
  // process
  abort:()=>{ throw new Error('env.abort() called'); },
  exit:(c)=>{ throw new ExitSignal(Number(c)); },
  _exit:(c)=>{ throw new ExitSignal(Number(c)); },
  signal:()=>0n,
  raise:()=>0,
  getpagesize:()=>65536,
  __cxa_atexit:()=>0,
  // threads — init/lock are noops (single-threaded); create spawns → WALL1
  pthread_self:()=>1n,  // the only thread there is
  pthread_mutex_init:()=>0, pthread_mutex_lock:()=>0, pthread_mutex_unlock:()=>0,
  pthread_cond_init:()=>0, pthread_cond_signal:()=>0, pthread_cond_wait:()=>0,
  pthread_cond_broadcast:()=>0, pthread_cond_destroy:()=>0,
  pthread_key_create:(out,_dtor)=>{ const k = nextThreadKey++; threadKeys.set(k, 0n); dv().setUint32(Number(out), k, true); return 0; },
  pthread_key_delete:(k)=>{ threadKeys.delete(Number(k)); return 0; },
  pthread_getspecific:(k)=>threadKeys.get(Number(k)) ?? 0n,
  pthread_setspecific:(k,v)=>{ threadKeys.set(Number(k), BigInt(v)); return 0; },
  pthread_attr_init:()=>0, pthread_attr_destroy:()=>0,
  pthread_attr_setstacksize:()=>0, pthread_attr_setguardsize:()=>0, pthread_join:()=>0,
  // metahost's mh-halt records the metaprogram diagnostic in the compiler's
  // MetaHostBox and then calls pthread_exit to end the (native) metaprogram thread.
  // In the sandbox there is no thread; THROW instead so the exception unwinds out of
  // the side-module (through the mh_* bridge and the metalowered (loop 0) it would
  // otherwise spin on) back into meta_run_wasm's try/catch, which returns null. The
  // compiler then reads the recorded Diag via meta-host-err and reports it located.
  pthread_exit:()=>{ throw new MetaHalt(); },
  pthread_create: trap('pthread_create'),
  // only the interpreter's native thread wrapper asks, and it never runs here
  pthread_attr_getstacksize: trap('pthread_attr_getstacksize'),
  // Wall 1: comptime JIT / dylib / subprocess — the wasm meta path replaces these
  // with meta_run_wasm (run a metaprogram as a shared-memory side-module in-sandbox).
  meta_run_wasm, meta_run_ct,
  coil_wasm_meta_load, coil_wasm_meta_export, coil_wasm_meta_call,
  // JIT/dylib in-sandbox execution stays a hard trap. `system` is different: the
  // compiler uses it only to invoke the host TOOLCHAIN (cc) to LINK the final object
  // it just emitted — a host build service, not sandboxed code execution, exactly like
  // the fs I/O this harness already provides. Run the command on the host and return
  // its exit status so `build` completes end to end.
  mmap: trap('mmap'), munmap: trap('munmap'), mprotect: trap('mprotect'),
  dlopen: trap('dlopen'), dlsym: trap('dlsym'), dlerror: trap('dlerror'), dladdr:()=>0,
  dlclose: trap('dlclose'),
  posix_spawnp: trap('posix_spawnp'), waitpid: trap('waitpid'),
  dup: trap('dup'), dup2: trap('dup2'), pipe: trap('pipe'), poll: trap('poll'),
  fork: trap('fork'), execvp: trap('execvp'),
  posix_spawn_file_actions_init: trap('posix_spawn_file_actions_init'),
  posix_spawn_file_actions_destroy: trap('posix_spawn_file_actions_destroy'),
  posix_spawn_file_actions_adddup2: trap('posix_spawn_file_actions_adddup2'),
  posix_spawn_file_actions_addopen: trap('posix_spawn_file_actions_addopen'),
  posix_spawn_file_actions_addchdir_np: trap('posix_spawn_file_actions_addchdir_np'),
  posix_spawnattr_init: trap('posix_spawnattr_init'),
  posix_spawnattr_destroy: trap('posix_spawnattr_destroy'),
  posix_spawnattr_setflags: trap('posix_spawnattr_setflags'),
  posix_spawnattr_setpgroup: trap('posix_spawnattr_setpgroup'),
  posix_spawnattr_setsigmask: trap('posix_spawnattr_setsigmask'),
  __divti3: trap('__divti3'), __modti3: trap('__modti3'),
  __udivti3: trap('__udivti3'), __umodti3: trap('__umodti3'),
  system: (cmdPtr) => {                              // returns i32 (a JS Number, not BigInt)
    const cmd = cstr(cmdPtr);
    try { execSync(cmd, { stdio: 'inherit' }); return 0; }
    catch (e) { return ((e && e.status ? e.status : 1) & 0xff) << 8; }  // wait()-style status
  },
};

class ExitSignal extends Error { constructor(code){ super('exit'); this.code = code; } }
class MetaHalt extends Error { constructor(){ super('meta-halt'); } }   // metaprogram (error …)

// Name EVERY env import this shim does not provide, before instantiating. The raw
// LinkError names one at a time, so a compiler that grew several new externs took as
// many build-and-run rounds to diagnose; one added `rmdir` was enough to make the
// whole wasm gate look broken for an unrelated reason.
const wasmModule = new WebAssembly.Module(bytes);
const absent = [...new Set(WebAssembly.Module.imports(wasmModule)
  .filter(i => i.module === 'env' && i.kind === 'function' && typeof env[i.name] !== 'function')
  .map(i => i.name))].sort();
if (absent.length) {
  console.error(`run-coil-wasm: the compiler imports env functions this host does not define:\n  ${absent.join('\n  ')}\n` +
                `Add them to the \`env\` table in ${new URL(import.meta.url).pathname}.`);
  process.exit(2);
}
const { instance: inst } = await WebAssembly.instantiate(bytes, { env });
instance = inst;
compilerExports = instance.exports;                          // meta_run_wasm bridges mh_* to these
heap = BigInt(instance.exports.__heap_base.value);          // start allocating after static+stack

// ---- set up argv = ["coil", ...coilArgs] -----------------------------------
// Preserve the compiler image's actual location. Using the bare name `coil`
// lets realpath resolve an unrelated installed compiler from PATH; stdlib
// discovery then prefers that installation over this checkout and self-checks
// against stale sources.
const argvStrings = [wasmPath, ...coilArgs];
const ptrs = argvStrings.map(s => { const b = Buffer.from(s + '\0'); const p = malloc(BigInt(b.length)); writeBytes(p, b); return p; });
const argvPtr = malloc(BigInt(ptrs.length * 8));
for (let i = 0; i < ptrs.length; i++) dv().setBigUint64(Number(argvPtr) + i * 8, ptrs[i], true);

// ---- run main --------------------------------------------------------------
try {
  const rc = instance.exports.main(argvStrings.length, argvPtr);
  console.error(`\n[wasm compiler main returned ${rc}]`);
  process.exit(Number(rc) & 0xff);
} catch (e) {
  if (e instanceof ExitSignal) { process.exit(e.code & 0xff); }
  console.error(`\n[wasm compiler trapped] ${e.message}`);
  if (process.env.COIL_WASM_STACK) console.error(e.stack);
  process.exit(70);
}
