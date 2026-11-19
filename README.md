# Coil compiler rewrite

Build a complete, self-hosting Coil compiler whose entire authored source is written in custom languages.

| Directory | What belongs here |
| --- | --- |
| [dsls/](dsls/) | Language definitions, their registered Coil readers, and the compilers for those languages |
| [src/](src/) | The replacement Coil compiler, written entirely in those languages |

Start with [AGENTS.md](AGENTS.md) for the implementation boundary and [DESIGN.md](DESIGN.md) for reference projects, a first implementation exercise, and the evidence needed to claim compatibility.

## Authoring compiler rules

The manifest registers each language's source extension with its reader metaprogram. The reader parses its grammar at build time and emits Coil definitions that other modules import normally. Place the lang-kit checkout at `../lang-kit` alongside the maintained Coil checkout.

- [Declaration patterns](src/declarations.patterns) match source nodes and derive extractors from named captures. [Signature indexing](src/signatures.scope) selects the extracted fields that become keys, values, and diagnostic sites.
- [Name resolution](src/names.resolution) declares lookup precedence, qualified visibility, prelude eligibility, and import and re-export conflict rules.
- [Desugaring](src/control.templates) constructs syntax with explicit operand slots and splice points. [Literal typing](src/literals.typing) declares default types, contextual constraints, and rejection messages.
- [Code observations](src/code.observations) declare the macro evaluator's syntax predicates, Boolean composition, integer reads, structural equality, and sequence access operations.
- [Scalar and signature rules](src/scalar.rules) use ordered premises, pattern-bound names, existential checks over syntax children, and located judgment failures. [Literal lowering rules](src/literals.lower-rules) use the same premise language to select typed graph constructors.
- [Layout rules](src/layout.rules) infer struct field offsets, tagged-sum and array sizes, and address representations using typed conclusions and located proof failures.
- [Constant rules](src/constants.rules) define contextual conversion, branch joins, storage restrictions, and array bounds. [Expression expectations](src/expectations.rules) define which synthesized results satisfy a requested type.
- [Trait rules](src/traits.rules) validate parameters, required traits, and method receivers using premises over syntax children. [Callable rules](src/callables.rules) resolve inline policies and calling conventions.
- [Macro quotation](src/macro.quotation) declares template stages and splicing, the scope of introduced syntax, and how expansion results become ordinary syntax.
- [Macro invocation](src/macro.invocation) declares call and expansion limits, argument arity, variadic packing, and local binding visibility.
- [Scalar representations](src/scalars.representations) define integer spellings, literal ranges, layout sizes, and native types. [Mutable cell storage](src/cells.lower-rules) defines memory representations and how loads and stores convert them. [Numeric conversions](src/numeric.lower-rules), [operator overloads](src/core.operators), and [graph builders](src/nodes.graphs) express backend choices in terms of Stogir operations.
- [Native call lowering](src/abi.lower-rules) produces the continuation control and optional result projection. A rule can declare graph emissions and effects that occur only when its premises hold. ABI rules also define specialization keys with a fold and map parameter names to resolved arguments with a text index.
- [Native joins](src/native.lower-rules) define when a join forwards an edge, constructs a region and phi, or marks the result unreachable.
- [Native value rules](src/native-values.lower-rules) select the lowering for each checked expression, resolve local values and cells, and emit static reads and specialized size literals.
- [Signature judgments](src/signatures.rules) validate declaration names, parameter shapes, result types, primitive opcodes, and foreign linker symbols. Collection judgments check each parameter in order and enforce name uniqueness with a scoped index.
- [Operator reduction rules](src/operator-reduction.lower-rules) select the starting value and Stogir reduction steps. Total lowerings can keep an existing node or emit a new one.
- [Operator typing rules](src/operator-typing.rules) select the operand that supplies the type, validate the overload, and infer the result. [Scalar rules](src/scalar.rules) also validate numeric cast operands.
- [Conditional lowering rules](src/branches.lower-rules) select truth tests and pair reachable branch controls with their values for the Stogir join.
- [Conditional typing rules](src/branches.rules) decide which branch supplies the type, how a diverging branch affects inference, and when the result is discarded.
- [Binding rules](src/bindings.rules) define which declarations introduce a name or cell, and which references can be loaded or written.
- [Jump edge rules](src/jump-edges.lower-rules) select backedges and exit values, and specify how to close a loop header or bypass it.
- [Jump rules](src/jumps.rules) select the nearest matching loop within the current control boundary.
- [Inlining rules](src/inlining.lower-rules) define inlining depth, cost and budget, and when native function bodies must be emitted eagerly.
- [Commands](src/main.commands) declare source inputs, options, and phase order. [Workspace rules](src/packages.workspace) describe which members each command visits and where artifacts go. [Host targets](src/host.machine) select backend modules and plans. The [toolchain](src/tools.toolchain) declares compiler and linker arguments, dependency selection, and link order.

The judgment modules and general native lowering still use their earlier S-expression formats with embedded Coil. Literal typing uses a dedicated language, and numeric conversions use the graph lowering rules.

## Build and exercise the checker

From this checkout, run:

```sh
coil build
build/debug/rewrite check program.coil
build/debug/rewrite run program.coil
build/debug/rewrite build program.coil -o program
build/debug/rewrite emit-obj program.coil -o program.o
coil run tests/declarations.coil
tests/cli/check.sh
```

In a package, run `rewrite check`, `rewrite run`, or `rewrite build -o app` from the directory containing `Coil.toml`. These commands use `[package] entry` when provided and default to `src/main.coil`. A module declaration sets the namespace for subsequent definitions. A file can declare several modules and reopen a namespace. Within that module, a function can call a sibling by its local name, its dotted name, or its module-qualified slash name. Native symbols carry the module prefix, except for the executable entry point `main`. A dotted call can refer to a function in another module in the same file. An import of an earlier module supports qualified calls, an optional `:as` alias, and either `:use [names]` or `:use *` with an optional `:exclude [names]`. An explicit `export` list controls which functions imports expose. Package builds load transitive Coil imports using explicit `[modules]` mappings and module declarations found in the package source roots. For standalone files, module discovery searches the directory containing the entry file and its subdirectories. Diagnostics identify the source file containing the failing form. Local path dependencies contribute their own module mappings, source roots, exclusions, and transitive path dependencies. A path dependency may also be a bare directory of Coil modules. The root package and loaded path dependencies can compile C sources with `[cc]` include directories and flags, and link `[link]` objects, search paths, libraries, frameworks, and flags. Linking includes the transitive dependencies of each loaded package. At a workspace root, `check` checks each member, including library sources. `build` and `run` select members with an entry point. Workspace programs inherit the invocation directory. Git dependencies remain open.

The command pipeline in `src/main.commands` reads a file, indexes ordinary function declarations, validates signatures, and checks bodies. The rules in `src/check.judgments` cover integer, floating-point and boolean literals, parameter references, direct calls, conditional branches, sequencing with `do`, and sequential `let` bindings. Scalar mutable locals support `set!`, `store!`, and `load`. Functions may return a scalar or `void`. Fixed-arity `extern` declarations can call C functions with scalar parameters using the default calling convention. The optional `:as "symbol"` names the linker symbol. Labelled and unlabelled loops support `break` values and `continue`. The templates in `src/control.templates` define the threading forms `|>` and `|>>`, plus `cond`, `while`, `when`, `unless`, `block`, `scope`, `return-from`, and `defer`. The checker records which cleanups each body exit crosses. Native lowering runs them in reverse registration order after computing the exit value. The rules in `src/logic.templates` define short-circuit `and`, `or`, and `not`. The checker resolves `isize` and `usize` to the word types declared for the host target. Scalar ascriptions and numeric casts feed the operator rules in `src/core.operators`, which cover addition, subtraction, multiplication, division, remainder, bitwise operations, shifts, and comparisons. The checker records each expression’s type and resolves each local reference to its binding before native lowering. The CLI suite compares acceptance and rejection with the installed Coil compiler. The native lowering rules in `src/native.lowering` build Stogir graphs for these expressions. The host target and object writer are selected in `src/host.machine`. Place the maintained Coil checkout at `../coil` for its `src/declarative` package. Its NOTICE records the backend’s provenance. The CLI tests link and execute generated objects on macOS arm64 and compare program exit statuses with the reference compiler. Native 128-bit integer lowering and self-hosting remain open.
