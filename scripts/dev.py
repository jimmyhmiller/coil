#!/usr/bin/env python3
"""Single developer entry point for building, installing, benchmarks, and examples."""

from __future__ import annotations

import argparse
import os
import platform
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts" / "compiler"))
import native_backend  # noqa: E402
import toolchain_stamp  # noqa: E402
from project_config import PROJECT_VARIABLES, clear as clear_project_config  # noqa: E402

clear_project_config()
import cleanup_on_signal  # noqa: E402
import interrupt  # noqa: E402


def execute(*command: str, env: dict[str, str] | None = None, cwd: Path = ROOT) -> None:
    print("+", shlex.join(command), flush=True)
    subprocess.run(command, cwd=cwd, env=env, check=True)


# The compiler's package (a package of its own beside the workspace): its Coil.toml, its sources
# in src/ and the languages' compilers in dsls/, beside the prelude.
PACKAGE = ROOT / "src" / "compiler"

# The tools `coil NAME` runs, each an artifact of the compiler's package
# (Coil.toml's [artifacts.coil-NAME]), built from its entry in dsls/.
TOOLS = ("fmt", "balance")


def build_tools(compiler: Path) -> None:
    """Build the coil-NAME tools beside COMPILER, with it.

    `coil NAME` runs the binary beside the running compiler, so a toolchain's tools
    are always that toolchain's. Each is an entry of the compiler's package, built
    in it (its readers read the languages the tool is written in).
    """
    compiler = compiler.resolve()
    env = {k: v for k, v in os.environ.items() if k not in PROJECT_VARIABLES}
    for tool in TOOLS:
        output = compiler.parent / f"coil-{tool}"
        result = subprocess.run([str(compiler), "build", f"dsls/{tool}-entry.coil", "--release",
                                 "-o", str(output), "--quiet"],
                                cwd=PACKAGE, env=env, capture_output=True, text=True)
        if result.returncode != 0:
            raise SystemExit(f"building coil-{tool} failed:\n{result.stdout}{result.stderr}")
        print(f"built {output}")


def build_compiler(compiler: str, output: Path) -> None:
    """COMPILER builds the compiler's package (src/compiler) optimized, and the
    result goes to OUTPUT with the tools beside it.

    The package's release build is src/compiler/build/release/rewrite; the same
    build makes the tool artifacts, at the paths its Coil.toml gives them
    (build/debug/coil-NAME, in the package).
    """
    env = {k: v for k, v in os.environ.items() if k not in PROJECT_VARIABLES}
    # An installed stage zero normally reads its own library. The compiler
    # package can already depend on fields added by this checkout. Named in the
    # environment, it reaches the processes that build the package's tools too.
    env["COIL_STDLIB"] = str(ROOT / "src" / "stdlib")
    execute(compiler, "build", "--release", "--quiet", env=env, cwd=PACKAGE)
    built = PACKAGE / "build" / "release" / "rewrite"
    output.parent.mkdir(parents=True, exist_ok=True)
    if built.resolve() != output.resolve():
        # Copied beside its place and renamed over it: a running compiler keeps
        # its file (see install).
        staged = output.with_name(f".{output.name}.building-{os.getpid()}")
        shutil.copy2(built, staged)
        os.replace(staged, output)
    for tool in TOOLS:
        tool_built = PACKAGE / "build" / "debug" / f"coil-{tool}"
        if not tool_built.is_file():
            raise SystemExit(f"the build made no {tool_built}")
        staged = output.parent / f".coil-{tool}.building-{os.getpid()}"
        shutil.copy2(tool_built, staged)
        os.replace(staged, output.parent / f"coil-{tool}")


def build(args: argparse.Namespace) -> None:
    if args.variant == "candidate":
        compiler = shutil.which("coil")
        if compiler is None:
            raise SystemExit("candidate build needs an existing `coil` on PATH")
        output = Path(args.output or "build/bin/coil-candidate")
        output = output if output.is_absolute() else ROOT / output
        output.parent.mkdir(parents=True, exist_ok=True)
        if Path(compiler).resolve() == output.resolve():
            raise SystemExit("candidate output must not overwrite the stage0 compiler")
        stamp = toolchain_stamp.stamp_text()
        # The bundled curl archives the hosted HTTP client links, found beside a
        # compiler in the checkout in build/bin/native. A fresh checkout or
        # worktree has none.
        execute(str(ROOT / "scripts/native/build-curl.sh"))
        build_compiler(compiler, output)
        toolchain_stamp.stamp_path(output).write_text(stamp)
        print(f"built compiler candidate -> {output}")
        return

    host = (sys.platform, platform.machine().lower())
    variant = args.variant
    # The compiler's fixpoint is its native-backend object, on either host the
    # native backend writes for.
    if host not in (("darwin", "arm64"), ("linux", "x86_64")):
        raise SystemExit(f"{variant} bootstrap is unsupported on {host[0]}/{host[1]}")
    # nollvm: the compiler built --jit=native, which links no LLVM, verified and
    # left at build/bin/coil-nollvm (or --output); it is never installed.
    if variant == "nollvm":
        command = ["scripts/compiler/rebootstrap-nollvm.sh"]
        if args.output:
            command.append(args.output)
        execute(*command)
        return
    command = ["scripts/compiler/rebootstrap.sh"]
    if args.output:
        command.append(args.output)
    env = None
    if args.no_install:
        env = os.environ.copy()
        env["COIL_SKIP_INSTALL"] = "1"
    execute(*command, env=env)
    build_tools(Path(args.output) if args.output else ROOT / "build" / "bin" / "coil")


def verify_toolchain_pair(binary: Path) -> str:
    """The library digest `binary` was built from, when it matches this checkout.

    Install copies this checkout's src/stdlib and src/compiler beside the binary.
    A binary built from other sources -- a stale build/bin/coil, or the already
    installed compiler after the tree moved on -- would then run against a library
    it was not built with. That pairing is refused rather than installed.
    """
    stamp = toolchain_stamp.stamp_path(binary)
    current = toolchain_stamp.digest()
    if not stamp.is_file():
        raise SystemExit(
            f"install: {binary} has no {stamp.name}, so nothing says which library "
            "sources it was built from; build it with `python3 scripts/dev.py build` "
            "(or `install --build`) so the stamp is written")
    built = toolchain_stamp.stamp_digest(stamp.read_text())
    if built != current:
        raise SystemExit(
            f"install: {binary} was built from different library sources than this "
            "checkout's src/stdlib and src/compiler; installing it would pair the compiler "
            "with a library it was not built with. Rebuild it, or use `install --build`")
    return stamp.read_text()


def refuse_downgrade(new_stamp: str, destination: Path, allow: bool) -> None:
    """Refuse to replace an installed compiler with one that lacks its commits.

    Both stamps name the commit they were built from. A build installs over the
    installed compiler only when it contains that commit. One that does not -- an
    ancestor, a branch that diverged from it, or a commit this checkout has never
    seen -- silently takes away changes every user of `coil` already has, and needs
    `--allow-downgrade`.
    """
    installed_stamp = toolchain_stamp.stamp_path(destination)
    if allow or not installed_stamp.is_file():
        return
    new_commit = toolchain_stamp.stamp_commit(new_stamp)
    old_commit = toolchain_stamp.stamp_commit(installed_stamp.read_text())
    if not new_commit or not old_commit or new_commit == old_commit:
        return
    contains = subprocess.run(["git", "-C", str(ROOT), "merge-base", "--is-ancestor", old_commit, new_commit],
                              capture_output=True).returncode == 0
    if not contains:
        raise SystemExit(
            f"install: {destination} is {old_commit[:12]}, which this build ({new_commit[:12]}) does not "
            "contain; refusing to downgrade. Rebase onto it, or pass --allow-downgrade to install anyway")


def install_library(prefix: Path) -> Path:
    """Install the standard library into <prefix>/lib/coil, replacing what is there.

    The compiler finds this directory by walking up from its own location, so the
    library and the binary that reads it are one toolchain with one version. They
    are therefore installed together, always, by this one function -- there is no
    way to install a compiler without its library or to leave a module behind from
    an older one (the directory is replaced, not merged, so a deleted module
    disappears instead of lingering as a phantom).
    """
    libdir = prefix / "lib" / "coil"
    libdir.mkdir(parents=True, exist_ok=True)

    staged = libdir / "stdlib.incoming"
    shutil.rmtree(staged, ignore_errors=True)
    shutil.copytree(ROOT / "src" / "stdlib", staged)

    live = libdir / "stdlib"
    previous = libdir / "stdlib.previous"
    shutil.rmtree(previous, ignore_errors=True)
    if live.exists():
        live.rename(previous)
    staged.rename(live)
    shutil.rmtree(previous, ignore_errors=True)

    shutil.copy2(ROOT / "src" / "compiler" / "prelude.coil", libdir / "prelude.coil")
    # Nothing reads these any more: an older install's compile-time units, and
    # the sealed coil.jit archive the per-backend units in units/ replaced. The
    # library state belongs to the compiler being installed and is built for it.
    for leftover in ("ct-units", "sealed", "library-state"):
        shutil.rmtree(libdir / leftover, ignore_errors=True)
    # `coil.jit` is an optional source-linked compiler SDK. Keep its implementation
    # out of stdlib/ so ordinary programs never discover or link compiler modules.
    # The SDK is the compiler's package (src/compiler: its Coil.toml, src/ and
    # dsls/, not what a build of it left there) and, beside it, the native
    # backend (CIR, the assembler and the backend, in the languages its lang/
    # reads), a repository of its own (native_backend.py), without its own tests.
    # The installed manifest names the backend beside it, not where it came from,
    # so the toolchain needs no network and no other checkout.
    for name in ("compiler", "native-backend", "wasm"):
        sdk_staged = libdir / f"{name}.incoming"
        shutil.rmtree(sdk_staged, ignore_errors=True)
        if name == "compiler":
            shutil.copytree(ROOT / "src" / "compiler", sdk_staged, ignore=shutil.ignore_patterns("build", ".coil"))
            native_backend.name_beside(sdk_staged / "Coil.toml")
        elif name == "wasm":
            for relative in toolchain_stamp.WASM_HOST:
                target = sdk_staged / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(ROOT / relative, target)
        else:
            native_backend.copy(native_backend.checkout(), sdk_staged)
        sdk_live = libdir / name
        sdk_previous = libdir / f"{name}.previous"
        shutil.rmtree(sdk_previous, ignore_errors=True)
        if sdk_live.exists():
            sdk_live.rename(sdk_previous)
        sdk_staged.rename(sdk_live)
        shutil.rmtree(sdk_previous, ignore_errors=True)
    return libdir


def install_native_archives(source: Path, destination: Path) -> Path | None:
    """Install optional native archives beside the compiler binary.

    Hosted stdlib modules resolve these archives relative to the executable, so
    copying only the compiler and Coil sources produces a toolchain that works
    until an HTTP/llhttp program reaches the native link step. Keep the directory
    replacement atomic for the same reason as the stdlib replacement above.
    """
    # Beside the binary for a checkout build; otherwise the checkout's own
    # build/bin/native, which scripts/native/build-curl.sh fills from the machine's
    # cache. A candidate built elsewhere (`build candidate --output /tmp/x`) used to
    # install with no archives at all, and the toolchain failed at the first HTTP
    # program's link.
    source_dir = source.parent / "native"
    if not source_dir.is_dir():
        execute(str(ROOT / "scripts/native/build-curl.sh"))
        source_dir = ROOT / "build" / "bin" / "native"

    live = destination.parent / "native"
    staged = destination.parent / "native.incoming"
    previous = destination.parent / "native.previous"
    shutil.rmtree(staged, ignore_errors=True)
    shutil.copytree(source_dir, staged)
    shutil.rmtree(previous, ignore_errors=True)
    if live.exists():
        live.rename(previous)
    staged.rename(live)
    shutil.rmtree(previous, ignore_errors=True)
    return live


def install(args: argparse.Namespace) -> None:
    """Install a compiler AND its standard library into the user's command path.

    Rebuilding the self-hosted compiler is intentionally opt-in: the normal
    developer workflow is to build/check once, then make that artifact the
    globally available `coil` command without paying for the bootstrap gates
    again. `--build` delegates to the existing verified bootstrap scripts.

    The library goes in before the binary, so the last step is the one that makes
    the new compiler current. An off-checkout compilation checks the installed
    library before the command reports its version.
    """
    destination = install_destination(args.dest)
    if args.build:
        built = ROOT / "build" / "bin" / "coil"
        build(argparse.Namespace(variant=args.variant, output=str(built), no_install=False))
        source = built
    else:
        source = Path(args.source).expanduser()
        if not source.is_absolute():
            source = ROOT / source
    if not source.is_file():
        raise SystemExit(
            f"install: compiler artifact not found: {source}\n"
            "build it first, or use `python3 scripts/dev.py install --build`"
        )

    stamp = verify_toolchain_pair(source)
    refuse_downgrade(stamp, destination, getattr(args, "allow_downgrade", False))

    destination.parent.mkdir(parents=True, exist_ok=True)
    # <prefix>/bin/coil -> <prefix>/lib/coil, the layout loader.coil searches for.
    libdir = install_library(destination.parent.parent)
    print(f"installed library -> {libdir}")

    native_dir = install_native_archives(source, destination)
    if native_dir is not None:
        print(f"installed native archives -> {native_dir}")

    if source.resolve() == destination.resolve():
        # The stamp beside it was verified above: the library just installed is
        # the one this binary was built from.
        print(f"already installed: {destination}")
        install_tools(source, destination)
        report_installed(destination)
        return

    # Written beside the destination and renamed over it, never copied into it.
    # Linux refuses to open a running executable for writing (ETXTBSY), so with any
    # `coil` process alive -- an editor's language tooling, a long test run -- an
    # in-place copy failed the install after the whole bootstrap had passed. A
    # rename replaces the name and leaves the running process its old file; it
    # also means nobody ever executes a half-written compiler.
    staged = destination.with_name(f".{destination.name}.installing-{os.getpid()}")
    try:
        shutil.copy2(source, staged)
        staged.chmod(source.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        if sys.platform == "darwin":
            subprocess.run(
                ["codesign", "-s", "-", "--force", str(staged)],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                check=False,
            )
        os.replace(staged, destination)
    finally:
        staged.unlink(missing_ok=True)
    toolchain_stamp.stamp_path(destination).write_text(stamp)
    print(f"installed {source} -> {destination}")
    install_tools(source, destination)
    if not args.no_warm_unit:
        warm_jit_unit(destination, libdir)
        warm_lint_profile(destination, libdir)
    report_installed(destination)



def toolchain_build(compiler: Path, *args: str) -> subprocess.CompletedProcess:
    """COMPILER ARGS, building part of the toolchain: from an empty directory, so
    it indexes nobody's sources, and with no project's configuration."""
    env = {k: v for k, v in os.environ.items() if k not in PROJECT_VARIABLES}
    with tempfile.TemporaryDirectory(prefix="coil-toolchain-build-") as cwd:
        return subprocess.run([str(compiler), *args], cwd=cwd, env=env,
                              capture_output=True, text=True)


def install_tools(source: Path, destination: Path) -> None:
    """The coil-NAME tools beside DESTINATION: those beside SOURCE, which the
    build that made it put there, else built by the installed compiler."""
    present = [source.parent / f"coil-{tool}" for tool in TOOLS]
    if all(p.is_file() for p in present):
        if source.parent.resolve() == destination.parent.resolve():
            return
        for tool, built in zip(TOOLS, present):
            staged = destination.parent / f".coil-{tool}.installing-{os.getpid()}"
            shutil.copy2(built, staged)
            os.replace(staged, destination.parent / f"coil-{tool}")
            print(f"installed {built} -> {destination.parent / f'coil-{tool}'}")
        return
    build_tools(destination)


def warm_jit_unit(compiler: Path, libdir: Path) -> None:
    """Prebuild coil.compiler.jit_api as a unit beside the library.

    A program that imports coil.jit links the in-process compiler. Compiled from
    source that is ~28s of LLVM per build; against a unit it is a fraction of a
    second. A unit's object follows the calling convention of the backend that
    emitted it, and Coil's backends do not share one for every aggregate, so
    there is one unit per backend, and per coil.jit implementation (`--jit=llvm`
    links LLVM's ORC JIT, `--jit=native` does not):
    `<lib>/coil/units/<backend>/jit-<implementation>/coil.compiler.jit_api`
    (the layout `shipped-unit-dir` in driver.coil reads). A consumer links only
    the unit built by its own backend, and the compiler builds a missing one on
    the first build that imports coil.jit. Installing warms the units of the
    common paths, so they are fast from the start: a release build's (the
    compiler's default backend, `llvm` for this LLVM-linked build) and, where the
    native backend compiles for the host, a debug build's (`native`, which a build
    without --release uses there). Both link `--jit=llvm`, the default
    implementation. Always -O3: every consumer optimization level shares the one
    unit. Best-effort: without one the compiler builds it on demand.
    """
    sdk = libdir / "compiler"
    entry = sdk / "src" / "jit-api.loom"
    if not entry.is_file():
        return
    units = libdir / "units"
    # The single-backend layout that preceded per-backend units. Nothing reads
    # it any more, and its arm64 object must never be linked into an LLVM build.
    shutil.rmtree(units / "coil.compiler.jit_api", ignore_errors=True)
    # The per-backend layout that preceded per-implementation units.
    for backend in units.iterdir() if units.is_dir() else ():
        shutil.rmtree(backend / "coil.compiler.jit_api", ignore_errors=True)
    backends = ["llvm"]
    if (sys.platform, platform.machine().lower()) in {("darwin", "arm64"), ("linux", "x86_64")}:
        backends.append("native")
    for backend in backends:
        out = units / backend / "jit-llvm" / "coil.compiler.jit_api"
        out.parent.mkdir(parents=True, exist_ok=True)
        # In the SDK's package, whose readers read the compiler's languages.
        env = {k: v for k, v in os.environ.items() if k not in PROJECT_VARIABLES}
        result = subprocess.run([str(compiler), "build-unit", "src/jit-api.loom", "-o", str(out),
                                 "--backend", backend, "--jit=llvm", "-O3", "--quiet"],
                                cwd=sdk, env=env, capture_output=True, text=True)
        if result.returncode == 0:
            print(f"warmed coil.jit unit -> {out}")
        else:
            print(f"note: could not warm the {backend} coil.jit unit; the first such coil.jit build will build it")
            shutil.rmtree(out, ignore_errors=True)


def warm_lint_profile(compiler: Path, libdir: Path) -> None:
    """Prebuild the standard lint profile beside the library.

    `coil lint` runs the checkers of coil.lint.default; compiling them and the
    library they import was most of what a small lint cost. The compiler keeps
    them compiled as a native image at `<lib>/coil/lint-profile` (the directory
    `lint-profile-dir` in driver.coil names) and builds a missing or stale one on
    the first lint. Installing builds it, so no lint pays for that. Best-effort.
    """
    out = libdir / "lint-profile"
    result = toolchain_build(compiler, "build-lint-profile", str(out))
    if result.returncode == 0:
        print(f"warmed lint profile -> {out}")
    else:
        print("note: could not warm the lint profile; the first coil lint will build it")


def report_installed(destination: Path) -> None:
    """Verify the installed library and print the compiler version."""
    verify_toolchain(destination)
    done = subprocess.run(
        [str(destination), "--version"], capture_output=True, text=True, check=True,
    )
    for line in (done.stdout or done.stderr).splitlines():
        print(f"  {line}")


def install_destination(explicit: str | None) -> Path:
    if explicit:
        destination = Path(explicit).expanduser()
        return destination if destination.is_absolute() else ROOT / destination

    # Prefer the command the user is already invoking when it lives in their
    # home directory (for example ~/.cargo/bin/coil). Otherwise use the
    # conventional user-local bin directory and avoid requiring sudo.
    active = shutil.which("coil")
    if active:
        active_path = Path(active).expanduser()
        try:
            active_path.relative_to(Path.home())
            return active_path
        except ValueError:
            pass
    return Path.home() / ".local" / "bin" / "coil"


def verify_toolchain(compiler: Path) -> None:
    """Prove that an installed compiler finds its library from an unrelated directory."""
    with tempfile.TemporaryDirectory(prefix="coil-toolchain-preflight-") as cwd:
        probe = Path(cwd) / "stdlib-probe.coil"
        probe.write_text(
            '(import "coil.io" :use *)\n'
            '(defn main [] (-> i64) (do (stdout) 0))\n'
        )
        checked = subprocess.run(
            [str(compiler), "check", str(probe)],
            cwd=cwd,
            capture_output=True,
            text=True,
        )
    if checked.returncode != 0:
        output = (checked.stdout + checked.stderr).strip()
        detail = output or f"exit status {checked.returncode} with no diagnostic"
        raise SystemExit(
            "the installed compiler cannot locate its matching standard library from an "
            f"unrelated working directory:\n  {compiler}\n{detail}"
        )


def llvm_flags(mode: str) -> list[str]:
    result = subprocess.run(["scripts/compiler/llvm-link-flags.sh", mode], cwd=ROOT,
                            text=True, stdout=subprocess.PIPE, check=True)
    return shlex.split(result.stdout)


def benchmark(args: argparse.Namespace) -> None:
    script = {
        "runtime": ["bash", "scripts/benchmarks/run.sh"],
        "compile-scale": ["bash", "scripts/benchmarks/compile_scale.sh"],
        "frontend": ["python3", "scripts/benchmarks/frontend.py"],
    }[args.kind]
    try:
        execute(*script, *args.names)
    except subprocess.CalledProcessError as error:
        raise SystemExit(error.returncode) from error


def example(args: argparse.Namespace) -> None:
    if args.name == "freestanding":
        program = args.program
        build_dir = ROOT / "build/examples/freestanding"
        build_dir.mkdir(parents=True, exist_ok=True)
        obj, boot, elf = (build_dir / f"{program}.{suffix}" for suffix in ("o", "boot.o", "elf"))
        execute(args.compiler, "emit-obj", f"src/examples/freestanding/{program}.coil", "-o", str(obj),
                "--target", "aarch64-unknown-none")
        execute("clang", "-target", "aarch64-unknown-none", "-c", "src/examples/freestanding/start.s", "-o", str(boot))
        execute("ld.lld", "--gc-sections", "-T", "src/examples/freestanding/virt.ld", str(boot), str(obj), "-o", str(elf))
        if not args.build_only:
            execute("qemu-system-aarch64", "-M", "virt", "-cpu", "cortex-a57", "-nographic", "-kernel", str(elf))
    elif args.name == "freestanding-riscv32":
        build_dir = ROOT / "build/examples/freestanding-riscv32"
        build_dir.mkdir(parents=True, exist_ok=True)
        llvm_bindir = Path(subprocess.run(["llvm-config", "--bindir"], cwd=ROOT,
                                         text=True, stdout=subprocess.PIPE, check=True).stdout.strip())
        source = ROOT / "src/examples/freestanding/riscv32/answer.coil"
        start = ROOT / "src/examples/freestanding/riscv32/start.s"
        linker = ROOT / "src/examples/freestanding/riscv32/virt.ld"
        obj, boot, elf = (build_dir / f"answer.{suffix}" for suffix in ("o", "boot.o", "elf"))
        execute(args.compiler, "emit-obj", str(source), "-o", str(obj),
                "--target", "riscv32-unknown-none-elf")
        execute(str(llvm_bindir / "clang"), "--target=riscv32-unknown-elf", "-march=rv32imc", "-mabi=ilp32",
                "-c", str(start), "-o", str(boot))
        lld = llvm_bindir / "ld.lld"
        if not lld.is_file():
            found_lld = shutil.which("ld.lld")
            if not found_lld:
                raise SystemExit("freestanding-riscv32 requires ld.lld")
            lld = Path(found_lld)
        execute(str(lld), "-m", "elf32lriscv", "--gc-sections", "-T", str(linker),
                str(boot), str(obj), "-o", str(elf))
        execute(str(llvm_bindir / "llvm-readelf"), "-h", "-A", str(elf))
        if not args.build_only:
            execute("qemu-system-riscv32", "-M", "virt", "-bios", "none", "-nographic",
                    "-kernel", str(elf))
    elif args.name == "esp32c3":
        build_dir = ROOT / "build/examples/esp32c3"
        build_dir.mkdir(parents=True, exist_ok=True)
        llvm_bindir = Path(subprocess.run(["llvm-config", "--bindir"], cwd=ROOT,
                                         text=True, stdout=subprocess.PIPE, check=True).stdout.strip())
        source = ROOT / "src/examples/freestanding/esp32c3/firmware.coil"
        linker = ROOT / "src/examples/freestanding/esp32c3/esp32c3.ld"
        obj, elf, flash = (build_dir / name for name in
                           ("firmware.o", "firmware.elf", "flash.bin"))
        execute(args.compiler, "emit-obj", str(source), "-o", str(obj),
                "--target", "riscv32-unknown-none-elf")
        lld = llvm_bindir / "ld.lld"
        if not lld.is_file():
            found_lld = shutil.which("ld.lld")
            if not found_lld:
                raise SystemExit("esp32c3 example requires ld.lld")
            lld = Path(found_lld)
        execute(str(lld), "-m", "elf32lriscv", "--gc-sections", "-T", str(linker),
                str(obj), "-o", str(elf))
        execute(str(llvm_bindir / "llvm-objcopy"), "-O", "binary", "--gap-fill=0xff",
                "--pad-to=0x400000", str(elf), str(flash))
        execute(str(llvm_bindir / "llvm-readelf"), "-h", "-l", "-A", str(elf))
        if not args.build_only:
            qemu = os.environ.get("ESP32C3_QEMU")
            if not qemu:
                local_qemu = ROOT / "build/toolchains/qemu-esp32c3/qemu/bin/qemu-system-riscv32"
                if local_qemu.is_file():
                    qemu = str(local_qemu)
            if not qemu:
                candidate = shutil.which("qemu-system-riscv32")
                if candidate:
                    machines = subprocess.run([candidate, "-machine", "help"], cwd=ROOT,
                                              text=True, stdout=subprocess.PIPE,
                                              stderr=subprocess.STDOUT, check=True).stdout
                    if "esp32c3" in machines:
                        qemu = candidate
            if not qemu:
                raise SystemExit(
                    "Espressif QEMU is required; set ESP32C3_QEMU to its qemu-system-riscv32 binary")
            command = [qemu, "-nographic", "-icount", "3", "-machine", "esp32c3",
                       "-drive", f"file={flash},if=mtd,format=raw"]
            print("+", shlex.join(command), flush=True)
            process = subprocess.Popen(command, cwd=ROOT, text=True, stdout=subprocess.PIPE,
                                       stderr=subprocess.STDOUT)
            try:
                output, _ = process.communicate(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                output, _ = process.communicate()
            print(output, end="")
            if "coil esp32-c3: ok" not in output:
                raise SystemExit("ESP32-C3 emulator did not reach the Coil success sentinel")


def memory(args: argparse.Namespace) -> None:
    sys.path.insert(0, str(ROOT / "scripts" / "memory"))
    import tool
    raise SystemExit(tool.run(args))


# What Coil's tests run as: each suite of tests/Coil.toml, the language's once for each
# way there is to compile a program. docs/reference/COMPILER_TESTS.md says what each is for.
TEST_RUNS = {
    "compiler": ("--suite", "compiler"),
    "docs": ("--suite", "docs"),
    "language": ("--suite", "language", "--backend", "native"),
    "language-O2": ("--suite", "language", "--backend", "native", "-O2"),
    "language-asan": ("--suite", "language", "--sanitize", "address"),
    "language-interpreted": ("--suite", "language", "--backend", "native"),
    "language-safety": ("--suite", "language", "--use", "coil.safety"),
    "language-llvm": ("--suite", "language", "--backend", "llvm", "-O0"),
    "language-llvm-O2": ("--suite", "language", "--backend", "llvm", "-O2"),
    "language-wasm32": ("--suite", "language", "--target", "wasm32"),
    "language-wasm64": ("--suite", "language", "--target", "wasm64"),
    "library": ("--suite", "library", "--backend", "native"),
    "library-safety": ("--suite", "library", "--use", "coil.safety"),
    "library-asan": ("--suite", "library", "--sanitize", "address"),
    "library-llvm-O2": ("--suite", "library", "--backend", "llvm", "-O2"),
}


# What takes minutes, or tools and machines not everyone has: `test --slow`. Each is a
# program of its own in scripts/tests, whose first lines say what it checks and needs.
SLOW_RUNS = {
    "backend": ("native-backend.py", "{coil}"),
    "c-abi": ("c-abi-shapes.py", "--compiler", "{coil}", "--rounds", "8"),
    "elf-sections": ("elf-many-sections.py", "{coil}"),
    "extern-prototypes": ("extern-prototypes.py", "{coil}"),
    "freestanding": ("freestanding.py", "--compiler", "{coil}"),
    "installed": ("installed.py", "{coil}"),
    "memory-repl": ("repl-growth.py", "{coil}"),
    "memory-scan": ("project-scan-memory.py", "{coil}"),
    "memory-units": ("generated-unit-memory.py", "{coil}"),
    "wasm-emitter": ("wasm-emitter.py", "--compiler", "{coil}"),
}


def unreported(root: int, lines: list[str]) -> str:
    """Which tests of the run under way below ROOT, a `coil test` that printed LINES, have not ended."""
    table = subprocess.run(["ps", "-axo", "ppid=,command="], capture_output=True, text=True).stdout
    # The program of tests, run by itself or by node, and then its options.
    program = next((words[:k + 1] for line in table.splitlines() for parent, *words in [line.split()]
                    if parent == str(root) for k, word in enumerate(words) if "rewrite-test-" in word.rsplit("/")[-1]), None)
    if program is None:
        return "it was still compiling"
    listed = subprocess.run([*program, "--list"], capture_output=True, text=True, timeout=60).stdout.split("\n")
    ended = {line.removeprefix("test ").rsplit(" ... ", 1)[0] for line in lines if line.startswith("test ") and " ... " in line}
    return "these have not ended: " + ", ".join(name for name in listed if name and name not in ended)


def test(args: argparse.Namespace) -> None:
    """Run the tests of Coil, several runs at once: what each says when it fails, and its time."""
    runs = SLOW_RUNS if args.slow else TEST_RUNS
    if args.stuck is None:
        args.stuck = 3600 if args.slow else 600
    names = [name for name in runs if not args.names or any(part in name for part in args.names)]
    if not names:
        raise SystemExit(f"no test run is named {' or '.join(args.names)}; there are {', '.join(runs)}")
    if any("wasm" in name and name != "language-wasm32" for name in names):
        node = shutil.which("node")
        version = subprocess.run([node, "--version"], text=True, stdout=subprocess.PIPE).stdout.strip() if node else "none"
        if not node or int(version.removeprefix("v").split(".")[0]) < 24:
            raise SystemExit(f"the wasm64 tests need Node 24 or newer (docs/reference/WASM.md), and `node` here is {version}; "
                             "name other runs to go without them")
    compiler = str(Path(args.compiler).resolve())
    # Half of the processors at work: each run is a compile, then a few processes of tests.
    at_once = 1 if args.slow else max(1, (os.cpu_count() or 2) // 4)

    def command(name: str) -> list[str]:
        if args.slow:
            script, *rest = SLOW_RUNS[name]
            return [sys.executable, "-u", str(ROOT / "scripts" / "tests" / script), *(each.format(coil=compiler) for each in rest)]
        return [compiler, "test", *TEST_RUNS[name], "--jobs", "2" if len(names) > 1 else str(2 * at_once)]

    def run(name: str) -> bool:
        started = time.monotonic()
        # The metaprograms of one run are interpreted, not compiled.
        env = dict(os.environ, COIL_META_INTERP="1") if name.endswith("-interpreted") else None
        if args.slow:
            # A script may run another: what each says is to be seen as it says it.
            env = dict(os.environ, PYTHONUNBUFFERED="1")
        if interrupt.STOP.is_set():
            return False
        child = subprocess.Popen(command(name), cwd=ROOT if args.slow else ROOT / "tests", env=env,
                                 text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
        with running_lock:
            running.append(child)
        lines: list[str] = []
        latest = time.monotonic()

        def read() -> None:
            nonlocal latest
            for line in child.stdout:
                lines.append(line.rstrip("\n"))
                latest = time.monotonic()

        reader = threading.Thread(target=read, daemon=True)
        reader.start()
        stuck = ""
        while reader.is_alive():
            reader.join(0.1)
            if not stuck and time.monotonic() - latest > args.stuck and not interrupt.STOP.is_set():
                last = f"it last said {lines[-1:]}" if args.slow else unreported(child.pid, lines)
                stuck = f"nothing new for {args.stuck:g} s: {last}"
                interrupt.end_tree(child.pid)
        child.wait()
        if interrupt.STOP.is_set():
            return False
        output = "\n".join([*lines, stuck])
        ok = child.returncode == 0 and not stuck
        summary = next((line for line in output.splitlines() if line.startswith("test result:")), "")
        said = "" if ok else "".join(line + "\n" for line in output.splitlines() if not line.endswith(" ... ok"))
        print(f"{said}{name:18} {'ok' if ok else 'FAILED':6} {time.monotonic() - started:6.1f} s  {summary.removeprefix('test result: ')}", flush=True)
        return ok

    # The first Ctrl-C, or `work stop`, ends every run with all it started, and starts no more.
    interrupt.listen()
    running: list[subprocess.Popen] = []
    running_lock = threading.Lock()

    with ThreadPoolExecutor(at_once) as pool:
        results = [pool.submit(run, name) for name in names]
        while not all(each.done() for each in results):
            if interrupt.STOP.wait(0.1):
                with running_lock:
                    under_way = [child for child in running if child.poll() is None]
                for child in under_way:
                    interrupt.end_tree(child.pid)
                # One started since the list was made is found the next time round.
    if interrupt.STOP.is_set():
        print("interrupted", flush=True)
        raise SystemExit(interrupt.STATUS)
    if not all(each.result() for each in results):
        raise SystemExit(1)


def parser() -> argparse.ArgumentParser:
    result = argparse.ArgumentParser(description=__doc__)
    commands = result.add_subparsers(dest="command", required=True)

    command = commands.add_parser("build", help="build a compiler candidate or rebuild and verify the compiler")
    command.add_argument("variant", choices=("candidate", "full", "nollvm"), nargs="?", default="full")
    command.add_argument("--output")
    command.add_argument(
        "--no-install",
        action="store_true",
        help="leave the verified compiler in the repository without updating the user-level installation",
    )
    command.set_defaults(func=build)

    command = commands.add_parser(
        "install",
        help="install the existing compiler artifact globally (use --build to rebuild first)",
    )
    command.add_argument("--source", default="build/bin/coil", help="compiler artifact to install")
    command.add_argument("--dest", help="exact destination path; defaults to the active user-level coil")
    command.add_argument("--build", action="store_true", help="run the full bootstrap before installing")
    command.add_argument("--variant", choices=("full",),
                         default="full", help="bootstrap variant used with --build")
    command.add_argument("--no-warm-unit", action="store_true",
                         help="skip prebuilding the coil.jit unit and the lint profile (the first coil.jit build or lint then builds it)")
    command.add_argument("--allow-downgrade", action="store_true",
                         help="install even when the installed compiler was built from a newer commit")
    command.set_defaults(func=install)

    command = commands.add_parser("test", help="run the tests of Coil")
    command.add_argument("names", nargs="*", help=f"only the runs whose name holds one of these: {', '.join(TEST_RUNS)}")
    command.add_argument("--compiler", default="build/bin/coil-candidate")
    command.add_argument("--stuck", type=float, metavar="SECONDS",
                         help="end a run that has said nothing new for so long, and name its tests that had not ended (default 600, or 3600 of the slow checks)")
    command.add_argument("--slow", action="store_true",
                         help=f"the slow checks instead, a script each, some needing tools of their own: {', '.join(SLOW_RUNS)}")
    command.set_defaults(func=test)

    command = commands.add_parser("benchmark", help="run benchmarks")
    command.add_argument("kind", choices=("runtime", "compile-scale", "frontend"), nargs="?", default="runtime")
    command.add_argument("names", nargs=argparse.REMAINDER)
    command.set_defaults(func=benchmark)

    command = commands.add_parser(
        "memory", help="what each edit of a running program leaves behind, and what holds it",
        description="Runs a live program, edits it, and says what each edit leaves behind, of what kind, and which field of the compiler "
                    "holds it (docs/rewrite/memory-tool.md).")
    command.add_argument("what", nargs="+", help="eval, function, relayout, trait-object, field, field-plain, variant, sum, trait, game (live's, written in the session), or one of live's scenarios (FILE.scn or FILE.scn:NAME); "
                              "or `why` and what its page names, a place or a type")
    command.add_argument("--edits", type=int, default=60)
    command.add_argument("--warm", type=int, default=30, help="edits made first, which are not looked at")
    command.add_argument("--compiler", default="build/bin/coil-candidate")
    command.add_argument("--live", default=str(Path.home() / "Documents/Code/projects/live-coil-2"), help="live's checkout")
    command.add_argument("--written", action="store_true", help="the program written in the session and not built: what a build made is never given back")
    command.add_argument("--steps", type=int, help="of game: how many files of its steps are sent (all)")
    command.add_argument("--no-exports", action="store_true", help="of game: without its modules' lists of exports, for a live that refuses a relayout beside one")
    command.add_argument("--check", action="store_true", help="say only whether each is within live's budget, and fail if not, naming what holds the most")
    command.set_defaults(func=memory)

    command = commands.add_parser("example", help="build an example application")
    command.add_argument("name", choices=("freestanding", "freestanding-riscv32", "esp32c3"))
    command.add_argument("program", nargs="?", default="hello")
    command.add_argument("--compiler", default="build/bin/coil")
    command.add_argument("--build-only", action="store_true")
    command.set_defaults(func=example)
    return result


def main() -> int:
    cleanup_on_signal.install()
    os.chdir(ROOT)
    args = parser().parse_args()
    args.func(args)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
