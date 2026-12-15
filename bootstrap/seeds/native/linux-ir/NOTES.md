# Linux x86-64 bootstrap IR

LLVM IR of the Coil self-hosted compiler (and two smoke-test programs) for
**x86_64-unknown-linux-gnu**. This is the version-mismatch **escape hatch** for the
Linux toolchain: the normal path is the committed ELF seed
(`bootstrap/seeds/native/coil-seed-linux-x86_64`) via `python3 scripts/dev.py build full`; if that
seed's libLLVM (21) doesn't match your system, rebuild a stage0 from this IR against
your installed libLLVM. The current artifact declares 65 LLVM C-API symbols and is
verified with LLVM 21; check parser and C-API compatibility before using another major.

## Artifacts (xz-compressed textual IR)

| file | program | notes |
|------|---------|-------|
| `coil-linux.ll.xz` | the compiler (the package `src/compiler`) | links with NO extra shims |
| `fib-linux.ll.xz`  | `src/examples/fib.coil` (exit code 55) | libc-only smoke test |
| `io-linux.ll.xz`   | `src/examples/io.coil` (prints `answer=42`) | strings + write(2) smoke test |

The two smoke tests are deliberately **not** refreshed alongside the compiler IR. They
are the control: they are known to link and run on a real Linux box, so if `fib` still
exits 55 and the compiler IR then fails, the toolchain is exonerated and the fault is in
the new IR. Refreshing all three together destroys that distinction — you would not be
able to tell a broken emission from a broken clang.

## Before you build: two things that bite on a fresh box

**Use a clang that matches your libLLVM.** The IR contains `captures(none)`, which
older clang front ends do not parse. Rather than editing the artifact, link with the
clang beside the libLLVM you are linking against (`/usr/lib/llvm-21/bin/clang` on a
Debian-ish box), which keeps parser and library on one version. A
`-Woverride-module` warning on the `-c` step is expected and harmless.

**The bundled curl needs network the first time.** Every bootstrap runs
`scripts/native/build-curl.sh`, which builds `libcurl.a` + mbedtls once per machine
into `~/.cache/coil` (downloading the pinned sources) and copies them into
`build/bin/native/curl/<arch>/`. On a fresh box that first build happens before
stage1, and needs cmake as well as a C compiler.

## Provenance

Regenerate with `scripts/compiler/emit-linux-ir.sh` from a clean, committed tree.
It builds a compiler linked against the Linux CI's LLVM major (LLVM 21, via
`LLVM_CONFIG`; Homebrew's `llvm@21` on macOS), emits
`coil emit-ir . --target x86_64-unknown-linux-gnu` in `src/compiler` with it,
and refuses to write the artifact unless that same LLVM's `llvm-as` parses the text
and its clang compiles it for x86_64-linux. The printing LLVM must match the parsing
one: an IR written by LLVM 22 carries `nocreateundeforpoison` on intrinsic
declarations, which LLVM 21 rejects as an "unterminated attribute group", and that is
exactly how the Linux CI job's IR fallback broke after the seeds went stale.

Current artifact: emitted at commit `96351f99e` (2026-12-14) by a compiler built
from that commit and linked against LLVM 21.1.8 (Homebrew `llvm@21` on macOS
arm64); parsed by LLVM 21 `llvm-as` and compiled by LLVM 21 clang for
x86_64-unknown-linux-gnu. It is the stage0 the Linux ELF seeds were refreshed from
(`scripts/compiler/build-linux-ir-stage0.sh`, then `STAGE0=…
scripts/compiler/refresh-seed.sh` on the x86_64 host): from c1632afa5 a reader is
a value whose type implements coil.readers' Reader, named in `[readers]` by its
definition (`".ext" = "MODULE/reader"`), which no earlier compiler reads, and the
compiler's own languages name theirs that way once the seeds do.

## Rebuilding a stage0 from this IR

```sh
xz -dk coil-linux.ll.xz
# LLVM 20's parser: first  sed -i 's/captures(none)/nocapture/g' coil-linux.ll
clang -c coil-linux.ll -o coil.o
clang coil.o -o coil-stage0 \
    -L"$(llvm-config --libdir)" -Wl,-rpath,"$(llvm-config --libdir)" -lLLVM \
    build/bin/native/curl/x86_64-linux/libcurl.a \
    build/bin/native/curl/x86_64-linux/libmbedtls.a \
    build/bin/native/curl/x86_64-linux/libmbedx509.a \
    build/bin/native/curl/x86_64-linux/libmbedcrypto.a \
    -lz -lstdc++ -lm -lpthread -ldl

# smoke-test the toolchain before the big one:
xz -dk fib-linux.ll.xz && clang -c fib-linux.ll -o fib.o && clang fib.o -o fib
./fib; echo "exit=$? (expect 55)"

# then: STAGE0=build/bin/coil-stage0 python3 scripts/dev.py build full
```

The `captures(none)` token (twice, on the `llvm.memcpy` declaration) is the LLVM-21
spelling; pre-21 parsers want `nocapture`. The sed is semantically inert.

## External link surface

libLLVM (C API) and libc/libm/libpthread/libdl. **No referenced Darwin-only symbols** — the historical
`dispatch_semaphore_*` (now pthread mutex+condvar in `metaengine.coil`) and
`sys_icache_invalidate` (now resolved via `dlsym` at runtime in `jit.coil`, null and
skipped on ELF hosts) are gone from the link surface.

Re-checked on this emission: 172 unique `declare`s, including 65 LLVM C-API symbols
and 18 LLVM intrinsics.
The non-LLVM surface is libc/libm/pthread/dl (it declares no curl symbol) — `__clear_cache
__cxa_atexit _exit abort access backtrace backtrace_symbols_fd calloc clock_gettime close
closedir dl_iterate_phdr dladdr dlclose dlerror dlopen dlsym dup dup2 execvp exit fclose
fileno fopen fork fread free getcwd getenv getpagesize getpid getrusage lseek madvise
mallinfo2 malloc memcmp memcpy memmem memset mkdir mmap mprotect munmap nanosleep open
opendir pipe poll posix_memalign qsort raise read readdir readlink realloc realpath rename
rmdir sched_getaffinity sched_yield sigaction sigaltstack sigemptyset signal sigprocmask
strerror strlen strtod sysconf system uname unlink waitpid write pthread_*`.
Worth re-running that scan after any
cross-emission, since a Darwin-only extern creeping back in is invisible on the emitting
host and only shows up as a link failure on the target.
