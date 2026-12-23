#!/usr/bin/env python3
"""An installed toolchain, used away from the checkout.

    installed.py COMPILER

Installs COMPILER into a prefix of its own in a temporary directory, touching no other
install, and uses it there through a symbolic link on PATH: its library is all there and
every namespace of it compiles, a program runs on this machine and as WebAssembly, one
holds the bundled HTTP client, one the compiler (coil.jit) without building it
again, and a compiler with no library beside it says so.
"""
import filecmp
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "compiler"))
import cleanup_on_signal  # noqa: E402
from project_config import PROJECT_VARIABLES  # noqa: E402

# Not imported with the rest: the core is every module's, one is another processor's, and
# one stands in for coil.safety rather than beside it.
APART = {"coil.core", "coil.arch.riscv", "coil.safety.operations"}


def differences(comparison: filecmp.dircmp) -> list[str]:
    here = [*comparison.left_only, *comparison.right_only, *comparison.diff_files]
    return here + [each for inner in comparison.subdirs.values() for each in differences(inner)]


def main() -> int:
    cleanup_on_signal.install()
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    failed = 0
    with tempfile.TemporaryDirectory(prefix="coil-installed-") as raw:
        base = Path(raw).resolve()
        prefix, work, on_path, alone = (base / name for name in ("prefix", "work", "path", "alone"))
        for directory in (work, on_path, alone):
            directory.mkdir()
        installed = prefix / "bin" / "coil"
        subprocess.run([sys.executable, str(ROOT / "scripts" / "dev.py"), "install", "--source", str(Path(sys.argv[1]).resolve()),
                        "--dest", str(installed), "--allow-downgrade"], check=True)
        (on_path / "coil").symlink_to(installed)
        env = {key: value for key, value in os.environ.items() if key not in PROJECT_VARIABLES}
        env |= {"PATH": f"{on_path}:{env['PATH']}", "XDG_CACHE_HOME": str(base / "cache")}

        def check(what: str, right: bool, said: str = "") -> None:
            nonlocal failed
            failed += not right
            print(f"{'ok  ' if right else 'FAIL'} {what}" + ("" if right else f"\n{said}"), flush=True)

        def coil(*args: str, program: str = "", cwd: Path = work, compiler: str = "coil") -> subprocess.CompletedProcess:
            (cwd / "program.coil").write_text(program)
            return subprocess.run([compiler, *args], cwd=cwd, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)

        unlike = differences(filecmp.dircmp(ROOT / "src" / "stdlib", prefix / "lib" / "coil" / "stdlib"))
        check("the library is all there", not unlike, str(unlike))

        names = [name for name in coil("namespaces").stdout.split() if name not in APART]
        imports = "".join(f'(import "{name}" :as n{k})\n' for k, name in enumerate(names))
        r = coil("check", "program.coil", program=f"(module every)\n{imports}(defn main [] (-> i64) 0)\n")
        check(f"{len(names)} namespaces compile", len(names) > 100 and r.returncode == 0, r.stdout)

        answer = "(module program)\n(defn main [] (-> i64) 79)\n"
        for how in ([], ["--release"], ["--backend", "wasm"]):
            r = coil("run", "program.coil", *how, program=answer)
            check(" ".join(["a program runs", *how]), r.returncode == 79, r.stdout)

        r = coil("run", "program.coil", program="""(module program)
(import "coil.http.client" :as http)
(import "coil.alloc" :use *)
(import "coil.primitive" :as primitive)
(defn main [] (-> i64)
  (let [(mut r) (primitive/zeroed http/Request)]
    (set! (.url r) "http://127.0.0.1:1/")
    (match (http/request (malloc-allocator) (cast (ptr http/Request) (mut r))) (Err [_] 7) (Ok [_] 1))))
""")
        check("a program holds the HTTP client", r.returncode == 7, r.stdout)

        r = coil("run", "program.coil", program="""(module program)
(import "coil.alloc" :use [malloc-allocator])
(import "coil.jit" :use *)
(defn main [] (-> i64)
  (let [(mut s) (jit-session-new (malloc-allocator))]
    (println "{}" (jit-compile-with-entry! (mut s) "(defn f [] (-> i64) 4)" "(- (f) 4)"))
    (jit-session-free! (mut s))))
""")
        check("a program holds the compiler, built when it was installed", r.returncode == 0 and r.stdout == "0\n", r.stdout)

        shutil.copy(installed, alone / "coil")
        r = coil("check", "program.coil", program=answer, cwd=alone, compiler=str(alone / "coil"))
        check("a compiler with no library says so", r.returncode != 0 and "cannot find the coil standard library" in r.stdout, r.stdout)
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
