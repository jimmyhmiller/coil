#!/usr/bin/env python3
"""A release archive as someone who downloaded it has it: unpacked in a directory of its own,
away from any checkout, with nothing of this environment but the system's PATH.

    check-package.py ARCHIVE --version X.Y.Z --commit SHA
"""
from __future__ import annotations

import argparse
import platform
import re
import subprocess
import tarfile
import tempfile
from pathlib import Path

HELLO = '(module hello)\n(defn main [] (-> i64) (println "hello {}" (+ 40 2)) 0)\n'
TESTS = '(module sums)\n(deftest adds (assert-eq (+ 2 2) 4))\n'
FETCH = Path(__file__).resolve().parents[2] / "tests/http/client_compile.coil"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive")
    parser.add_argument("--version", required=True)
    parser.add_argument("--commit", required=True)
    args = parser.parse_args()
    # Not under /tmp: the compiler looks for its library from the working directory up too.
    with tempfile.TemporaryDirectory(prefix="coil-package-", dir="/var/tmp") as raw:
        root = Path(raw).resolve()
        prefix, work = root / "coil", root / "work"
        prefix.mkdir()
        work.mkdir()
        with tarfile.open(args.archive) as archive:
            archive.extractall(prefix, filter="data")
        env = {"HOME": str(root / "home"), "PATH": f"{prefix}/bin:/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C.UTF-8"}
        (root / "home").mkdir()

        def run(what: str, *command: str, wanted: str | None = None, given: str | None = None) -> str:
            ran = subprocess.run(command, cwd=work, env=env, input=given, text=True, timeout=900,
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            if ran.returncode != 0 or (wanted is not None and wanted not in ran.stdout):
                raise SystemExit(f"check-package: FAIL: {what}: {' '.join(command)} exited {ran.returncode}"
                                 f"{f', wanted {wanted!r}' if wanted else ''}:\n{ran.stdout[-4000:]}")
            print(f"ok   {what}", flush=True)
            return ran.stdout

        said = run("the version", "coil", "--version")
        if not re.fullmatch(rf"coil {re.escape(args.version)} \(commit {args.commit[:12]}, \d{{4}}-\d\d-\d\d\)\n", said):
            raise SystemExit(f"check-package: FAIL: this is not {args.version} of {args.commit}: {said}")
        run("its own library", "coil", "--print-stdlib-path", wanted=str(prefix))
        (work / "hello.coil").write_text(HELLO)
        (work / "sums.coil").write_text(TESTS)
        (work / "fetch.coil").write_text(FETCH.read_text())
        run("coil run", "coil", "run", "hello.coil", wanted="hello 42")
        run("a release build", "coil", "build", "hello.coil", "--release", "-o", "hello")
        run("what it built", "./hello", wanted="hello 42")
        run("coil test", "coil", "test", "sums.coil")
        run("a program with the bundled libcurl", "coil", "build", "fetch.coil", "-o", "fetch")
        run("coil fmt", "coil", "fmt", "-", given="(defn  f [] (-> i64) 0)\n", wanted="(defn f []")
        run("coil guide", "coil", "guide", "gotchas", wanted="NaN")
        run("coil repl", "coil", "repl", given="(+ 40 2)\n", wanted="42")
        # Only what every machine of its kind has.
        mac = platform.system() == "Darwin"
        for tool in sorted((prefix / "bin").glob("coil*")):
            if not tool.is_file() or tool.suffix:
                continue
            linked = run(f"what {tool.name} links", *(["otool", "-L"] if mac else ["ldd"]), str(tool)).splitlines()
            names = [line.split()[0] for line in (linked[1:] if mac else linked) if line.strip()]
            wrong = [n for n in names if not (n.startswith("/usr/lib/") if mac else
                     re.match(r"(linux-vdso|lib(c|m|dl|pthread|rt|gcc_s))\.so|/lib64/ld-linux", n))]
            if wrong:
                raise SystemExit(f"check-package: FAIL: {tool.name} needs {wrong}")
    print("check-package: PASS")


if __name__ == "__main__":
    main()
