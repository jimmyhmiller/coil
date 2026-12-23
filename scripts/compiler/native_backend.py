#!/usr/bin/env python3
"""Where the native backend's sources are.

The backend (`--backend native`, CIR and the assembler) is a repository of its
own, coil-stogir-declarative. The workspace's Coil.toml and the compiler's
(src/compiler/Coil.toml) both name it under [dependencies] as `native-backend`,
the same way: a git repository at a pinned commit, or a directory to develop
the two together. Coil fetches a git dependency itself when it compiles; this
is for what else needs the sources: the toolchain's library (dev.py install),
stage 0's, the toolchain stamp and the
backend's own tests. A pinned commit is checked out once, under
build/native-backend/<sha>.

    native_backend.py                      # print the backend's directory, checking it out if need be
    native_backend.py copy DIR             # its sources (not its tests) into DIR, not there yet
    native_backend.py name-beside COIL.TOML  # make a copy of the compiler's manifest name ../native-backend
"""
import os
import re
import shutil
import subprocess
import sys
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
MANIFESTS = (ROOT / "Coil.toml", ROOT / "src/compiler/Coil.toml")


def dependency(manifest: Path) -> dict:
    with manifest.open("rb") as f:
        found = tomllib.load(f).get("dependencies", {}).get("native-backend")
    if not isinstance(found, dict):
        raise SystemExit(f"{manifest}: [dependencies] has no native-backend table")
    return found


def pinned() -> dict:
    """The workspace's native-backend dependency, after checking the compiler's
    names the same one: a git repository at the same commit, or the same
    directory."""
    workspace, compiler = (dependency(m) for m in MANIFESTS)
    if "git" in workspace:
        if set(workspace) != {"git", "sha"}:
            raise SystemExit(f"{MANIFESTS[0]}: native-backend is pinned by `git` and `sha` alone: {workspace}")
        if workspace != compiler:
            raise SystemExit(f"Coil.toml and src/compiler/Coil.toml name different native backends: {workspace} and {compiler}")
    elif "path" in workspace:
        if (MANIFESTS[0].parent / workspace["path"]).resolve() != (MANIFESTS[1].parent / compiler.get("path", "")).resolve():
            raise SystemExit(f"Coil.toml and src/compiler/Coil.toml name different native backends: {workspace} and {compiler}")
    else:
        raise SystemExit(f"{MANIFESTS[0]}: native-backend is neither `git` nor `path`: {workspace}")
    return workspace


def git_environment() -> dict[str, str]:
    """The environment for a git told its directory. Under a hook or `git bisect run` GIT_DIR and
    others name the repository git is in, and git goes by them, not by the directory. The
    configuration given in variables stays."""
    named = subprocess.run(["git", "rev-parse", "--local-env-vars"], capture_output=True, text=True).stdout.split()
    theirs = {"GIT_QUARANTINE_PATH", *(v for v in named if not v.startswith("GIT_CONFIG"))}
    return {k: v for k, v in os.environ.items() if k not in theirs}


def checkout() -> Path:
    """The backend's directory: the named one, or the pinned commit's checkout."""
    dep = pinned()
    if "path" in dep:
        here = (ROOT / dep["path"]).resolve()
        if not (here / "Coil.toml").is_file():
            raise SystemExit(f"native-backend: no Coil.toml in {here}")
        return here
    sha = dep["sha"]
    here = ROOT / "build/native-backend" / sha
    if (here / "Coil.toml").is_file():
        return here
    staged = here.with_name(sha + ".incoming")
    shutil.rmtree(staged, ignore_errors=True)
    staged.mkdir(parents=True)
    git = ["git", "-C", str(staged)]
    env = git_environment()
    try:
        for step in (git + ["init", "-q"],
                     git + ["fetch", "-q", "--depth", "1", dep["git"], sha],
                     git + ["-c", "advice.detachedHead=false", "checkout", "-q", "FETCH_HEAD"]):
            subprocess.run(step, check=True, env=env)
    except subprocess.CalledProcessError as e:
        shutil.rmtree(staged, ignore_errors=True)
        raise SystemExit(f"native-backend: could not check out {dep['git']} at {sha}: {e}")
    shutil.rmtree(staged / ".git")
    staged.rename(here)
    return here


# What is not the backend's sources in its directory: its tests, which the
# toolchain does not carry, and what a checkout of it to develop in may hold.
NOT_SOURCES = {"tests", ".git", ".coil", ".worktrees", "out", "build"}


def sources(backend: Path) -> list[Path]:
    """The backend's files, not NOT_SOURCES at its top."""
    return sorted(p for p in backend.rglob("*")
                  if p.is_file() and p.relative_to(backend).parts[0] not in NOT_SOURCES)


def copy(backend: Path, to: Path) -> None:
    """The backend's sources into `to`, a directory that is not there yet."""
    for path in sources(backend):
        target = to / path.relative_to(backend)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, target)


def name_beside(manifest: Path) -> None:
    """Make a copy of the compiler's manifest name the backend beside it,
    `../native-backend`, as a toolchain's library lays the two out."""
    text = manifest.read_text()
    line = re.compile(r"^native-backend = \{[^}\n]*\}$", re.M)
    if len(line.findall(text)) != 1:
        raise SystemExit(f"{manifest}: expected one `native-backend = {{ ... }}` line")
    manifest.write_text(line.sub('native-backend = { path = "../native-backend" }', text))


if __name__ == "__main__":
    match sys.argv[1:]:
        case []:
            print(checkout())
        case ["copy", to]:
            copy(checkout(), Path(to))
        case ["name-beside", manifest]:
            name_beside(Path(manifest))
        case _:
            raise SystemExit(__doc__)
