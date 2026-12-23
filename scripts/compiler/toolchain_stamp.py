#!/usr/bin/env python3
"""The identity of the sources a compiler was built from.

A compiler and its library are one toolchain: the binary reads <prefix>/lib/coil
at run time, and a library newer or older than the binary it sits beside fails in
ways that look like compiler bugs. A build records the digest of the sources it
started from in `<binary>.toolchain`; `dev.py install` refuses to pair the binary
with any other sources.

The stamp's first line is that digest. The lines after it record provenance for
`coil --version` and the install downgrade check: `commit <sha>`, `date <ISO-8601
committer date>`, and `dirty` when the stamped trees had uncommitted changes.

    toolchain_stamp.py digest          # print the digest of this checkout
    toolchain_stamp.py stamp           # print the whole stamp (digest + provenance)
    toolchain_stamp.py write STAMP     # write the whole stamp to STAMP
"""
import hashlib
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import native_backend  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
# The library and the compiler's package (with the prelude); and the backend,
# a repository of its own (native_backend.py), as `native-backend/`.
TREES = ("src/stdlib", "src/compiler")
# Runtime files shipped alongside the library. Keep the relative paths of
# the web and Node hosts so both can use the same libc helpers.
WASM_HOST = ("src/tooling/wasm-host/run-standalone.mjs", "src/tooling/wasm-host/memory.mjs",
             "src/tooling/wasm-host/workers.mjs", "src/tooling/wasm-host/errno.mjs",
             "web/hostlib.js", "web/libc.js", "web/package.json")


def sources(root: Path) -> list[tuple[str, Path]]:
    """The files of TREES, not what a build of the compiler's package left in
    it (src/compiler/build, and src/compiler/.coil, where it checks out what
    the package depends on), and the backend's, each with the name it is
    digested under."""
    named = []
    for tree in TREES:
        base = root / tree
        named += [(p.relative_to(root).as_posix(), p) for p in base.rglob("*")
                  if p.is_file() and p.relative_to(base).parts[0] not in ("build", ".coil")]
    named += [(path, root / path) for path in WASM_HOST]
    backend = native_backend.checkout()
    named += [("native-backend/" + p.relative_to(backend).as_posix(), p)
              for p in native_backend.sources(backend)]
    return sorted(named)


def digest(root: Path = ROOT) -> str:
    h = hashlib.sha256()
    for rel, path in sources(root):
        h.update(rel.encode() + b"\0")
        h.update(hashlib.sha256(path.read_bytes()).digest())
    return h.hexdigest()


def _git(root: Path, *args: str) -> str | None:
    try:
        return subprocess.run(["git", "-C", str(root), *args], capture_output=True,
                              text=True, check=True, env=native_backend.git_environment()).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return None


def stamp_text(root: Path = ROOT) -> str:
    lines = [digest(root)]
    commit = _git(root, "rev-parse", "HEAD")
    if commit:
        lines.append(f"commit {commit}")
        date = _git(root, "show", "-s", "--format=%cI", "HEAD")
        if date:
            lines.append(f"date {date}")
        if _git(root, "status", "--porcelain", "--", *TREES, *WASM_HOST, *native_backend.MANIFESTS):
            lines.append("dirty")
    return "\n".join(lines) + "\n"


def stamp_digest(text: str) -> str:
    """The sources' digest a stamp records: its first line."""
    return text.splitlines()[0].strip() if text.strip() else ""


def stamp_commit(text: str) -> str | None:
    for line in text.splitlines()[1:]:
        if line.startswith("commit "):
            return line.split(" ", 1)[1].strip()
    return None


def stamp_path(binary: Path) -> Path:
    return binary.with_name(binary.name + ".toolchain")


def main() -> int:
    if len(sys.argv) == 2 and sys.argv[1] == "digest":
        print(digest())
        return 0
    if len(sys.argv) == 2 and sys.argv[1] == "stamp":
        sys.stdout.write(stamp_text())
        return 0
    if len(sys.argv) == 3 and sys.argv[1] == "write":
        Path(sys.argv[2]).write_text(stamp_text())
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
