// Runs a Coil wasm32 module and checks its exports:
//   node run.mjs module.wasm name=expected ...
// The host supplies a bump allocator, write, memcmp, strlen, atexit, the stack
// protector's failure, and the imports tests/wasm/wasm32.coil declares.
import fs from "node:fs";
import assert from "node:assert/strict";

const [file, ...checks] = process.argv.slice(2);
let instance;
let heapTop = 0;
let sunk = 0;
const exitHandlers = [];
let errno = 0;
function errnoCell() { if (!errno) errno = malloc(4); return errno; }

function memory() { return instance.exports.memory; }
function ensureMemory(end) {
  if (end > memory().buffer.byteLength) {
    memory().grow(Math.ceil((end - memory().buffer.byteLength) / 65536));
  }
}
function malloc(size) {
  const pointer = (heapTop + 15) & ~15;
  heapTop = pointer + Number(size);
  ensureMemory(heapTop);
  return pointer;
}

const env = {
  malloc,
  realloc: (_pointer, size) => malloc(size),
  free: () => {},
  posix_memalign: (out, alignment, size) => {
    alignment = Number(alignment);
    const raw = malloc(Number(size) + alignment);
    const aligned = (raw + alignment - 1) & ~(alignment - 1);
    new DataView(memory().buffer).setUint32(Number(out), aligned, true);
    return 0;
  },
  write: (_fd, pointer, length) => {
    process.stdout.write(Buffer.from(memory().buffer, Number(pointer), Number(length)));
    return length;
  },
  memcmp: (a, b, n) => {
    const bytes = new Uint8Array(memory().buffer);
    for (let i = 0; i < Number(n); i++) {
      const d = bytes[Number(a) + i] - bytes[Number(b) + i];
      if (d !== 0) return d;
    }
    return 0;
  },
  strlen: (pointer) => {
    const bytes = new Uint8Array(memory().buffer);
    let end = Number(pointer);
    while (bytes[end] !== 0) end++;
    return end - Number(pointer);
  },
  // The errno accessor: os.coil names __error or __errno_location by target os.
  __error: () => errnoCell(),
  __errno_location: () => errnoCell(),
  abort: () => { throw new Error(`${file} aborted`); },
  // A stack-protector canary that no longer matches (sspstrong, under --debug-checks).
  __stack_chk_fail: () => { throw new Error(`${file}: stack smashing detected`); },
  // Exit handlers run when the program is done, most recent first, as C runs them.
  atexit: (handler) => { exitHandlers.push(handler); return 0; },
  js_get: () => ({ tag: 7 }),
  js_bit: x => x,
  js_byte(x) {
    assert.equal(x, x << 24 >> 24, "outgoing byte must be signed");
    return (x & 255) | 0x13570000;
  },
  js_use: (reference) => reference.tag,
  sink: (pointer) => { sunk = Number(pointer); },
  "host.function$1": (n) => n + 1n,
};

({ instance } = await WebAssembly.instantiate(fs.readFileSync(file), { env }));
if (instance.exports.__heap_base) heapTop = Number(instance.exports.__heap_base.value);

for (const x of [0, 1, 2, -1, -2, 128, 255, 256, 0x1234017f, -0x76543211]) {
  assert.equal(instance.exports.forward_byte(x), x << 24 >> 24, "forwarded byte");
  assert.equal(instance.exports.receive_bit(x), x & 1 ? 17n : -23n, "imported bool");
}

let failed = 0;
// A reference select hands back the very reference it chose, null and undefined included.
const select = instance.exports.externref_select;
const left = { side: "left" }, right = { side: "right" };
if (typeof select !== "function") {
  console.error("FAIL externref_select: export missing");
  failed++;
} else {
  for (const [condition, a, b, expected] of [
    [1, left, right, left], [0, left, right, right],
    [1, null, right, null], [0, left, undefined, undefined],
  ]) {
    if (select(condition, a, b) !== expected) {
      console.error("FAIL externref_select: returned a different reference");
      failed++;
    }
  }
}
for (const check of checks) {
  const [name, expected] = check.split("=");
  const actual = instance.exports[name]?.(...(name === "use_stack" ? [5n] : []));
  if (actual !== BigInt(expected)) {
    console.error(`FAIL ${name}: returned ${actual}, expected ${expected}`);
    failed++;
  }
}
while (exitHandlers.length) {
  instance.exports.__indirect_function_table.get(Number(exitHandlers.pop()))();
}
if (checks.includes("use_stack=5") && sunk === 0) {
  console.error("FAIL use_stack: the host never received the stack address");
  failed++;
}
process.exit(failed ? 1 : 0);
