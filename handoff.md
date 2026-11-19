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

## Status (2026-11-18)

- `tests/run.sh`: 15/15. Hello world with `println` builds through the full stdlib on both backends in 0.15 s; the reference takes 0.13 s.
- Corpus: 0/9. Each program is blocked by a missing feature:
  - `pattern-*` destructuring primitives (memory)
  - `code-call-scope`, used by comptime (sums_match)
  - struct options `:hidden`, `:packed`, `:align` (types_traits)
  - `export-c` (ffi_abi), `defcc` (machine_code)
  - arity of variadic calls (numerics:97)
  - deriving for the generic struct pattern (ownership)
  - ownership: Drop elaboration is not implemented at all.
- Explicit "not implemented yet" errors: `export-c`, `transform`, `transform-once`, `checker`, `static-assert`, SIMD inline IR.

## Next

1. Keep moving checking out of `check.loom` into `.judge` and `.logic`.
   - Calls: classify the callee in logic; let rules choose the path.
   - Quasiquote templates as rules.
   - Implement the `pattern-*` primitives as rules.
2. A lowering language for `lower.loom`: control-flow templates and value/memory conventions.
3. The corpus long tail, then ownership (Drop elaboration as rules), then self-hosting (run the readers in `dsls/` through the engine).
4. x86-64/ELF target selection, Linux.
