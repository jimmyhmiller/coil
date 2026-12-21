#!/usr/bin/env python3
"""Build, check and measure identical Coil programs via the four code generators.

Use a release compiler, Node with memory64, wasm-tools and LLVM. Durations
are process wall times, including the linker or the Node host at startup.
Each pass alternates backend order. Use --keep DIR to inspect the binaries.
--baseline-host PATH adds an older compiler to the same host workload.
This also accepts versions that predate the --print-backend flag.
"""
from __future__ import annotations

import argparse
import csv
import json
import os
from pathlib import Path
import platform
import statistics
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
HOST = ROOT / "src/tooling/wasm-host/run-standalone.mjs"
# The programs deliberately exercise wraparound. Check their complete
# decimal output, including all high bits of the ILP32 varargs arguments.
RESULTS = {
    "loop": "11754921320367621504",
    "float": "19.691043591914",
    "structcall": "662921403052298880",
    "genreduce": "-5152730677547340032",
    "slicesum": "-5152730677547340032",
    "memory": "8277958355204043136",
    "fib": "102334155",
    "tak": "9",
    "regex_literal": "0",
    "regex_nfa": "0",
    "json_tape": str((1800 * 9 + 1) * 200),
}


def timed(command: list) -> tuple[float, str, str]:
    start = time.perf_counter_ns()
    job = subprocess.run(command, cwd=ROOT, text=True, capture_output=True,
                         timeout=600, stdin=subprocess.DEVNULL)
    milliseconds = (time.perf_counter_ns() - start) / 1_000_000
    if job.returncode:
        raise SystemExit(f"{command} exited {job.returncode}\n{job.stdout}{job.stderr}")
    return milliseconds, job.stdout, job.stderr


def measure(args, directory: Path) -> list[dict]:
    fixture = directory / "records.json"
    record = '{"name":"π","values":[null,12,"hey",{}]}'
    fixture.write_text("[" + ",".join([record] * 1800) + "]", encoding="utf-8")
    print("program        target   backend         opt  build-ms     bytes    run-ms", flush=True)
    rows = []
    for name in args.programs:
        source = ROOT / "src/benchmarks" / (name + ".coil")
        inputs = [fixture, "200"] if name == "json_tape" else []
        for target in args.targets:
            wasm = target != "host"
            flags = ["--target", target] if wasm else []
            if wasm and args.wasm_strip:
                flags.append("--wasm-strip")
            host = ["node", HOST, *(["--file", fixture] if inputs else [])] if wasm else []
            routes = {b: (args.compiler, b) for b in ("wasm" if wasm else "native", "llvm")}
            if not wasm and args.baseline_host:
                routes.update({f"baseline-{b}": (args.baseline_host, b) for b in ("native", "llvm")})
            backends = list(routes)
            for level in args.levels:
                paths = {b: directory / f"{name}-{target}-{b}-O{level}{'.wasm' if wasm else ''}" for b in backends}
                builds = {b: [] for b in backends}
                runs = {b: [] for b in backends}
                for i in range(args.builds):
                    for b in (backends if i % 2 == 0 else reversed(backends)):
                        compiler, backend = routes[b]
                        report = compiler == args.compiler or args.baseline_reports
                        trace = ["--print-backend"] if report else []
                        ms, out, err = timed([compiler, "build", source, *flags, "--no-debug", *trace,
                                              "--backend", backend, f"-O{level}", "-o", paths[b]])
                        if report and f"backend {backend} target " not in out + err:
                            raise SystemExit(f"{paths[b].name}: unexpected backend\n{out}{err}")
                        builds[b].append(ms)
                if wasm:
                    for path in paths.values():
                        timed(["wasm-tools", "validate", path])
                for i in range(args.runs):
                    for b in (backends if i % 2 == 0 else reversed(backends)):
                        ms, out, _ = timed([*host, paths[b], *inputs])
                        if out != RESULTS[name] + "\n":
                            raise SystemExit(f"{paths[b].name}: got {out!r}, expected {RESULTS[name]}")
                        runs[b].append(ms)
                for b in backends:
                    size = paths[b].stat().st_size
                    build, elapsed = statistics.median(builds[b]), statistics.median(runs[b])
                    print(f"{name:14} {target:8} {b:15} O{level} {build:9.2f} {size:9} {elapsed:9.2f}", flush=True)
                    rows.append(dict(program=name, target=target, backend=b, level=level, bytes=size,
                                     stripped=wasm and args.wasm_strip, build_ms=builds[b],
                                     run_ms=runs[b], result=RESULTS[name]))
    return rows


def write_csv(path: Path, rows: list[dict]) -> None:
    fields = ("program", "target", "backend", "level", "stripped", "bytes", "result")
    with path.open("w", newline="") as dest:
        writer = csv.writer(dest, lineterminator="\n")
        writer.writerow([*fields, *(f"build_{i + 1}_ms" for i in range(len(rows[0]["build_ms"]))),
                         *(f"run_{i + 1}_ms" for i in range(len(rows[0]["run_ms"])))])
        for row in rows:
            writer.writerow([*(row[k] for k in fields), *row["build_ms"], *row["run_ms"]])


def positive(s: str) -> int:
    n = int(s)
    if n < 1:
        raise argparse.ArgumentTypeError("expected a positive count")
    return n


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, default=ROOT / "build/bin/coil")
    parser.add_argument("--builds", type=positive, default=3)
    parser.add_argument("--runs", type=positive, default=5)
    parser.add_argument("--levels", type=int, choices=range(4), nargs="+", default=[0, 2, 3])
    parser.add_argument("--targets", choices=["host", "wasm32", "wasm64"], nargs="+",
                        default=["host", "wasm32", "wasm64"])
    parser.add_argument("--wasm-strip", action="store_true",
                        help="strip the final Wasm module for both backends")
    parser.add_argument("--programs", choices=RESULTS, nargs="+", default=list(RESULTS))
    parser.add_argument("--baseline-host", type=Path, metavar="COMPILER",
                        help="also measure this compiler on the selected host programs and backends")
    parser.add_argument("--csv", type=Path, help="write all build and run samples to a CSV file")
    parser.add_argument("--json", type=Path, help="record tool versions and every sample")
    parser.add_argument("--keep", type=Path, help="put generated executables in a new directory")
    args = parser.parse_args()
    args.compiler = args.compiler.resolve(strict=True)
    versions = {"system": platform.platform(), "compiler": timed([args.compiler, "--version"])[1].strip(),
                "llvm": timed([os.getenv("LLVM_CONFIG", "llvm-config"), "--version"])[1].strip()}
    args.baseline_reports = False
    if args.baseline_host:
        if "host" not in args.targets:
            parser.error("--baseline-host needs host in --targets")
        args.baseline_host = args.baseline_host.resolve(strict=True)
        versions["baseline"] = timed([args.baseline_host, "--version"])[1].strip()
        _, out, err = timed([args.baseline_host, "help", "build", "--all"])
        args.baseline_reports = "--print-backend" in out + err
        versions["baseline_reports_backend"] = args.baseline_reports
    if any(t != "host" for t in args.targets):
        for tool in ["node", "wasm-tools"]:
            versions[tool] = timed([tool, "--version"])[1].strip()
    print(versions)
    if args.keep:
        args.keep.mkdir(parents=True)
        rows = measure(args, args.keep.resolve())
    else:
        with tempfile.TemporaryDirectory(prefix="coil-outputs-") as directory:
            rows = measure(args, Path(directory))
    if args.csv:
        write_csv(args.csv, rows)
    if args.json:
        args.json.write_text(json.dumps({"versions": versions, "samples": rows}, indent=2) + "\n")


if __name__ == "__main__":
    main()
