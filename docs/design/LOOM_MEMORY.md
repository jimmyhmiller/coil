# Loom: memory by declaration

Status: proposed, 2026-12-21. Nothing here is built. The syntax is a sketch.

Loom's regions already make short-lived values easy: allocate, end the region,
and what was stored somewhere older is copied out. This plan does the same for
long-lived state. A type's declaration says how it lives, the compiler checks
that, and the copying, rollback and freeing now written by hand are generated.

## What is wrong

| Today | Where |
|---|---|
| `Compiler` has 239 fields. Copying, settling, releasing and freeing a copy are four hand-written lists of them, about 570 lines | `load.loom`: `clone_compiler`, `settle_layers`, `release_layers`, `free_copy` |
| Declarations are shared by a state and its copy and changed in place, so a refused submission is undone from logs | `load.loom`: `discard_copy`, `instances_put_back`, `bounds_put_back`; `dispatch.loom`: `unset_impl` |
| Declarations hold each other, so counts never reach zero and rings are found by trial over all cells | `region.coil`, "cycles" |
| Thread arenas have no check that nothing kept points into them; the memo tables are reset in case | `engine.loom`: `heap_arena_open!` and what follows it |

They have one cause: **every named type is a mutable shared reference**, so
nothing says who owns a value, or whether it may change under someone else.

## The model

Four kinds of declaration:

| Kind | Changes | Lives | May hold |
|---|---|---|---|
| `record`, `data` (as now) | yes | in a region, or the process | anything |
| `value record`, `value data` | never, once built | with what holds it, counted | lasting types |
| `entity` | never, once declared | with the state that declares it | lasting types |
| `state` | only while it is a draft | until dropped | tables, facts, lasting types |

**Lasting** types are scalars, `Text`, `Syntax`, values, links to entities, and
`Seq`, `Option` and frozen maps of those. A `record`, a `List`, a `Ptr` and a
`Dyn` are not lasting. (`Seq[T]` is a list that no longer changes; `freeze(xs)`
makes one from a `List`.)

```
value data Type { TInt(bits: i64, signed: bool), TStruct(def: StructDef, args: Seq[Type]), ... }

entity Func { name: Text, module: Text, form: Syntax, tparams: Seq[Text] }

state Compiler {
  table functions: Map[Text, Func];        // owns its entities
  fact  signature: Signature of Func;      // a column: c.signature[f]
  fact  checked:   Expr of Func;
  fact  node_type: Type of Node;           // goes when the node goes
  draft computing: List[Text];             // empty in each new draft
  config target:   Text;                   // the same in every draft
}
```

### Entities and links

Outside its table, naming an entity's type means a **link**, which does not own.
Nothing new is written at a use: `ECall(func: Func, ...)` holds a link because
`Func` is an entity.

An entity never changes, so a link is a plain pointer that is right in every
version of the state, and `f.name` costs what it does now. What does change (a
signature being resolved, a checked body, bounds, instances) becomes a **fact**,
kept by the state in a column indexed by the entity.

### Drafts

`draft(c)` makes a state whose tables and columns are layers over `c`'s.

- **Accept** settles the layers into the base.
- **Reject** drops them. There is nothing to undo, because nothing the base owns
  was changed.

An accepted state never changes while a draft is open, so it can't point at
anything of the draft's.

## The type system

Six rules:

1. **Fields last.** Every field of a value or an entity, and every fact, has a
   lasting type.
2. **No writes.** A field of a value or an entity is never assigned. `Seq` has no
   `push`, `put` or `set_at`.
3. **Every state field has a policy.** `table`, `fact`, `draft` or `config`; a
   field without one does not compile.
4. **Only a table makes an entity.** The constructor is `declare`, given the table.
5. **Retiring takes the facts too.** A retired entity's columns are cleared.
6. **What a memo keeps lasts.** A tabled relation's answer has a lasting type, and
   is kept in the layer of the state it was asked of.

What follows from them:

- A refused draft leaves no trace (2, 3).
- Values form no rings: one can only hold what was built before it (1, 2). Plain
  counting is exact for them.
- Every ring therefore passes through an entity.

### Checked by Coil

Loom's reader has no types, and doesn't need them. Rules 1, 2 and 6 become trait
bounds in the Coil it generates: `value` and `entity` generate
`(impl loom/Lasting ...)`, only `record` and `data` generate
`(impl loom/Writable ...)`, and each field and store asks for its bound. Tried by
hand on 2026-12-21 with the installed compiler:

```
error: in 'main': '(ptr proto.Walk)' does not implement 'proto.Lasting' (required by 'proto.must-last!' bound on 'T')
error: in 'main': 'proto.Func' does not implement 'proto.Writable' (required by 'proto.write-field!' bound on 'R')
```

Rules 3 and 4 are syntax, checked by the reader. Rule 5 is generated code.

### Left out on purpose

- **Lifetimes or borrow checking.** Regions copy out what escapes, so an escape is
  already safe. Lifetimes would annotate every function to prevent something that
  can't happen.
- **A static type for drafts.** Writing to an accepted state is a hard error at run
  time. A static check would mark every function taking a `Compiler`.

## When an entity is given back

Retiring is explicit, but other things may still link to what was retired: live
code, or a handle the host holds. So at accept, over **only the retired entities
and what they own**:

1. Count each one's links, less those from the retired set itself.
2. Keep any with links left over, and whatever those reach in the set.
3. Give back the rest.

This is today's trial, confined to a set that is known exactly. It needs no
search for starting points and no `loose!` telling. A compile-time function that
still refers to an old declaration keeps it, as now.

In debug runs a given-back entity's memory is poisoned and its identity checked
at each link, so a stale link faults where it is used.

## Cost

20,000 entities read in random order, own layer first and then the base's (a C
model on this Mac, not Loom):

| | ns a read |
|---|---|
| field of the record, as now | 0.9 |
| paged column with one layer | 1.5 |
| two hash maps | 3.6 |

So columns are pages indexed by a small number the entity carries, not maps. The
fields to watch are a function's `params`, `result` and `symbol`, read at a few
hundred places. They go together in one `Signature` value, so that a caller looks
once.

## Stages

Each lands on its own and leaves the compiler working.

| | Work | Done when |
|---|---|---|
| 0 | **Prove the risky part.** In a worktree, make `bounds` a fact of `Func` (few reads, and it has an undo log today) | `bounds_put_back`'s log is gone; the self-build's instructions are within 1% |
| 1 | **`state`**, with policies on `Compiler` and `Module`. No change to entities | the four hand-written lists are deleted |
| 2 | **`value` and `Seq`**, from the leaves up: `Type`, then `Expr` | both are `value`; dumps are identical |
| 3 | **`entity` and facts**: `TraitDef` and `ImplDef`, then `StructDef` and `SumDef`, then `Func` | `discard_copy` only drops layers |
| 4 | **The confined trial** replaces the general one | "cycles" in `region.coil` is replaced, and the memory suites pass |
| 5 | **Arenas and memos**: regions replace `heap_arena_*`; memos follow rule 6 | no `memo_reset!` guards an arena |
| 6 | **Facts that end with a phase**, for builds: a checked body goes once it is lowered | the hand-written retiring of bodies is generated |

**If stage 0 misses its 1%,** stop before stage 3. Stages 1, 2 and 5 don't depend
on facts of entities.

**Checks at every stage:** `scripts/tests/pipeline-differential.py` at `0 differ`;
`compiler-tests/ownership`; the JIT suite, with `memory_kept`, `edits_kept` and
`edits_flat`; `LOOM_ARC_VERIFY=1` and `LOOM_REGION_DEBUG=1`. In stage 4 the old
trial runs beside the new one until the two agree over the JIT suite.

## Risks

- **`Local` is a ring of its own**: `parts` and `whole` point at each other. `whole`
  has to become the binding's id before `Expr` can be a value.
- **Building `Expr` by mutation.** Any pass that fills in a node after making it has
  to build it whole. How many do is not counted yet; stage 2 starts by counting.
- **Saved states.** The image format changes at stages 1 and 3. A state is already
  refused by a compiler with another layout.
- **Builds gain little before stage 6.** A build doesn't count references, so stages
  1 to 5 are for sessions and for correctness.

## How this relates to COMPILER_STATE.md

It keeps that plan's rules for the rewrite: one state, values that are never
rings, and copying derived from types. It differs in one way: declarations refer
to each other by a checked link, not by name, so reading one costs no lookup.
