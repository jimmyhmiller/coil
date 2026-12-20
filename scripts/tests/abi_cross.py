"""Freestanding runners for the C ABI signature generator on Linux.

The program checks both tests/wasm/abi.c's fixed cases and the generated
arguments and results. The RV32IMC program needs soft-float compiler-rt.
A large Windows frame needs __chkstk. Set RV32_BUILTINS or WIN64_BUILTINS
to the platform runtime archive, or use Zig to build it.
"""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

TESTS = Path(__file__).resolve().parents[2] / "tests/wasm"
ARM = "aarch64-unknown-linux-gnu"
RV = "riscv32-unknown-none-elf"
WIN = "x86_64-pc-windows-msvc"
TARGETS = (ARM, RV, WIN)


def run(work: Path, *cmd: str | Path) -> None:
    subprocess.run(cmd, cwd=work, check=True, timeout=180)


def builtins(work: Path, target: str) -> Path:
    rv = target == RV
    if supplied := os.environ.get("RV32_BUILTINS" if rv else "WIN64_BUILTINS"):
        return Path(supplied).resolve()
    (work / "builtins.zig").touch()
    flags = ["riscv32-freestanding-none", "-mcpu=generic_rv32+m+c"] if rv else ["x86_64-windows-msvc"]
    out = "libbuiltins.a" if rv else "compiler_rt.lib"
    run(work, os.environ.get("ZIG", "zig"), "build-lib", "-target", *flags, "-OReleaseSmall",
        "-fcompiler-rt", f"-femit-bin={out}", "builtins.zig")
    return work / out


def check(work: Path, target: str, compiler: str, backend: str, descriptions: list[str]) -> int:
    flags = ["-march=rv32imc", "-mabi=ilp32"] if target == RV else []
    objs = ["abi.c.o", "abi-cross.c.o", "shapes.c.o"]
    for src, obj in zip([TESTS / "abi.c", TESTS / "abi-cross.c", "shapes.c"], objs):
        run(work, "clang", "-target", target, *flags, "-ffreestanding", "-fno-builtin", "-O2",
            "-fno-stack-protector", "-Wno-psabi", "-c", src, "-o", obj)
    if target in (RV, WIN):
        objs.append(str(builtins(work, target)))
    if target == WIN:
        runner = os.environ.get("WINE") or shutil.which("wine64") or "wine"
    else:
        runner = f"qemu-{target.split('-')[0]}"
    failures = 0
    for level in (0, 2):
        for src in (TESTS / "abi.coil", Path("shapes.coil")):
            run(work, compiler, "build", src, "--target", target, "--backend", backend, f"-O{level}",
                "--emit", "obj", "--quiet", "-o", src.name + ".o")
        inputs = ["abi.coil.o", "shapes.coil.o", *objs]
        if target == WIN:
            run(work, "lld-link", "/nodefaultlib", "/entry:entry", "/subsystem:console", "/out:test.exe", *inputs)
        else:
            run(work, "ld.lld", "-static", "-o", "test.exe", *inputs)
        code = subprocess.run([runner, "./test.exe"], cwd=work, timeout=120).returncode
        label = f"{target} {backend} -O{level}"
        if code == 0:
            print(f"ok   {label}: 1025 fixed inputs, {len(descriptions)} generated calls")
            continue
        print(f"FAIL {label}: exit {code}")
        if 8 <= code < 248:
            for i in range(code - 8, len(descriptions), 240):
                print(f"  possible failing call {i}: {descriptions[i]}")
        failures += 1
    return failures
