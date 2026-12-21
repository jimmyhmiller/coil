#!/usr/bin/env python3
"""Validate and summarize the comparisons in STOGIR_OUTPUTS.md.

Include the longer JSON tape run and Stogir's object API timings when
tape.csv and objects.json are present.

Print Markdown tables with equal weight per source program. A ratio is
always the first backend divided by the second, for time or size alike.
"""
import argparse
import csv
import json
import math
from pathlib import Path
from statistics import geometric_mean, median

from outputs import RESULTS, tape_result


def samples(path: Path, variants: dict[str, tuple[str, ...]], levels: range, stripped=False, results=RESULTS):
    """Key rows by the complete test condition. Reject missing pairs and bad samples."""
    remaining = {(target, backend, level, name) for target, backends in variants.items()
                 for backend in backends for level in levels for name in results}
    values = {}
    with path.open(newline="") as source:
        reader = csv.DictReader(source)
        columns = reader.fieldnames or []
        timing = {}
        for kind in ("build", "run"):
            series = [k for k in columns if k.startswith(kind + "_") and k.endswith("_ms")]
            if not series or series != [f"{kind}_{i+1}_ms" for i in range(len(series))]:
                raise ValueError(f"{path}: missing or misnumbered {kind} samples")
            timing[kind] = series
        fixed = ["program", "target", "backend", "level", "stripped", "bytes", "result"]
        if columns != fixed + timing["build"] + timing["run"]:
            raise ValueError(f"{path}: unexpected columns")
        for line, row in enumerate(reader, 2):
            if None in row or None in row.values():
                raise ValueError(f"{path}:{line} wrong column count")
            key = row["target"], row["backend"], int(row["level"]), row["program"]
            if key not in remaining or row["stripped"] != str(stripped):
                raise ValueError(f"{path}:{line} unexpected or duplicate measurement {key}")
            remaining.remove(key)
            if row["result"] != results[row["program"]]:
                raise ValueError(f"{path}:{line} wrong result for {key}")

            def duration(kind: str) -> float:
                series = [float(row[k]) for k in timing[kind]]
                if any(x <= 0 or not math.isfinite(x) for x in series):
                    raise ValueError(f"{path}:{line} invalid {kind} samples")
                return median(series)

            size = int(row["bytes"])
            if size <= 0:
                raise ValueError(f"{path}:{line} invalid output size")
            values[key] = duration("build"), size, duration("run")
    if remaining:
        raise ValueError(f"{path} missing {len(remaining)} rows including {min(remaining)}")
    return values


def row(*items):
    print("|", " | ".join(map(str, items)), "|")


def comparison(label, lhs, rhs, details, totals):
    ratios = {}
    for name in lhs:
        a, b = lhs[name], rhs[name]
        ratios[name] = [x / y for x, y in zip(a, b)]
    if totals:
        means = [sum(a) / sum(b) for a, b in zip(zip(*lhs.values()), zip(*rhs.values()))]
    else:
        means = [geometric_mean(series) for series in zip(*ratios.values())]
    row(label, *(f"{x:.3f}×" for x in means))
    if details:
        for name, (build, size, run) in ratios.items():
            a, b = lhs[name], rhs[name]
            row(name, f"{a[0]:.1f} / {b[0]:.1f} ({build:.2f}×)",
                f"{a[1]:,} / {b[1]:,} ({size:.2f}×)", f"{a[2]:.1f} / {b[2]:.1f} ({run:.2f}×)")


def group(data, target, backend, level, names=RESULTS):
    return {name: data[target, backend, level, name] for name in names}


def objects(path: Path):
    """Check the independent tools/benchmark-outputs.py measurements."""
    report = json.loads(path.read_text())
    count = report["functions"]
    first = report["first"]
    if any(type(n) is not int or n < 1 for n in (count, first)):
        raise ValueError(f"{path}: expected positive function count and first seed")
    entries = report["measurements"]
    hosts = {s["target"] for s in entries if s["backend"] == "native"}
    if len(hosts) != 1 or hosts & {"wasm32", "wasm64"}:
        raise ValueError(f"{path}: expected one native host")
    routes = {hosts.pop(): "native", "wasm32": "wasm", "wasm64": "wasm"}
    expected = [(t, b, level) for t, b1 in routes.items()
                for level in range(4) for b in (b1, "llvm")]
    trials = len(entries[0]["samples"])
    rows = {}
    for entry in entries:
        key = entry["target"], entry["backend"], entry["level"]
        data = entry["samples"]
        if key not in expected or key in rows or not trials or len(data) != trials:
            raise ValueError(f"{path}: unexpected measurement or trial count for {key}")
        fields = ("resolve_ns", "compile_ns", "object_bytes")
        for sample in data:
            for field in fields:
                value = sample[field]
                if type(value) is not int or value <= 0:
                    raise ValueError(f"{path}: bad {field} for {key}")
        rows[key] = tuple(median(sample[f] for sample in data) for f in fields)
    if len(rows) != len(expected):
        raise ValueError(f"{path}: missing object measurements")
    print(f"\nMedians of {trials} object trials, CIR seeds {first}–{first + count - 1}\n")
    row("Target", "Backend", "Level", "Resolve ms", "Compile ms", "µs / function", "Object bytes")
    row("---", "---", "---", "---:", "---:", "---:", "---:")
    for key in expected:
        resolve, compile_ns, size = rows[key]
        row(*key, f"{resolve / 1e6:.4f}", f"{compile_ns / 1e6:,.1f}",
            f"{compile_ns / (1000 * count):,.2f}", f"{size:,.0f}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="sample directory from the benchmark instructions")
    parser.add_argument("--details", action="store_true", help="include every pair of medians")
    parser.add_argument("--totals", action="store_true",
                        help="compare sums of medians instead of geometric means of ratios")
    args = parser.parse_args()
    print("Ratio of sums of medians" if args.totals else "Geometric mean of paired ratios")
    wasm = {t: ("wasm", "llvm") for t in ("wasm32", "wasm64")}
    routes = {"host": ("native", "llvm"), **wasm}
    full = samples(args.directory / "programs.csv", routes, range(4))
    stripped = samples(args.directory / "stripped.csv", wasm, range(2, 4), stripped=True)
    host = {"host": ("native", "llvm", "baseline-native", "baseline-llvm")}
    baseline = samples(args.directory / "baseline.csv", host, range(4))

    # The older LLVM backend overflows the call stack in six kernels at O0.
    # Use all programs at O1–3, and label the smaller O0 comparison explicitly.
    old_o0 = ("fib", "tak", "regex_literal", "regex_nfa", "json_tape")
    routes_wasm = {target: ("wasm", "llvm", "baseline-llvm") for target in wasm}
    base_wasm = samples(args.directory / "wasm-baseline.csv", routes_wasm, range(1, 4))
    base_wasm.update(samples(args.directory / "wasm-o0-baseline.csv", routes_wasm, range(1),
                             results={n: RESULTS[n] for n in old_o0}))

    def heading(label):
        print()
        row(label, "Build ratio", "Bytes ratio", "Run ratio")
        row("---", "---:", "---:", "---:")

    heading("Native or direct / LLVM")
    for target, (first, second) in routes.items():
        for level in range(4):
            comparison(f"{target} O{level}", group(full, target, first, level),
                       group(full, target, second, level), args.details, args.totals)
    heading("Stripped / default")
    for target, backends in wasm.items():
        for backend in backends:
            for level in (2, 3):
                comparison(f"{target} {backend} O{level}", group(stripped, target, backend, level),
                           group(full, target, backend, level), args.details, args.totals)
    heading("Host, current / baseline")
    for backend in routes["host"]:
        for level in range(4):
            comparison(f"{backend} O{level}", group(baseline, "host", backend, level),
                       group(baseline, "host", "baseline-" + backend, level), args.details, args.totals)
    for backend, label in (("llvm", "LLVM Wasm"), ("wasm", "Direct Wasm")):
        heading(f"{label} / baseline LLVM")
        for target in wasm:
            for level in range(4):
                names = old_o0 if level == 0 else RESULTS
                comparison(f"{target} O{level} ({len(names)})", group(base_wasm, target, backend, level, names),
                           group(base_wasm, target, "baseline-llvm", level, names), args.details, args.totals)
    tape = args.directory / "tape.csv"
    if tape.is_file():
        variants = {**host, **routes_wasm}
        repeats = samples(tape, variants, range(2, 4), results={"json_tape": tape_result(2000)})
        print("\nJSON tape, 2,000 parses per invocation, median times in ms\n")
        row("Target", "Level", "Native or direct", "LLVM", "Baseline native", "Baseline LLVM")
        row("---", "---", "---:", "---:", "---:", "---:")
        for target in variants:
            for level in (2, 3):
                def time_ms(backend):
                    return f"{repeats[target, backend, level, 'json_tape'][2]:.1f}"
                row(target, level, time_ms(variants[target][0]), time_ms("llvm"),
                    time_ms("baseline-native") if target == "host" else "—", time_ms("baseline-llvm"))
    path = args.directory / "objects.json"
    if path.is_file():
        objects(path)


if __name__ == "__main__":
    main()
