#!/usr/bin/env python3
"""The native backend's own tests: its tools/check.py, from its checkout
(scripts/compiler/native_backend.py), run with the given compiler.

    scripts/tests/native-backend.py <coil> [--count N] [--part NAME] ...
    scripts/tests/native-backend.py <coil> --short
    scripts/tests/native-backend.py --pin
    scripts/tests/native-backend.py --latest

The backend is a repository of its own (coil-stogir-declarative); what its
tests are and what each checks is in its tools/check.py. Its own CI runs them
for every commit on its main, so Coil's runs what can go wrong here alone:

  --short  whether this Coil compiles the backend rightly: every rewrite rule and
           fact against the meanings of the nodes, and random CIR programs, the
           same each time, interpreted and compiled;
  --pin    whether the commit pinned in Coil.toml is one of the backend's main,
           and its CI passed there: some of its jobs did, and none failed. One
           that never ran (GitHub had no Mac for it), or that a time limit
           ended, is said, and no failure;
  --latest prints the newest commit of the backend's main whose CI passed so and has
           ended, or the pinned one if none after it did. A release pins it.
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


def asked(dep: dict, path: str):
    """GitHub's answer about the backend's repository."""
    repository = dep["git"].removesuffix(".git").removeprefix("https://github.com/")
    request = urllib.request.Request(f"https://api.github.com/repos/{repository}/{path}?per_page=100")
    if token := os.environ.get("GITHUB_TOKEN"):
        request.add_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(request, timeout=60) as answer:
        return json.load(answer)


def ended_jobs(dep: dict, sha: str) -> dict[str, str]:
    """How each job of the backend's CI ended for the commit SHA; its status, if it has not."""
    def ended(job: dict) -> str:
        """How JOB ended: a step's time limit ends its job as a failure, which only a note on it tells apart."""
        if job["conclusion"] != "failure":
            return job["conclusion"] or job["status"]
        faults = [note["message"] for note in asked(dep, f"check-runs/{job['id']}/annotations") if note["annotation_level"] == "failure"]
        return "timed_out" if faults and all("has timed out after" in fault for fault in faults) else "failure"

    return {job["name"]: ended(job) for job in asked(dep, f"commits/{sha}/check-runs")["check_runs"]}


def passed(jobs: dict[str, str]) -> bool:
    return "success" in jobs.values() and "failure" not in jobs.values()


def latest() -> None:
    dep = native_backend.pinned()
    if "path" in dep:
        raise SystemExit(f"native-backend: pinned to a directory, {dep['path']}, not to a commit of its main")
    after = asked(dep, f"compare/{dep['sha']}...main")
    if after["status"] not in ("ahead", "identical"):
        raise SystemExit(f"native-backend: the pinned commit {dep['sha']} is not on the backend's main ({after['status']})")
    # The comparison is given oldest first and a page at a time; the main branch's own list, newest first.
    for commit in asked(dep, "commits"):
        if commit["sha"] == dep["sha"]:
            break
        jobs = ended_jobs(dep, commit["sha"])
        if passed(jobs) and not {"queued", "in_progress", "waiting", "pending", "requested"} & set(jobs.values()):
            print(commit["sha"])
            return
    print(dep["sha"])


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
    jobs = ended_jobs(dep, dep["sha"])
    for name, end in sorted(jobs.items()):
        print(f"  {end:12} {name}")
    if not passed(jobs):
        raise SystemExit(f"native-backend: FAIL — the backend's CI did not pass for the pinned commit {dep['sha']}")
    print(f"native-backend: {dep['sha']} is on the backend's main, and no job of its CI failed there")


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
    case ["--latest"]:
        latest()
    case [coil, "--short"]:
        short(str(Path(coil).resolve()))
    case [coil, *options]:
        check = native_backend.checkout() / "tools" / "check.py"
        if not check.is_file():
            raise SystemExit(f"native-backend: FAIL — the backend has no tools/check.py: {check}")
        os.execv(sys.executable, [sys.executable, str(check), str(Path(coil).resolve()), *options])
    case _:
        raise SystemExit(__doc__)
