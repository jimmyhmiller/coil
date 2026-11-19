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

- `tests/run.sh`: 25/25. Each program is compared on exit status and stdout, against the reference, on both backends.
- Corpus: **ownership passes** on native and LLVM (127 checks: drop order, moves, temporaries, defers, match, forget/take!). The other programs stop at a later missing feature:
  - comptime machinery: `code-call-scope`, `code-known-value`, `code-without-locals`, `code-hoist`, `code-lift`, `code-specialized-value` (comptime, sums_match)
  - `static-assert` (comptime), `export-c` (ffi_abi), `defcc` (machine_code)
  - hidden fields (types_traits), 128-bit integers (numerics), `write-view!` (control_collections)
  - nested patterns in match arms, which are refused explicitly
  - static move checking (use after move) is not done; drops are right at runtime.
- Explicit "not implemented yet" errors: `export-c`, `transform`, `transform-once`, `checker`, `static-assert`, SIMD inline IR, hidden fields, custom struct options, nested arm patterns.

## Where things are

- **Ownership:**
  - Policy as rules in `src/ownership.logic`: `needs_drop`, `affine`, `drop_steps`, `forget`/`take!`.
  - The walk that marks moves and drops: `src/elaborate.loom`.
  - Drop flags, cleanups and drop glue: the end of `src/lower.loom`.
- **Layouts:** `src/layout.logic`, with every layout mistake as a rule.
- **Bitfields, destructuring, match, defer, operators:** typing rules in `src/forms.judge`.

## Next

1. Comptime: give the macro engine the checker's scope at a call (`code-call-scope`), then the other comptime operations, then `static-assert` through the JIT.
2. Move the remaining checking out of `check.loom` into `.judge`/`.logic`: calls, quasiquote templates. Write the elaboration walk as rewrite rules.
3. Static move checking as a dataflow relation.
4. 128-bit integers, hidden fields, export-c, defcc.
5. A lowering language for `lower.loom`; self-hosting; x86-64/ELF.
