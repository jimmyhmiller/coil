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
never copies, so its code is the same whoever calls it, and code compiled apart (a unit, an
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

## What is known of a function

Worked out from its checked body, once, when a call first asks:

- **keeps(i)**: whether the address given for parameter `i` may outlive the call: stored,
  returned, given to a function that keeps it, or to one that is not known.
- **writes**: whether it may write anything but its own locals. An assignment through a
  pointer or a mutable reference does, and so do an atomic or volatile operation, a call
  through a pointer or a trait object, inline IR that is given an address, and a function
  whose body is not at hand, but for the few C functions listed as reading only.
- **early(i)**: whether every read of parameter `i` is before anything that writes. Giving
  it on by value to a function reads it then, if that one is early in it too; else it is
  read for as long as that call runs. In a loop a read is after the loop's own writes. A
  branch that never comes back (a panic) counts for nothing after it.

A function that is asked about while its own answer is being worked out is taken to keep,
to write and not to be early. That is a proof not found, so at worst a copy too many.

## Tail calls

A copy lies in the caller's frame, so two things need care:

- A function that has given a copy to a call that *returned* may still end in a tail call.
  Nothing may use that address any more, as C says of a parameter's. The argument is
  marked so in CIR, and does not make the frame escape.
- A call in tail position that itself needs a copy. If it calls the function it is in, the
  call is a jump to the beginning: the new values are all read first, then written to the
  room this function keeps for each such parameter. The stack stays as it is however deep
  the recursion.

## What this is not

A pointer to a function made with `(fnptr-of f)` alone has `(ref T)` where `f` takes a `T`
by value. A call through it lends by the pointer's own type, and the caller answers for the
contract. Written with the type `T`, it is given a copy.
