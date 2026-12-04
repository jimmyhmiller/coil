#!/usr/bin/env python3
"""Structs passed to C and from it by value, wherever they are among the arguments.

Makes random signatures: integers, floats and structs of many shapes (of integers, of
floats, of both, aligned to 16, past 16 bytes), so that a struct comes when the argument
registers are free, nearly taken and all taken. Each is a C function Coil calls and a Coil
function C calls through a pointer, and each gives a checksum of every field it was given,
or a struct made from it. Each is also the unnamed arguments of a C function that takes any
number of them.
The C compiler is what says where everything goes.

Usage: c-abi-shapes.py [--compiler COIL] [--count N] [--seed N] [--target TRIPLE] [--backend B]...

--target builds both sides for another target this machine can run (x86_64-apple-macosx11.0.0
on Apple silicon, under Rosetta).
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

# A struct: its fields, what it is aligned to if it says, and its name.
INTS = {"u8": "uint8_t", "u16": "uint16_t", "u32": "uint32_t", "u64": "uint64_t"}
FLOATS = {"f32": "float", "f64": "double"}
TYPES = {**INTS, **FLOATS}
SHAPES = [
    (["u64", "u64"], 0), (["u64", "u64"], 16), (["u64"], 16), (["f64"], 16), (["f64", "f64"], 0), (["f64", "f64"], 16),
    (["u64", "f64"], 0), (["f64", "u64"], 0), (["u64", "f64"], 16), (["f64", "u64"], 16), (["f32", "f32", "f32"], 0),
    (["f32", "f32", "f32", "f32"], 0), (["f32", "f32", "f32", "f32"], 16), (["f32", "u32", "f64"], 0), (["u8"], 0), (["u8", "u16", "u32"], 0),
    (["u32", "u32", "u32"], 0), (["f64", "f64", "f64"], 0), (["u64", "u64", "u64"], 0), (["u64", "u64", "u64", "u64"], 16),
    (["f64", "f64", "f64", "f64"], 16), (["u64", "u8"], 0), (["f64", "f32"], 0), (["f32", "f32"], 0), (["u32", "f32"], 8),
]


def declarations() -> tuple[str, str]:
    c, coil = [], []
    for n, (types, align) in enumerate(SHAPES):
        attribute = f"__attribute__((aligned({align}))) " if align else ""
        c.append(f"typedef struct {attribute}{{ " + " ".join(f"{TYPES[t]} m{k};" for k, t in enumerate(types)) + f" }} S{n};")
        layout = f" :layout (layout/Align {align})" if align else ""
        coil.append(f"(defstruct S{n}{layout} [" + " ".join(f"(m{k} {t})" for k, t in enumerate(types)) + "])")
    return "\n".join(c), "\n".join(coil)


def signature(rng: random.Random) -> list[str]:
    """Types in order, a struct as `S<number>`: enough scalars first that where the
    registers end falls near a struct."""
    out = [rng.choice(["u64", "u64", "u64", "f64", "u32", "f32"]) for _ in range(rng.randrange(0, 10))]
    for _ in range(rng.randrange(1, 5)):
        out.append(f"S{rng.randrange(len(SHAPES))}")
        out += [rng.choice(["u64", "f64", "u32", "u8", "f32"]) for _ in range(rng.randrange(0, 4))]
    return out


def leaves(types: list[str]) -> list[tuple[str, str]]:
    """Every scalar given: how a function of these parameters reads it, and its type."""
    out = []
    for i, t in enumerate(types):
        if t[0] == "S":
            out += [(f"a{i}.m{k}", ft) for k, ft in enumerate(SHAPES[int(t[1:])][0])]
        else:
            out.append((f"a{i}", t))
    return out


def literal(t: str, v: int) -> str:
    return f"(: {v}.0 {t})" if t in FLOATS else f"(: {v} {t})"


def in_c(t: str, vs: list[int]) -> str:
    return "(S%s){%s}" % (t[1:], ", ".join(map(str, vs))) if t[0] == "S" else f"({TYPES[t]}){vs[0]}"


def in_coil(t: str, vs: list[int]) -> str:
    if t[0] != "S":
        return literal(t, vs[0])
    return f"({t} " + " ".join(f":m{k} {literal(ft, v)}" for k, (ft, v) in enumerate(zip(SHAPES[int(t[1:])][0], vs))) + ")"


def spelled(t: str) -> str:
    return t if t[0] == "S" else TYPES[t]


def made_of(result: str, h: int) -> list[int]:
    """What a function that computed h gives as a result of this type: each field from h."""
    return [(h >> k) & 127 for k in range(len(SHAPES[int(result[1:])][0]))]


def folded(values: list[int]) -> int:
    h = 0
    for v in values:
        h = (h * 31 + v) % (1 << 64)
    return h


def coil_steps(places: list[str]) -> str:
    return " ".join(f"(set! h (+ (* h 31) (cast u64 {p})))" for p in places)


def coil_place(p: str) -> str:
    return f"(.{p.split('.')[1]} {p.split('.')[0]})" if "." in p else p


def program(cases: list[tuple[list[str], str]]) -> tuple[str, str, list[int], list[str]]:
    """The C file, the Coil file, what each call must give, and what each call is."""
    c_types, coil_types = declarations()
    c = ["#include <stdint.h>", "#include <stdarg.h>", c_types]
    coil = ["(module abi_shapes)", '(import "coil.cc" :as cc)', '(import "coil.layout" :as layout)', coil_types]
    for n, (types, _) in enumerate(SHAPES):
        c.append(f"static uint64_t fold{n}(S{n} r) {{ uint64_t h = 0; " + " ".join(f"h = h * 31 + (uint64_t)r.m{k};" for k in range(len(types))) + " return h; }")
        coil.append(f"(defn fold{n} [(r S{n})] (-> u64) (let [(mut h) (: 0 u64)] {coil_steps([f'(.m{k} r)' for k in range(len(types))])} h))")
    calls, want, said = [], [], []
    for n, (types, result) in enumerate(cases):
        params = ", ".join(f"{spelled(t)} a{i}" for i, t in enumerate(types))
        values, at = [], 1
        for t in types:
            size = len(SHAPES[int(t[1:])][0]) if t[0] == "S" else 1
            values.append([(at + k) * 3 % 251 for k in range(size)])
            at += size
        total = folded([v for vs in values for v in vs])
        given = folded(made_of(result, total)) if result[0] == "S" else total
        places = [p for p, _ in leaves(types)]
        shape = int(result[1:]) if result[0] == "S" else -1
        fields_of = SHAPES[shape][0] if shape >= 0 else []
        # C's function, and C's caller of Coil's.
        done = f"return (S{shape}){{{', '.join(f'(h >> {k}) & 127' for k in range(len(fields_of)))}}};" if shape >= 0 else "return h;"
        body = " ".join(f"h = h * 31 + (uint64_t){p};" for p in places)
        c.append(f"{spelled(result)} take{n}({params}) {{ uint64_t h = 0; {body} {done} }}")
        call = f"f({', '.join(in_c(t, vs) for t, vs in zip(types, values))})"
        c.append(f"uint64_t give{n}({spelled(result)} (*f)({params})) {{ return {f'fold{shape}({call})' if shape >= 0 else call}; }}")
        # Coil's caller of C's, and Coil's function.
        coil.append(f"(extern take{n} :cc (cc/C) [{' '.join(types)}] (-> {result}))")
        coil.append(f"(extern give{n} :cc (cc/C) [(fnptr (cc/C) [{' '.join(types)}] {result})] (-> u64))")
        done = f"(S{shape} " + " ".join(f":m{k} (cast {ft} (& (>> h {k}) 127))" for k, ft in enumerate(fields_of)) + ")" if shape >= 0 else "h"
        coil.append(f"(defn taken{n} :cc (cc/C) [{' '.join(f'(a{i} {t})' for i, t in enumerate(types))}] (-> {result}) "
                    f"(let [(mut h) (: 0 u64)] {coil_steps([coil_place(p) for p in places])} {done}))")
        args = " ".join(in_coil(t, vs) for t, vs in zip(types, values))
        call = f"(take{n} {args})"
        calls.append(f"(fold{shape} {call})" if shape >= 0 else call)
        calls.append(f"(give{n} (fnptr-of taken{n}))")
        want += [given, given]
        signature_text = f"{' '.join(types)} -> {result}"
        said += [f"Coil calls C: {signature_text}", f"C calls Coil: {signature_text}"]
        # A C function of any number of arguments: those after the first are unnamed, and
        # C passes none narrower than an int or a double.
        rest = [(t, vs) for t, vs in zip(types, values) if t in ("u64", "f64") or t[0] == "S"]
        reads = " ".join(f"{{ {spelled(t)} r = va_arg(ap, {spelled(t)}); " + (f"h = h * 31 + fold{t[1:]}(r);" if t[0] == "S" else "h = h * 31 + (uint64_t)r;") + " }"
                         for t, _ in rest)
        c.append(f"uint64_t vary{n}(uint64_t h, ...) {{ va_list ap; va_start(ap, h); {reads} va_end(ap); return h; }}")
        coil.append(f"(extern vary{n} :cc (cc/C) [u64 & ...] (-> u64))".replace(" & ...", " ..."))
        calls.append(f"(vary{n} (: 7 u64) {' '.join(in_coil(t, vs) for t, vs in rest)})")
        h = 7
        for t, vs in rest:
            h = (h * 31 + folded(vs)) % (1 << 64)
        want.append(h)
        said.append(f"Coil calls C, unnamed: {' '.join(t for t, _ in rest)}")
    for n in range(0, len(calls), 20):
        coil.append(f"(defn part{n // 20} [] (-> void) " + " ".join(f'(println "{{}}" {c})' for c in calls[n:n + 20]) + " (do))")
    coil.append(f"(defn main [] (-> i64) {' '.join(f'(part{k})' for k in range((len(calls) + 19) // 20))} 0)")
    return "\n".join(c) + "\n", "\n".join(coil) + "\n", want, said


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--compiler", default=os.environ.get("COIL") or shutil.which("coil") or "coil")
    parser.add_argument("--count", type=int, default=300)
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--target")
    parser.add_argument("--backend", action="append")
    args = parser.parse_args()
    rng = random.Random(args.seed)
    cases = [(signature(rng), rng.choice(["u64", f"S{rng.randrange(len(SHAPES))}"])) for _ in range(args.count)]
    c, coil, want, said = program(cases)
    cc = os.environ.get("CC", "cc")
    target = ["--target", args.target] if args.target else []
    failures = 0
    with tempfile.TemporaryDirectory(prefix="coil-abi-shapes-") as tmp:
        work = Path(tmp)
        (work / "shapes.c").write_text(c)
        (work / "shapes.coil").write_text(coil)
        c_target = ["-target", args.target] if args.target else []
        subprocess.run([cc, *c_target, "-O1", "-w", "-c", "shapes.c", "-o", "shapes.o"], cwd=work, check=True)
        for backend in args.backend or (["llvm"] if args.target else [None, "llvm"]):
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
                ran = subprocess.run([str(exe)], capture_output=True, text=True, timeout=120)
                got = ran.stdout.split()
                wrong = [k for k, w in enumerate(want) if k >= len(got) or got[k] != str(w)]
                if ran.returncode != 0 or wrong:
                    failures += 1
                    print(f"FAIL {label}: exit {ran.returncode}, {len(wrong)} of {len(want)} wrong")
                    for k in wrong[:6]:
                        print(f"  {said[k]}: gave {got[k] if k < len(got) else 'nothing'}, not {want[k]}")
                else:
                    print(f"ok   {label}: {len(want)} calls")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
