# Memory-safe Loom

Status, 2026-12-22: stages 1 and 2 are built, most of 6 and 9, of 8 what a
one-shot compile needs, and of 3 `Type` (see "What is built").
The rest is proposed, and its syntax is a sketch.

## The promise

Loom code with no `unsafe` in it:

1. never reads or writes memory that was given back, and never gives it back twice;
2. leaves nothing behind when a submission is refused;
3. never makes long-lived data point at scratch;
4. makes nothing without an owner: a region, a draft, a state, a local, or the
   process where it says so;
5. shares nothing between threads that can change.

It does not promise a limit on memory. A table can still be added to for ever, and
a compile's peak depends on the program. Those stay measured (`memory_kept`,
`edits_flat`, `dev.py memory`).

What has to be trusted: `dsls/loom`'s runtime, the checker, Coil, and each `unsafe`.

## What is built

**Raw operations are written in `unsafe { }`.** The reader refuses a file that has one
outside, and lists each by line. Raw are:

- making a pointer, a record or a function from a number (`x as Ptr[T]`, `x as Func`);
  `0 as Ptr[T]`, null, is not: following it faults;
- calling C, or a function of a module that is C's or Coil's primitives;
- giving storage back, reading or writing at an address, and the runtime's functions
  that do (`compiler.coil`: `raw-runtime?`);
- lending a list's storage (`items`, `lent`, `array_slice`), but as a call's argument.

Following a `Ptr` is not raw; making one is. So R14 above is about where pointers come
from: what a program does with one it was given can still be wrong if whoever made it
was.

**R1**, by a trait bound (`loom.rt`: `Plain`).

**`safe extern fn`**: a C function anything may call. It takes numbers and `CText` (a
text, passed as a copy that ends in a zero and goes when the call returns) and gives a
number or nothing. Any other C function is its own module's alone: no other can name it.

**`state`**, with a rule for each field:

| Rule | A draft has | Accepting |
|---|---|---|
| `shared` | the same value | keeps the draft's |
| `copied` | a copy of the list or map | keeps the draft's |
| `layered` | a layer over the map | settles the layer |
| `fresh` | an empty one | keeps the draft's |
| `given` | what `draft_NAME` is passed | keeps the draft's |

`draft_NAME(s, ...)` and `accept_NAME(d)` are generated.

A draft of the compiler's state ends once: `accepted`, `dropped`, or `kept` as a state
of its own (`load.loom`: `end_draft`). Two things see to it (R6):

- What a call takes from its session to publish or accept is an `own Draft`
  (`session.loom`). `accept` takes it, and one let go of in any other way is dropped, on
  every way out.
- `Compiler.ended` says how a draft ended. To end one twice, to check against one that
  was dropped or is still being checked, or to finish a check with its draft in neither
  state, stops the compiler and says which.

The second is a run-time check because a draft outlives what an owner may: it is copied
out of the region it is made in, waits in the session between two of the host's calls,
and is given up by another thread when the one checking it is stopped. R7 is not checked:
an accepted state is still written, for what is known of code that is gone.

**Dropping a draft undoes nothing** (the part of stage 4 a session needs). A draft shares
its traits, impls and functions with the state it is of. What it changes about them is in
tables of its own, layers over the state's, which go with it: `implementers` (each trait's
impls), `superseded` (the traits declared again), `instances_of` (each generic's
instances) and `bounds_again` (a generic's bounds, read again). They are by the number of
the trait or generic (`declared_id`), as an address changes when a region copies out what
is there. An impl not read yet is copied into the draft that may read it. So the logs of
what a draft changed, and what put it back, are gone.

A shared function's body is still checked in place, since what the check finds is as true
of the state. A check that is stopped in the middle still has to be put back
(`check.loom`: `unfinished_again`).
`Compiler`, `Module`, `Sources` and `NativeInputs` are states.

**The compiler's own code.** What a session holds is counted, so the frees written by
hand did nothing there and are gone. Files are looked through in regions. A process-wide
value is a typed root (`loom::root[T]`), not a word cast to a record. A thread is given a
function and what that function takes, checked together (`host.loom`: `work_of`).

**Owners and loans** (R8 to R11), in the reader and Coil's own ownership, in every build:

```
record Buf { n: i64 }
impl loom::Ends for val Buf { fn end!(b: Ptr[val Buf]) { ... } }

fn made(n: i64) -> own Buf { own Buf { n: n } }
fn read(b: lent Buf) -> i64 { b.n }                 // lent to read
fn more(b: mut Buf, by: i64) { b.n = b.n + by; }    // lent to change, to this call alone
fn ended(b: own Buf) -> i64 { b.n }                 // given

let own b = made(1);
more(mut b, 2);
read(b);
ended(b);                                           // b is no more
```

An `own T` is a box (`rt.coil`: `Held`) that `Ends` when its owner's scope is left,
whichever way: Coil moves it and drops it. So R8 is Coil's check. The rest is said by
the reader (`compiler.coil`: owners), which needs no flow analysis because a loan is
only ever a parameter:

- `lent` and `mut` are no types: nothing stores or returns one.
- What a call is lent `mut`, nothing else in the call names. An owner's storage and the
  owner itself are not both given to one call.
- What is read out of an owner is a number, but as an argument of a library's function.
- An owner is a local, a parameter, a result, or an `Option`'s or a `Result`'s value; no
  field or element, and no region's value. An owner's name has one meaning in a function.
- `loom::at(b)` is where an owner's value is, for a library that changes it, and
  `loom::value(b)` for one that reads it. Each is an argument and nothing else, and `at`
  is not to be had of what is `lent`.

A list's or a text's storage (`items`, `lent`, `array_slice`, `x as Slice[u8]`) is such an
argument too. No argument after it calls anything, since that might grow the list.
`Slice` is no type of a local, a parameter, a result or a field.

Such an argument goes to a library's function alone. A constructor, a method or a function
of Loom's might keep it or give it back, and takes the owner itself. The reader tells whose
a function is by the module its name was imported from, and the manifest's file for that
module (`compiler.coil`: `library?`). It does not know of a Loom module in another package.

Owned in the compiler (`held.loom`): the native backend's images, plan states, arenas,
assemblers, modules and compiled functions; an object's bytes; LLVM's context, module and
target machine; and `loom::room`, storage for a C function to fill, read back by offset
within its bounds. What a library does with a pointer it is given is not checked, nor what
is read through one it gave.

Coil had a hole here. A call lent a value and given the same value by a later argument
compiled, and read what it had dropped. `moves.dataflow` refuses it.

**A region has the syntax made in it** (`loom::region_has_syntax!()`), and what of it
the region's value reaches is copied out with the value. No arena is opened or let go by
hand.

**The front end is one region** (part of stage 8). A command that writes a program with
the LLVM or the native backend makes its `Compiler` in a region, and all that loading,
checking and lowering keep is there. What the region hands on is a `Linking`
(`main.loom`): the lowered unit, and what writing and linking it need. The rest is given
back before the backend begins. `Linking` is a type of its own, so what is written after
the front end cannot name any of it: that is a type error, not a dangling pointer.

- `loom::region_is_home!()`: what says it makes values in the process, as a module's
  loading does, makes them in that region.
- What a list or a table outgrows in a home is used again, and the pages of a large one
  are the system's meanwhile (`region.coil`: `Bins`).
- Every partition's LLVM text is printed before any is compiled, and the unit's functions
  are given back between the two.
- Compile-time code stays loaded to the end: it may have asked to be called then (`atexit`).

**What a phase is done with goes before the next begins.** In the order of a build:

- *Reading.* The scratch metaprograms build syntax in is kept between expansions, but
  only 64 MB of it with its pages (`region.coil`: `KEPT-SPARE`). One expansion may take
  half a gigabyte, which was held until the whole program was read.
- *Checking.* What it notes of each node (type, scope, declaration, binding, role,
  target) is found by the node's number, in pages of 32-bit places and not in a hash
  table (`loom::number_keys!`; `region.coil`: `Numbered`). What a tabled relation
  answered is kept in the region it was asked in (`rt.coil`: `hold`).
- *Before lowering.* The whole tree of syntax is given back (`load.loom`:
  `release_syntax`). What is lowered refers to syntax for where it is and nothing else,
  so all that the `Compiler` reaches has each node replaced by a *place*: a node where
  that one was, with nothing in it (`rt.coil`: `syntax-placed!`). Each type's evacuator
  says which of its fields are syntax, so none can be forgotten. A place is read as a
  list by nothing: its kind is a joined list that is not there, and following it faults.
- *Lowered.* The unit is a second region's, which ends once the code is made, or, with
  LLVM, once every module is printed.
- *Native code.* A function's graph is let go of when no call will be given a copy of it,
  and its CIR when it is compiled (the backend's `adapter/machine.coil`: `never-copied?`,
  `spend!`). What is put in place of what is decided as before, so the code is the same.
- *LLVM's.* No machine outliner, no names of locals, and what malloc has free is given to
  the system between modules.

A program of generated modules, WebAssembly, `build-unit`, `--emit-state`, `check` and a
session keep their compiler, as before.

**Values** (R2, R3; stage 3 for `Type` and `ConstValue`):

```
linked record StructDef { ... }
value data Type { TInt(bits: i64, signed: bool), TStruct(def: link StructDef, args: Seq[Type]), ... }

let args = List[Type]();
args.push(TInt(64, true));
TStruct(def, freeze(args))
```

- A `value data`'s fields are lasting (`rt.coil`: `Lasting`): numbers, `Text`, `Syntax`,
  values, and a `Seq` or an `Option` of those. A list, a map, a record or a `Ptr` is not.
  Each field is checked where it is written, by a bound Coil checks, and a `Ptr` by the
  reader (Coil lets a pointer to a type meet the bounds the type meets).
- `link T` is a field that refers to a record declared `linked` (`Linked`) and does not own
  it: what a value says of a declaration. It is a pointer, copied out of a region as the
  record is. Nothing but a value's field is a link.
- R3: a data type's fields are only matched, so nothing assigns one. `Seq[T]` has no
  push, no set-at and no storage to lend; `freeze(xs)` makes one of a list's elements
  as they are then, in a body of its own, so what is done to the list after is the
  list's.
- `subst` gives back what it does not change, so two types may share a part.

What is not a value yet: `StructDef`, `SumDef` and `TraitDef` are linked records that
still change (they are resolved when first asked for); stage 4 makes them entities.
`Func`'s and `Bound`'s lists of types are `Seq`s too; `Expr` is next.

Cost (Linux x86-64, the native self-build, `emit-obj --backend native --meta-opt=3`,
medians of three runs after one that warms): 303.09 G instructions against 300.11 G
for ae0b1a4ae (+1.0%), peak 2.338 GB against 2.334. `freeze` copies, which is most of
it. Freezing in place, with a mark on the list that stops what writes to it after,
was +0.9% and +1.1% of memory (8 bytes more in every list); taking the list's
elements and leaving it empty needs each list frozen once, where it is made, which
about 40 places are not yet.

**What `unsafe` is left for**: LLVM's C interface, the host's C functions, memory that
compile-time code asks for, loaded code and its slots, handles a host holds
(`jit-api.loom`), and the CIR a unit is lowered into.

## Before

Each of these compiles, with no cast and no pointer in it, and reads memory that
was given back (run 2026-12-21, coil 1f1ec0791):

| Program | Should give | Gives |
|---|---|---|
| a local outside a `region` is assigned a record made inside it, and read after | 42 | 533519687776 |
| `loom::items(xs)`, then `xs` grows, then the slice is read | 42 | 2 |
| `loom::free_list(b.xs)`, then another name for the list is read | an error | 1 |

The first matters most: a region copies out what was stored in a *field*, and a
local is not a field. An earlier version of this plan said that no escape from a
region was unsafe. That was wrong. (The compiler assigns an outer local inside a
region in one place, `engine.loom`'s `made_after`, and that is an integer.)

The unsafe operations (`Ptr`, `extern fn`, Coil primitives in backticks, frees,
lent storage, arenas, process words) are 2,119 uses, in 385 of 3,618 functions.
Eight files have 81% of them, `meta.loom` alone 654. 14 of the 51 files have none.

By hand as well: copying, settling, releasing and freeing a `Compiler`, four lists
of its 239 fields (about 570 lines of `load.loom`); undoing a refused submission
from logs; and finding rings by trial over every cell.

## Why not Rust's rules everywhere

Rust makes every changeable reference exclusive. Loom can't take that whole, and
doesn't need to:

- **It would stop most of the compiler.** 796 functions take a `Compiler` and also a
  record that holds one (`Fx`, `Walk`, ...). Each would be refused.
- **Sharing is not what makes memory unsafe.** Freeing is. Two names for one record
  in a region are safe, as in a language with a collector, because nothing in a
  region is given back on its own.

So each kind of memory gets the weakest rule that makes it safe, and Rust's rules
apply where something can be freed, moved or handed over while another name sees it.

| Kind | Declared | Sharing | Freed | Rule from |
|---|---|---|---|---|
| Scratch | `record`, `data` | free, changeable | with its region | arenas |
| Values | `value record`, `value data` | free, never changes | when nothing holds it | `Arc<T>` |
| Entities | `entity` | links, never changes | when retired and unlinked | safe-coil's pools and handles |
| Owners | `own T`, `state` | one owner; lent, not copied | when the owner ends | Rust, safe-coil |

What Loom gives up against Rust: two names may change one scratch record. That can
be a logic mistake. It can't be a memory one.

## The language

### Scratch

As now. One rule is new:

- **R1.** Inside `region { }`, a local from outside it is assigned only plain data
  (integers, booleans). Anything else leaves as the region's value.

```
let made = region { build(c) };          // copied out, as now
region { made = build(c); 0 }            // refused
```

### Values

```
value data Type { TInt(bits: i64, signed: bool), TStruct(def: StructDef, args: Seq[Type]), ... }
```

- **R2.** A value's fields have **lasting** types: scalars, `Text`, `Syntax`, values,
  links, and `Seq`, `Option` and frozen maps of those. `record`, `List`, `Ptr` and
  `own` are not lasting.
- **R3.** A value's field is never assigned. `Seq[T]` is a list that no longer
  changes, made by `freeze(xs)`.

A value can only hold what was built before it, so values form no rings, and
counting is exact for them.

### Entities and links

```
entity Func { name: Text, module: Text, form: Syntax, tparams: Seq[Text] }
```

- **R4.** Only a state's table makes an entity: `declare c.functions[key] = Func { ... }`.
- R2 and R3 hold for its fields.

Anywhere else, the type `Func` is a link, which does not own. An entity never
changes, so a link is a plain pointer, right in every version of the state, and
`f.name` costs what it does now. What does change about it is a fact of the state.

### States and drafts

```
state Compiler {
  table  functions: Map[Text, Func];       // owns its entities
  fact   signature: Signature of Func;     // c.signature[f]
  fact   checked:   Expr of Func;
  fact   node_type: Type of Node;          // goes when the node goes
  fresh  computing: List[Text];            // empty in each draft
  config target:    Text;                  // the same in every draft
}

let d = draft(accepted);                   // own draft Compiler: layers over it
match check(d, forms) {                    // lent
  Ok(_)  => accepted = accept(d),          // d is used up
  Err(e) => { drop(d); say(e) }            // d is used up; nothing to undo
}
```

- **R5.** Each field of a state has a policy: `table`, `fact`, `fresh` or `config`.
- **R6.** A `state` is an owner: `accept` and `drop` use it up, and neither is
  allowed while it is lent.
- **R7.** An accepted state is only read. A function that writes says so, with
  `c: draft Compiler`; a draft may be passed where a `Compiler` is read.

A draft may be lent to many at once, and written through any of them. That is safe
because a table hands out pointers to values and entities, never to its own
storage, and an old value is given back only when no call is in the compiler. It is
what lets those 796 functions stay as they are.

### Owners and loans

For what must go before its region does (a large table), or is not Loom's (a parse
tree, an LLVM buffer, a mapping). Built: see "What is built" for how it is written.

- **R8.** An owner is moved, not copied; is not used after it moved; and is given
  back when its owner ends. There is no `free`.
- **R9.** A loan is a parameter. It is never stored or returned.
- **R10.** While a thing is lent it is not moved or given back, and while it is lent
  `mut` no one else uses it. A loan ends with the call.
- **R11.** A list's storage is lent to a call, and the list does not change before the
  call begins.

safe-coil lets a loan be a local or a result, and follows it. Here it is less, and no
analysis is needed. R11 has a gap: a library's function may keep the storage, or be given
the list by another name as well.

### Threads, memos, unsafe

- **R12.** Another thread is given values, links, an accepted state, and owners moved
  to it. Never scratch, and never a draft.
- **R13.** A tabled relation's answer is lasting, and is kept in the layer of the
  state it was asked of.
- **R14.** Raw operations are written in `unsafe { }`, with a comment saying why it
  holds. `Ptr` may be named anywhere, and followed only there.

## Giving back entities

The one part that no type gives. When nothing is in the compiler, over **only the
retired entities and what they own**:

1. count the links to each, less those from the retired set itself;
2. keep each that has some left, and what it reaches in the set;
3. give back the rest, and their facts.

A handle the host holds counts as a link. Rings pass only through entities (R2, R3),
so nothing else needs a search.

## What checks it

| Rules | Checked by | When |
|---|---|---|
| R4, R5, R9, R10, R11, R14 | Loom's reader | every build |
| R8 | Coil's ownership, of what Loom generates | every build |
| R1, R2, R3, R7, R12, R13 | trait bounds in the Coil that Loom generates (`Plain`, `Lasting`, `Writable`, `Sendable`), so Coil's checker | every build |
| R6 | Coil's ownership, for what a call publishes (`own Draft`); `end_draft` and `served` for the rest | every build; when it runs |
| giving back | a Redex model, then the runtime's own verifier | before stage 5; in the suites |

Two things were tried on 2026-12-21:

- **Trait bounds work.** A hand-written version refused a scratch record in lasting
  data, and a write to an entity, each with a located error.
- **safe-coil's checker was not used.** It ran on what Loom generates, and reported
  5,194 errors, nearly all raw pointers in the runtime, and none of the three programs
  above. Loom has its own rules, made after safe-coil's.

## Stages

Each lands alone and leaves the compiler working.

| | Work | Done when |
|---|---|---|
| **0. Prove it** | In a worktree: `bounds` as a fact of `Func` | the self-build's instructions are within 1% |
| **1. Draw the line** (built) | `unsafe { }`, R1 and R14. Wrap what is there. A count per file that may only fall | the first program above is refused; no raw operation is outside `unsafe` |
| **2. States** (built; R7 is not checked) | R5, and R6 and R7 as run-time errors | the four hand-written lists are gone |
| **3. Values** (built for `Type`) | R2, R3, `Seq`: `Type`, then `Expr` | both are values |
| **4. Entities** (built for what a draft had to undo) | R4 and facts: traits and impls, then structs and sums, then functions | refusing a draft only drops layers; the undo logs are gone |
| **5. Giving back** | The Redex model whole, then the search over retired entities | it agrees with today's trial over the JIT suite, run side by side; then the old one goes |
| **6. Owners** (R6 and R8 to R11 built; R7 is not) | R6 and R7 made static. Regions and owners replace frees | all three programs are refused (they are); no `.loom` file frees by hand but in `Ends` (left: loaded code, a lowered unit's CIR, what compile-time code asks for, threads, a session's image) |
| **7. Threads and memos** | R12, R13 | no `memo_reset!` guards an arena |
| **8. Phases** | A fact may end with a phase: a checked body goes once lowered | the hand-written retiring of bodies is gone; a build's peak is no higher |
| **9. Shrink `unsafe`** (mostly built) | Host calls behind typed wrappers, `meta.loom` first | `unsafe` is only in files that talk to the host, LLVM, the JIT or the native backend |

1 needs nothing before it. 2, 3 and 6 don't need each other. 4 needs 2 and 3; 5 needs
4; 8 needs 4.

**If stage 0 fails**, a function's hot facts stay fields that are set once, and the draft
copies an entity it has to change.

## How each stage is tested

- **Refusals.** One file of programs that must be refused, each with what its own rule
  says (`tests/readers/loom/refused.txt`), and one that is accepted and says when each of
  its owners ends.
- **The same compiler.** `pipeline-differential.py` at `0 differ`.
- **Memory.** `compiler-tests/ownership`, and the JIT suite with `LOOM_ARC_VERIFY=1`
  and with `LOOM_REGION_DEBUG=1`.
- **Cost.** Instructions and peak memory of the self-build, before and after.

## Costs and risks

- **Reading a fact.** In a C model, 20,000 entities in random order: 0.9 ns for a
  field, 1.5 ns for a paged column with a layer, 3.6 ns for two hash maps. So columns
  are pages. `params`, `result` and `symbol` are read at hundreds of places, and go
  together in one `Signature`.
- **Stage 4 is the largest.** `Func`'s changing fields are read all over `check.loom`
  and `lower.loom`.
- **`Local` is a ring**: `parts` and `whole` hold each other. `whole` becomes the
  binding's id before `Expr` can be a value.
- **Scratch that lives long.** Without `free_list`, a list lasts as long as its region.
  Where that raises the peak it needs a smaller region or an `own List`.
- **The other languages** (`.logic`, `.judge` and the rest) share Loom's expression
  compiler, so they come under R1, R3 and R14 with it.
- **The native backend** is another repository. Calls into it are `unsafe` until its
  own signatures say what they keep.

## Related

[COMPILER_STATE.md](COMPILER_STATE.md) set the rules this keeps for the rewrite: one
state, no rings among values, copying derived from types. Here declarations refer to
each other by link and not by name.
[session-memory.md](../rewrite/session-memory.md) is how giving back works today.
