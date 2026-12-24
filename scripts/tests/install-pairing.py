#!/usr/bin/env python3
"""`dev.py install` pairs a compiler only with the library it was built from."""
from pathlib import Path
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


def install(source: Path, dest: Path) -> subprocess.CompletedProcess:
    # The pairing check is about the compiler and library; warming the coil.jit
    # unit is an -O3 build of the whole compiler that it never looks at.
    return subprocess.run([sys.executable, str(ROOT / "scripts/dev.py"), "install",
                           "--source", str(source), "--dest", str(dest), "--no-warm-unit"],
                          cwd=ROOT, text=True, capture_output=True, timeout=600)


with tempfile.TemporaryDirectory(prefix="coil-install-pairing-") as raw:
    work = Path(raw)
    # A bootstrap compiler must also find this checkout's library when
    # invoked outside it, without any shared paths under the system tmpdir.
    stage = work / "stage"
    subprocess.run(["bash", "scripts/compiler/stage-lib.sh", str(stage)], cwd=ROOT, check=True)
    assert (stage / "bin/native").samefile(ROOT / "build/bin/native")
    assert (stage / "lib/coil/stdlib").samefile(ROOT / "src/stdlib")
    for relative in toolchain_stamp.WASM_HOST:
        assert (stage / "lib/coil/wasm" / relative).samefile(ROOT / relative)
    stage_compiler = stage / "bin/coil-rb1"
    shutil.copy2(COMPILER, stage_compiler)
    (work / "probe.coil").write_text(
        '(module probe)\n(import "coil.project" :as project)\n'
        '(defn requested [(m (ptr project/Manifest))] (-> String) (.backend m))\n'
    )
    subprocess.run([str(stage_compiler), "check", "probe.coil"], cwd=work, check=True, timeout=60)

    # With the tools built beside it: an install builds those it does not find.
    source = work / "coil"
    for name in ("coil", *(f"coil-{tool}" for tool in dev.TOOLS)):
        shutil.copy2(COMPILER.with_name(name), work / name)
    dest = work / "prefix" / "bin" / "coil"

    missing = install(source, dest)
    assert missing.returncode != 0 and "no coil.toolchain" in missing.stderr, missing
    assert not dest.exists(), "an unstamped compiler was installed"

    toolchain_stamp.stamp_path(source).write_text("0" * 64 + "\n")
    stale = install(source, dest)
    assert stale.returncode != 0 and "different library sources" in stale.stderr, stale
    assert not (dest.parent.parent / "lib").exists(), "a stale pairing touched the library"

    toolchain_stamp.stamp_path(source).write_text(toolchain_stamp.digest() + "\n")
    matched = install(source, dest)
    assert matched.returncode == 0, matched
    assert toolchain_stamp.stamp_digest(toolchain_stamp.stamp_path(dest).read_text()) == toolchain_stamp.digest()
    lib = dest.parent.parent / "lib/coil"
    for relative in toolchain_stamp.WASM_HOST:
        assert (lib / "wasm" / relative).read_bytes() == (ROOT / relative).read_bytes(), relative

    # A build from an ancestor of the installed commit is a downgrade.
    head = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "HEAD"], text=True,
                          capture_output=True, check=True).stdout.strip()
    parent = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "HEAD~1"], text=True,
                            capture_output=True, check=True).stdout.strip()
    toolchain_stamp.stamp_path(dest).write_text(f"{toolchain_stamp.digest()}\ncommit {head}\n")
    toolchain_stamp.stamp_path(source).write_text(f"{toolchain_stamp.digest()}\ncommit {parent}\n")
    older = install(source, dest)
    assert older.returncode != 0 and "refusing to downgrade" in older.stderr, older
    # So is a build that diverged from it, and one over a commit this checkout
    # has never seen: either would take away what the installed compiler has.
    # Make a sibling of HEAD so a depth-two checkout suffices. This
    # unreferenced test commit needs no user identity on the machine.
    sibling = subprocess.run(["git", "-C", str(ROOT), "-c", "user.name=Coil install test",
                              "-c", "user.email=install-test@example.invalid",
                              "commit-tree", "HEAD^{tree}", "-p", parent,
                              "-m", "install-pairing: a sibling of HEAD"],
                             text=True, capture_output=True, check=True).stdout.strip()
    toolchain_stamp.stamp_path(source).write_text(f"{toolchain_stamp.digest()}\ncommit {sibling}\n")
    diverged = install(source, dest)
    assert diverged.returncode != 0 and "refusing to downgrade" in diverged.stderr, diverged
    toolchain_stamp.stamp_path(dest).write_text(f"{toolchain_stamp.digest()}\ncommit {'f' * 40}\n")
    unknown = install(source, dest)
    assert unknown.returncode != 0 and "refusing to downgrade" in unknown.stderr, unknown
    # A build that contains the installed commit replaces it.
    toolchain_stamp.stamp_path(dest).write_text(f"{toolchain_stamp.digest()}\ncommit {parent}\n")
    toolchain_stamp.stamp_path(source).write_text(f"{toolchain_stamp.digest()}\ncommit {head}\n")
    newer = install(source, dest)
    assert newer.returncode == 0, newer
    toolchain_stamp.stamp_path(source).write_text(f"{toolchain_stamp.digest()}\ncommit {parent}\n")
    allowed = subprocess.run([sys.executable, str(ROOT / "scripts/dev.py"), "install", "--allow-downgrade",
                              "--source", str(source), "--dest", str(dest), "--no-warm-unit"],
                             cwd=ROOT, text=True, capture_output=True, timeout=600)
    assert allowed.returncode == 0, allowed
print("install pairing: PASS")
