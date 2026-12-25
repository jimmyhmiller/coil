#!/usr/bin/env python3
"""`dev.py build full --no-install`, which installs nothing, and `dev.py install` into a
home that has no coil: the verified compiler and the tools of the same build are there,
and nothing an earlier build left.

    scripts/tests/build-install.py HOME [--short | --no-fixpoint]

CI builds and installs its toolchain with this. HOME is a directory that is not
there yet or is empty; the compiler goes to HOME/.local/bin/coil. What compiling caches
stays where it is for the checks that follow.
"""
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import dev  # noqa: E402

if len(sys.argv) < 2 or sys.argv[2:] not in ([], ["--short"], ["--no-fixpoint"]):
    raise SystemExit(__doc__)
home = Path(sys.argv[1]).resolve()
if home.exists() and any(home.iterdir()):
    raise SystemExit(f"build-install: {home} is not empty")
home.mkdir(parents=True, exist_ok=True)
built = ROOT / "build" / "bin"
built.mkdir(parents=True, exist_ok=True)
STALE = "#!/bin/sh\necho an earlier build\n"
for tool in dev.TOOLS:
    (built / f"coil-{tool}").write_text(STALE)
    (built / f"coil-{tool}").chmod(0o755)

env = {**os.environ, "HOME": str(home), "XDG_CACHE_HOME": os.environ.get("XDG_CACHE_HOME", str(Path.home() / ".cache"))}
env.pop("COIL_SKIP_INSTALL", None)
subprocess.run([sys.executable, str(ROOT / "scripts/dev.py"), "build", "full", "--no-install", *sys.argv[2:]], env=env, check=True)
installed = home / ".local" / "bin"
assert not installed.exists(), f"--no-install installed {sorted(installed.iterdir())}"
for tool in dev.TOOLS:
    assert (built / f"coil-{tool}").read_bytes() != STALE.encode(), f"coil-{tool}: not built"
subprocess.run([sys.executable, str(ROOT / "scripts/dev.py"), "install", "--source", str(built / "coil"),
                "--dest", str(installed / "coil")], env=env, check=True)
assert (installed / "coil").is_file(), f"nothing was installed: {sorted(home.rglob('*'))[:20]}"
for tool in dev.TOOLS:
    there = (installed / f"coil-{tool}").read_bytes()
    assert there != STALE.encode(), f"coil-{tool}: an earlier build's was installed"
    assert there == (built / f"coil-{tool}").read_bytes(), f"coil-{tool}: not the one built"
formatted = subprocess.run([str(installed / "coil"), "fmt", "-"], input="(defn  f [] (-> i64) 0)\n",
                           cwd=home, text=True, capture_output=True, timeout=60)
assert formatted.returncode == 0 and formatted.stdout.startswith("(defn f []"), formatted
print("build and install: PASS")
