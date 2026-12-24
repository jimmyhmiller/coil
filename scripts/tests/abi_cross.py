"""Freestanding runners for the C ABI signature generator, on Linux; ARMv4T's, which
QEMU runs as a whole board, on macOS too.

The program checks both tests/wasm/abi.c's fixed cases and the generated
arguments and results. The RV32IMC, ARMv4T and Thumb programs need soft-float compiler-rt.
A large Windows frame needs __chkstk. Set RV32_BUILTINS, ARMV4T_BUILTINS or WIN64_BUILTINS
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
V4T = "armv4t-none-eabi"
THUMB = "thumbv4t-none-eabi"
BOARD = (V4T, THUMB)
TARGETS = (ARM, RV, *BOARD, WIN)
# What each is called when its runtime routines are asked for, and how Zig is.
BUILTINS = {
    RV: ("RV32_BUILTINS", ["riscv32-freestanding-none", "-mcpu=generic_rv32+m+c"], "libbuiltins.a"),
    V4T: ("ARMV4T_BUILTINS", ["arm-freestanding-eabi", "-mcpu=arm7tdmi"], "libbuiltins.a"),
    WIN: ("WIN64_BUILTINS", ["x86_64-windows-msvc"], "compiler_rt.lib"),
}
BUILTINS[THUMB] = BUILTINS[V4T]
FLAGS = {RV: ["-march=rv32imc", "-mabi=ilp32"], V4T: ["-mcpu=arm7tdmi", "-marm", "-mfloat-abi=soft"],
         THUMB: ["-mcpu=arm7tdmi", "-mthumb", "-mfloat-abi=soft"]}


def run(work: Path, *cmd: str | Path) -> None:
    subprocess.run(cmd, cwd=work, check=True, timeout=180)


def builtins(work: Path, target: str) -> Path:
    variable, flags, out = BUILTINS[target]
    if supplied := os.environ.get(variable):
        return Path(supplied).resolve()
    (work / "builtins.zig").touch()
    run(work, os.environ.get("ZIG", "zig"), "build-lib", "-target", *flags, "-OReleaseSmall",
        "-fcompiler-rt", f"-femit-bin={out}", "builtins.zig")
    return work / out


def check(work: Path, target: str, compiler: str, backend: str, descriptions: list[str]) -> int:
    flags = FLAGS.get(target, [])
    objs = ["abi.c.o", "abi-cross.c.o", "shapes.c.o"]
    for src, obj in zip([TESTS / "abi.c", TESTS / "abi-cross.c", "shapes.c"], objs):
        run(work, "clang", "-target", target, *flags, "-ffreestanding", "-fno-builtin", "-O2",
            "-fno-stack-protector", "-Wno-psabi", "-c", src, "-o", obj)
    if target in BUILTINS:
        objs.append(str(builtins(work, target)))
    if target == WIN:
        runner = [os.environ.get("WINE") or shutil.which("wine64") or "wine", "./test.exe"]
    elif target in BOARD:
        runner = ["qemu-system-arm", "-M", "versatilepb", "-cpu", "arm926", "-display", "none", "-semihosting", "-kernel", "test.exe"]
    else:
        runner = [f"qemu-{target.split('-')[0]}", "./test.exe"]
    failures = 0
    # The native backend compiles for these at the first two levels.
    for level in (0, 1) if target in BOARD and backend == "native" else (0, 2):
        for src in (TESTS / "abi.coil", Path("shapes.coil")):
            run(work, compiler, "build", src, "--target", target, "--backend", backend, f"-O{level}",
                "--emit", "obj", "--quiet", "-o", src.name + ".o")
        inputs = ["abi.coil.o", "shapes.coil.o", *objs]
        if target == WIN:
            run(work, "lld-link", "/nodefaultlib", "/entry:entry", "/subsystem:console", "/out:test.exe", *inputs)
        else:
            run(work, "ld.lld", "-static", *(["--image-base=0x10000"] if target in BOARD else []), "-o", "test.exe", *inputs)
        code = subprocess.run(runner, cwd=work, timeout=120).returncode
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
