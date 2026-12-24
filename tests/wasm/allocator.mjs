// The host's allocator (src/tooling/wasm-host/memory.mjs) against a list of what is
// live, on both pointer widths: a block keeps its contents until it is freed, through
// realloc too, has the alignment asked for, and what is freed is joined and used again.
import assert from 'node:assert/strict';
import { allocator } from '../../src/tooling/wasm-host/memory.mjs';

const BASE = 1032, OUT = 1024;                       // no multiple of 16; below the heap
for (const wide of [false, true]) {
  const memory = new WebAssembly.Memory(wide ? { initial: 1n, address: 'i64' } : { initial: 1 });
  const a = allocator({ memory, __heap_base: { value: wide ? BigInt(BASE) : BASE } });
  const bytes = () => new Uint8Array(memory.buffer);
  let seed = 7;
  const random = n => (seed = (seed * 48271) % 2147483647) % n;
  const fill = b => bytes().fill(b.tag, b.at, b.at + b.size);
  const kept = b => assert(bytes().subarray(b.at, b.at + b.size).every(x => x === b.tag), `block at ${b.at} was overwritten`);
  const live = [];
  let used = 0, most = 0;
  for (let step = 0; step < 30000; step++) {
    used = live.reduce((n, b) => n + b.size, 0);
    most = Math.max(most, used);
    const what = random(8), size = 1 + random(random(50) ? 400 : 40000);
    if (!live.length || (what < 4 && live.length < 1000)) {
      const alignment = what ? 16 : 16 << random(6);
      let at;
      if (what) at = Number(a.malloc(a.pointer(size)));
      else {
        assert.equal(a.posix_memalign(a.pointer(OUT), a.pointer(alignment), a.pointer(size)), 0);
        const view = new DataView(memory.buffer);
        at = wide ? Number(view.getBigUint64(OUT, true)) : view.getUint32(OUT, true);
      }
      assert(at >= BASE && at % alignment === 0, `address ${at}, alignment ${alignment}`);
      live.push({ at, size, tag: 1 + random(255) });
      fill(live.at(-1));
    } else {
      const k = random(live.length), b = live[k];
      kept(b);
      if (what < 7) {
        a.free(a.pointer(b.at));
        live[k] = live.at(-1);
        live.pop();
      } else {
        b.at = Number(a.realloc(a.pointer(b.at), a.pointer(size)));
        kept({ ...b, size: Math.min(size, b.size) });
        b.size = size;
        fill(b);
      }
    }
  }
  assert(memory.buffer.byteLength < 2 * most, `${memory.buffer.byteLength} bytes for ${most} live ones`);
  for (const b of live) { kept(b); a.free(a.pointer(b.at)); }
  const pages = memory.buffer.byteLength;
  const all = a.malloc(a.pointer(pages - BASE - 64));
  assert.equal(memory.buffer.byteLength, pages, 'what was freed is one range again');
  assert.throws(() => a.free(a.pointer(Number(all) + 16)), /unknown address/);

  // Memory that cannot grow: what is freed is all there is, and every range is tried
  // before there is none.
  const full = new WebAssembly.Memory(wide ? { initial: 2n, maximum: 2n, address: 'i64' } : { initial: 2, maximum: 2 });
  const f = allocator({ memory: full, __heap_base: { value: wide ? 16n : 16 } });
  const get = n => Number(f.malloc(f.pointer(n))), free = at => f.free(f.pointer(at));
  const fits = get(2032), small = [];
  get(16);
  for (let i = 0; i < 40; i++) { small.push(get(1024)); get(16); }
  while (get(16));
  assert.equal(get(2032), 0);
  free(fits);
  small.forEach(free);
  assert.equal(get(2032), fits, 'the one range with room, past many without');
  assert.equal(get(2032), 0);
  free(fits);
  assert.equal(get(2032), fits);

  // calloc clears memory used before, and refuses a product past the address space.
  new Uint8Array(full.buffer).fill(255, small[3], small[3] + 1024);
  let cleared;
  for (let i = 0; i < 40; i++) {
    cleared = Number(f.calloc(f.pointer(64), f.pointer(16)));
    assert(small.includes(cleared) && new Uint8Array(full.buffer).subarray(cleared, cleared + 1024).every(x => x === 0));
  }
  assert.equal(Number(f.calloc(f.pointer(-1), f.pointer(17))), 0);
  assert.equal(get(-1), 0);
  assert.equal(Number(f.realloc(f.pointer(cleared), f.pointer(0))), 0);
  assert.equal(Number(f.realloc(f.pointer(0), f.pointer(1000))), cleared);
}
