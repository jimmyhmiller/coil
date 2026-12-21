#!/usr/bin/env python3
"""COMPREHENSIVE: the x86-64 Linux half, run on a remote host over ssh.

    scripts/tests/x64-host.py [--host HOST]      (default $COIL_X64_HOST or computer.jimmyhmiller.com)

Copies this working tree's tracked files to the host, then there: builds the
Linux compiler from the committed seed as `dev.py build full` does (its fixpoint
is its native-backend object), runs the runtime corpus on it with the LLVM
backend and with the native backend, and the command line's `check` section,
installs it into a private prefix there and runs the coil.jit sessions and the
REPL with that toolchain, through LLVM ORC and through the native backend alone
(`--jit=native`), the C ABI checks (LLVM and native against each other, and the
SysV eightbyte rules against gcc), the SIMD tests, the ELF writer's gate, the
native backend's own tests, the ELF reader's section count, and the LLVM-free
compiler's bootstrap (`dev.py build nollvm`). The host needs
LLVM 21, a C compiler, python3 and node.
When the host is unreachable this fails and says so: an x64 run that silently
did nothing would read as a pass. Run `dev.py test comprehensive --no-x64` to
leave it out deliberately.
"""

from __future__ import annotations

import argparse
import os
import shlex
import subprocess
import sys
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SSH = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10",
       "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3"]

REMOTE_SCRIPT = """
set -eu
cd {dir}/coil
echo "== bundled libcurl"; scripts/native/build-curl.sh >/dev/null
echo "== build the Linux compiler from the committed seed, its native-backend fixpoint checked (no install)"
python3 scripts/dev.py build full --no-install
# The compiler and workspace pin the same backend but have separate caches.
# Reuse the bootstrap's Git checkout so a slow second clone cannot consume
# the first corpus program's build timeout. Coil still checks origin and HEAD.
if [ -d src/compiler/.coil/deps ]; then
    mkdir -p .coil/deps
    cp -R src/compiler/.coil/deps/. .coil/deps/
fi
echo "== runtime corpus on Linux, LLVM backend"
python3 scripts/oracle.py corpus llvm --compiler build/bin/coil
echo "== runtime corpus on Linux, native backend"
python3 scripts/oracle.py corpus native --compiler build/bin/coil
echo "== the command line's check section on Linux: compile-time failures on the ELF loader and a --wrap-linked dylib"
COIL=build/bin/coil scripts/tests/fast/cli.sh check
echo "== install into a private prefix: a coil.jit program's source graph reads the toolchain's coil.jit unit"
python3 scripts/dev.py install --source build/bin/coil --dest "$HOME/{dir}/prefix/bin/coil"
echo "== coil.jit sessions and the REPL, through LLVM ORC and through the native backend alone (--jit=native)"
python3 scripts/tests/jit-static-session.py "$HOME/{dir}/prefix/bin/coil"
python3 scripts/tests/jit-static-session.py "$HOME/{dir}/prefix/bin/coil" --jit=native
python3 scripts/tests/jit-single-form.py "$HOME/{dir}/prefix/bin/coil"
python3 scripts/tests/jit-single-form.py "$HOME/{dir}/prefix/bin/coil" --backend native
echo "== the C ABI on Linux: LLVM and native, each against the other, and the SysV eightbyte rules against gcc"
python3 scripts/tests/c-abi.py --compiler build/bin/coil
scripts/compiler/oracle/x64/gate-cabi.sh build/bin/coil
echo "== SIMD semantics and differential tests, as CI's Linux job runs them"
python3 scripts/tests/comprehensive.py --compiler build/bin/coil --only simd
echo "== ELF output"
scripts/compiler/oracle/x64/gate-elf.sh build/bin/coil
echo "== the native backend's own tests: rules, linking, calls, CIR, the fuzzers"
python3 scripts/tests/native-backend.py build/bin/coil
echo "== an LLVM -O0 object with more sections than e_shnum counts still links"
python3 scripts/tests/elf-many-sections.py build/bin/coil
echo "== the LLVM-free Linux compiler from its committed seed (else the compiler built above): no libLLVM, its fixpoint, the corpus"
PATH="$PWD/build/bin:$PATH" python3 scripts/dev.py build nollvm
echo "x64 host: PASS"
"""


def ssh(host: str, command: str, **kwargs) -> subprocess.CompletedProcess:
    return subprocess.run([*SSH, host, command], **kwargs)


def copy_tree(host: str, root: Path, dest: str) -> bool:
    files = subprocess.run(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
                           cwd=root, capture_output=True, check=True).stdout
    present = b"\0".join(f for f in files.split(b"\0") if f and (root / f.decode()).exists())
    print(f"== copying {root} to {host}:~/{dest}", flush=True)
    # macOS tar would also send extended attributes GNU tar on the host warns about.
    tar = subprocess.Popen(["tar", "--no-mac-metadata", "--no-xattrs", "--null", "-T", "-", "-czf", "-"],
                           cwd=root, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                           env={**os.environ, "COPYFILE_DISABLE": "1"})
    untar = subprocess.Popen([*SSH, host,
                              f"mkdir -p {dest} && tar -xzf - -C {dest}"], stdin=tar.stdout)
    tar.stdin.write(present)
    tar.stdin.close()
    tar.stdout.close()
    return untar.wait() == 0 and tar.wait() == 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--host", default=os.environ.get("COIL_X64_HOST", "computer.jimmyhmiller.com"))
    parser.add_argument("--keep", action="store_true", help="leave the remote copy for inspection")
    args = parser.parse_args()

    probe = ssh(args.host, "uname -sm", capture_output=True, text=True, timeout=30)
    if probe.returncode != 0 or probe.stdout.split() != ["Linux", "x86_64"]:
        print(f"FAIL the x64 host {args.host} is unreachable or not x86-64 Linux "
              f"({(probe.stdout + probe.stderr).strip()[:300]}); run with --no-x64 to leave it out")
        return 1
    remote = f"coil-comprehensive-x64-{uuid.uuid4().hex[:8]}"
    if not copy_tree(args.host, ROOT, f"{remote}/coil"):
        print(f"FAIL could not copy {ROOT} to the x64 host")
        return 1
    try:
        # Preserve output on the host as well as streaming it. If a connection
        # drops, retrieving this file keeps the useful failure instead of forcing
        # another full bootstrap just to recover its diagnostics.
        command = ("set -o pipefail; PYTHONUNBUFFERED=1 bash -c "
                   + shlex.quote(REMOTE_SCRIPT.format(dir=remote))
                   + " 2>&1 | tee " + shlex.quote(f"{remote}/run.log")
                   + "; result=${PIPESTATUS[0]}; printf '%s\\n' \"$result\" > "
                   + shlex.quote(f"{remote}/exit-status") + "; exit \"$result\"")
        result = ssh(args.host, "bash -c " + shlex.quote(command), timeout=1800)
        return 0 if result.returncode == 0 else 1
    finally:
        logs = ROOT / "build" / "test-logs"
        logs.mkdir(parents=True, exist_ok=True)
        local_log = logs / f"{remote}.log"
        with local_log.open("wb") as output:
            saved = ssh(args.host, "cat " + shlex.quote(f"{remote}/run.log"),
                        stdout=output, stderr=subprocess.PIPE, timeout=30)
        if saved.returncode == 0:
            print(f"Linux host log: {local_log}", flush=True)
        else:
            print(f"Linux host log could not be retrieved; remote copy: {remote}", flush=True)
        if not args.keep and saved.returncode == 0:
            ssh(args.host, f"rm -rf {remote}", timeout=120)


if __name__ == "__main__":
    raise SystemExit(main())
