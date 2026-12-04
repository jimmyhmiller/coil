# A JIT session's memory: ownership by reference counting

A JIT session keeps a compiler state for as long as the program that holds it
runs; live keeps one for the life of a program. What the compiler makes for a
submission has to go when nothing the session holds reaches it any more, so
that the last edit of a day costs what the first did.

Loom gives it back by counting references. Counting is how a session works:
there is no switch for it, no collector, and no walk of the state. A build counts
nothing, whether it saves its state or not, and gives its memory back by ending.

To find what a program grows by, use `scripts/dev.py memory`
([memory-tool.md](memory-tool.md)). This document is about how what it looks at
works.

## What is counted

A value of Loom's lives in a region (`dsls/loom/region.coil`) and goes when the
region ends, unless the work stored it into something older, which has it
copied out. A value copied out of every region is the process's. From the first
session on (`count-from-now!`), each cell of the process's carries a count of
the **slots** that refer to it: a field of a cell, an element of a list, a
value of a map. Every store into such a slot goes through `loom/write!` or
`loom.rt`, which count it. A local variable is no slot.

- **A cell whose count falls to zero** may still be a local's. It is put in a
  list, as is every new cell, and looked at when the last call leaves the
  compiler (`compiler-left!`). No local holds anything then.
  A thread that ends inside a call has left it: a compile that code run at compile
  time ended from a function of the host's, or an entry that ended its thread
  (`own-calls!`).
- **Syntax and text** are in blocks (`dsls/loom/blocks.coil`), each with a count
  of what refers into it, a node or the whole. What nodes refer to is not counted
  as they are made, by the reader and by metaprograms, but once, when the
  compiler is next left.
- **A cell made before the first session, or loaded with a state's image,** is
  permanent: nothing retains or releases it. Its own slots still count what they
  refer to.
- **The count is the first word of a cell's header.** In a region, where nothing is
  counted, the same word says where the cell was copied to. Which of the two a
  cell is, its address says, by a table that all threads read. An address has a
  bit that no count has, and reading one as the other ends the process
  (`word-misread`).
- **A list's storage can't be taken from Loom** except by `loom::take_array`,
  which leaves the list empty. `loom::items` and `loom::lent` lend it. (Code that
  took the storage and left the list its own freed it twice.)

## A program that adopts its state

**What is saved.** The image has what the state's root comes to. What is known of
a node is written once that node was, or one with its number, and what is known of
a mark once something written has the mark (`image.coil`: `write-facts!`). So it
has nothing that was known of what is gone, though the build counted nothing.

**What came with the image is the image's for good.** It is permanent as a whole:
no count in it is ever taken down, so nothing in it can be given back while
something else there refers to it. A slot in it that is written over lets go of
what the session put there before, and holds what it is given.

**What edits of it give back.** The first edit of something the image had leaves
the old one where it is, and the image has the size it had, for good. Every later
edit gives back what the one before it made. The same goes for facts: a node of the
image is never gone, so what is known of it stays, with one entry a table at most,
and an entry that is written over lets go of what it had. `adopted_rings` lays out anew, over and over, a
struct that the program was built with.

## What is known of syntax goes with it

What a state knows of a node, such as its type or what it names, is filed in
tables by the node's number, by the node, or by the mark of the expansion that
made it. Such a table (`loom::facts`) holds none of its keys. Each block of
nodes says which numbers and marks its nodes carry. When the last node with a
number goes, each state forgets what it has of that number
(`session.loom: forget_gone`), and so for a node and a mark.

## Rings

A function that calls itself is held by its own body. So is a type by the form
that declares it, whose nodes have facts that name the type. No count of these
reaches zero. They are found by **trial** (`region.coil`, "cycles"), when the
compiler is left and what nothing holds was given back:

1. **Start** from what may have lost its last holder from outside.
2. **Suppose it gone**, and go through everything it comes to, counting the
   references to each thing on the way.
3. **Put back what is held from outside.** Anything with more references than
   were come to has one from outside. It is held, and so is all it comes to.
4. **The rest is given back.**

Counts are exact at that point, so what is left has no reference from outside
itself.

### Where a trial starts

From anything let go of and held still, whatever its type, and from new things
that may be a ring already: a new function, impl, struct, sum or trait, and what
was newly filed of a number, a node or a mark. These are no starts, because
nothing can be lost by them:

- **what can be in no ring by its type.** The compiler of Loom says which types
  each type's fields refer to (`types-query`), and one that does not come back
  to itself is in none. Of the 66 types a state has, 39 can be in none;
- **what something made since lets go of.** Whatever held it before still does;
- **what a state holds.** A state copies its lists for each submission and lets
  the old copies go, and all in them are in the new ones. What the states there
  are hold, and what those hold through anything made since, is held
  (`owners-hold!`). Going through what was made since costs what the edit made.

That a thing is old decides where a trial *starts*, never where it may go. With
`x ↔ y ↔ z`, all old and only `x` let go of, treating `y` as held for being old
would keep all three for ever.

### Where a trial stops

A declaration of the program (`ring_type!`: a function, impl, struct, sum or
trait) is gone through only once all its references were come to. Otherwise a
trial would come to the whole program by what each function calls. One that a
state no longer declares is **told of** (`loose!`), and gone through like
anything else from then on.

So it matters that what is told of is right, both ways:

- **One dropped and not told of** leaves its ring. That is a leak and never a
  fault.
- **One told of that the program still declares** costs every trial the way
  through it. A check at the telling, `session.loom: declares?`, asks whether
  the state declares that very record.

A struct declared twice in one submission is the case to remember. A transform
gives a module back, and it is declared again. The first was never retired, so
the instances of generics made at it stayed, a score for each time a live
program laid a struct out anew. They go with it now (`loose_dropped`).

## What else a session holds, and for how long

- **The report of instances** (`code-session-monomorphs`) has one entry for each
  generic and its argument types by name, while every type named is declared
  (`jit.logic: monomorph_listed?`). It is kept up from what each submission made
  (`Compiler.made`) and not read from the program.
- **Tabled answers** are kept by the state they are of, and go when the next
  submission is accepted (`tabled by … within`).
- **A name's versions.** A function defined again has a symbol of its own,
  `f.v7`, since the code of the one before may still run. `Compiler.versioned_from`
  says which name each is of, because a function's static storage is found by
  its first name. That is a name for each definition, and stays. An instance at
  a generic's own parameters never has code, and has no version.
- **A table that outgrows the loaded image** moves to the process once, at twice
  its size, some time in the first hundred edits or so. The pages it had in the
  image are given back.
- **Published code** is the host's to give back (`jit-reclaim-retired!`).

## How it is checked

- **`compiler-tests/ownership`** has no compiler over it. `cells` is of counts,
  `rings` of trials: each step makes a ring in some way, and says what is given
  back and what is not.
- **`LOOM_ARC_VERIFY=1`** compares every count with what refers to each cell and
  block each time nothing is in the compiler. `LOOM_ARC_VERIFY=N` does it each
  Nth time, for a program with a state's image. It looks for missed rings by a
  way of its own (`verify-missed!`): it goes through everything from the roots,
  and says what was never come to. `LOOM_ARC_SAYS=FILE` puts what it says in a
  file.
- **`LOOM_REGION_DEBUG=1`** writes over what is given back and keeps it, so a use
  of it faults. Nothing is freed then, so the two tests that measure memory are
  skipped by name.
- **`LOOM_ARC_TRIALS=1`** says how many dropped declarations are held still, and
  how many trials there have been, through how many things.
- **`LOOM_ARC_WATCH=ID`** and **`LOOM_ARC_TRACE`** say where a cell was made, and
  what is given back twice.

In the JIT suite:

- **`memory_kept`** measures what each kind of edit leaves in live's program,
  against live's budgets.
- **`edits_kept`** does the same for a program of live's shape that needs no
  checkout of live.
- **`edits_flat`** says that an edit's cost follows the edit. As many dropped
  declarations are held after the 50th of the same edit as after the 10th, and
  its trial goes through at most twice as much in a program ten times the size.
- **`monomorphs_listed`** and **`instances_listed`** are of the report of
  instances.

The numbers an evacuator is asked its questions by are given in one place
(`region.coil: asked-each-by-a-number`). Given by hand, three of them were taken
twice when branches were merged, and one of those broke the memory tool without
a word.

## What was tried and is not here

- **Letting a trial settle what it finds.** If something was held at a time T,
  then what was made after T can let go of it and no ring is lost by that. It is
  right, and its tests passed. In live's finished game it left 7 blocks to start
  from in place of 87, and the trial went through as much from the 7.
- **Taking a dropped function's body at once,** with its syntax. Compile-time
  code refers to declarations a build made for a while, and lowering one whose
  body was gone failed.
