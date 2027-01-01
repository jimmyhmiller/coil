#!/usr/bin/env python3
"""Values passed to C and from it, wherever they are among the arguments: a differential
fuzzer of the C ABI, in which the C compiler is what says where everything goes.

Makes random signatures over random structs: nested, holding arrays, bitfields and vectors,
packed (with bitfields, or a struct of them, out of place), over-aligned, empty, of every size from 1 byte to past what travels in registers.
Each signature is a C function Coil calls, by its name or through a pointer, and a Coil
function C calls, by its export-c symbol or by its address, taken each way there is, and
each gives a checksum of every field it was given, or a value made from it. Each is also the unnamed arguments of a
C function that takes any number of them. Coil's caller keeps values alive over its call and
checks that its own copies of the arguments are as they were, which C's callee writes over.
On x86-64 every call goes through a few instructions that check the stack's alignment and
that what a callee must keep it kept, and change every register it need not.

Usage: c-abi-shapes.py [--compiler COIL] [--count N] [--shapes N] [--seed N] [--rounds N]
                       [--target TRIPLE] [--backend B]... [--level FLAG]... [--cc CC]... [--c-level FLAG]...

--rounds N makes N programs, of the seeds from --seed on, each with the next C compiler
(--cc, else $CC, else cc) and level (--c-level, else -O1): a long run is, say,
  c-abi-shapes.py --rounds 200 --cc gcc --cc clang --c-level=-O0 --c-level=-O1 --c-level=-O2 --c-level=-O3

--target builds both sides for another target this machine can run (x86_64-apple-macosx11.0.0
on Apple silicon, under Rosetta). For wasm32 and wasm64 the C side uses Clang's
SIMD128 ABI and Node runs each linked module through the standalone Coil host.
On Linux use --cross with --target aarch64-unknown-linux-gnu, riscv32-unknown-none-elf,
armv4t-none-eabi, thumbv4t-none-eabi or x86_64-pc-windows-msvc for freestanding execution. See abi_cross.py. With --target the
structs are the fixed ones, unless --shapes asks for random ones.
"""
from __future__ import annotations

import argparse
import os
import platform
import random
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import abi_cross

WORD = (1 << 64) - 1
INTS = {"u8": "uint8_t", "u16": "uint16_t", "u32": "uint32_t", "u64": "uint64_t",
        "i8": "int8_t", "i16": "int16_t", "i32": "int32_t", "i64": "int64_t"}
WIDE = {"i128": "__int128", "u128": "unsigned __int128"}
FLOATS = {"f32": "float", "f64": "double"}
# A vector: what its lanes are, and how many.
VECTORS = {"v2u64": ("u64", 2), "v4u32": ("u32", 4), "v4f32": ("f32", 4), "v2f64": ("f64", 2), "v2f32": ("f32", 2)}
TYPES = {**INTS, **WIDE, **FLOATS, "bool": "_Bool", **{v: v for v in VECTORS}}
# A struct: its fields' types, what it is aligned to if it says, and "packed" or "bits" if it is
# laid out so. A field's type is one of the above, S<number> for an earlier struct, T*N for an
# array, or in a struct of bitfields T:N for N bits of a T. A packed struct may end in bitfields
# of its own, which Coil has as an array of bytes.
SHAPES: list[tuple[list[str], int, str]] = [(fields, align, "") for fields, align in [
    (["u64", "u64"], 0), (["u64", "u64"], 16), (["u64"], 16), (["f64"], 16), (["f64", "f64"], 0), (["f64", "f64"], 16),
    (["u64", "f64"], 0), (["f64", "u64"], 0), (["u64", "f64"], 16), (["f64", "u64"], 16), (["f32", "f32", "f32"], 0),
    (["f32", "f32", "f32", "f32"], 0), (["f32", "f32", "f32", "f32"], 16), (["f32", "u32", "f64"], 0), (["u8"], 0), (["u8", "u16", "u32"], 0),
    (["u32", "u32", "u32"], 0), (["f64", "f64", "f64"], 0), (["u64", "u64", "u64"], 0), (["u64", "u64", "u64", "u64"], 16),
    (["f64", "f64", "f64", "f64"], 16), (["u64", "u8"], 0), (["f64", "f32"], 0), (["f32", "f32"], 0), (["u32", "f32"], 8),
    (["v2u64"], 0), (["v4f32"], 0), (["v4u32"], 0), (["v2f64"], 0), (["v2f32"], 0), (["v2f32", "v2f32"], 0), (["v2f32", "u64"], 0),
    (["v2u64", "v2u64"], 0), (["v4f32", "u64"], 0),
    (["f64", "f64"], 32), (["u64", "u8"], 32), (["f64", "u64"], 64), (["u64", "u64", "u64", "u64", "u64"], 128),
]]
# Floats with padding between them, inside a struct they hold, are no homogeneous aggregate; one
# bitfield alone is to wasm a value of its type.
SHAPES += [(["f32"], 8, ""), ([f"S{len(SHAPES)}", "f32"], 0, ""), ([f"S{len(SHAPES)}*2"], 0, ""), (["f32", f"S{len(SHAPES)}"], 0, ""),
           (["u32:5"], 0, "bits"), (["u8:3"], 0, "bits"), (["u64:40"], 0, "bits"), (["u32:5", "u32:9"], 0, "bits")]
# Those of this machine's own C compiler besides: sizes that are no register's, wide integers,
# fields where their types would not have them, bitfields, and nothing at all.
NATIVE_SHAPES: list[tuple[list[str], int, str]] = [
    (["u8*3"], 0, ""), (["i8*5"], 0, ""), (["u8*7"], 0, ""), (["i16*3"], 0, ""), (["bool", "i8"], 0, ""), (["i128"], 0, ""), (["u128", "u8"], 0, ""),
    (["u8", "u32"], 0, "packed"), (["u8", "u8"], 0, "packed"), (["u8", "f64"], 0, "packed"), (["u32", "u64"], 0, "packed"), (["f32", "u8*3"], 0, "packed"),
    (["u16:5", "u16:6", "u16:5"], 0, "bits"), (["u64:40", "u64:20"], 0, "bits"), ([], 0, ""), (["f32*3"], 0, ""), (["f64*2"], 0, ""),
    # Bitfields in a packed struct: of the struct's own, and in a struct it holds.
    (["u8", "u32:3", "u32:13", "u32:16"], 0, "packed"), (["u32", "u64:40", "u64:20"], 0, "packed"),
]
# A struct of bitfields that a packed one holds, and what is before it there.
HELD_BITS: list[tuple[list[str], str]] = [
    (["u32:3", "u32:13", "u32:16"], "u8"), (["u32:3", "u32:13", "u32:15"], "u8"), (["u32:3", "u32:13", "u32:16"], "u32"), (["u16:16"], "u8"),
    (["u64:32", "u64:32"], "u32"), (["u64:40", "u64:24"], "u32"), (["u8:5", "u8:3"], "u8"),
]


# How many of these clang passes in another place than gcc.
HELD_DIFFER = 3


def shape(t: str) -> tuple[list[str], int, str]:
    return SHAPES[int(t[1:])]


def struct(t: str) -> bool:
    return t[0] == "S" and "*" not in t


def array(t: str) -> tuple[str, int] | None:
    """An array's element and length."""
    element, star, n = t.rpartition("*")
    return (element, int(n)) if star else None


def parts(t: str) -> list[tuple[str, str, str]]:
    """What a value is made of: each part's type, how C reaches it from the value, and how Coil
    does ({} the value); none for a scalar."""
    if held := array(t):
        return [(held[0], f"{{}}[{k}]", f"(get {{}} {k})") for k in range(held[1])]
    if struct(t):
        fields = shape(t)[0]
        return [(f, f"{{}}.m{k}", f"({t}-m{k} {{}})" if ":" in f else f"(.m{k} {{}})") for k, f in enumerate(fields)]
    if t in VECTORS:
        return [(VECTORS[t][0], f"{{}}[{k}]", f"(p/vector-extract {{}} {k})") for k in range(VECTORS[t][1])]
    return []


def aggregate(t: str) -> bool:
    return bool(array(t)) or struct(t) or t in VECTORS


def scalars(t: str) -> list[str]:
    """The scalars a value holds, in order."""
    return [s for p, _, _ in parts(t) for s in scalars(p)] if aggregate(t) else [t]


def own_bits(t: str) -> list[int]:
    """The widths of the bitfields a packed struct ends in."""
    fields, _, layout = shape(t)
    return [bits_of(f) for f in fields if ":" in f] if layout == "packed" else []


def places(t: str, c: str, coil: str) -> list[tuple[str, str, str]]:
    """Every scalar of the value C and Coil call by these: its type and what each calls it."""
    if not aggregate(t):
        return [(t, c, coil)]
    return [s for p, in_c_, in_coil_ in parts(t) for s in places(p, in_c_.format(c), in_coil_.format(coil))]


def layout(t: str) -> tuple[int, int]:
    """A type's size and alignment."""
    if held := array(t):
        size, align = layout(held[0])
        return size * held[1], align
    if struct(t):
        fields, asked, kind = shape(t)
        if kind == "bits":
            return layout(fields[0].split(":")[0])
        at, most = 0, asked or 1
        for size, align in [*map(layout, (f for f in fields if ":" not in f)), (-(-sum(own_bits(t)) // 8), 1)]:
            align = 1 if kind == "packed" else align
            at = -(-at // align) * align + size
            most = max(most, align)
        return -(-at // most) * most, most
    if t in VECTORS:
        return (VECTORS[t][1] * int(VECTORS[t][0][1:]) // 8,) * 2
    return (1, 1) if t == "bool" else (int(t[1:]) // 8,) * 2


def held(t: str, base: int = 0) -> list[tuple[str, int]]:
    """Each value T at BASE holds, at any depth, and the byte it is at: T first."""
    out = [(t, base)]
    if of := array(t):
        for k in range(of[1]):
            out += held(of[0], base + k * layout(of[0])[0])
    elif struct(t) and shape(t)[2] != "bits":
        at = base
        for f in shape(t)[0]:
            if ":" not in f:
                size, align = layout(f)
                at = at if shape(t)[2] == "packed" else -(-at // align) * align
                out += held(f, at)
                at += size
    return out


def compilers_differ(t: str) -> bool:
    """Whether gcc and clang pass T in different places on x86-64: a struct of at most 16 bytes
    that holds one off its alignment, which clang puts in memory for that alone, and gcc if
    an integer in it is off its own. To gcc a bitfield of 16, 32 or 64 bits at a multiple of
    its width in its struct is one."""
    if not struct(t) or not 0 < layout(t)[0] <= 16:
        return False
    clang = gcc = False
    for f, at in held(t):
        off = at % layout(f)[1] != 0
        clang |= off
        if struct(f) and shape(f)[2] == "bits":
            start = 0
            for width in map(bits_of, shape(f)[0]):
                gcc |= width in (16, 32, 64) and start % width == 0 and (at * 8 + start) % width != 0
                start += width
        elif not struct(f):
            gcc |= off
    return clang != gcc


def random_shape(rng: random.Random, wide: bool) -> tuple[list[str], int, str]:
    kind = rng.choice(["", "", "", "", "", "", "", "aligned", "aligned", "packed", "packed", "bits"])
    if kind == "bits":
        backing = rng.choice([8, 16, 32, 64])
        fields, left = [], backing
        while left > 0 and len(fields) < 6 and (not fields or rng.random() < 0.8):
            width = rng.randint(1, left)
            fields.append(f"u{backing}:{width}")
            left -= width
        return fields, 0, "bits"
    small = ["u8", "i8", "u16", "i16", "bool", "f32", "u32", "i32"]
    word = ["u64", "i64", "f64", "f32", "v2f32"]
    most = rng.choice([4, 8, 16, 16, 16, 24, 40, 100])
    fields: list[str] = []
    for _ in range(rng.choice([1, 1, 2, 2, 3, 4, 6])):
        earlier = [f"S{n}" for n in range(len(SHAPES)) if layout(f"S{n}")[0] <= most and SHAPES[n][0]]
        t = rng.choice([rng.choice(small), rng.choice(small), rng.choice(word), rng.choice(earlier),
                        rng.choice([*VECTORS, *(WIDE if wide else [])])])
        if rng.random() < 0.3:
            t = f"{t}*{rng.choice([1, 2, 3, 3, 4, 5, 7])}"
        if sum(layout(f)[0] for f in [*fields, t]) <= most:
            fields.append(t)
    if kind == "packed" and rng.random() < 0.3:
        left = rng.choice([8, 16, 32, 64])
        base = f"u{left}"
        while left > 0 and rng.random() < 0.8:
            width = rng.randint(1, left)
            fields.append(f"{base}:{width}")
            left -= width
    align = rng.choice([2, 8, 16, 16, 32, 64]) if kind == "aligned" else 0
    return fields or [rng.choice(small)], align, "packed" if kind == "packed" else ""


def coil_type(t: str) -> str:
    if held := array(t):
        return f"(array {coil_type(held[0])} {held[1]})"
    return f"(vec {VECTORS[t][0]} {VECTORS[t][1]})" if t in VECTORS else t


def spelled(t: str) -> str:
    return t if struct(t) else TYPES[t]


def declarations(wide: bool) -> tuple[str, str]:
    c, coil = [], []
    for v, (t, n) in VECTORS.items():
        c.append(f"typedef {TYPES[t]} {v} __attribute__((vector_size({n * int(t[1:]) // 8})));")
        made = f"(p/vector-splat [{coil_type(v)}] l0)"
        for k in range(1, n):
            made = f"(p/vector-insert {made} {k} l{k})"
        coil.append(f"(defn {v} [{' '.join(f'(l{k} {t})' for k in range(n))}] (-> {coil_type(v)}) {made})")
    if wide:
        c.append("#define WIDE(hi, lo) (((unsigned __int128)(uint64_t)(hi) << 64) | (uint64_t)(lo))")
        coil.append("(defn wide [(hi u64) (lo u64)] (-> u128) (| (<< (cast u128 hi) (: 64 u128)) (cast u128 lo)))")
        for t in WIDE:
            coil.append(f"(defn high-{t} [(v {t})] (-> u64) (cast u64 (>> v (: 64 {t}))))")
    for n, (fields, align, kind) in enumerate(SHAPES):
        attribute = f"__attribute__((aligned({align}))) " if align else "__attribute__((packed)) " if kind == "packed" else ""
        members = []
        for k, f in enumerate(fields):
            base, bits, width = f.partition(":")
            base, dims = base, ""
            while held := array(base):
                base, dims = held[0], f"{dims}[{held[1]}]"
            members.append(f"{spelled(base)} m{k}{dims}{bits}{width};")
        c.append(f"typedef struct {attribute}{{ {' '.join(members)} }} S{n};")
        said = f" :layout (layout/Layout::Align {align})" if align else " :layout (layout/Layout::Packed)" if kind == "packed" else ""
        if kind != "bits":
            coil.append(f"(defstruct S{n}{said} [" + " ".join([f"(m{k} {coil_type(f)})" for k, f in enumerate(fields) if ":" not in f]
                                                                + ([f"(own (array u8 {-(-sum(own) // 8)}))"] if (own := own_bits(f"S{n}")) else [])) + "])")
            start = 0
            for k, f in enumerate(fields):
                if ":" in f:
                    # A bit at a time: what is right is plain.
                    coil.append(f"(defn S{n}-m{k} [(v S{n})] (-> u64) (let [(mut r) (: 0 u64)] (for [i (range 0 {bits_of(f)})] "
                                f"(let [at (+ i {start}) b (cast u64 (get (.own v) (/ at 8)))] "
                                f"(set! r (| r (<< (& (>> b (cast u64 (% at 8))) 1) (cast u64 i)))))) r))")
                    start += bits_of(f)
            if own:
                word = " ".join(f"(<< (& b{k} {(1 << w) - 1}) {sum(own[:k])})" for k, w in enumerate(own))
                coil.append(f"(defn S{n}-own [{' '.join(f'(b{k} u64)' for k in range(len(own)))}] (-> (array u8 {-(-start // 8)})) "
                            f"(let [w (| (: 0 u64) {word})] [{' '.join(f'(cast u8 (>> w {at}))' for at in range(0, start, 8))}]))")
            continue
        backing = fields[0].split(":")[0]
        widths = [f.split(":")[1] for f in fields]
        coil.append(f"(defstruct S{n} :layout (layout/Layout::Bits) :backing {backing} [" + " ".join(f"(m{k} :bits {w})" for k, w in enumerate(widths)) + "])")
        coil.append(f"(defn S{n}-of [{' '.join(f'(b{k} u64)' for k in range(len(fields)))}] (-> S{n}) (let [(mut v) (zeroed S{n})] "
                    + " ".join(f"(p/bit-set! (cast (ptr S{n}) (mut v)) m{k} (cast u{w} b{k}))" for k, w in enumerate(widths)) + " v))")
        for k in range(len(fields)):
            coil.append(f"(defn S{n}-m{k} [(v S{n})] (-> u64) (let [(mut w) v] (cast u64 (p/bit-get (cast (ptr S{n}) (mut w)) m{k}))))")
    return "\n".join(c), "\n".join(coil)


# ---- values -----------------------------------------------------------------------


def bits_of(t: str) -> int:
    return int(t.split(":")[1]) if ":" in t else 1 if t == "bool" else int(t[1:])


def random_scalar(rng: random.Random, t: str) -> int:
    if t in FLOATS:
        return rng.randint(-(1 << (22 if t == "f32" else 50)), 1 << (22 if t == "f32" else 50))
    n = bits_of(t)
    v = rng.choice([rng.getrandbits(n), rng.getrandbits(n), rng.getrandbits(n), (1 << n) - 1, 1 << (n - 1), 0])
    return truncated(t, v)


def truncated(t: str, v: int) -> int:
    """V as an integer of type T."""
    n = bits_of(t)
    v &= (1 << n) - 1
    return v - (1 << n) if t[0] == "i" and v >> (n - 1) else v


def words(t: str, v: int) -> list[int]:
    """What a checksum has of a scalar."""
    return [(v >> 64) & WORD, v & WORD] if t in WIDE else [v & WORD]


def fold(h: int, ts: list[str], vs: list[int]) -> int:
    for t, v in zip(ts, vs):
        for w in words(t, v):
            h = (h * 31 + w) & WORD
    return h


def folded(t: str, vs: list[int]) -> int:
    return fold(0, scalars(t), vs)


def made(t: str, h: int) -> list[int]:
    """What a function that computed h gives as a result of this type: each scalar from h."""
    out = []
    for k, s in enumerate(scalars(t)):
        x = h >> (k % 40)
        out.append((x & 0x3FFFFF) - 0x200000 if s in FLOATS else truncated(s, x << 64 | h) if s in WIDE else truncated(s, x))
    return out


def c_scalar(t: str, v: int) -> str:
    if t in FLOATS:
        return f"({TYPES[t]})({v})"
    if t in WIDE:
        return f"({TYPES[t]})WIDE({(v >> 64) & WORD}ull, {v & WORD}ull)"
    return f"({TYPES[t.split(':')[0]]}){v & WORD}ull"


def coil_scalar(t: str, v: int) -> str:
    if t in FLOATS:
        return f"(: {v}.0 {t})"
    if t in WIDE:
        return f"(cast {t} (wide (: {(v >> 64) & WORD} u64) (: {v & WORD} u64)))"
    if t == "bool":
        return "true" if v else "false"
    return f"(: {v} {'u64' if ':' in t else t})"


def made_in_c(t: str, k: int) -> str:
    x = f"(h >> {k % 40})"
    if t in FLOATS:
        return f"({TYPES[t]})((int64_t)({x} & 0x3fffff) - 0x200000)"
    return f"({TYPES[t]})WIDE({x}, h)" if t in WIDE else f"(_Bool)({x} & 1)" if t == "bool" else f"({TYPES[t.split(':')[0]]}){x}"


def made_in_coil(t: str, k: int) -> str:
    x = f"(>> h {k % 40})"
    if t in FLOATS:
        return f"(cast {t} (- (cast i64 (& {x} 4194303)) 2097152))"
    if ":" in t:
        return f"(& {x} (: {(1 << bits_of(t)) - 1} u64))"
    return f"(cast {t} (wide {x} h))" if t in WIDE else f"(= (& {x} 1) 1)" if t == "bool" else f"(cast {t} {x})"


def whole_in_c(t: str, each: list[str]) -> str:
    """A value of type T whose scalars EACH spells, in order (and takes from the front of)."""
    if not aggregate(t):
        return each.pop(0)
    inner = "{" + ", ".join(whole_in_c(p, each) for p, _, _ in parts(t)) + "}"
    return inner if array(t) else f"({t}){inner}"


def whole_in_coil(t: str, each: list[str]) -> str:
    if not aggregate(t):
        return each.pop(0)
    values = [whole_in_coil(p, each) for p, _, _ in parts(t)]
    if array(t):
        return f"[{' '.join(values)}]"
    if t in VECTORS:
        return f"({t} {' '.join(values)})"
    if shape(t)[2] == "bits":
        return f"({t}-of {' '.join(values)})"
    plain = len(values) - len(own_bits(t))
    own = f" :own ({t}-own {' '.join(values[plain:])})" if own_bits(t) else ""
    return f"({t}{''.join(f' :m{k} {v}' for k, v in enumerate(values[:plain]))}{own})"


def in_c(t: str, vs: list[int]) -> str:
    return whole_in_c(t, [c_scalar(s, v) for s, v in zip(scalars(t), vs)])


def in_coil(t: str, vs: list[int]) -> str:
    return whole_in_coil(t, [coil_scalar(s, v) for s, v in zip(scalars(t), vs)])


def c_steps(t: str, place: str) -> str:
    out = []
    for s, p, _ in places(t, place, ""):
        out += [f"(uint64_t)({p} >> 64)", f"(uint64_t){p}"] if s in WIDE else [f"(uint64_t)(int64_t){p}" if s in FLOATS else f"(uint64_t){p}"]
    return " ".join(f"h = h * 31 + {w};" for w in out)


def coil_steps(t: str, place: str) -> str:
    out = []
    for s, _, p in places(t, "", place):
        out += ([f"(high-{s} {p})", f"(cast u64 {p})"] if s in WIDE else [f"(if {p} (: 1 u64) (: 0 u64))"] if s == "bool" else
                [p] if ":" in s else [f"(cast u64 (cast i64 {p}))"])
    return " ".join(f"(set! h (+ (* h 31) {w}))" for w in out)


# ---- calls ------------------------------------------------------------------------

# Every call between the two goes through one of these (x86-64, System V). They are on no
# stack of their own, as the arguments are where the callee looks for them: what they keep is
# in static storage, and no call here is inside another.
#
# guard_out, which Coil reaches C's function (in r11) through: is the stack aligned? What a
# callee need not keep is changed once it returns. guard_in, which C reaches Coil's function
# (guard_target) through: what a callee must keep is given known values, and checked.
GUARD = r"""
uint64_t guard_wrong, guard_return, guard_kept[6];
void *volatile guard_target;
void guard_in(void);
__asm__(".text\n"
"guard_out:\n"
"  lea 8(%rsp), %r10\n  test $15, %r10b\n  je 1f\n  incq guard_wrong(%rip)\n1:\n"
"  popq guard_return(%rip)\n  call *%r11\n"
"  mov $0x5a5a5a5a5a5a5a5a, %rcx\n  mov %rcx, %rsi\n  mov %rcx, %rdi\n  mov %rcx, %r8\n  mov %rcx, %r9\n  mov %rcx, %r10\n  mov %rcx, %r11\n"
"  movq %rcx, %xmm2\n  punpcklqdq %xmm2, %xmm2\n"
"  .irp r,3,4,5,6,7,8,9,10,11,12,13,14,15\n  movaps %xmm2, %xmm\\r\n  .endr\n"
"  jmp *guard_return(%rip)\n"
".globl guard_in\nguard_in:\n"
"  popq guard_return(%rip)\n"
"  mov %rbx, guard_kept(%rip)\n  mov %rbp, 8+guard_kept(%rip)\n  mov %r12, 16+guard_kept(%rip)\n"
"  mov %r13, 24+guard_kept(%rip)\n  mov %r14, 32+guard_kept(%rip)\n  mov %r15, 40+guard_kept(%rip)\n"
"  mov $0x1b1b1b1b1b1b1b1b, %rbx\n  lea 1(%rbx), %rbp\n  lea 2(%rbx), %r12\n  lea 3(%rbx), %r13\n  lea 4(%rbx), %r14\n  mov %rsp, %r15\n"
"  mov $0x5a5a5a5a5a5a5a5a, %r11\n  mov %r11, %r10\n"
"  call *guard_target(%rip)\n"
"  cmp %rsp, %r15\n  jne 2f\n"
"  lea -1(%rbp), %rcx\n  cmp %rcx, %rbx\n  jne 2f\n  lea -2(%r12), %rcx\n  cmp %rcx, %rbx\n  jne 2f\n"
"  lea -3(%r13), %rcx\n  cmp %rcx, %rbx\n  jne 2f\n  lea -4(%r14), %rcx\n  cmp %rcx, %rbx\n  jne 2f\n"
"  mov $0x1b1b1b1b1b1b1b1b, %rcx\n  cmp %rcx, %rbx\n  je 3f\n"
"2:\n  incq guard_wrong(%rip)\n3:\n"
"  mov guard_kept(%rip), %rbx\n  mov 8+guard_kept(%rip), %rbp\n  mov 16+guard_kept(%rip), %r12\n"
"  mov 24+guard_kept(%rip), %r13\n  mov 32+guard_kept(%rip), %r14\n  mov 40+guard_kept(%rip), %r15\n"
"  jmp *guard_return(%rip)\n");
#define GUARDED(name) __asm__(".text\n.globl " #name "\n" #name ":\n  lea " #name "_c(%rip), %r11\n  jmp guard_out\n");
#define THROUGH(type, f) (guard_target = (void *)(f), (type)guard_in)
"""
UNGUARDED = """
uint64_t guard_wrong;
#define THROUGH(type, f) (f)
"""
# What Coil's caller has alive over a call: words and floats made of a number C gives.
LIVE_WORDS, LIVE_FLOATS, LIVE_FROM = 7, 3, 3


def signature(rng: random.Random, mixed: bool, wide: bool, chosen: list[int]) -> list[str]:
    """Types in order: enough scalars first that where the registers end falls near a struct."""
    first = ["u64", "u64", "u64", "f64", "u32", "f32", "v2u64", "v4f32"]
    later = ["u64", "f64", "u32", "u8", "f32"]
    if mixed:
        first += ["f64", "i64", "i32"]
        later += ["i8", "i16", "u16", "i32", "bool", "v2f32"]
        if wide:
            first.append("i128")
            later += ["u128", "i128"]
    out = [rng.choice(first) for _ in range(rng.randrange(0, 18 if mixed and rng.random() < 0.2 else 10))]
    for _ in range(rng.randrange(1, 5)):
        out.append(f"S{rng.choice(chosen)}")
        out += [rng.choice(later) for _ in range(rng.randrange(0, 4))]
    return out


def promoted(t: str) -> str:
    """What C reads an unnamed argument of this type as."""
    if t == "f32":
        return "double"
    return "int" if t in ("bool", "u8", "u16", "i8", "i16") else spelled(t)


def program(rng: random.Random, cases: list[tuple[list[str], str]], wide: bool, guarded: bool, cross: bool = False) -> tuple[str, str, list[int], list[str]]:
    """The C file, the Coil file, what each call must give, and what each call is."""
    c_types, coil_types = declarations(wide)
    c = ["#include <stdint.h>", "#include <stdarg.h>", c_types, GUARD if guarded else UNGUARDED,
         "#ifdef __arm__\n#define PLACED(t) (sizeof(t) > 64 && _Alignof(t) > 8 ? 8 : _Alignof(t))\n#else\n#define PLACED(t) _Alignof(t)\n#endif",
         # The asm hides from the compiler that the address is of something aligned.
         'static uint64_t misplaced(const void *at, uint64_t align) { __asm__("" : "+r"(at)); return (uintptr_t)at % align; }',
         # A callee's copy of an argument is its own to write over.
         'static void written_over(void *at, uint64_t n) { for (uint64_t i = 0; i < n; i++) ((volatile unsigned char *)at)[i] = 0xa5; }',
         f"uint64_t live_from(void) {{ return {LIVE_FROM}; }}",
         "uint64_t wrong_so_far(void) { return guard_wrong; }"]
    external = "(extern {} :cc (cc/NativeCc::C) [{}] (-> {}))"
    coil = ["(module abi_shapes)", '(import "coil.cc" :as cc)', '(import "coil.layout" :as layout)', '(import "coil.primitive" :as p)', coil_types,
            external.format("live_from", "", "u64"), external.format("wrong_so_far", "", "u64")]
    exports, calls, want, said = [], [], [], []
    for t in [f"S{n}" for n in range(len(SHAPES))] + [*VECTORS, *(WIDE if wide else [])]:
        c.append(f"static uint64_t fold{t}({spelled(t)} r) {{ uint64_t h = 0; {c_steps(t, 'r')} return h; }}")
        coil.append(f"(defn fold{t} [(r {coil_type(t)})] (-> u64) (let [(mut h) (: 0 u64)] {coil_steps(t, 'r')} h))")
        if struct(t) and not cross:
            c.append(f"uint64_t layout{t}(void) {{ return sizeof({t}) * 1000 + _Alignof({t}); }}")
            coil.append(external.format(f"layout{t}", "", "u64"))
            size, align = layout(t)
            calls += [f"(layout{t})", f"(cast u64 (+ (* (p/sizeof {t}) 1000) (p/alignof {t})))"]
            want += [size * 1000 + align] * 2
            said += [f"{who}'s size and alignment of {t} {shape(t)}" for who in ("C", "Coil")]
    live = [(LIVE_FROM * (2 * k + 3)) for k in range(LIVE_WORDS)] + [LIVE_FROM + k for k in range(LIVE_FLOATS)]
    lives = " ".join([f"w{k} (* s {2 * k + 3})" for k in range(LIVE_WORDS)] + [f"x{k} (cast f64 (+ s {k}))" for k in range(LIVE_FLOATS)])
    lived = " ".join([f"(set! h (+ (* h 31) w{k}))" for k in range(LIVE_WORDS)] + [f"(set! h (+ (* h 31) (cast u64 x{k})))" for k in range(LIVE_FLOATS)])

    def coil_calls(name: str, callee: str, args: list[tuple[str, list[int]]], result: str, gives: int, what: str, bound: bool) -> None:
        """Coil's caller NAME of CALLEE. BOUND: its arguments are its locals, which it reads after."""
        whole = result in WIDE or aggregate(result)
        given = [in_coil(t, vs) for t, vs in args]
        kept = [i for i, (t, _) in enumerate(args) if bound and aggregate(t)]
        for i in kept:
            given[i] = f"v{i}"
        locals_ = " ".join(f"v{i} {in_coil(*args[i])}" for i in kept)
        call = f"({callee} {' '.join(given)})"
        coil.append(f"(defn {name} [] (-> u64) (let [s (live_from) {lives} {locals_} (mut h) {f'(fold{result} {call})' if whole else call}] "
                    f"{' '.join(f'(set! h (+ (* h 31) (fold{args[i][0]} v{i})))' for i in kept)} {lived} h))")
        for i in kept:
            gives = (gives * 31 + folded(*args[i])) & WORD
        for v in live:
            gives = (gives * 31 + v) & WORD
        calls.append(f"({name})")
        want.append(gives)
        said.append(what)

    for n, (types, result) in enumerate(cases):
        params = ", ".join(f"{spelled(t)} a{i}" for i, t in enumerate(types)) or "void"
        args = [(t, [random_scalar(rng, s) for s in scalars(t)]) for t in types]
        total = 0
        for t, vs in args:
            total = fold(total, scalars(t), vs)
        whole = result in WIDE or aggregate(result)
        given = folded(result, made(result, total)) if whole else total
        results = scalars(result)
        signature_text = f"{' '.join(types)} -> {result}"
        # A struct is where its alignment says, wherever it was passed; but clang for 32-bit ARM
        # leaves one of more than 64 bytes among the arguments, which are aligned to 8.
        misplaced = " ".join(f"h += misplaced(&a{i}, PLACED({t}));" for i, t in enumerate(types) if struct(t) and shape(t)[0])
        spoiled = " ".join(f"written_over(&a{i}, sizeof a{i});" for i, t in enumerate(types) if struct(t))
        steps = " ".join(c_steps(t, f"a{i}") for i, t in enumerate(types))
        done = f"return {whole_in_c(result, [made_in_c(s, k) for k, s in enumerate(results)])};" if whole else "return h;"
        coil_params = " ".join(map(coil_type, types))
        pointer = f"(fnptr (cc/NativeCc::C) [{coil_params}] {coil_type(result)})"
        # Coil calls C, by name or through a pointer.
        name = f"take{n}"
        c.append(f"{spelled(result)} {name}{'_c' if guarded else ''}({params}) {{ uint64_t h = 0; {misplaced} {steps} {spoiled} {done} }}")
        if guarded:
            c.append(f"GUARDED({name})\n{spelled(result)} {name}({params});")
        how, callee = "", name
        if n % 3 == 2:
            how, callee = " through a pointer", f"(p/call-ptr (cast {pointer} (at{n})))"
            c.append(f"void *at{n}(void) {{ return (void *){name}; }}")
            coil.append(external.format(f"at{n}", "", "(ptr i8)"))
            callee = f"call-ptr (cast {pointer} (at{n}))"
        else:
            coil.append(external.format(name, coil_params, coil_type(result)))
        coil_calls(f"call{n}", callee, args, result, given, f"Coil calls C{how}: {signature_text}", n % 2 == 0)
        # C calls Coil, through a pointer or by the function's C symbol.
        steps = " ".join(coil_steps(t, f"a{i}") for i, t in enumerate(types))
        done = whole_in_coil(result, [made_in_coil(s, k) for k, s in enumerate(results)]) if whole else "h"
        # One of Coil's own convention is reached through an entry that takes what C gives; one
        # that is not to be inlined there is called from it.
        own = ":cc (cc/NativeCc::C)" if n % 2 else ":inline (Never)" if n % 4 else ""
        coil.append(f"(defn taken{n} {own} [{' '.join(f'(a{i} {coil_type(t)})' for i, t in enumerate(types))}] (-> {coil_type(result)}) "
                    f"(let [(mut h) (: 0 u64)] {steps} {done}))")
        ways = ["by its symbol", "through a pointer", "by an address", "by an address a local held", "by an address a static held",
                "by an address a function gave", "by a function literal's address"]
        way = ways[n % len(ways)]
        if way == "by its symbol" and any(t in VECTORS for t in [*types, result]):
            way = "through a pointer"
        call = f"THROUGH({spelled(result)} (*)({params}), {'exported%d' % n if way == 'by its symbol' else 'f'})({', '.join(in_c(t, vs) for t, vs in args)})"
        takes = f"{spelled(result)} (*f)({params})"
        typed = f"(cast {pointer} (fnptr-of taken{n}))"
        address = f"(cast (ptr i8) {typed})"
        if way == "by its symbol":
            c.append(f"{spelled(result)} exported{n}({params});")
            exports.append(f'[taken{n} :as "exported{n}"]')
            takes, given_to_c, coil_takes = "void", "", ""
        elif way == "through a pointer":
            given_to_c, coil_takes = f"(fnptr-of taken{n})", pointer
        else:
            coil_takes = "(ptr i8)"
            if way == "by an address":
                given_to_c = address
            elif way == "by an address a local held":
                given_to_c = f"(let [f {typed}] (cast (ptr i8) (cast i64 (cast (ptr i8) f))))"
            elif way == "by an address a static held":
                coil.append(f"(def held{n} (p/alloc-static (ptr i8) {address}))")
                given_to_c = f"(p/load held{n})"
            elif way == "by an address a function gave":
                coil.append(f"(defn address{n} [] (-> (ptr i8)) (let [f {typed}] (cast (ptr i8) f)))")
                given_to_c = f"(address{n})"
            else:
                names = " ".join(f"a{i}" for i in range(len(types)))
                given_to_c = f"(cast (ptr i8) (: (fn [{names}] (taken{n} {names})) {pointer}))"
        c.append(f"uint64_t give{n}({takes}) {{ return {f'fold{result}({call})' if whole else call}; }}")
        coil.append(external.format(f"give{n}", coil_takes, "u64"))
        calls.append(f"(give{n} {given_to_c})")
        want.append(given)
        said.append(f"C calls Coil {way}: {signature_text}")
        # A C function of any number of arguments: those after the last it names are unnamed.
        named = rng.randrange(0, min(4, len(args) + 1))
        # A struct of nothing is no argument at all, which va_arg has no way to say.
        rest = [(t, vs) for t, vs in args[named:] if not struct(t) or shape(t)[0]]
        reads = " ".join(f"{{ {promoted(t)} r = va_arg(ap, {promoted(t)}); {c_steps(t, 'r')} }}" for t, _ in rest)
        fixed = "".join(f"{spelled(t)} a{i}, " for i, (t, _) in enumerate(args[:named]))
        steps = " ".join(c_steps(t, f"a{i}") for i, (t, _) in enumerate(args[:named]))
        name = f"vary{n}"
        c.append(f"uint64_t {name}{'_c' if guarded else ''}({fixed}uint64_t h, ...) {{ {steps} va_list ap; va_start(ap, h); {reads} va_end(ap); return h; }}")
        if guarded:
            c.append(f"GUARDED({name})")
        coil.append(external.format(name, " ".join([*(coil_type(t) for t, _ in args[:named]), "u64", "..."]), "u64"))
        h = 7
        for t, vs in [*args[:named], *rest]:
            h = fold(h, scalars(t), vs)
        coil_calls(f"varied{n}", name, [*args[:named], ("u64", [7]), *rest], "u64", h,
                   f"Coil calls C, {' '.join(t for t, _ in args[:named]) or 'nothing'} named, unnamed: {' '.join(t for t, _ in rest)}", n % 2 == 1)
    calls.append("(wrong_so_far)")
    want.append(0)
    said.append("calls with the stack out of line, or that lost a register a callee keeps")
    if cross:
        coil.append("(extern check_result :cc (cc/NativeCc::C) [i32 u64 u64] (-> void))")
    for n in range(0, len(calls), 20):
        steps = [f"(check_result (: {i} i32) {calls[i]} (: {want[i]} u64))" if cross else f'(println "{{}}" {calls[i]})'
                 for i in range(n, min(n + 20, len(calls)))]
        coil.append(f"(defn part{n // 20} [] (-> void) " + " ".join(steps) + " (do))")
    entry = "check-shapes" if cross else "main"
    coil.append(f"(defn {entry} [] (-> i64) {' '.join(f'(part{k})' for k in range((len(calls) + 19) // 20))} 0)")
    if cross:
        exports.append('[check-shapes :as "check_shapes"]')
    if exports:
        coil.append(f"(export-c {' '.join(exports)})")
    return "\n".join(c) + "\n", "\n".join(coil) + "\n", want, said


def is_clang(cc: str, target: str) -> bool:
    return bool(target) or "clang" in subprocess.run([cc, "--version"], capture_output=True, text=True, check=True).stdout


def one_round(args: argparse.Namespace, seed: int, cc: str, c_level: str, fixed: int) -> int:
    """How many builds of the program of SEED were wrong."""
    rng = random.Random(seed)
    target = args.target or ""
    wasm = target.startswith("wasm")
    machine = target.split("-")[0] or platform.machine()
    wide = not wasm and not args.cross
    guarded = machine == "x86_64" and "windows" not in target and not args.cross and (bool(target) or sys.platform == "linux")
    guarded = guarded and "apple" not in target
    del SHAPES[fixed:]
    extra = args.shapes if args.shapes is not None else 0 if target else 16
    if extra:
        SHAPES.extend(NATIVE_SHAPES if wide else [])
        for bits, before in HELD_BITS if wide else []:
            SHAPES.append((bits, 0, "bits"))
            SHAPES.append(([before, f"S{len(SHAPES) - 1}"], 0, "packed"))
        for _ in range(extra):
            SHAPES.append(random_shape(rng, wide))
    every = list(range(len(SHAPES)))
    # Coil passes structs as the platform's C compiler does. Where gcc and clang differ, this is
    # no test of it with the other one.
    if machine == "x86_64" and "windows" not in target and "apple" not in target and sys.platform != "darwin" and is_clang(cc, target):
        differ = [n for n in every if compilers_differ(f"S{n}")]
        every = [n for n in every if n not in differ]
        known = [n for n in differ if n < fixed + len(NATIVE_SHAPES) + 2 * len(HELD_BITS)]
        print(f"left out with {cc}: {len(differ)} of {len(SHAPES)} structs, which gcc passes in registers and clang in memory: "
              + ", ".join(f"S{n} {shape(f'S{n}')[0]}" for n in differ), flush=True)
        if extra and wide and len(known) != HELD_DIFFER:
            raise SystemExit(f"{len(known)} of the structs always tried are left out, not {HELD_DIFFER}")
    # Random structs as often as the fixed ones, however few they are.
    chosen = every + [n for n in every if n >= fixed] * 2
    results = ["u64", "S", "S", "S", "v2u64", "v4f32", *(["i128"] if wide and extra else [])]
    cases = [(signature(rng, bool(extra), wide, chosen), rng.choice(results)) for _ in range(args.count)]
    cases = [(types, f"S{rng.choice(chosen)}" if result == "S" else result) for types, result in cases]
    if target:
        # Exercise every vector size and each record as both parameter
        # and result, independent of the seed and the number of random cases.
        cases = [([t], t) for t in [*VECTORS, *(f"S{n}" for n in every)]] + cases
    elif extra:
        cases = [([f"S{n}"], f"S{n}") for n in every if n >= fixed] + cases
    if wide and extra:
        # A struct copied to the stack, where the arguments of a call made last would go.
        copied = [f"S{n}" for n in range(fixed) if layout(f"S{n}")[0] > 16][:3]
        cases = [(["u64"] * 8 + [t] * n, "u64") for t in copied for n in (1, 3)] + cases
        # A struct of one word aligned to 16 takes 16 bytes of the stack, once the registers are gone.
        for t, left in (("u64", 6), ("f64", 8)):
            one = f"S{SHAPES.index(([t], 16, ''))}"
            cases = [([t] * n + [one] * many + [t, "u8"], "u64") for n in (left - 1, left, left + 1) for many in (1, 2)] + cases
    c, coil, want, said = program(rng, cases, wide, guarded, args.cross)
    with tempfile.TemporaryDirectory(prefix="coil-abi-shapes-") as tmp:
        work = Path(args.keep or tmp).resolve()
        work.mkdir(parents=True, exist_ok=True)
        (work / "shapes.c").write_text(c)
        (work / "shapes.coil").write_text(coil)
        if args.cross:
            return sum(abi_cross.check(work, args.target, args.compiler, backend, said)
                       for backend in args.backend or ["auto"])
        c_target = ["-target", target] if target else []
        if wasm:
            bindir = subprocess.check_output([os.getenv("LLVM_CONFIG", "llvm-config"), "--bindir"], text=True).strip()
            clang = Path(bindir) / "clang"
            cc = str(clang) if clang.is_file() else "clang"
            c_target += ["-ffreestanding", "-msimd128"]
        subprocess.run([cc, *c_target, c_level, "-w", "-Wno-psabi", "-c", "shapes.c", "-o", "shapes.o"], cwd=work, check=True)
        levels = args.level or ["-O0", "-O0 --no-debug", "--release"]
        backends = args.backend or (["wasm", "llvm"] if wasm else ["llvm"] if target else ["native", "llvm"])
        builds = [(backend, level) for backend in backends for level in levels]
        if not args.backend and not target:
            builds.append((None, "-O1"))
        return sum(not built(args, work, backend, level, want, said, wasm, f"seed {seed} {cc} {c_level}") for backend, level in builds)


def built(args: argparse.Namespace, work: Path, backend: str | None, level: str, want: list[int], said: list[str], wasm: bool, against: str) -> bool:
    """Whether the program in WORK, built so, says what it must."""
    label = f"{backend or 'default'} {level}, {against}"
    exe = work / "shapes"
    exe.unlink(missing_ok=True)
    build = subprocess.run([args.compiler, "build", "shapes.coil", "--no-safety", *level.split(), *(["--backend", backend] if backend else []),
                            *(["--target", args.target] if args.target else []),
                            "--link-flag", str(work / "shapes.o"), "-o", str(exe)], cwd=work, capture_output=True, text=True)
    if build.returncode != 0 or not exe.exists():
        print(f"FAIL {label}: did not build\n{(build.stdout + build.stderr)[-2000:]}")
        return False
    runner = []
    if wasm:
        subprocess.run(["wasm-tools", "validate", exe], check=True)
        runner = ["node", str(Path(__file__).resolve().parents[2] / "src/tooling/wasm-host/run-standalone.mjs")]
    ran = subprocess.run([*runner, str(exe)], capture_output=True, text=True, timeout=120)
    got = ran.stdout.split()
    wrong = [k for k, w in enumerate(want) if k >= len(got) or got[k] != str(w)]
    if ran.returncode == 0 and not wrong:
        print(f"ok   {label}: {len(want)} checks", flush=True)
        return True
    print(f"FAIL {label}: exit {ran.returncode}, {len(wrong)} of {len(want)} wrong")
    if ran.stderr:
        print(ran.stderr[-2000:])
    named = set()
    for k in wrong[:6]:
        print(f"  {said[k]}: gave {got[k] if k < len(got) else 'nothing'}, not {want[k]}")
        named |= {t for t in said[k].replace("*", " ").split() if t[0] == "S" and t[1:].isdigit()}
    for t in sorted(named, key=lambda t: int(t[1:])):
        print(f"    {t}: {shape(t)}", flush=True)
    return False


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--compiler", default=os.environ.get("COIL") or shutil.which("coil") or "coil")
    parser.add_argument("--count", type=int, default=300, help="random signatures in each program")
    parser.add_argument("--shapes", type=int, help="random structs in each program")
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--rounds", type=int, default=1)
    parser.add_argument("--target")
    parser.add_argument("--backend", action="append")
    parser.add_argument("--level", action="append", help="a level Coil builds at")
    parser.add_argument("--cc", action="append")
    parser.add_argument("--c-level", action="append")
    parser.add_argument("--cross", action="store_true")
    parser.add_argument("--keep", help="write the program here, and leave it")
    args = parser.parse_args()
    if args.cross and args.target not in abi_cross.TARGETS:
        parser.error(f"--cross requires --target with one of {abi_cross.TARGETS}")
    if Path(args.compiler).is_file():
        args.compiler = str(Path(args.compiler).resolve())
    compilers = args.cc or [os.environ.get("CC", "cc")]
    pairs = [(cc, level) for level in args.c_level or ["-O1"] for cc in compilers]
    fixed = len(SHAPES)
    failures = sum(one_round(args, args.seed + k, *pairs[k % len(pairs)], fixed) for k in range(args.rounds))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
