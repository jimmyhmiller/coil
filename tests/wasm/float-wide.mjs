import assert from 'node:assert/strict';
import fs from 'node:fs';

const module = new WebAssembly.Module(fs.readFileSync(process.argv[2]));
assert.deepEqual(WebAssembly.Module.imports(module), []);
const e = new WebAssembly.Instance(module).exports;
const sp = e.__stack_pointer.value;
const word = n => BigInt.asUintN(64, n);
const pair = (lo, hi) => word(lo) | (word(hi) << 64n);

// Integer to binary32 rounded just once. Going through Number can lose
// a low bit that distinguishes a halfway case from a value just above it.
function single(n) {
  if (n < 0n) return -single(-n);
  if (n < 1n << 24n) return Number(n);
  const shift = BigInt(n.toString(2).length - 24);
  const half = 1n << (shift - 1n);
  const top = n >> shift;
  const rest = n - (top << shift);
  const up = rest > half || (rest === half && (top & 1n) !== 0n);
  return Math.fround(Number((top + BigInt(up)) << shift));
}

function check(n, x) {
  for (const t of ['u128', 'i128']) {
    const signed = t === 'i128';
    const value = signed ? BigInt.asIntN(128, n) : n;
    const limit = 1n << (signed ? 127n : 128n);
    const min = signed ? -limit : 0n;
    for (const f of ['f64', 'f32']) {
      const cast = e[t + '_to_' + f];
      assert.equal(cast(word(n), word(n >> 64n)), f === 'f32' ? single(value) : Number(value));
      const input = f === 'f32' ? Math.fround(x) : x;
      const result = Number.isNaN(input) ? 0n : input >= limit ? limit - 1n :
                     input <= min ? min : BigInt(Math.trunc(input));
      const convert = e[f + '_to_' + t];
      assert.equal(pair(convert(input, 0), convert(input, 1)), BigInt.asUintN(128, result),
                   f + ' to ' + t + ' for ' + input);
    }
  }
}

for (const x of [0, -0, 0.9, -1.1, 3.375, -125.75, NaN, Infinity, -Infinity, Number.MIN_VALUE]) {
  check(0n, x);
}
for (let k = 0; k <= 128; ++k) {
  const p = 1n << BigInt(k);
  for (const d of [-1n, 0n, 1n]) {
    for (const sign of [-1n, 1n]) {
      for (const precision of [24n, 53n]) {
        const n = (p + (p >> precision) + d) * sign;
        check(BigInt.asUintN(128, n), Number(n));
      }
      const x = Number(p * sign);
      check(BigInt.asUintN(128, (p + d) * sign), x + x * Number.EPSILON * Number(d));
    }
  }
}
let seed = 0x6412832;
function random() {
  seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
  return BigInt(seed);
}
const data = new DataView(new ArrayBuffer(8));
const samples = Number(process.argv[3] || 4096);
for (let i = 0; i < samples; ++i) {
  const lo = random() << 32n | random(), hi = random() << 32n | random();
  data.setBigUint64(0, lo);
  check(pair(lo, hi), data.getFloat64(0));
  check(pair(hi, lo), data.getFloat32(0));
}
assert.equal(e.__stack_pointer.value, sp);
