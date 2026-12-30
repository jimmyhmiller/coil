#!/usr/bin/env python3
"""Make a release of Coil and publish it on GitHub. .github/workflows/release.yml runs it.

    release.py [--if-due] [--version X.Y.Z]
    release.py --prepare-only [--version X.Y.Z]   # the commit alone, here: nothing is pushed

1. A commit on a branch of its own, release/vX.Y.Z, from main: the next minor version, the
   newest commit of the native backend whose CI passed, and the changelog's unreleased
   entries under the version's name.
2. On that commit, all of CI (ci.yml) and the archives (release-build.yml), side by side.
   GitHub cancels a job it finds no Mac for in fifteen minutes; that one is started again,
   for hours. Anything else that fails ends the release, and nothing is published.
3. The tag and the GitHub release, and then what its download addresses give, checked.
4. main gets the commit: as it is, or merged if main has moved.

--if-due does nothing if there was a release since Monday, or nothing changed since the last.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import tomllib
import urllib.request
from datetime import datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
VERSION_FILE = "src/compiler/src/cli.logic"
MANIFESTS = ("Coil.toml", "src/compiler/Coil.toml")
CHANGELOG = "CHANGELOG.md"
UNRELEASED = "## Unreleased\n"
TARGETS = ("aarch64-apple-darwin", "x86_64-unknown-linux-gnu")
# A job on GitHub ends after six hours; what is left is for publishing.
PATIENCE = timedelta(hours=5, minutes=15)


def say(text: str) -> None:
    print(f"release: {text}", flush=True)


def run(*command: str) -> str:
    ran = subprocess.run(command, cwd=ROOT, text=True, capture_output=True)
    if ran.returncode != 0:
        raise SystemExit(f"release: {' '.join(command)} exited {ran.returncode}:\n{ran.stdout}{ran.stderr}")
    return ran.stdout.strip()


def ask(*command: str) -> str:
    """A question to GitHub, asked again if it does not answer: a release waits for hours."""
    for wait in (5, 20, 60, 120, None):
        ran = subprocess.run(command, cwd=ROOT, text=True, capture_output=True)
        if ran.returncode == 0:
            return ran.stdout.strip()
        if wait is None:
            raise SystemExit(f"release: {' '.join(command)} exited {ran.returncode}:\n{ran.stderr}")
        time.sleep(wait)
    raise AssertionError


def numbers(version: str) -> tuple[int, ...]:
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        raise SystemExit(f"release: {version!r} is no version: it is three numbers, as 0.4.0")
    return tuple(map(int, version.split(".")))


# What a release changes in the sources. Each is also done again on a main that has moved.

def set_version(version: str) -> None:
    path = ROOT / VERSION_FILE
    text, count = re.subn(r'"coil \d+\.\d+\.\d+', f'"coil {version}', path.read_text())
    if count != 2:
        raise SystemExit(f"release: {VERSION_FILE} says its version {count} times, not twice")
    path.write_text(text)


def pinned() -> str:
    pins = {tomllib.loads((ROOT / m).read_text())["dependencies"]["native-backend"].get("sha") for m in MANIFESTS}
    if len(pins) != 1 or None in pins:
        raise SystemExit(f"release: the native backend is not pinned to one commit: {pins}")
    return pins.pop()


def set_pin(old: str, new: str) -> None:
    for manifest in MANIFESTS:
        path = ROOT / manifest
        text = path.read_text()
        if text.count(old) != 1:
            raise SystemExit(f"release: {manifest} does not name {old} once")
        path.write_text(text.replace(old, new))


def entries() -> str:
    """The changelog's unreleased entries."""
    text = (ROOT / CHANGELOG).read_text()
    if text.count(UNRELEASED) != 1:
        raise SystemExit(f"release: {CHANGELOG} has no one line {UNRELEASED.strip()!r}")
    return re.split(r"^## ", text.split(UNRELEASED)[1], maxsplit=1, flags=re.M)[0].strip()


def set_changelog(heading: str, released: str) -> None:
    """HEADING over the entries RELEASED. What main got since stands above them, still unreleased."""
    path = ROOT / CHANGELOG
    before, after = path.read_text().split(UNRELEASED)
    if released:
        first = released.splitlines()[0] + "\n"
        if after.count(first) != 1:
            raise SystemExit(f"release: {CHANGELOG} does not have the entry {first.strip()!r} once")
        newer, rest = after.split(first)
        after = f"{newer}{heading}\n\n{first}{rest}"
    else:
        newer, *older = re.split(r"^(?=## )", after, maxsplit=1, flags=re.M)
        after = f"{newer.rstrip()}\n\n{heading}\n\nNothing changes for programs.\n\n{''.join(older)}"
    path.write_text(before + UNRELEASED + after)


def last_release() -> dict:
    return json.loads(ask("gh", "release", "view", "--json", "tagName,publishedAt"))


def due(last: dict) -> bool:
    now = datetime.now(timezone.utc)
    monday = (now - timedelta(days=now.weekday())).replace(hour=0, minute=0, second=0, microsecond=0)
    if datetime.fromisoformat(last["publishedAt"].replace("Z", "+00:00")) >= monday:
        say(f"not due: {last['tagName']} was released this week")
        return False
    if run("git", "rev-parse", f"{last['tagName']}^{{tree}}") == run("git", "rev-parse", "HEAD^{tree}") and newest_backend() == pinned():
        say(f"not due: nothing changed since {last['tagName']}")
        return False
    return True


def newest_backend() -> str:
    return ask(sys.executable, "scripts/tests/native-backend.py", "--latest").splitlines()[-1]


# The two workflows on the release's commit.

class Run:
    def __init__(self, workflow: str, branch: str, commit: str, *inputs: str):
        self.workflow, self.tries = workflow, 1
        run("gh", "workflow", "run", workflow, "--ref", branch, *inputs)
        for _ in range(30):
            time.sleep(5)
            found = json.loads(ask("gh", "run", "list", "--workflow", workflow, "--commit", commit,
                                   "--event", "workflow_dispatch", "--json", "databaseId,url"))
            if found:
                self.id, url = str(found[0]["databaseId"]), found[0]["url"]
                say(f"{workflow}: {url}")
                return
        raise SystemExit(f"release: {workflow} was started and GitHub shows no run of it")

    def passed(self) -> bool:
        """Whether it is done, and well. Starts it again if all it lacked was a machine."""
        now = json.loads(ask("gh", "run", "view", self.id, "--json", "status,conclusion,jobs,attempt"))
        # Until a run that was started again shows as such, this is still how it ended before.
        if now["status"] != "completed" or now["attempt"] < self.tries:
            return False
        if now["conclusion"] == "success":
            return True
        ended = [job for job in now["jobs"] if job["conclusion"] not in ("success", "skipped")]
        failed = [job for job in ended if job["conclusion"] != "cancelled" or job["steps"]]
        if failed or not ended:
            steps = [f"{job['name']}: {step['name']}" for job in failed for step in job["steps"] if step["conclusion"] == "failure"]
            raise SystemExit(f"release: {self.workflow} failed: {'; '.join(steps) or [job['name'] for job in failed] or now['conclusion']}")
        self.tries += 1
        say(f"{self.workflow}: no machine for {', '.join(job['name'] for job in ended)}; try {self.tries}")
        ask("gh", "run", "rerun", self.id, "--failed")
        return False


def build_and_test(branch: str, commit: str, version: str) -> Path:
    until = datetime.now(timezone.utc) + PATIENCE
    build = Run("release-build.yml", branch, commit, "-f", f"version={version}")
    waiting = [build, Run("ci.yml", branch, commit)]
    try:
        while waiting := [one for one in waiting if not one.passed()]:
            if datetime.now(timezone.utc) > until:
                raise SystemExit(f"release: {', '.join(one.workflow for one in waiting)} did not end in {PATIENCE}")
            time.sleep(30)
    except SystemExit:
        # What is still running is for nothing now.
        for one in waiting:
            subprocess.run(["gh", "run", "cancel", one.id], cwd=ROOT, capture_output=True)
        raise
    archives = Path(tempfile.mkdtemp(prefix="coil-release-"))
    ask("gh", "run", "download", build.id, "--dir", str(archives))
    return archives


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def assets(archives: Path, commit: str, version: str) -> list[Path]:
    """The files of the release, each what its build says it made."""
    found, sums = [], []
    for target in TARGETS:
        here = archives / f"release-{target}"
        described = json.loads((here / f"{target}.json").read_text())
        archive = here / f"coil-{target}.tar.gz"
        if (described["commit"], described["version"], described["sha256"]) != (commit, version, digest(archive)):
            raise SystemExit(f"release: {archive.name} is not what was built of {commit}: {described}")
        found += [archive, here / f"{target}.json"]
        sums.append(f"{described['sha256']}  {archive.name}\n")
    sums_file = archives / "SHA256SUMS"
    sums_file.write_text("".join(sums))
    return [*found, sums_file]


def notes(repository: str, last: str, tag: str, released: str) -> str:
    at = f"https://github.com/{repository}/releases/download/{tag}"
    return f"""{released or 'Nothing changes for programs.'}

[Every commit since {last}](https://github.com/{repository}/compare/{last}...{tag})

## Install

| Platform | Archive | Needs |
|---|---|---|
| macOS 26 or newer, Apple silicon | `coil-aarch64-apple-darwin.tar.gz` | Xcode command line tools |
| Linux, x86-64, glibc 2.39 or newer | `coil-x86_64-unknown-linux-gnu.tar.gz` | gcc or clang |

```sh
mkdir -p ~/.coil
curl -L {at}/coil-aarch64-apple-darwin.tar.gz | tar xz -C ~/.coil      # macOS
curl -L {at}/coil-x86_64-unknown-linux-gnu.tar.gz | tar xz -C ~/.coil  # Linux
export PATH="$HOME/.coil/bin:$PATH"
coil --version
```

Over an older one, delete `~/.coil/bin`, `~/.coil/lib` and `~/.coil/share` first. The macOS binaries
are not signed: download them with `curl`, not a browser, or macOS will quarantine them.
"""


def publish(tag: str, commit: str, text: str, files: list[Path], repository: str) -> None:
    run("git", "tag", tag, commit)
    run("git", "push", "origin", f"refs/tags/{tag}")
    with tempfile.NamedTemporaryFile("w", suffix=".md") as body:
        body.write(text)
        body.flush()
        # A draft until every file is there.
        run("gh", "release", "create", tag, "--verify-tag", "--draft", "--title", f"Coil {tag[1:]}",
            "--notes-file", body.name, *map(str, files))
    run("gh", "release", "edit", tag, "--draft=false", "--latest")
    for file in files:
        for address in (f"download/{tag}", "latest/download"):
            url = f"https://github.com/{repository}/releases/{address}/{file.name}"
            for wait in (5, 20, 60, None):
                try:
                    with urllib.request.urlopen(url, timeout=300) as answer:
                        got = hashlib.sha256(answer.read()).hexdigest()
                except OSError as error:
                    got = str(error)
                if got == digest(file):
                    break
                if wait is None:
                    raise SystemExit(f"release: {url} does not give {file.name} as it was built: {got}")
                time.sleep(wait)
    say(f"published: https://github.com/{repository}/releases/tag/{tag}")


def land(commit: str, tag: str, was_pinned: str, change) -> None:
    """main gets COMMIT. If main has moved, it is merged: CHANGE is made again on what main is now, so
    entries it got since are no conflict, and a backend main has pinned itself stays."""
    for _ in range(5):
        run("git", "fetch", "-q", "origin", "main")
        moved = subprocess.run(["git", "merge-base", "--is-ancestor", "origin/main", commit], cwd=ROOT).returncode != 0
        run("git", "checkout", "-q", "--detach", "origin/main" if moved else commit)
        if moved:
            run("git", "merge", "-q", "--no-commit", "--no-ff", "-s", "ours", commit)
            change(pinned() == was_pinned)
            run("git", "commit", "-qam", f"Merge Coil {tag[1:]}")
        if subprocess.run(["git", "push", "-q", "origin", "HEAD:main"], cwd=ROOT).returncode == 0:
            say(f"main is {run('git', 'rev-parse', '--short', 'HEAD')}{', merged' if moved else ''}")
            if moved:
                # Nothing else starts CI for what a workflow pushes.
                run("gh", "workflow", "run", "ci.yml", "--ref", "main")
            return
        time.sleep(5)
    raise SystemExit(f"release: {tag} is published, but main moved each time it was to get {commit}: merge it by hand")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--if-due", action="store_true")
    parser.add_argument("--version", default="")
    parser.add_argument("--prepare-only", action="store_true")
    args = parser.parse_args()
    if run("git", "status", "--porcelain", "--untracked-files=no"):
        raise SystemExit("release: this checkout has changes")
    last = last_release()
    if args.if_due and not due(last):
        return
    major, minor, _ = numbers(last["tagName"][1:])
    version = args.version or f"{major}.{minor + 1}.0"
    if numbers(version) <= numbers(last["tagName"][1:]):
        raise SystemExit(f"release: {version} is not after {last['tagName']}")
    tag, branch = f"v{version}", f"release/v{version}"
    # What stopped after the tag needs a look: the tag may be somebody's already.
    if run("git", "ls-remote", "origin", f"refs/tags/{tag}"):
        raise SystemExit(f"release: {tag} is a tag already, and no release: publish it or delete it")

    was_pinned, backend, released = pinned(), newest_backend(), entries()
    heading = f"## {version} ({datetime.now(timezone.utc):%Y-%m-%d})"

    def change(pin: bool) -> None:
        set_version(version)
        if pin and backend != was_pinned:
            set_pin(was_pinned, backend)
        set_changelog(heading, released)

    change(True)
    run("git", "checkout", "-q", "--detach")
    run("git", "commit", "-qam", f"Coil {version}\n\nThe native backend is {backend}.")
    commit = run("git", "rev-parse", "HEAD")
    say(f"{version} is {commit}, with the native backend {backend}{'' if backend != was_pinned else ', as before'}")
    if args.prepare_only:
        return
    repository = os.environ.get("GITHUB_REPOSITORY") or ask("gh", "repo", "view", "--json", "nameWithOwner", "--jq", ".nameWithOwner")
    run("git", "push", "-q", "--force", "origin", f"{commit}:refs/heads/{branch}")
    archives = build_and_test(branch, commit, version)
    publish(tag, commit, notes(repository, last["tagName"], tag, released), assets(archives, commit, version), repository)
    land(commit, tag, was_pinned, change)
    run("git", "push", "-q", "origin", "--delete", branch)


if __name__ == "__main__":
    main()
