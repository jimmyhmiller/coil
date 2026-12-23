#!/usr/bin/env python3
"""`dev.py build full` installs the compiler and the tools it has just built.

The fixpoint takes minutes and is not what is asked here, so the compiler given
stands for the one rebootstrap.sh would make. The rest is what `build full`
runs: the tools are built by that compiler and installed, with it, for the user
whose HOME is a temporary directory. Beside the compiler are an earlier build's
tools, which must not be the ones installed.
"""
from pathlib import Path
import argparse
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
sys.path.insert(0, str(ROOT / "scripts" / "compiler"))
import dev  # noqa: E402
import toolchain_stamp  # noqa: E402

COMPILER = Path(sys.argv[1] if len(sys.argv) > 1 else os.environ["COIL"]).resolve()
STALE = "#!/bin/sh\necho an earlier build\n"
run = dev.execute


def execute(*command: str, **options) -> None:
    if command[0].endswith("rebootstrap.sh"):
        built = Path(command[1])
        shutil.copy2(COMPILER, built)
        toolchain_stamp.stamp_path(built).write_text(toolchain_stamp.digest() + "\n")
    elif "install" in command:
        # Warming the coil.jit unit compiles the whole compiler.
        run(*command, "--no-warm-unit", **options)
    else:
        run(*command, **options)


def build_full(work: Path, no_install: bool) -> tuple[Path, Path]:
    """`build full` into WORK/bin, over an earlier build's tools: that directory,
    and the HOME it was run with."""
    out, home = work / "bin", work / "home"
    out.mkdir(parents=True)
    home.mkdir()
    for tool in dev.TOOLS:
        (out / f"coil-{tool}").write_text(STALE)
        (out / f"coil-{tool}").chmod(0o755)
    os.environ["HOME"] = str(home)
    destination = dev.install_destination(None)
    assert destination.is_relative_to(home), f"this would install to {destination}"
    dev.build(argparse.Namespace(variant="full", output=str(out / "coil"), no_install=no_install))
    return out, home


dev.execute = execute
os.environ.pop("COIL_SKIP_INSTALL", None)
with tempfile.TemporaryDirectory(prefix="coil-build-install-") as raw:
    work = Path(raw).resolve()

    out, home = build_full(work / "installed", no_install=False)
    bin_dir = home / ".local" / "bin"
    assert (bin_dir / "coil").is_file(), f"nothing was installed: {sorted(home.rglob('*'))[:20]}"
    for tool in dev.TOOLS:
        installed = (bin_dir / f"coil-{tool}").read_bytes()
        assert installed != STALE.encode(), f"coil-{tool}: an earlier build's was installed"
        assert installed == (out / f"coil-{tool}").read_bytes(), f"coil-{tool}: not the one built"
    formatted = subprocess.run([str(bin_dir / "coil"), "fmt", "-"], input="(defn  f [] (-> i64) 0)\n",
                               cwd=work, text=True, capture_output=True, timeout=60)
    assert formatted.returncode == 0 and formatted.stdout.startswith("(defn f []"), formatted

    out, home = build_full(work / "kept", no_install=True)
    # What compiling caches in a HOME is no installation.
    assert not list(home.rglob("coil*/stdlib")) and not list(home.rglob("bin/coil*")), sorted(home.rglob("*"))[:20]
    for tool in dev.TOOLS:
        assert (out / f"coil-{tool}").read_bytes() != STALE.encode(), f"coil-{tool} was not built"
print("build and install: PASS")
