#!/usr/bin/env python3
"""Compile the pinned Stogir Wasm emitter itself to wasm32 and wasm64.

Each instance emits both widths. Compare its bytes to the same client
compiled to native code and execute each generated module. --measure adds
a small end-to-end timing comparison using the real JSON tape benchmark.
"""
from __future__ import annotations

import argparse
import os
from pathlib import Path
import statistics
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
HOST = ROOT / "src/tooling/wasm-host/run-standalone.mjs"
sys.path.insert(0, str(ROOT / "scripts/compiler"))
import native_backend  # noqa: E402


def run(*args, cwd=ROOT, isolated=False):
    env = dict(os.environ)
    if isolated:
        env.update(PATH="/nonexistent", LLVM_CONFIG="/nonexistent")
    return subprocess.run(list(map(str, args)), cwd=cwd, env=env, check=True,
                          stdout=subprocess.PIPE, stdin=subprocess.DEVNULL, timeout=600).stdout


def emitters(coil: Path, work: Path) -> None:
    tests = native_backend.checkout() / "tests"
    native = work / "emitter"
    run(coil, "build", "wasm-only.coil", "--backend", "native", "-O0", "-o", native, cwd=tests)
    for guest in ("wasm32", "wasm64"):
        emitter = work / f"emitter-{guest}.wasm"
        run(coil, "build", "wasm-only.coil", "--target", guest, "--backend", "wasm", "-O2",
            "-o", emitter, cwd=tests)
        run("wasm-tools", "validate", emitter)
        for target in ("wasm32", "wasm64"):
            for level in ("0", "2"):
                for kind in ("wasm", "object"):
                    path = work / f"{guest}-{target}-O{level}.{kind}"
                    expected = path.with_suffix(".reference")
                    run(native, target, level, kind, expected, isolated=True)
                    run("node", HOST, "--file", path, emitter, target, level, kind, path)
                    if path.read_bytes() != expected.read_bytes():
                        raise SystemExit(f"{path.name} differs from the native emitter")
                    run("wasm-tools", "validate", path)
                    if kind == "wasm":
                        run("node", tests / "output-optimization.mjs", target, level, path)
                        run("node", tests / "output-wide.mjs", path)
                print(f"ok   {guest} emitted {target} O{level} module and object, identical bytes", flush=True)


def measure(coil: Path, work: Path) -> None:
    fixture = work / "records.json"
    record = '{"name":"π","values":[null,12,"hey",{}]}'
    fixture.write_text("[" + ",".join([record] * 1800) + "]", encoding="utf-8")
    expected = b"810050\n"  # 50 parses of (1 + 1800 * 9) tokens
    print("JSON tape, 50 parses per process, median of three launches including startup")
    print("target   backend  level  build-ms    bytes  run-ms")
    for target in ("host", "wasm32", "wasm64"):
        wasm = target != "host"
        flags = ["--target", target] if wasm else []
        for backend in (("wasm", "llvm") if wasm else ("native", "llvm")):
            for level in ("-O0", "-O2"):
                out = work / f"json-{target}-{backend}{level}"
                command = ["node", HOST, "--file", fixture] if wasm else []
                start = time.perf_counter()
                run(coil, "build", "src/benchmarks/json_tape.coil", *flags, "--backend", backend, level, "-o", out)
                build = time.perf_counter() - start
                if wasm:
                    run("wasm-tools", "validate", out)
                runs = []
                for _ in range(3):
                    start = time.perf_counter()
                    actual = run(*command, out, fixture, "50")
                    runs.append(time.perf_counter() - start)
                    if actual != expected:
                        raise SystemExit(f"{out.name} gave {actual!r}, expected {expected!r}")
                print(f"{target:8} {backend:8} {level:5} {build*1000:9.1f} {out.stat().st_size:8} "
                      f"{statistics.median(runs)*1000:7.1f}", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, required=True)
    parser.add_argument("--measure", action="store_true", help="also time host and Wasm programs (needs LLVM)")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="wasm-emitter-") as directory:
        emitters(args.compiler.resolve(), Path(directory))
        if args.measure:
            measure(args.compiler.resolve(), Path(directory))
