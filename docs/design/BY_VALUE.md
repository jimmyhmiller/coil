# A parameter given by value

Decided by Jimmy on 2026-12-24: a struct given by value behaves as it does in C and C++.
This replaces the ruling in [PHASE2_DESIGNS.md](../archive/PHASE2_DESIGNS.md) (#4), by
which such a parameter was a reference to the caller's place, never copied, and could be
seen to change. A program that swapped two lists through one lost its contents that way,
without a warning.

## What holds

A by-value parameter has the value its argument had when it was evaluated, for as long as
the function runs. Arguments are evaluated in order, each as if copied there and then.
Nothing done outside the function's own body to the place it came from is seen in it: not
by a later argument, through a pointer, to a global, by a function it calls, nor by
another thread. That is so for every type (struct, sum, array, vector, trait object, wide
integer, a type parameter's instance) and every way to call (by name, by a trait's method,
through a trait object, through a function pointer), at every level, on every backend, and
in a session.

`(x (ref T))` is the read-only reference, and `(x (mut T))` the one to write through. Who
wants no copy, or wants to see the changes, writes one of those.

## Who copies

A Coil function still receives the address of the value, and may not write through it. The
contract is new: *what lies there does not change until the function returns, as far as the
function can tell*. The caller keeps it, by giving the address of a copy in its own frame
unless it can prove that the original will do. Without a proof it copies. The function
does not copy, so its code is the same whoever calls it, and code compiled apart (a unit, an
earlier submission) needs to know nothing but the contract.

## When the original will do

Either of these is a proof. `P` is the place the argument lies in.

1. **Nobody can write P during the call.** No later argument of the call writes it, and
   P is one of:
   - a value made for this call (a construction, a call's result);
   - a local that cannot be assigned, or a by-value parameter, which holds this very
     contract;
   - a local whose address is not known outside this function: every use of it reads or
     writes through it here, or lends it to a function that does not keep it. If another
     argument of this call lends it to be written, that is no proof.
   An owner that is moved into the call is no exception: its place may be given a new
   value while the function runs, as `(f x (mut x))` with an `(out T)` parameter does.
2. **The function reads the parameter only before anything that may write.** Then what
   happens to P later cannot be told. A function that writes nothing but its own locals is
   the common case.

An operand of a construction, an assignment or a primitive is a value in the same way: a
struct's field given `x` holds what `x` was, though a later field's expression writes it.
There the first proof is asked, for the operands that come after.

## What is known of a function

`src/compiler/src/byvalue.loom` goes through a function's checked body, in the order it runs
in, once those it calls are known; functions that call each other are gone through together
until nothing new is found. It is done for the functions a unit lowers and all they call.

Memory is told apart by classes. Each local's storage is one, so is each value made in place
and what each parameter leads to; one more is everything out of the function's sight. When an
expression may reach either of two, they become one (Steensgaard's analysis). So a class holds
all that an address may lead to, and a local whose address got out is seen to be in the same
class as the outside. What is found for each parameter:

- whether what it leads to may be reached once the function has returned (**kept**), or by
  what the function gives (**given**), or by what another parameter leads to (**joined**);
- whether that may be **written**, and whether it may be read after something the caller can
  see was written (**late**); for a value, whether the place it was given in is (**place
  late**), which is what a copy hangs on.

And of the function: whether it writes what it was not given. A function whose body is not at
hand, a call through a pointer or a trait object, a fence, a volatile access and LLVM IR that
may touch memory are taken to do everything. What a few C functions do is written in
`byvalue.logic`.

A way that ends in a call that never returns, as a bounds check's does, writes nothing for
whoever comes after it, as nobody does; without that, every function that indexes would be one
that writes. But the way itself is run up to its end, and may read a parameter after it wrote
(an error's report does). So such a late read is told apart (**place lost**), and a caller then
copies whatever the function could reach, not only what it is known to write.

Classes follow the types of memory: where a type has an address, its class says what that leads
to. Memory taken for a type that has its addresses elsewhere (a pointer cast, a load as another
type, a struct laid out by hand whose fields overlap) may give an address as a number, or a
number as an address, so all that lies there leads outside from then on. So does an address
computed from no address, by LLVM IR or the linker.

What a `let` without `mut` holds, and a parameter given by value, is taken not to change;
writing through a pointer cast from one is undefined, as for a `const` object in C.

## Function pointers

`(fnptr-of f)` with no type written has a `(ref T)` where `f` takes a `T` by value, and a call
through it lends. Whoever calls promises nothing, so such a pointer is of an entry that copies
the value and calls `f`, unless `f` reads it only before it writes. Written with the type `T`,
the pointer passes a value as C does, and that is a copy already.

## Tail calls

A copy lies in the caller's frame, so two things need care:

- **A copy given to a call that has returned** must not keep the function from ending in a
  tail call. CIR takes a frame whose address was given to a call for one that may still be
  used. So a call that is lent an address says that it lets go of it as it returns
  (`AF-LENT`), where the function called keeps it nowhere. And in a function that comes round
  to itself by last calls, each call says whether it wants the frame while it runs
  (`CALL-IN-FRAME`): every one does but those of which the analysis knows that neither what
  they are given nor anything kept outside leads to the frame. It has to be said of every
  call, not of those Coil takes for the last: the backend may find another to be last, one in
  a `match`'s arm, or one after which nothing is left once the code is simplified.
- **A last call that needs a copy** can't leave the frame the copy is in. Where functions come
  round to themselves by last calls alone, each gets a second body, `SYMBOL$byvalue$words`,
  which receives an aggregate as its words, among its arguments, under the `Tail` convention,
  by which the arguments' room goes with the frame. The first round is a call into it; from
  there each body leaves for the next, and the recursion runs in the room of one. Last calls
  that don't come round are plain calls, a frame each.

The limits: values of more than 900 words together, recursion by function pointers or trait
objects, and what was already no tail call (an owner to drop, a result given in memory),
and through LLVM at -O0 for WebAssembly a last call of a function whose parameters differ.

## What it costs

Measured in instructions retired, on macOS on Apple silicon (2026-12-24), against the
compiler before it with the same backend:

- the compiler compiling itself: 1.7% more in all (421.1e9 from 414.2e9). The copies in it are
  about 0.5% of that, where copying at every call without a proof cost 3.1%; the rest is
  working out what functions do, and compiling the code that does so. Its code is 0.5% larger
  and its memory 1% (4.16 GB from 4.11 GB);
- stogir-c compiling SQLite: 0.2% more at -O2, and the difference between two runs at -O0; it
  writes the same objects.

## What this is not

`(x (ref T))` and `(m (mut T))` say in the type that they see what is written. `coil.safety`
has nothing to say about a value that can't change. `safe.check` still takes a value given by
value for lent as long as the call runs (its S0007), so it refuses programs that are right
now; that is stricter than need be, not wrong.
