#!/usr/bin/env python3
"""The native backend's own tests: its tools/check.py, from its checkout
(scripts/compiler/native_backend.py), run with the given compiler.

    scripts/tests/native-backend.py <coil> [--count N] [--part NAME] ...
    scripts/tests/native-backend.py <coil> --short
    scripts/tests/native-backend.py --pin

The backend is a repository of its own (coil-stogir-declarative); what its
tests are and what each checks is in its tools/check.py. Its own CI runs them
for every commit on its main, so Coil's runs what can go wrong here alone:

  --short  whether this Coil compiles the backend rightly: every rewrite rule and
           fact against the meanings of the nodes, and random CIR programs, the
           same each time, interpreted and compiled;
  --pin    whether the commit pinned in Coil.toml is one of the backend's main,
           and its CI passed there: some of its jobs did, and none failed. One
           that never ran (GitHub had no Mac for it) is said, and no failure.
"""
import json
import os
import shlex
import subprocess
import sys
import tempfile
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "compiler"))
import native_backend  # noqa: E402
import project_config  # noqa: E402

# The tests of --short with the arguments of each run.
SHORT = {"rules": [[]], "cir-fuzz": [["250", "1"], ["250", "251"]]}


def pin() -> None:
    dep = native_backend.pinned()
    if "path" in dep:
        raise SystemExit(f"native-backend: FAIL — pinned to a directory, {dep['path']}, not to a commit of its main")
    with tempfile.TemporaryDirectory(prefix="native-backend-pin-") as raw:
        git, env = ["git", "-C", raw], native_backend.git_environment()
        subprocess.run([*git, "init", "-q"], check=True, env=env)
        # The commits alone, without their files.
        subprocess.run([*git, "fetch", "-q", "--filter=tree:0", dep["git"], "refs/heads/main"], check=True, env=env)
        on_main = subprocess.run([*git, "merge-base", "--is-ancestor", dep["sha"], "FETCH_HEAD"],
                                 capture_output=True, env=env).returncode == 0
    if not on_main:
        raise SystemExit(f"native-backend: FAIL — the pinned commit {dep['sha']} is not on the backend's main: "
                         "land it there first, and pin that commit")
    repository = dep["git"].removesuffix(".git").removeprefix("https://github.com/")
    request = urllib.request.Request(f"https://api.github.com/repos/{repository}/commits/{dep['sha']}/check-runs?per_page=100")
    if token := os.environ.get("GITHUB_TOKEN"):
        request.add_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(request, timeout=60) as answer:
        jobs = {job["name"]: job["conclusion"] or job["status"] for job in json.load(answer)["check_runs"]}
    for name, ended in sorted(jobs.items()):
        print(f"  {ended:12} {name}")
    if "success" not in jobs.values() or {"failure", "timed_out"} & set(jobs.values()):
        raise SystemExit(f"native-backend: FAIL — the backend's CI did not pass for the pinned commit {dep['sha']}")
    print(f"native-backend: {dep['sha']} is on the backend's main, and passed there")


def short(compiler: str) -> None:
    project_config.clear()
    tests = native_backend.checkout() / "tests"

    def check(name: str) -> str:
        """What is wrong, or nothing."""
        exe = Path(work) / name
        for argv in ([compiler, "build", str(tests / f"{name}.coil"), "--release", "-O1", "-o", str(exe)],
                     *([str(exe), *args] for args in SHORT[name])):
            ran = subprocess.run(argv, cwd=tests, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=600)
            if ran.returncode != 0:
                return f"{shlex.join(argv)} exited {ran.returncode}:\n{ran.stdout[-3000:]}"
        return ""

    with tempfile.TemporaryDirectory(prefix="native-backend-short-") as work, ThreadPoolExecutor() as pool:
        wrong = list(pool.map(check, SHORT))
    for name, what in zip(SHORT, wrong):
        print(f"ok   {name}" if not what else f"FAIL {name}: {what}")
    if any(wrong):
        raise SystemExit("native-backend: FAIL")


match sys.argv[1:]:
    case ["--pin"]:
        pin()
    case [coil, "--short"]:
        short(str(Path(coil).resolve()))
    case [coil, *options]:
        check = native_backend.checkout() / "tools" / "check.py"
        if not check.is_file():
            raise SystemExit(f"native-backend: FAIL — the backend has no tools/check.py: {check}")
        os.execv(sys.executable, [sys.executable, str(check), str(Path(coil).resolve()), *options])
    case _:
        raise SystemExit(__doc__)
