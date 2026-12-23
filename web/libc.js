// C-locale conversions and array operations for Node and the browser.
// A wasm32 long, pointer and size_t arrive as numbers, a wasm64 one as
// a bigint. Keep 64-bit integers exact through parsing and callbacks.
const offset = p => typeof p === 'bigint' ? Number(BigInt.asUintN(64, p)) : p >>> 0;
const address = (p, n) => typeof p === 'bigint' ? BigInt(n) : n;
const ERANGE = 34, EINVAL = 22;
const space = c => c === 32 || (c >= 9 && c <= 13);
const digit = c => c >= 48 && c <= 57 ? c - 48 :
  c >= 65 && c <= 90 ? c - 55 : c >= 97 && c <= 122 ? c - 87 : 36;

function integer(s, start, base, bits, signed) {
  if (base !== 0 && (base < 2 || base > 36)) return [0n, start, EINVAL];
  let i = start;
  while (space(s[i])) ++i;
  const negative = s[i] === 45;
  if (negative || s[i] === 43) ++i;
  if (s[i] === 48) {
    const marker = s[i + 1] | 32;
    const radix = marker === 120 ? 16 : marker === 98 ? 2 : 0;
    if ((base === 0 || base === radix) && digit(s[i + 2]) < radix) {
      base = radix;
      i += 2;
    } else if (!base) base = 8;
  }
  if (!base) base = 10;
  const first = i, radix = BigInt(base);
  const limit = (1n << BigInt(bits - Number(signed))) - (signed && negative ? 0n : 1n);
  let value = 0n;
  while (digit(s[i]) < base) {
    if (value <= limit) value = value * radix + BigInt(digit(s[i]));
    ++i;
  }
  if (i === first) return [0n, start, 0];
  if (value > limit) return [signed && negative ? -limit : limit, i, ERANGE];
  if (negative) value = -value;
  return [signed ? value : BigInt.asUintN(bits, value), i, 0];
}

// Convert a nonnegative mantissa times a power of 10 or 2. Round once
// at the destination's precision, including at the subnormal boundary.
// Binary64 midpoints have at most 1075 fractional decimal places and
// fewer than 1100 significant digits. Beyond that a sticky digit suffices.
function magnitude(text, exponent, hex, single) {
  const point = text.indexOf('.');
  const unit = hex ? 4 : 1;
  if (point >= 0) exponent -= (text.length - point - 1) * unit;
  let digits = text.replace('.', '').replace(/^0+/, '');
  if (!digits) return [0, 0];
  if (digits.length > 1100) {
    exponent += (digits.length - 1101) * unit;
    digits = digits.slice(0, 1100) + (/[1-9a-f]/i.test(digits.slice(1100)) ? '1' : '0');
  }
  const top = digits.length * unit + exponent;
  if (top > (hex ? 1027 : 309)) return [Infinity, ERANGE];
  if (top < (hex ? -1075 : -323)) return [0, ERANGE];
  const base = hex ? 2n : 10n;
  let n = BigInt((hex ? '0x' : '') + digits), d = 1n;
  if (exponent > 0) n *= base ** BigInt(exponent);
  if (exponent < 0) d = base ** BigInt(-exponent);
  let e = n.toString(2).length - d.toString(2).length;
  if (e < 0 ? (n << BigInt(-e)) < d : n < (d << BigInt(e))) --e;
  const scale = single ? Math.max(e - 23, -149) : Math.max(e - 52, -1074);
  if (scale < 0) n <<= BigInt(-scale);
  else d <<= BigInt(scale);
  let q = n / d;
  const rest = (n % d) * 2n;
  if (rest > d || (rest === d && (q & 1n))) ++q;
  const value = Number(q) * 2 ** scale;
  if (!Number.isFinite(value) || (single && value >= 2 ** 128)) return [Infinity, ERANGE];
  return [value, rest && value < 2 ** (single ? -126 : -1022) ? ERANGE : 0];
}

function floating(bytes, start, single) {
  let i = start;
  while (space(bytes[i])) ++i;
  const negative = bytes[i] === 45;
  if (negative || bytes[i] === 43) ++i;
  let end = i;
  // Only ASCII can be part of a C-locale token. Its character count
  // is also its byte count, even when followed by multibyte text.
  for (; end < bytes.length; ++end) {
    const c = bytes[end];
    if (digit(c) === 36 && c !== 43 && c !== 45 && c !== 46 && c !== 95 &&
        c !== 40 && c !== 41) break;
  }
  const text = new TextDecoder().decode(bytes.subarray(i, end));
  const special = /^(?:inf(?:inity)?|nan(?:\([a-z0-9_]*\))?)/i.exec(text);
  if (special) {
    const value = /^inf/i.test(text) ? Infinity : NaN;
    return [negative ? -value : value, i + special[0].length, 0];
  }
  const hex = /^0x([a-f0-9]+(?:\.[a-f0-9]*)?|\.[a-f0-9]+)(?:p([+-]?\d+))?/i.exec(text);
  const match = hex || /^(\d+(?:\.\d*)?|\.\d+)(?:e([+-]?\d+))?/i.exec(text);
  if (!match) return [0, start, 0];
  const [value, error] = magnitude(match[1], Number(match[2] || 0), !!hex, single);
  return [negative ? -value : value, i + match[0].length, error];
}

// The archived compiler imports compiler-rt multiplication and memchr.
// Current Stogir modules define their wide arithmetic in the guest.
export function compilerRuntime(memory) {
  const join = (lo, hi) => (hi << 64n) | BigInt.asUintN(64, lo);
  return {
    __multi3(dst, alo, ahi, blo, bhi) {
      const product = join(alo, ahi) * join(blo, bhi);
      const view = new DataView(memory().buffer);
      view.setBigUint64(offset(dst), product, true);
      view.setBigUint64(offset(dst) + 8, product >> 64n, true);
    },
    memchr(p, byte, n) {
      // C reads no further than the byte it finds, so a count may pass the end of memory.
      const start = offset(p), size = memory().buffer.byteLength - start;
      const data = new Uint8Array(memory().buffer, start, Math.min(offset(n), size));
      const at = data.indexOf(byte & 255);
      return address(p, at < 0 ? 0 : offset(p) + at);
    },
  };
}

export function cLibrary(memory, table, setErrno) {
  const bytes = () => new Uint8Array(memory().buffer);
  const view = () => new DataView(memory().buffer);
  function finish(end, [value, next, error]) {
    if (end) {
      if (typeof end === 'bigint') view().setBigUint64(offset(end), BigInt(next), true);
      else view().setUint32(offset(end), next, true);
    }
    if (error) setErrno(error);
    return value;
  }
  function parse(signed, width) {
    return (p, end, radix) => {
      const bits = width || (typeof p === 'bigint' ? 64 : 32);
      const result = finish(end, integer(bytes(), offset(p), radix, bits, signed));
      return bits === 64 ? result : Number(result);
    };
  }
  function compare(a, b, limit = Infinity) {
    const data = bytes();
    let x = offset(a), y = offset(b);
    for (let k = 0; k < limit; ++k) {
      if (x >= data.length || y >= data.length) throw new RangeError('unterminated C string');
      const left = data[x++], right = data[y++];
      if (!left || left !== right) return left - right;
    }
    return 0;
  }
  // A C struct with two independent fields is returned indirectly.
  function quotient(dst, n, d) {
    const at = offset(dst), dv = view();
    if (!d) throw new WebAssembly.RuntimeError('integer divide by zero');
    if (typeof n === 'bigint') {
      dv.setBigInt64(at, n / d, true);
      dv.setBigInt64(at + 8, n % d, true);
    } else {
      dv.setInt32(at, Math.trunc(n / d), true);
      dv.setInt32(at + 4, n % d, true);
    }
  }
  function array(p, count, width, cmp) {
    const start = offset(p), n = offset(count), size = offset(width);
    if (!size || n * size > bytes().length - start) throw new RangeError('invalid array range');
    const compare = table().get(address(cmp, offset(cmp)));
    if (!compare) throw new WebAssembly.RuntimeError('null C comparator');
    return { n, size, compare, at: i => address(p, start + i * size) };
  }
  function bsearch(key, p, count, width, cmp) {
    if (!count) return address(p, 0);
    const { n, compare, at } = array(p, count, width, cmp);
    let lo = 0, hi = n;
    while (lo < hi) {
      const mid = lo + Math.floor((hi - lo) / 2);
      const order = compare(key, at(mid));
      if (!order) return at(mid);
      if (order < 0) hi = mid;
      else lo = mid + 1;
    }
    return address(p, 0);
  }
  // In-place heapsort keeps both callback arguments inside the guest
  // array. Reacquire the view after any callback that grew memory.
  function qsort(p, count, width, cmp) {
    if (offset(count) < 2) return;
    const { n, size, compare, at } = array(p, count, width, cmp);
    function swap(i, j) {
      const data = bytes(), a = offset(at(i)), b = offset(at(j));
      for (let k = 0; k < size; ++k) {
        const tmp = data[a + k];
        data[a + k] = data[b + k];
        data[b + k] = tmp;
      }
    }
    function sift(i, end) {
      while (2 * i + 1 < end) {
        let child = 2 * i + 1;
        if (child + 1 < end && compare(at(child), at(child + 1)) < 0) ++child;
        if (compare(at(i), at(child)) >= 0) break;
        swap(i, child);
        i = child;
      }
    }
    for (let i = Math.floor(n / 2) - 1; i >= 0; --i) sift(i, n);
    for (let end = n - 1; end > 0; --end) {
      swap(0, end);
      sift(0, end);
    }
  }
  const abs = x => x < 0 ? -x : x;
  const strtol = parse(true), strtoll = parse(true, 64);
  return {
    strtol, strtoll, strtoul: parse(false), strtoull: parse(false, 64),
    atoi: p => parse(true, 32)(p, 0, 10),
    atol: p => strtol(p, 0, 10), atoll: p => strtoll(p, 0, 10),
    strtod: (p, end) => finish(end, floating(bytes(), offset(p), false)),
    strtof: (p, end) => finish(end, floating(bytes(), offset(p), true)),
    strcmp: (a, b) => compare(a, b), strncmp: (a, b, n) => compare(a, b, offset(n)),
    toupper: c => c >= 97 && c <= 122 ? c - 32 : c,
    tolower: c => c >= 65 && c <= 90 ? c + 32 : c,
    abs, labs: abs, llabs: abs,
    div: quotient, ldiv: quotient, lldiv: quotient,
    bsearch, qsort,
  };
}
