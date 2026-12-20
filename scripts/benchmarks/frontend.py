#!/usr/bin/env python3
"""Measure Coil in fresh processes, serially, on this checkout.

    python3 scripts/dev.py benchmark frontend
    python3 scripts/dev.py benchmark frontend calc-check calc-build --repeat 5
    python3 scripts/dev.py benchmark frontend compiler-check --meta-opt 3 --warmup 1
    python3 scripts/dev.py benchmark frontend compiler-build compiler-native-release
    ... --compiler build/bin/coil-candidate --save base.json
    ... --compare base.json

Checks run by default. Builds also measure code generation and linking.
Wall time covers the command. --timings spans are inclusive. A phase's RSS
is the high-water mark through that phase. The malloc measurement is bytes
in use at the boundary. Both use MiB, including in the *_mb JSON fields.
Lint is opt-in and reports phase CPU time without --timings.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
import tomllib

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "compiler"))
import project_config  # noqa: E402

MIB = 1 << 20
HELLO = '(module hello)\n(import "coil.io" :use *)\n(defn main [] (-> i64) (println "hello") 0)\n'


def entry(directory):
    with (ROOT / directory / "Coil.toml").open("rb") as f:
        return tomllib.load(f)["package"]["entry"]


# Compile just the named entry. A package build can also build tool artifacts.
PROJECTS = {"hello": None, "calc": "examples/calc", "statemachine": "examples/statemachine",
            "compiler": "src/compiler"}
DEFAULTS = [f"{p}-check" for p in PROJECTS]
WORKLOADS = DEFAULTS + ["compiler-lint"] + [
    f"{p}-{kind}" for p in PROJECTS for kind in ("build", "release", "native-release")
]

# REWRITE_PHASES reports cumulative process CPU and RSS at each boundary.
PHASES = {"start": "driver.setup", "load": "frontend.load", "transforms": "frontend.transforms",
          "check": "frontend.check", "checkers": "frontend.checkers", "lower": "backend.lower",
          "codegen": "backend.codegen", "link": "driver.link"}


def measurements(out, command):
    result = {"exit": 0}
    if sys.platform == "darwin":
        rss = re.search(r"(\d+)\s+maximum resident set size", out)
        footprint = re.search(r"(\d+)\s+peak memory footprint", out)
        instructions = re.search(r"(\d+)\s+instructions retired", out)
        if footprint:
            result["peak_footprint_mb"] = int(footprint[1]) / MIB
        if instructions:
            result["instructions_g"] = int(instructions[1]) / 1e9
        cpu = re.search(r"([\d.]+) user\s+([\d.]+) sys", out)
    else:
        rss = re.search(r"Maximum resident set size \(kbytes\):\s*(\d+)", out)
        cpu = re.search(r"User time \(seconds\):\s*([\d.]+)\s+System time \(seconds\):\s*([\d.]+)", out)
    if not rss or not cpu:
        raise ValueError("missing process RSS or CPU time from /usr/bin/time")
    result["peak_rss_mb"] = int(rss[1]) / (MIB if sys.platform == "darwin" else 1024)
    result["cpu_s"] = float(cpu[1]) + float(cpu[2])

    phases = {}
    previous = 0
    for mark, cpu_ms, peak, unit, extra in re.findall(
            r"^phase (\w+): (\d+) ms of CPU; peak (\d+) (Mi?B)(.*)$", out, re.M):
        name = PHASES.get(mark, mark)
        if name in phases:
            raise ValueError(f"multiple compilations reached {name}")
        phases[name] = {"cpu_ms": int(cpu_ms) - previous}
        previous = int(cpu_ms)
        # Older compilers labeled this MB and assumed Darwin's ru_maxrss units.
        if unit == "MiB" or sys.platform == "darwin":
            phases[name]["peak_rss_mb"] = int(peak)
        live = re.search(r"malloc holds (\d+) bytes", extra)
        if live:
            phases[name]["live_mb"] = int(live[1]) / MIB
    # The load measurement is also available on older compilers.
    for span, live in re.findall(r"^coil-profile\tarena.live\t([^\t]+)\t(\d+)$", out, re.M):
        phases.setdefault(span, {}).setdefault("live_mb", int(live) / MIB)
    for ms, calls, name in re.findall(r"^ *([\d.]+) +\d+% +(\d+) +([\w.-]+)$", out, re.M):
        phases.setdefault(name, {}).update(ms=float(ms), calls=int(calls))
    if "live_mb" not in phases.get("frontend.load", {}) or "cpu_ms" not in phases.get("frontend.check", {}):
        raise ValueError("missing load memory or check phase")
    if command != "lint" and not all("ms" in phases[p] for p in ("frontend.load", "frontend.check")):
        raise ValueError("missing --timings table")
    if command == "build" and "ms" not in phases.get("backend.codegen", {}):
        raise ValueError("missing code generation timings")
    result["phases"] = phases
    return result


def run(compiler, name, scratch, meta_opt):
    project, kind = name.split("-", 1)
    directory = PROJECTS[project]
    cwd = ROOT / directory if directory else scratch
    if kind == "lint":
        args = ["lint", entry(directory)]  # lint does not accept --timings or --meta-opt
    else:
        source = entry(directory) if directory else "hello.coil"
        args = ["check" if kind == "check" else "build", source, "--timings"]
        if meta_opt is not None:
            args.append(f"--meta-opt={meta_opt}")
        if kind != "check":
            args.extend(["-o", str(scratch / "program")])
        if kind in ("release", "native-release"):
            args.append("--release")
        if kind == "native-release":
            args.extend(["--backend", "native"])
    env = dict(os.environ, COIL_TRACE="1", REWRITE_PHASES="1", LC_ALL="C")
    cmd = ["/usr/bin/time", "-l" if sys.platform == "darwin" else "-v", compiler, *args]
    started = time.perf_counter()
    proc = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, errors="replace")
    wall = time.perf_counter() - started
    try:
        if proc.returncode:
            raise ValueError(f"exit {proc.returncode}")
        sample = measurements(proc.stderr, args[0])
    except ValueError as e:
        raise SystemExit(f"{name}: {e}\n{proc.stdout[-2000:]}{proc.stderr[-3000:]}") from e
    sample["wall_s"] = wall
    return sample


def medians(rows):
    """Only report a metric at the top level when every repetition measured it."""
    result = {}
    for key, value in rows[0].items():
        if all(key in row for row in rows):
            values = [row[key] for row in rows]
            result[key] = medians(values) if isinstance(value, dict) else statistics.median(values)
    return result


def show(name, result, base):
    def metrics(row, prior, fields):
        parts = []
        for key, label, unit, precision in fields:
            if key not in row:
                continue
            value = row[key]
            old = prior.get(key)
            change = f" ({(value / old - 1):+.1%})" if old else ""
            parts.append(f"{label} {value:.{precision}f}{unit}{change}")
        return "  ".join(parts)

    totals = [("wall_s", "wall", "s", 3), ("cpu_s", "CPU", "s", 2),
              ("instructions_g", "instructions", "G", 3),
              ("peak_rss_mb", "peak RSS", " MiB", 1), ("peak_footprint_mb", "peak footprint", " MiB", 1)]
    details = [("ms", "wall", " ms", 2), ("cpu_ms", "CPU", " ms", 0),
               ("peak_rss_mb", "RSS so far", " MiB", 0), ("live_mb", "malloc in use", " MiB", 1),
               ("calls", "calls", "", 0)]
    print(f"{name}  {metrics(result, base, totals)}")
    for phase, row in result["phases"].items():
        if row:
            prior = base.get("phases", {}).get(phase, {})
            print(f"    {phase:22}  {metrics(row, prior, details)}")
    sys.stdout.flush()


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("names", nargs="*", help="checks by default. Choices: " + ", ".join(WORKLOADS))
    ap.add_argument("--compiler", default="coil")
    ap.add_argument("--save", type=Path, help="save the medians and individual measurements as JSON")
    ap.add_argument("--compare", type=Path, help="show changes from a saved run")
    ap.add_argument("--warmup", type=int, default=0, help="unmeasured runs per workload")
    ap.add_argument("--repeat", type=int, default=1, help="measured runs per workload")
    ap.add_argument("--meta-opt", type=int, choices=range(4), help="set the compile-time optimization level")
    args = ap.parse_args()
    names = args.names or DEFAULTS
    for name in names:
        if name not in WORKLOADS:
            ap.error(f"unknown workload {name}. Choose from {', '.join(WORKLOADS)}")
    if args.repeat < 1 or args.warmup < 0:
        ap.error("--repeat must be positive and --warmup nonnegative")
    if "compiler-lint" in names and args.meta_opt is not None:
        ap.error("lint cannot take --meta-opt. Select check or build workloads explicitly.")
    if sys.platform not in ("darwin", "linux") or not os.access("/usr/bin/time", os.X_OK):
        ap.error("profiling needs /usr/bin/time on macOS or GNU time on Linux")
    project_config.clear()
    compiler = shutil.which(args.compiler)
    if not compiler:
        ap.error(f"compiler not found: {args.compiler}")
    compiler = str(Path(compiler).resolve())
    info = subprocess.run([compiler, "--version"], capture_output=True, text=True)
    version = info.stdout.strip()
    if info.returncode or not version:
        why = info.stderr.strip() or (f"exit {info.returncode}" if info.returncode else "empty --version")
        ap.error(f"cannot identify compiler {compiler}: {why}")
    with open(compiler, "rb") as f:
        digest = hashlib.file_digest(f, "sha256").hexdigest()
    level = "default" if args.meta_opt is None else str(args.meta_opt)
    print(f"{version} ({digest[:12]})  |  median of {args.repeat}, {args.warmup} warmup(s)"
          f"  |  meta-opt {level}", flush=True)
    base = {}
    if args.compare:
        try:
            base = json.loads(args.compare.read_text())
        except (OSError, ValueError) as e:
            ap.error(f"cannot read {args.compare}: {e}")
        for name in names:
            prior = base.get(name) if isinstance(base, dict) else None
            if (not isinstance(prior, dict) or prior.get("exit") != 0
                    or not isinstance(prior.get("phases"), dict)
                    or not isinstance(prior.get("wall_s"), (int, float))):
                ap.error(f"{name} has no successful baseline in {args.compare}")
    results = {}
    with tempfile.TemporaryDirectory(prefix="coil-frontend-") as tmp:
        scratch = Path(tmp)
        (scratch / "hello.coil").write_text(HELLO)
        for name in names:
            for _ in range(args.warmup):
                run(compiler, name, scratch, args.meta_opt)
            samples = [run(compiler, name, scratch, args.meta_opt) for _ in range(args.repeat)]
            summary = medians(samples)
            show(name, summary, base.get(name, {}))
            results[name] = dict(summary, samples=samples, compiler=version, compiler_sha256=digest,
                                 platform=sys.platform, meta_opt=args.meta_opt, warmup=args.warmup)
    if args.save:
        try:
            args.save.write_text(json.dumps(results, indent=2) + "\n")
        except OSError as e:
            ap.error(f"cannot save {args.save}: {e}")


if __name__ == "__main__":
    main()
