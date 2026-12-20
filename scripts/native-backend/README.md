# Tools for the native backend

Development tools for the native backend (coil-stogir-declarative, which
`Coil.toml` pins; `scripts/compiler/native_backend.py` prints its checkout), run from anywhere
after `python3 scripts/dev.py build candidate` (they use
`build/bin/coil-candidate`). Its tests are `scripts/tests/native-backend.py`.

- `selfcheck.sh` — the compiler built by the backend at -O2 rebuilds itself to
  the same object (`build/bin/coil-self`).
- `stress.sh` — the corpus and the self-check under inlining limits far above
  the defaults (`SMALL=`, `GROWTH=`, `ONCE=`).
- `runtime.sh [profile]` — `coil-self` against the candidate (LLVM at -O3),
  each checking the compiler's own source: instructions and cycles, and with
  `profile`, time by function.
- `bisect.sh 'COMMAND'` — which function a trial (`DECLARATIVE_TRIAL`) goes
  wrong in, by halving how many functions it is on for.
- `random-programs.py COMPILER` — random Coil programs (loops, sums over arrays,
  matches against searches), each the same from the optimizer, from `-O0` and from LLVM.
- `debugger.sh [stops]` — what lldb shows in the corpus built with `-g` by the
  backend against LLVM's `-O0 -g` build (`debugger-trace.py` takes one trace).
- `disasm.py [a64|x64]` — disassemble the `code:` line a fuzzer seed prints.
- The sweep against LLVM over the corpus, demos, stdlib suites and examples is
  `scripts/tests/stogir-x86-sweep.py`.
