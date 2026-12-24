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

  // Every address and size here is a multiple of 16. A free range touches no other
  // one and does not end at the heap's end: each is joined with its neighbours as it
  // is made free, found by where it starts and by where it ends.
  const aligned = (n, a) => Math.ceil(n / a) * a;
  let heap = aligned(index(base), 16);
  const blocks = new Map(), endOf = new Map(), startOf = new Map();
  // The free ranges by size: one bin for each size below 1024, then one for each power
  // of two, so that whatever a later bin holds is large enough. PLACE is where in its
  // bin a range is.
  const bins = Array.from({ length: 128 }, () => []), place = new Map();
  const binOf = size => size < 1024 ? size / 16 : 54 + Math.floor(Math.log2(size));
  function add(start, end) {
    const bin = bins[binOf(end - start)];
    endOf.set(start, end);
    startOf.set(end, start);
    place.set(start, bin.length);
    bin.push(start);
  }
  function remove(start, end) {
    const bin = bins[binOf(end - start)], at = place.get(start), last = bin.pop();
    if (last !== start) { bin[at] = last; place.set(last, at); }
    place.delete(start);
    endOf.delete(start);
    startOf.delete(end);
  }
  function release(start, end) {
    if (start === end) return;
    const before = startOf.get(start), after = endOf.get(end);
    if (before !== undefined) { remove(before, start); start = before; }
    if (after !== undefined) { remove(end, after); end = after; }
    if (end === heap) heap = start;
    else add(start, end);
  }
  // SIZE bytes at ALIGNMENT out of a free range, or undefined. TRIES of each bin's are
  // looked at, the last freed first: past the first bin only an alignment above 16 can
  // make one too small.
  function reuse(size, alignment, tries) {
    for (let bin = binOf(size); bin < bins.length; bin++) {
      const starts = bins[bin];
      for (let i = starts.length - 1; i >= Math.max(0, starts.length - tries); i--) {
        const start = starts[i], end = endOf.get(start), p = aligned(start, alignment);
        if (p + size > end) continue;
        remove(start, end);
        blocks.set(p, size);
        release(start, p);
        release(p + size, end);
        return pointer(p);
      }
    }
    return undefined;
  }
  // The same out of memory past the heap's end, or undefined when there is no more.
  function extend(size, alignment) {
    const p = aligned(heap, alignment), end = p + size;
    if (!Number.isSafeInteger(end) || (!wide && end > 2 ** 32)) return undefined;
    const grow = Math.ceil((end - memory.buffer.byteLength) / 65536);
    if (grow > 0) {
      try { memory.grow(pointer(grow)); }
      catch (e) { if (e instanceof RangeError) return undefined; throw e; }
    }
    const previous = heap;
    heap = end;
    release(previous, p);
    blocks.set(p, size);
    return pointer(p);
  }
  function reserve(n, alignment = 16) {
    const size = aligned(Math.max(1, n), 16);
    if (!Number.isSafeInteger(size) || n < 0 || (!wide && size >= 2 ** 32)) return pointer(0);
    return reuse(size, alignment, 16) ?? extend(size, alignment) ?? reuse(size, alignment, Infinity) ?? pointer(0);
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
