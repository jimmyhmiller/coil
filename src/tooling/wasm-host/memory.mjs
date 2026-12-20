// A Coil program's static storage and stack end at __heap_base. The host
// allocates above it and always recreates views after growing memory.
export function allocator({ memory, __heap_base }) {
  const base = __heap_base?.value;
  if (base === undefined || !memory) {
    throw new Error('Coil programs must export memory and __heap_base');
  }
  const wide = typeof base === 'bigint', pointerBytes = wide ? 8 : 4;
  const pointer = x => wide ? BigInt(x) : Number(x);
  // WebAssembly JS imports receive signed integers even for size_t. A large
  // size must fail the range check before any allocation or shrink decision.
  const index = x => wide ? Number(BigInt.asUintN(64, BigInt(x))) : Number(x) >>> 0;
  const mem = () => new Uint8Array(memory.buffer);
  function storePointer(at, value) {
    const view = new DataView(memory.buffer);
    if (wide) view.setBigUint64(index(at), BigInt(value), true);
    else view.setUint32(index(at), Number(value), true);
  }

  // Keep free ranges ordered and coalesced, including blocks returned
  // by realloc and unused space left by alignment.
  let heap = index(base);
  const blocks = new Map(), ranges = [];
  const aligned = (n, a) => Math.ceil(n / a) * a;
  function release(start, end) {
    if (start === end) return;
    let i = 0;
    while (i < ranges.length && ranges[i].end < start) i++;
    if (i < ranges.length && ranges[i].end === start) start = ranges.splice(i, 1)[0].start;
    if (i < ranges.length && ranges[i].start === end) end = ranges.splice(i, 1)[0].end;
    if (end === heap) heap = start;
    else ranges.splice(i, 0, { start, end });
  }
  function reserve(n, alignment = 16) {
    const size = aligned(Math.max(1, n), 16);
    if (!Number.isSafeInteger(size) || n < 0 || (!wide && size >= 2 ** 32)) return pointer(0);
    for (let i = 0; i < ranges.length; i++) {
      const { start, end } = ranges[i];
      const p = aligned(start, alignment);
      if (p + size > end) continue;
      ranges.splice(i, 1);
      release(start, p);
      release(p + size, end);
      blocks.set(p, size);
      return pointer(p);
    }
    const p = aligned(heap, alignment), end = p + size;
    if (!Number.isSafeInteger(end) || (!wide && end > 2 ** 32)) return pointer(0);
    const grow = Math.ceil((end - memory.buffer.byteLength) / 65536);
    if (grow > 0) {
      try { memory.grow(pointer(grow)); }
      catch (e) { if (e instanceof RangeError) return pointer(0); throw e; }
    }
    const previous = heap;
    heap = end;
    release(previous, p);
    blocks.set(p, size);
    return pointer(p);
  }
  function malloc(n) { return reserve(index(n)); }
  function free(p) {
    const start = index(p);
    if (start === 0) return;
    const size = blocks.get(start);
    if (size === undefined) throw new Error('free of unknown address ' + start);
    blocks.delete(start);
    release(start, start + size);
  }
  function realloc(p, n) {
    const start = index(p), size = index(n);
    if (start === 0) return malloc(n);
    if (size === 0) { free(p); return pointer(0); }
    const old = blocks.get(start);
    if (old === undefined) throw new Error('realloc of unknown address ' + start);
    if (size <= old) return p;
    const q = reserve(size);
    if (index(q) !== 0) {
      mem().copyWithin(index(q), start, start + old);
      free(p);
    }
    return q;
  }
  function calloc(n, k) {
    const size = index(n) * index(k), p = reserve(size);
    if (index(p) !== 0) mem().fill(0, index(p), index(p) + size);
    return p;
  }
  function posix_memalign(out, align, n) {
    const al = index(align);
    if (al < pointerBytes || !Number.isInteger(Math.log2(al))) return 22;
    const p = reserve(index(n), Math.max(16, al));
    if (index(p) === 0) return 12;
    storePointer(out, p);
    return 0;
  }
  return { wide, pointerBytes, pointer, index, storePointer, malloc, free, realloc, calloc, posix_memalign };
}
