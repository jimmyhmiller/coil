#!/usr/bin/env python3
"""Structs passed to C and from it by value, wherever they are among the arguments.

Makes random signatures: integers, floats, vectors and structs of many shapes (of integers,
of floats, of both, of vectors, aligned to 16, past 16 bytes), so that a struct comes when the argument
registers are free, nearly taken and all taken. Each is a C function Coil calls and a Coil
function C calls through a pointer, and each gives a checksum of every field it was given,
or a struct made from it. Each is also the unnamed arguments of a C function that takes any
number of them.
The C compiler is what says where everything goes.

Usage: c-abi-shapes.py [--compiler COIL] [--count N] [--seed N] [--target TRIPLE] [--backend B]...

--target builds both sides for another target this machine can run (x86_64-apple-macosx11.0.0
on Apple silicon, under Rosetta). For wasm32 and wasm64 the C side uses Clang's
SIMD128 ABI and Node runs each linked module through the standalone Coil host.
On Linux use --cross with --target aarch64-unknown-linux-gnu, riscv32-unknown-none-elf
or x86_64-pc-windows-msvc for freestanding execution. See abi_cross.py.
"""
from __future__ import annotations

import argparse
import os
import random
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import abi_cross

# A struct: its fields, what it is aligned to if it says, and its name.
INTS = {"u8": "uint8_t", "u16": "uint16_t", "u32": "uint32_t", "u64": "uint64_t"}
FLOATS = {"f32": "float", "f64": "double"}
# A vector: what its lanes are, and how many.
VECTORS = {"v2u64": ("u64", 2), "v4u32": ("u32", 4), "v4f32": ("f32", 4), "v2f64": ("f64", 2), "v2f32": ("f32", 2)}
TYPES = {**INTS, **FLOATS, **{v: v for v in VECTORS}}
SHAPES = [
    (["u64", "u64"], 0), (["u64", "u64"], 16), (["u64"], 16), (["f64"], 16), (["f64", "f64"], 0), (["f64", "f64"], 16),
    (["u64", "f64"], 0), (["f64", "u64"], 0), (["u64", "f64"], 16), (["f64", "u64"], 16), (["f32", "f32", "f32"], 0),
    (["f32", "f32", "f32", "f32"], 0), (["f32", "f32", "f32", "f32"], 16), (["f32", "u32", "f64"], 0), (["u8"], 0), (["u8", "u16", "u32"], 0),
    (["u32", "u32", "u32"], 0), (["f64", "f64", "f64"], 0), (["u64", "u64", "u64"], 0), (["u64", "u64", "u64", "u64"], 16),
    (["f64", "f64", "f64", "f64"], 16), (["u64", "u8"], 0), (["f64", "f32"], 0), (["f32", "f32"], 0), (["u32", "f32"], 8),
    (["v2u64"], 0), (["v4f32"], 0), (["v4u32"], 0), (["v2f64"], 0), (["v2f32"], 0), (["v2f32", "v2f32"], 0), (["v2f32", "u64"], 0),
    (["v2u64", "v2u64"], 0), (["v4f32", "u64"], 0),
    (["f64", "f64"], 32), (["u64", "u8"], 32), (["f64", "u64"], 64), (["u64", "u64", "u64", "u64", "u64"], 128),
]


def lanes(t: str) -> list[str]:
    """The scalars in a field or parameter that is no struct."""
    return [VECTORS[t][0]] * VECTORS[t][1] if t in VECTORS else [t]


def scalars(t: str) -> int:
    """How many scalars a parameter of this type holds."""
    return sum(len(lanes(f)) for f in SHAPES[int(t[1:])][0]) if t[0] == "S" else len(lanes(t))


def grouped(shape: int, vs: list) -> list[list]:
    """The scalars of a struct, by its fields."""
    out, at = [], 0
    for f in SHAPES[shape][0]:
        out.append(vs[at:at + len(lanes(f))])
        at += len(lanes(f))
    return out


def field_leaves(shape: int, place: str) -> list[str]:
    return [p for k, t in enumerate(SHAPES[shape][0]) for p in lane_places(f"{place}.m{k}", t)]


def lane_places(place: str, t: str) -> list[str]:
    return [f"{place}[{k}]" for k in range(len(lanes(t)))] if t in VECTORS else [place]


def coil_type(t: str) -> str:
    return f"(vec {VECTORS[t][0]} {VECTORS[t][1]})" if t in VECTORS else t


def declarations() -> tuple[str, str]:
    c, coil = [], []
    for v, (t, n) in VECTORS.items():
        c.append(f"typedef {TYPES[t]} {v} __attribute__((vector_size({n * int(t[1:]) // 8})));")
    for n, (types, align) in enumerate(SHAPES):
        attribute = f"__attribute__((aligned({align}))) " if align else ""
        c.append(f"typedef struct {attribute}{{ " + " ".join(f"{TYPES[t]} m{k};" for k, t in enumerate(types)) + f" }} S{n};")
        layout = f" :layout (layout/Layout::Align {align})" if align else ""
        coil.append(f"(defstruct S{n}{layout} [" + " ".join(f"(m{k} {coil_type(t)})" for k, t in enumerate(types)) + "])")
    for v, (t, n) in VECTORS.items():
        made = f"(p/vector-splat [{coil_type(v)}] l0)"
        for k in range(1, n):
            made = f"(p/vector-insert {made} {k} l{k})"
        coil.append(f"(defn {v} [{' '.join(f'(l{k} {t})' for k in range(n))}] (-> {coil_type(v)}) {made})")
    return "\n".join(c), "\n".join(coil)


def signature(rng: random.Random) -> list[str]:
    """Types in order, a struct as `S<number>`: enough scalars first that where the
    registers end falls near a struct."""
    out = [rng.choice(["u64", "u64", "u64", "f64", "u32", "f32", "v2u64", "v4f32"]) for _ in range(rng.randrange(0, 10))]
    for _ in range(rng.randrange(1, 5)):
        out.append(f"S{rng.randrange(len(SHAPES))}")
        out += [rng.choice(["u64", "f64", "u32", "u8", "f32"]) for _ in range(rng.randrange(0, 4))]
    return out


def leaves(types: list[str]) -> list[str]:
    """Every scalar given: how a function of these parameters reads it."""
    out = []
    for i, t in enumerate(types):
        out += field_leaves(int(t[1:]), f"a{i}") if t[0] == "S" else lane_places(f"a{i}", t)
    return out


def literal(t: str, vs: list) -> str:
    if t in VECTORS:
        return f"({t} {' '.join(literal(VECTORS[t][0], [v]) for v in vs)})"
    return f"(: {vs[0]}.0 {t})" if t in FLOATS else f"(: {vs[0]} {t})"


def in_c(t: str, vs: list) -> str:
    if t[0] == "S":
        return "(S%s){%s}" % (t[1:], ", ".join(in_c(f, g) for f, g in zip(SHAPES[int(t[1:])][0], grouped(int(t[1:]), vs))))
    return "(%s){%s}" % (t, ", ".join(map(str, vs))) if t in VECTORS else f"({TYPES[t]}){vs[0]}"


def in_coil(t: str, vs: list[int]) -> str:
    if t[0] != "S":
        return literal(t, vs)
    return f"({t} " + " ".join(f":m{k} {literal(ft, g)}" for k, (ft, g) in enumerate(zip(SHAPES[int(t[1:])][0], grouped(int(t[1:]), vs)))) + ")"


def spelled(t: str) -> str:
    return t if t[0] == "S" else TYPES[t]


def made_of(result: str, h: int) -> list[int]:
    """What a function that computed h gives as a result of this type: each field from h."""
    return [(h >> k) & 127 for k in range(scalars(result))]


def folded(values: list[int]) -> int:
    h = 0
    for v in values:
        h = (h * 31 + v) % (1 << 64)
    return h


def coil_steps(places: list[str]) -> str:
    return " ".join(f"(set! h (+ (* h 31) (cast u64 {p})))" for p in places)


def coil_place(p: str) -> str:
    place, _, lane = p.partition("[")
    place = f"(.{place.split('.')[1]} {place.split('.')[0]})" if "." in place else place
    return f"(p/vector-extract {place} {lane[:-1]})" if lane else place


def made_in_coil(result: str) -> str:
    """The result of a Coil function that computed h."""
    def made(t: str, at: int) -> str:
        cast = [f"(cast {s} (& (>> h {at + k}) 127))" for k, s in enumerate(lanes(t))]
        return f"({t} {' '.join(cast)})" if t in VECTORS else cast[0]
    if result[0] != "S":
        return made(result, 0)
    out, at = [], 0
    for k, t in enumerate(SHAPES[int(result[1:])][0]):
        out.append(f":m{k} {made(t, at)}")
        at += len(lanes(t))
    return f"({result} {' '.join(out)})"


def program(cases: list[tuple[list[str], str]], cross: bool = False) -> tuple[str, str, list[int], list[str]]:
    """The C file, the Coil file, what each call must give, and what each call is."""
    c_types, coil_types = declarations()
    c = ["#include <stdint.h>", "#include <stdarg.h>", c_types,
         # The asm hides from the compiler that the address is of something aligned.
         'static uint64_t misplaced(const void *at, uint64_t align) { __asm__("" : "+r"(at)); return (uintptr_t)at % align; }']
    coil = ["(module abi_shapes)", '(import "coil.cc" :as cc)', '(import "coil.layout" :as layout)', '(import "coil.primitive" :as p)', coil_types]
    folds = [(f"S{n}", str(n), field_leaves(n, "r")) for n in range(len(SHAPES))] + [(v, v, lane_places("r", v)) for v in VECTORS]
    for t, name, places in folds:
        c.append(f"static uint64_t fold{name}({t} r) {{ uint64_t h = 0; " + " ".join(f"h = h * 31 + (uint64_t){p};" for p in places) + " return h; }")
        coil.append(f"(defn fold{name} [(r {coil_type(t)})] (-> u64) (let [(mut h) (: 0 u64)] {coil_steps([coil_place(p) for p in places])} h))")
    calls, want, said = [], [], []
    for n, (types, result) in enumerate(cases):
        params = ", ".join(f"{spelled(t)} a{i}" for i, t in enumerate(types))
        values, at = [], 1
        for t in types:
            size = scalars(t)
            values.append([(at + k) * 3 % 251 for k in range(size)])
            at += size
        total = folded([v for vs in values for v in vs])
        whole = result[0] == "S" or result in VECTORS
        given = folded(made_of(result, total)) if whole else total
        places = leaves(types)
        fold = "fold" + (result[1:] if result[0] == "S" else result)
        # C's function, and C's caller of Coil's.
        done = f"return {in_c(result, [f'((h >> {k}) & 127)' for k in range(scalars(result))])};" if whole else "return h;"
        # A struct that says what it is aligned to is there, wherever it was passed.
        body = " ".join(f"h += misplaced(&a{i}, {SHAPES[int(t[1:])][1]});" for i, t in enumerate(types) if t[0] == "S" and SHAPES[int(t[1:])][1])
        body += " " + " ".join(f"h = h * 31 + (uint64_t){p};" for p in places)
        c.append(f"{spelled(result)} take{n}({params}) {{ uint64_t h = 0; {body} {done} }}")
        call = f"f({', '.join(in_c(t, vs) for t, vs in zip(types, values))})"
        c.append(f"uint64_t give{n}({spelled(result)} (*f)({params})) {{ return {f'{fold}({call})' if whole else call}; }}")
        # Coil's caller of C's, and Coil's function.
        coil.append(f"(extern take{n} :cc (cc/NativeCc::C) [{' '.join(map(coil_type, types))}] (-> {coil_type(result)}))")
        coil.append(f"(extern give{n} :cc (cc/NativeCc::C) [(fnptr (cc/NativeCc::C) [{' '.join(map(coil_type, types))}] {coil_type(result)})] (-> u64))")
        done = made_in_coil(result) if whole else "h"
        coil.append(f"(defn taken{n} :cc (cc/NativeCc::C) [{' '.join(f'(a{i} {coil_type(t)})' for i, t in enumerate(types))}] (-> {coil_type(result)}) "
                    f"(let [(mut h) (: 0 u64)] {coil_steps([coil_place(p) for p in places])} {done}))")
        args = " ".join(in_coil(t, vs) for t, vs in zip(types, values))
        call = f"(take{n} {args})"
        calls.append(f"({fold} {call})" if whole else call)
        calls.append(f"(give{n} (fnptr-of taken{n}))")
        want += [given, given]
        signature_text = f"{' '.join(types)} -> {result}"
        said += [f"Coil calls C: {signature_text}", f"C calls Coil: {signature_text}"]
        # A C function of any number of arguments: those after the first are unnamed, and
        # C passes none narrower than an int or a double.
        rest = [(t, vs) for t, vs in zip(types, values) if t in ("u64", "f64") or t in VECTORS or t[0] == "S"]
        reads = " ".join(f"{{ {spelled(t)} r = va_arg(ap, {spelled(t)}); " + (f"h = h * 31 + fold{t[1:] if t[0] == 'S' else t}(r);" if t[0] == "S" or t in VECTORS else "h = h * 31 + (uint64_t)r;") + " }"
                         for t, _ in rest)
        c.append(f"uint64_t vary{n}(uint64_t h, ...) {{ va_list ap; va_start(ap, h); {reads} va_end(ap); return h; }}")
        coil.append(f"(extern vary{n} :cc (cc/NativeCc::C) [u64 & ...] (-> u64))".replace(" & ...", " ..."))
        calls.append(f"(vary{n} (: 7 u64) {' '.join(in_coil(t, vs) for t, vs in rest)})")
        h = 7
        for t, vs in rest:
            h = (h * 31 + folded(vs)) % (1 << 64)
        want.append(h)
        said.append(f"Coil calls C, unnamed: {' '.join(t for t, _ in rest)}")
    if cross:
        coil.append("(extern check_result :cc (cc/NativeCc::C) [i32 u64 u64] (-> void))")
    for n in range(0, len(calls), 20):
        steps = [f"(check_result (: {i} i32) {calls[i]} (: {want[i]} u64))" if cross else f'(println "{{}}" {calls[i]})'
                 for i in range(n, min(n + 20, len(calls)))]
        coil.append(f"(defn part{n // 20} [] (-> void) " + " ".join(steps) + " (do))")
    entry = "check-shapes" if cross else "main"
    coil.append(f"(defn {entry} [] (-> i64) {' '.join(f'(part{k})' for k in range((len(calls) + 19) // 20))} 0)")
    if cross:
        coil.append('(export-c [check-shapes :as "check_shapes"])')
    return "\n".join(c) + "\n", "\n".join(coil) + "\n", want, said


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--compiler", default=os.environ.get("COIL") or shutil.which("coil") or "coil")
    parser.add_argument("--count", type=int, default=300)
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--target")
    parser.add_argument("--backend", action="append")
    parser.add_argument("--cross", action="store_true")
    args = parser.parse_args()
    if args.cross and args.target not in abi_cross.TARGETS:
        parser.error(f"--cross requires --target with one of {abi_cross.TARGETS}")
    rng = random.Random(args.seed)
    cases = [(signature(rng), rng.choice(["u64", f"S{rng.randrange(len(SHAPES))}", f"S{rng.randrange(len(SHAPES))}", "v2u64", "v4f32"])) for _ in range(args.count)]
    if Path(args.compiler).is_file():
        args.compiler = str(Path(args.compiler).resolve())
    wasm = bool(args.target and args.target.startswith("wasm"))
    if wasm or args.cross:
        # Exercise every vector size and each record as both parameter
        # and result, independent of the seed and the number of random cases.
        cases = [([t], t) for t in [*VECTORS, *(f"S{n}" for n in range(len(SHAPES)))]] + cases
    c, coil, want, said = program(cases, args.cross)
    cc = os.environ.get("CC", "cc")
    target = ["--target", args.target] if args.target else []
    failures = 0
    with tempfile.TemporaryDirectory(prefix="coil-abi-shapes-") as tmp:
        work = Path(tmp)
        (work / "shapes.c").write_text(c)
        (work / "shapes.coil").write_text(coil)
        if args.cross:
            failures = sum(abi_cross.check(work, args.target, args.compiler, backend, said)
                           for backend in args.backend or ["auto"])
            return int(failures != 0)
        c_target = ["-target", args.target] if args.target else []
        if wasm:
            bindir = subprocess.check_output([os.getenv("LLVM_CONFIG", "llvm-config"), "--bindir"], text=True).strip()
            clang = Path(bindir) / "clang"
            cc = str(clang) if clang.is_file() else "clang"
            c_target += ["-ffreestanding", "-msimd128"]
        subprocess.run([cc, *c_target, "-O1", "-w", "-c", "shapes.c", "-o", "shapes.o"], cwd=work, check=True)
        backends = ["wasm", "llvm"] if wasm else ["llvm"] if args.target else [None, "llvm", "native"]
        for backend in args.backend or backends:
            for flags in (["-O0"], ["-O0", "--no-debug"], ["--release"]):
                label = f"{backend or 'default'} {' '.join(flags)}"
                exe = work / "shapes"
                exe.unlink(missing_ok=True)
                build = subprocess.run([args.compiler, "build", "shapes.coil", *flags, *(["--backend", backend] if backend else []), *target,
                                        "--link-flag", str(work / "shapes.o"), "-o", str(exe)], cwd=work, capture_output=True, text=True)
                if build.returncode != 0 or not exe.exists():
                    print(f"FAIL {label}: did not build\n{(build.stdout + build.stderr)[-2000:]}")
                    failures += 1
                    continue
                runner = []
                if wasm:
                    subprocess.run(["wasm-tools", "validate", exe], check=True)
                    runner = ["node", str(Path(__file__).resolve().parents[2] / "src/tooling/wasm-host/run-standalone.mjs")]
                ran = subprocess.run([*runner, str(exe)], capture_output=True, text=True, timeout=120)
                got = ran.stdout.split()
                wrong = [k for k, w in enumerate(want) if k >= len(got) or got[k] != str(w)]
                if ran.returncode != 0 or wrong:
                    failures += 1
                    print(f"FAIL {label}: exit {ran.returncode}, {len(wrong)} of {len(want)} wrong")
                    if ran.stderr:
                        print(ran.stderr[-2000:])
                    for k in wrong[:6]:
                        print(f"  {said[k]}: gave {got[k] if k < len(got) else 'nothing'}, not {want[k]}")
                else:
                    print(f"ok   {label}: {len(want)} calls")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
