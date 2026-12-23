# Tools for the native backend

Development tools for the native backend (coil-stogir-declarative, which
`Coil.toml` pins; `scripts/compiler/native_backend.py` prints its checkout), run from anywhere
after `python3 scripts/dev.py build candidate` (they use
`build/bin/coil-candidate`). Its tests are in its own repository.

- `selfcheck.sh` — the compiler built by the backend at -O2 rebuilds itself to
  the same object (`build/bin/coil-self`).
- `runtime.sh [profile]` — `coil-self` against the candidate (LLVM at -O3),
  each checking the compiler's own source: instructions and cycles, and with
  `profile`, time by function.
- `bisect.sh 'COMMAND'` — which function a trial (`DECLARATIVE_TRIAL`) goes
  wrong in, by halving how many functions it is on for.
- `disasm.py [a64|x64]` — disassemble the `code:` line a fuzzer seed prints.
