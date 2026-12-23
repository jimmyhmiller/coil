#!/usr/bin/env python3
"""Records a C header declares, bound by cimport and passed to C and from it: a differential
fuzzer in which the C compiler says what every record is.

Makes a header of random records: structs and unions, nested and anonymous, packed and
over-aligned, with padding at any depth, arrays, and bitfields: named, unnamed, of no bits, of
enums and _Bool. For each, C gives one by value, is given it back, and calls a Coil function
that takes and gives it, each among arguments that use up a random number of registers. Coil's
size, alignment and fields must be C's, and a few bitfields must be where a :bits probe says.

A record Coil cannot pass as C does must be refused: cimport leaves its functions out and says
why. Those are left out here too, and counted; a fixed list of records says which must be.

Usage: cimport-records.py [--compiler COIL] [--records N] [--seed N] [--rounds N]
                          [--target TRIPLE [--cross]] [--backend B]... [--level FLAG]... [--cc CC]

The targets and how they run are c-abi-shapes.py's.
"""
from __future__ import annotations

import argparse
import importlib.util
import os
import platform
import random
import re
import shutil
import subprocess
import sys
import tempfile
from dataclasses import dataclass, field
from pathlib import Path

import abi_cross

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("c_abi_shapes", HERE / "c-abi-shapes.py")
shapes = importlib.util.module_from_spec(spec)
sys.modules["c_abi_shapes"] = shapes
spec.loader.exec_module(shapes)

# C's integer types: how many bits, and whether signed. No long: its size is the target's.
INTS = {"signed char": (8, True), "unsigned char": (8, False), "short": (16, True), "unsigned short": (16, False),
        "int": (32, True), "unsigned": (32, False), "long long": (64, True), "unsigned long long": (64, False)}
UNNAMED = ["int", "signed char", "long long", "short"]
COIL = {"long long": "i64", "double": "f64", "signed char": "i8"}


@dataclass
class Leaf:
    """A scalar in a record: how C reaches it, what it is given, and what it is."""
    path: str
    value: str
    real: bool = False
    bits: bool = False


@dataclass
class Record:
    name: str
    text: str
    leaves: list[Leaf]
    before: list[str] = field(default_factory=list)


# Records whose class turns on something their named fields do not show: always tried. What
# they are, the members checked, and where cimport must refuse to pass them: with sysv (gcc
# on x86-64), mac (clang on x86-64 macOS), wasm, or aapcs (arm64, but Apple's).
FIXED = [
    # Floats with padding at some depth are no homogeneous aggregate, and with an unnamed bitfield neither.
    ("struct { struct { float x; } __attribute__((aligned(8))) a; float b; }", ["a.x", "b"], ""),
    ("union { float v[2]; struct { float x; } __attribute__((aligned(8))) i; }", ["v[0]", "v[1]"], ""),
    ("struct { struct { float x; int : 0; float y; } a; float z; }", ["a.x", "a.y", "z"], ""),
    ("struct { float x; int : 5; }", ["x"], ""),
    ("struct { double x; float y; int : 5; }", ["x", "y"], "mac"),
    ("struct { double x; long long : 40; }", ["x"], "mac"),
    ("struct { long long : 40; double x; }", ["x"], "mac"),
    ("union { float f; int : 32; }", ["f"], ""),
    ("struct { union { double d; int : 8; }; }", ["d"], ""),
    ("struct { union { double d; int : 0; }; float after; }", ["d", "after"], "sysv"),
    # A bitfield of an enum has the enum's sign, which Microsoft's C has as an int's.
    ("struct { enum few a : 2; volatile enum few b : 2; int c : 28; }", ["a", "b", "c"], ""),
    # One bitfield, of a type as large as the record and smaller than it.
    ("struct { int a : 5; }", ["a"], ""),
    ("struct { unsigned char a : 5; }", ["a"], ""),
    ("struct { int a : 5, : 3; }", ["a"], ""),
    ("struct { int a : 5, b : 3; }", ["a", "b"], ""),
    ("struct __attribute__((packed)) { int a : 12; }", ["a"], ""),
    ("struct { struct { int a : 9; }; }", ["a"], ""),
    ("struct __attribute__((packed)) { int a : 5; }", ["a"], "wasm"),
    # A bitfield whose name comes twice, once in a member with a name.
    ("struct { struct { unsigned a : 7; int b : 6; } in; unsigned a : 3; int b : 9; }", ["in.a", "in.b", "a", "b"], ""),
    ("struct { long long pad; struct { unsigned a : 3; int b : 9; }; }", ["pad", "a", "b"], ""),
    # Names cimport would choose for its own fields.
    ("struct { unsigned a : 3; signed char _bits0; int : 9; unsigned b : 4; short _unused3; }", ["a", "_bits0", "b", "_unused3"], ""),
    ("struct { unsigned _unused3 : 3; unsigned : 4; unsigned b : 5; }", ["_unused3", "b"], ""),
    # Anonymous records that a packed one puts out of place.
    ("struct __attribute__((packed)) { float f; struct { long long a; }; }", ["f", "a"], "mac"),
    ("struct __attribute__((packed)) { short f; struct { signed char a : 3; int b : 20; }; }", ["f", "a", "b"], "mac"),
    ("struct __attribute__((packed)) { signed char f; struct { int b : 16; }; }", ["f", "b"], "sysv mac"),
    # To gcc a bitfield in a union is the integer that holds it, which these put out of place.
    ("struct __attribute__((packed)) { short f; union { long long b : 29; }; }", ["f", "b"], "sysv mac"),
    ("struct __attribute__((packed)) { short f; struct { union { int b : 20; } u; } in; }", ["f", "in.u.b"], "sysv wasm"),
    ("struct { struct __attribute__((packed)) { union { int b : 9; }; signed char c; } two[2]; }", ["two[0].b", "two[1].c"], "sysv mac"),
    # A bitfield as wide as an integer, in a record of bitfields a packed one holds out of
    # place, puts it in memory, as Coil sees; bits C has nothing in are no integer.
    ("struct __attribute__((packed)) { signed char f; struct { unsigned a : 3, b : 13; int c : 16; } in; }", ["f", "in.a", "in.b", "in.c"], ""),
    ("struct __attribute__((packed)) { signed char f; struct { unsigned long long a : 3, b : 13; int : 0; int c : 9; } in; }", ["f", "in.a", "in.b", "in.c"], ""),
    # One that is out of place in a record is so in what holds that, wherever.
    ("struct { struct __attribute__((packed)) { short f; union { long long b : 29; }; } in; }", ["in.f", "in.b"], "sysv mac"),
    ("struct { struct __attribute__((packed)) { float f; struct { long long a; }; } in; }", ["in.f", "in.a"], "mac"),
    # AAPCS64 starts a record at an even register for what is in it, not for what it says itself.
    ("struct { float x __attribute__((aligned(16))); }", ["x"], "aapcs"),
    ("struct { long long x __attribute__((aligned(16))); long long y; }", ["x", "y"], "aapcs"),
    ("struct __attribute__((aligned(16))) { long long x; long long y; }", ["x", "y"], ""),
    ("struct { struct { long long x; } __attribute__((aligned(16))) in; }", ["in.x"], ""),
    ("struct __attribute__((packed)) { struct { long long x; } __attribute__((aligned(16))) in; }", ["in.x"], ""),
    ("struct { struct { double x; } __attribute__((aligned(16))) a; }", ["a.x"], ""),
    ("struct __attribute__((packed, aligned(16))) { struct { long long x; } __attribute__((aligned(16))) in; }", ["in.x"], "aapcs"),
]


class Maker:
    """Random records, each of which may hold those before it."""

    def __init__(self, rng: random.Random) -> None:
        self.rng = rng
        self.records: list[Record] = []
        self.names = 0

    def fresh(self) -> str:
        self.names += 1
        return f"f{self.names}"

    def whole(self, bits: int, signed: bool) -> str:
        low = -(1 << (bits - 1)) if signed else 0
        high = low + (1 << bits) - 1
        v = self.rng.choice([low, high, self.rng.randint(low, high)])
        if v == -(1 << 63):
            return "(-9223372036854775807LL-1)"
        return f"{v}{'ULL' if v >> 63 > 0 else 'LL'}"

    def real(self) -> str:
        return repr(self.rng.randrange(1, 999) / 4.0)

    def add(self, text: str, leaves: list[Leaf]) -> None:
        kinds = [self.rng.choice(list(COIL)) for _ in range(self.rng.choice([0, 1, 3, 5, 6, 7, 8, 11]))]
        self.records.append(Record(f"R{len(self.records)}", text, leaves, kinds))

    def fixed(self, text: str, paths: list[str]) -> None:
        leaves = []
        for path in paths:
            last = re.split(r"\.", path)[-1].split("[")[0]
            found = re.findall(rf"(\w+)(?: \w+ : \d+,)* {last}(?:\[\d\])?( : \d+)?(?: __attribute__\(\(aligned\(16\)\)\))?[;,]", text)
            real = found[-1][0] in ("float", "double")
            leaves.append(Leaf(path, self.real() if real else str(self.rng.randrange(0, 4)), real, bool(found[-1][1])))
        self.add(text, leaves)

    def member(self, depth: int, union: bool, floats: str | None, only_bits: bool) -> tuple[str, list[Leaf]]:
        rng = self.rng
        kinds, weights = zip(*({"real": 8, "aligned": 2, "record": 2, "nested": 3, "none": 1, "unnamed": 1} if floats else
                               {"bits": 8, "none": 1, "unnamed": 2} if only_bits else
                               {"bits": 10, "none": 1, "unnamed": 2, "whole": 7, "aligned": 1, "real": 5, "record": 3, "nested": 6}).items())
        kind = rng.choices(kinds, weights)[0]
        if kind == "record" and not self.records or kind == "nested" and depth == 2 or kind == "none" and union and rng.random() < 0.7:
            kind = "real" if floats else "bits"
        name = self.fresh()
        if kind == "bits":
            t = rng.choice([*INTS, "_Bool", "enum few", "enum below"])
            most, signed = INTS.get(t, (32, t == "enum below"))
            n = 1 if t == "_Bool" else rng.randint(1 if t in INTS else 3, most)
            return f"{t} {name} : {n};", [Leaf(name, self.whole(n, signed), bits=True)]
        if kind == "none":
            return f"{rng.choice(UNNAMED)} : 0;", []
        if kind == "unnamed":
            t = rng.choice(UNNAMED)
            return f"{t} : {rng.randint(1, INTS[t][0])};", []
        if kind == "record":
            r = rng.choice(self.records)
            return f"{r.name} {name};", [Leaf(f"{name}.{l.path}", l.value, l.real, l.bits) for l in r.leaves]
        if kind == "nested":
            inner = rng.random() < 0.5
            text, leaves = self.body(depth + 1, inner, floats)
            packed = "__attribute__((packed)) " if rng.random() < 0.15 else ""
            text = f"{'union' if inner else 'struct'} {packed}{{ {text} }}"
            if rng.random() < 0.6:
                return f"{text};", leaves
            return f"{text} {name};", [Leaf(f"{name}.{l.path}", l.value, l.real, l.bits) for l in leaves]
        real = bool(floats) or kind == "real"
        t = floats or (rng.choice(["float", "float", "double"]) if real else rng.choice(list(INTS)))
        value = self.real if real else lambda: self.whole(*INTS[t])
        align = f" __attribute__((aligned({rng.choice([1, 2, 4, 8, 16])})))" if kind == "aligned" else ""
        if rng.random() < 0.25:
            n = rng.randint(1, 3)
            return f"{t} {name}[{n}]{align};", [Leaf(f"{name}[{k}]", value(), real) for k in range(n)]
        return f"{t} {name}{align};", [Leaf(name, value(), real)]

    def body(self, depth: int, union: bool, floats: str | None) -> tuple[str, list[Leaf]]:
        only_bits = depth == 0 and not union and not floats and self.rng.random() < 0.4
        made = [self.member(depth, union, floats, only_bits) for _ in range(self.rng.choice([1, 2, 2, 3, 3, 4, 5]))]
        if not any(leaves for _, leaves in made):
            name = self.fresh()
            made.append((f"int {name} : 7;", [Leaf(name, self.whole(7, True), bits=True)]))
        text = " ".join(t for t, _ in made)
        # Of a union, one member is what C sets.
        return text, self.rng.choice([l for _, l in made if l]) if union else [x for _, l in made for x in l]

    def record(self) -> None:
        rng = self.rng
        union = rng.random() < 0.25
        text, leaves = self.body(0, union, rng.choice(["float", "double"]) if rng.random() < 0.3 else None)
        attribute = rng.choice([""] * 5 + ["__attribute__((packed)) "] * 2 + ["__attribute__((aligned(16))) ", "__attribute__((packed, aligned(4))) "])
        self.add(f"{'union' if union else 'struct'} {attribute}{{ {text} }}", leaves)


def values(kinds: list[str], coil: bool) -> list[str]:
    return [f"(: {k + 1}{'.0' if t == 'double' else ''} {COIL[t]})" if coil else str(k + 1) for k, t in enumerate(kinds)]


def c_files(records: list[Record], cross: bool) -> tuple[str, str]:
    """The header, and the C file: what C gives, what it wants back, and what it sees in each."""
    h = ["enum few { FEW_A, FEW_B = 5 };", "enum below { BELOW = -1, ABOVE = 1 };"]
    c = ['#include "shapes.h"', "#include <stddef.h>", "void *memset(void *, int, size_t);",
         # What is on the stack where a call left it is no zero.
         "static void smash(void) { volatile unsigned char b[600]; for (int i = 0; i < 600; i++) b[i] = 0x5a; }"]
    for r in records:
        n = r.name
        params = ", ".join(f"{t} p{k}" for k, t in enumerate(r.before))
        lead = params + ", " if params else ""
        rest = f"signed char z1, short z2, double z3, {n} r2, long long z4"
        h += [f"typedef {r.text} {n};",
              f"{n} give_{n}({params or 'void'});", f"long long same_{n}({lead}{n} r, {rest});", f"long long layout_{n}(void);",
              f"long long back_{n}({n} (*f)({lead}{n} r, {rest}));", f"long long seen_{n}(int which);",
              f"long long place_{n}(int which);"]
        equal = " && ".join(f"a.{l.path} == b.{l.path}" for l in r.leaves)
        given = " && ".join([f"p{k} == {k + 1}" for k in range(len(r.before))] + ["z1 == -3 && z2 == -4 && z3 == 5.5 && z4 == 77"])
        c += [f"static {n} of_{n}(void) {{ {n} x; memset(&x, 0, sizeof x); {' '.join(f'x.{l.path} = {l.value};' for l in r.leaves)} return x; }}",
              f"static int equal_{n}({n} a, {n} b) {{ return {equal}; }}",
              f"{n} give_{n}({params or 'void'}) {{ smash(); return of_{n}(); }}",
              f"long long same_{n}({lead}{n} r, {rest}) {{ smash(); return ({given} ? 0 : 1) + (equal_{n}(r, of_{n}()) ? 0 : 2) + (equal_{n}(r2, of_{n}()) ? 0 : 4); }}",
              f"long long layout_{n}(void) {{ return sizeof({n}) * 1000 + _Alignof({n}); }}",
              f"long long back_{n}({n} (*f)({lead}{n} r, {rest})) {{ return equal_{n}(f({', '.join([*values(r.before, False), f'of_{n}()', '-3', '-4', '5.5', f'of_{n}()', '77'])}), of_{n}()) ? 0 : 1; }}",
              f"long long seen_{n}(int which) {{ {n} x = of_{n}(); switch (which) {{ "
              + " ".join(f"case {k}: return (long long)(x.{l.path}{' * 4' if l.real else ''});" for k, l in enumerate(r.leaves)) + " } return 0; }",
              # Where a bitfield is: the first bit set when it is all ones, and how many are.
              f"long long place_{n}(int which) {{ {n} x; memset(&x, 0, sizeof x); switch (which) {{ "
              + " ".join(f"case {k}: x.{l.path} = -1; break;" for k, l in enumerate(r.leaves) if l.bits and "." not in l.path)
              + " } long long first = -1, n = 0; for (int i = 0; i < (int)sizeof x * 8; i++) if (((unsigned char *)&x)[i / 8] >> i % 8 & 1) { if (first < 0) first = i; n++; } return first * 1000 + n; }"]
    return "\n".join(h) + "\n", "\n".join(c) + "\n"


def coil_file(records: list[Record], bound: str, probed: list[tuple[Record, int]], cross: bool) -> tuple[str, list[str]]:
    """The Coil file, whose every check gives 0, and what each is."""
    names = " ".join(f"{f}_{r.name}" for r in records for f in ("give", "same", "layout", "back", "seen", "place"))
    probes = " ".join(f'({r.name}_{k} :bits "{r.name}" "{r.leaves[k].path}")' for r, k in probed)
    out = ["(module shapes)", '(import "coil.cc" :as cc)', '(import "coil.primitive" :as p)',
           f'(cimport "shapes.h" :use [{names}]{f" :probe [{probes}]" if probes else ""})']
    calls, said = [], []

    def check(call: str, what: str) -> None:
        calls.append(call)
        said.append(what)

    for r in records:
        n = r.name
        lead = " ".join(values(r.before, True))
        given = f"(give_{n} {lead})"
        out.append(f"(defn same{n} [] (-> i64) (let [(mut r) {given}] (same_{n} {lead} r (: -3 i8) (: -4 i16) 5.5 r (: 77 i64))))")
        check(f"(same{n})", f"{n} from C and back after {r.before}: {r.text}")
        check(f"(- (cast i64 (+ (* 1000 (p/sizeof {n})) (p/alignof {n}))) (layout_{n}))", f"the size and alignment of {n}: {r.text}")
        params = " ".join(f"(p{k} {COIL[t]})" for k, t in enumerate(r.before))
        right = " ".join(f"(= p{k} {v})" for k, v in enumerate(values(r.before, True)))
        out.append(f"(defn taken{n} :cc (cc/NativeCc::C) [{params} (r {n}) (z1 i8) (z2 i16) (z3 f64) (r2 {n}) (z4 i64)] (-> {n}) "
                   f"(if (and {right} (= z1 (: -3 i8)) (= z2 (: -4 i16)) (= z3 5.5) (= z4 77)) (if (= (same{n}) 0) r2 r) (p/zeroed {n})))")
        check(f"(back_{n} (p/fnptr-of taken{n}))", f"{n} from C to Coil and back after {r.before}: {r.text}")
        # A bitfield is a field of a record of bitfields; elsewhere its bytes are.
        in_bits = f"(defstruct {n} :layout (Bits)" in bound
        for k, l in enumerate(r.leaves):
            if "." in l.path or l.bits and not in_bits:
                continue
            name, _, index = l.path.rstrip("]").partition("[")
            read = f"(get (.{name} r) {index})" if index else f"(.{name} r)"
            read = f"(cast i64 (* {read} 4.0))" if l.real else f"(cast i64 {read})"
            out.append(f"(defn seen{n}-{k} [] (-> i64) (let [(mut r) {given}] (if (= {read} (seen_{n} {k})) 0 1)))")
            check(f"(seen{n}-{k})", f"{l.path} of {n}: {r.text}")
    for r, k in probed:
        p = f"{r.name}_{k}"
        check(f"(- (+ (* 1000 (+ (* 8 (cast i64 {p}_byte)) (cast i64 {p}_bit))) (cast i64 {p}_width)) (place_{r.name} {k}))",
              f"where the probe puts {r.leaves[k].path} of {r.name}: {r.text}")
    if cross:
        out.append("(extern check_result :cc (cc/NativeCc::C) [i32 u64 u64] (-> void))")
    for n in range(0, len(calls), 20):
        steps = " ".join(f"(check_result (: {i} i32) (cast u64 {calls[i]}) (: 0 u64))" if cross else f'(println "{{}}" {calls[i]})'
                         for i in range(n, min(n + 20, len(calls))))
        out.append(f"(defn part{n // 20} [] (-> void) {steps} (do))")
    parts = " ".join(f"(part{k})" for k in range((len(calls) + 19) // 20))
    out.append(f"(defn {'check-shapes' if cross else 'main'} [] (-> i64) {parts} 0)")
    if cross:
        out.append('(export-c [check-shapes :as "check_shapes"])')
    return "\n".join(out) + "\n", said


def passing(target: str) -> str:
    """Which of the rules FIXED names TARGET passes records by, "" for this machine: none is "other"."""
    machine = target or f"{platform.machine()}-{'apple' if sys.platform == 'darwin' else sys.platform}"
    if machine.startswith("wasm"):
        return "wasm"
    if machine.startswith("aarch64") and "apple" not in machine:
        return "aapcs"
    if not machine.startswith("x86_64") or "windows" in machine:
        return "other"
    return "mac" if "apple" in machine else "sysv"


def one_round(args: argparse.Namespace, seed: int) -> int:
    """How many builds of the program of SEED were wrong."""
    maker = Maker(random.Random(seed))
    for text, paths, _ in FIXED:
        maker.fixed(text, paths)
    for _ in range(args.records):
        maker.record()
    target = args.target or ""
    wasm = target.startswith("wasm")
    with tempfile.TemporaryDirectory(prefix="coil-cimport-records-") as tmp:
        work = Path(args.keep or tmp).resolve()
        work.mkdir(parents=True, exist_ok=True)
        header, c = c_files(maker.records, args.cross)
        (work / "shapes.h").write_text(header)
        (work / "shapes.c").write_text(c)
        bind = subprocess.run([args.compiler, "cimport", "shapes.h", *(["--target", target] if target else [])],
                              cwd=work, capture_output=True, text=True)
        if bind.returncode:
            print(f"FAIL seed {seed}: cimport of the header failed\n{(bind.stdout + bind.stderr)[-3000:]}")
            return 1
        refused = dict(re.findall(r"function give_(R\d+) \S+ it takes or gives \w+ by value, (.*)", bind.stderr))
        why: dict[str, int] = {}
        for reason in refused.values():
            why[reason] = why.get(reason, 0) + 1
        for reason, count in sorted(why.items()):
            print(f"left out, seed {seed}: {count} of {len(maker.records)} records, {reason}", flush=True)
        must = {f"R{k}" for k, (_, _, where) in enumerate(FIXED) if passing(target) in where.split()}
        if wrong := must ^ {n for n in refused if int(n[1:]) < len(FIXED)}:
            for n in sorted(wrong):
                print(f"FAIL seed {seed}: {n} is {'not refused' if n in must else 'refused'}: {FIXED[int(n[1:])][0]}")
            return 1
        kept = [r for r in maker.records if r.name not in refused]
        if len(kept) < len(maker.records) // 2:
            print(f"FAIL seed {seed}: more than half of the records are refused")
            return 1
        # Every probe is a run of the C compiler: those of the fixed records, and a few more.
        bits = [(r, k) for r in kept for k, l in enumerate(r.leaves) if l.bits and "." not in l.path]
        always = [b for b in bits if int(b[0].name[1:]) < len(FIXED)]
        probed = always + bits[len(always):][:8]
        coil, said = coil_file(kept, bind.stdout, probed, args.cross)
        (work / "shapes.coil").write_text(coil)
        if args.cross:
            return sum(abi_cross.check(work, target, args.compiler, backend, said) for backend in args.backend or ["auto"])
        cc, flags = args.cc, []
        if target:
            found = Path(subprocess.check_output([os.getenv("LLVM_CONFIG", "llvm-config"), "--bindir"], text=True).strip()) / "clang"
            cc = str(found) if found.is_file() else "clang"
            flags = ["-target", target, *(["-ffreestanding", "-msimd128"] if wasm else [])]
        subprocess.run([cc, *flags, ["-O1", "-O0", "-O2"][seed % 3], "-w", "-Wno-psabi", "-c", "shapes.c", "-o", "shapes.o"], cwd=work, check=True)
        levels = args.level or ["-O0", "--release"]
        backends = args.backend or (["wasm", "llvm"] if wasm else ["llvm"] if target else ["native", "llvm"])
        return sum(not shapes.built(args, work, backend, level, [0] * len(said), said, wasm, f"seed {seed} {cc}")
                   for backend in backends for level in levels)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--compiler", default=os.environ.get("COIL") or shutil.which("coil") or "coil")
    parser.add_argument("--records", type=int, default=30, help="random records in each program")
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--rounds", type=int, default=1)
    parser.add_argument("--target")
    parser.add_argument("--backend", action="append")
    parser.add_argument("--level", action="append", help="a level Coil builds at")
    parser.add_argument("--cc", default=os.environ.get("CC", "cc"))
    parser.add_argument("--cross", action="store_true")
    parser.add_argument("--keep", help="write the program here, and leave it")
    args = parser.parse_args()
    if args.cross and args.target not in abi_cross.TARGETS:
        parser.error(f"--cross requires --target with one of {abi_cross.TARGETS}")
    # Where gcc and clang pass a record each in its own way, Coil does as gcc on Linux.
    if not args.target and sys.platform == "linux" and platform.machine() == "x86_64" and shapes.is_clang(args.cc, ""):
        parser.error("on x86-64 Linux Coil passes records as gcc does: use --cc gcc")
    if Path(args.compiler).is_file():
        args.compiler = str(Path(args.compiler).resolve())
    failures = sum(one_round(args, args.seed + k) for k in range(args.rounds))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
