#!/usr/bin/env python3
"""The native backend's own tests: its tools/check.py, from its checkout
(scripts/compiler/native_backend.py), run with the given compiler.

    scripts/tests/native-backend.py <coil> [--count N]

The backend is a repository of its own (coil-stogir-declarative); what its
tests are and what each checks is in its tools/check.py.
"""
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "compiler"))
import native_backend  # noqa: E402

if len(sys.argv) < 2:
    raise SystemExit(__doc__)
compiler = str(Path(sys.argv[1]).resolve())
check = native_backend.checkout() / "tools" / "check.py"
if not check.is_file():
    raise SystemExit(f"native-backend: FAIL — the backend has no tools/check.py: {check}")
os.execv(sys.executable, [sys.executable, str(check), compiler, *sys.argv[2:]])
