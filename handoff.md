# Coil rewrite handoff

The previous attempt (a staged *interpreter* for compile-time code plus
S-expression "judgment" formats) is preserved at the git tag `legacy-v1`. This
rewrite starts over with a different architecture.

## Architecture

- **Backend boundary: CIR** (`native.cir` in `../coil/src/declarative`).
  - Native: CIR → the declarative backend's direct a64 compiler → `rt/image` → Mach-O (`src/native.loom`).
  - LLVM: CIR printed as LLVM IR, compiled by clang (`src/llvm.loom`).
  - Metaprograms: CIR → the same direct compiler → `rt/jit`, loaded into the compiler's process and called (`src/engine.loom`).
    Code operations are host functions in `src/meta.loom`. There is no interpreter: macros, readers and derivers run as native code.
- **Languages** (`dsls/`). Each is a lang-kit grammar plus a reader written as a Coil metaprogram.
  - `dsls/langkit`: vendored lang-kit. Its fixes are listed in its NOTICE.
  - `dsls/expr`: the shared expression sublanguage (types, expressions, patterns, `#( )` syntax quotes, `data`/`record`). Its compiler places generated forms on their source line, so Coil errors point into DSL files.
  - `.logic` (`dsls/logic`): relations with ordered clauses.
    - Premises: joins (`x in xs`, `r(..) -> p`, `r(..) ->* p`), `every … satisfies`, `not`, `P = e`, aggregates (`n = sum e for x in xs`).
    - Modes: `-> T` (first answer), `->* T` (all answers), `best by`, `tabled by` (memoized; cycles fail inductively).
  - `.judge` (`dsls/judge`): typing rules `rule (shape) : T ~> Kind { premises }`.
    - Metavariables are solved in order. A known type is checked against; an unknown one is synthesized; a never-typed premise doesn't fix it.
    - Premises: `body... : T`, `xs* : T`, `scope`, `each … in …` (gathers lists), `require`, `forbid P = e`, `P = e`, `when`, `x : T by j(..)` (named sub-judgments).
    - The compiler derives head dispatch, fall-through between rules, and located "expected X, found Y" errors.
  - `.prims` (`dsls/prims`): the primitive table (operand constraints, result rule, lowering strategy).
  - `.loom` (`dsls/loom`): thin host glue (data, functions, externs). It is being drained: semantics belong in the declarative languages.
- **Compiler sources** (`src/`):
  - `names.logic`: name resolution. `traits.logic`: impl selection. `abi.logic`: AAPCS64 classes. `matching.logic`: match coverage.
  - `conversions.logic`: implicit conversions. `machine.logic`: machine code, pinned conventions, returns-twice. `layout.logic`: struct, bitfield and vector layout.
  - `wide.loom`: 128-bit operations CIR lacks, built from word operations (a candidate for a rewrite language).
  - `forms.judge`: core forms (if, do, not/and/or, let*, loop, block*, break, continue, set!, mut, match). `primitives.prims`.
  - Loom glue: `check.loom` (calls, generics, constructors, quasiquote, primitives), `dispatch.loom`, `lower.loom`, `load.loom`, `types.loom`, `engine.loom`, `meta.loom`, `inline-ir.loom`, `llvm.loom`, `native.loom`, `main.loom`.

## Build and test

```sh
coil build                 # ~10 s; build/debug/rewrite
tests/run.sh [-q] [name]   # differential programs: the reference agrees, then the rewrite matches natively and through LLVM
tests/corpus.sh [name]     # ../coil/tests/corpus: stdout and exit status vs the reference outputs
build/debug/rewrite build FILE -o OUT [--backend native|llvm]   # also: run, check, emit-obj, emit-llvm
REWRITE_TRACE=1            # prints each function as it is lowered
```

## Status (2026-11-19, later)

- `tests/run.sh`: 43/43. Each program's exit status and stdout are compared with the reference, natively and through LLVM. `;; build-error:` covers checks that run only on build, including their source positions.
- Corpus: **ownership, sums_match, memory, control_collections, types_traits, ffi_abi and machine_code pass** on both backends (14/18 runs).
  - numerics: everything but SIMD passes (128-bit integers are done). SIMD is in progress: `vec`/`mask` types and their layout are in; the vector operations are next, as a lanes language (`dsls/lanes`, `src/vectors.lanes`), plus `<N x T>` in inline IR.
  - comptime: whole-program `checker` registrations need per-node answers (type, declaration, alias, scope, macro provenance) and about a dozen reflection host primitives.
- Explicit "not implemented yet" errors:
  - `transform`, `transform-once`, `checker`
  - a Coil body under a `:shim` convention (the reference uses a trampoline); function pointers to pinned-convention functions
  - comptime in a generic body (`code-specialized-value`), custom struct options
- Known divergences, each noted where it is in the code:
  - generic element indexing decides "bare type parameter" by instance type arguments
  - `Callable::call` on a function pointer is checked as `call-ptr`, standing in for the prelude's pack impl
  - static move checking (use after move) is not done; runtime drops are right

## Where things are

- **Ownership:**
  - Policy as rules in `src/ownership.logic`: `needs_drop`, `affine`, `drop_steps`, `forget`/`take!`.
  - The walk that marks moves and drops: `src/elaborate.loom`.
  - Drop flags, cleanups and drop glue: the end of `src/lower.loom`.
- **Layouts:** `src/layout.logic`, with every layout mistake as a rule.
- **Bitfields, destructuring, match, defer, operators:** typing rules in `src/forms.judge`.

## Next

1. SIMD: the lanes language and table, vector lowering, `<N x T>` inline IR. Then numerics passes.
2. Comptime checkers: record per-node answers while checking; the reflection host primitives.
3. Move the remaining checking out of `check.loom` into `.judge`/`.logic`: calls, quasiquote templates. Write the elaboration walk as rewrite rules.
4. Static move checking as a dataflow relation.
5. A lowering language for `lower.loom`; self-hosting; x86-64/ELF.
