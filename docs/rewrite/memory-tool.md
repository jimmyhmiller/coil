# What a running program's memory goes to

A program that holds a JIT session, as live's do, must be as large after a
thousand edits as after ten. `dev.py memory` makes an edit over and over in a
real live program, and says what each leaves behind, of what kind, and which
field of the compiler holds it. macOS only.

```
python3 scripts/dev.py build candidate                   # after each change to the compiler
python3 scripts/dev.py memory relayout                   # the page
python3 scripts/dev.py memory why Session.generations    # one thing on it, and the way to it from a root
python3 scripts/dev.py memory relayout --check           # within live's budget or not
```

`build candidate` writes `build/bin` and installs nothing; `dev.py build` by
itself does install. The edit is `eval`, `function`, `relayout` or
`trait-object` (live's soak test's), `field`, `field-plain`, `variant`, `sum` or
`trait` (`scripts/memory/edits.scn`), `game` (live's, written in the session),
or a scenario of live's (`FILE.scn:NAME`). `--written` sends a scenario's
program as an edit and builds none of it: what a build made is the loaded
state's, which nothing counts, so a leak that begins in what was written shows
only so. Live is `~/Documents/Code/projects/live-coil-2` as it is when the run
starts, or `--live DIR`; the page's first line says which commit. `--edits` and
`--warm` say how many are looked at, and how many come first. It takes one to
five minutes; change nothing in the checkout meanwhile. A program that takes
more than 4 GB is stopped, and the edit it was in is said.

## From "my program grows" to "this field holds it"

Read the page from the top.

1. **`unexplained`.** The lines are measured apart from the process's footprint,
   and come to it. Past a tenth, the page says not to trust it: do not.
2. **`LEAKED`.** Nothing refers to it and no one freed it: a bug however small,
   with its type or size and the functions that made it. When it is under a
   twentieth of the growth it is one line here and its list is further down: the
   cause of the rest comes first.
   `MULTIPLIES` is worse: a list or a map that has more the more it has.
3. **`STEADILY`.** What an edit adds that is in use, without what depends on which
   edits were looked at: a table's doubling, its move out of the loaded state, and
   what malloc keeps. Compare runs by this figure; the budget is of the whole. The
   tables that grew are under it, from what to what and at which edit.
4. **The largest line that is not `level`.** Each kind has a fix of its own:

| The line | What to do |
| --- | --- |
| still referred to, needed no longer | a field has it: step 5 |
| room for more in the compiler's tables | which has it is listed. If it gains entries too, step 5 |
| the runtime's own lists of the heap | follows syntax still held: mend that |
| freed, and kept by malloc | no field has it. Whose the pages were is listed, or that it cannot be said. Fewer sizes, or pages of its own, unmapped |
| freed, and kept by loom.blocks; regions' chunks | give the pages back as the compiler is left |
| code and data published | code not reclaimed: `why Session.generations` |
| the program's own; stacks, libraries | not the compiler's |

5. **`STILL REFERRED TO`.** After each round of edits the program is what it was,
   so nothing they made is needed: that is the whole test, with no threshold. The
   first row holds the most. `Session.reported{}` is the values of the map in
   `Session`'s field `reported`, `Module.forms[]` a list's elements; the names are
   those in `src/compiler/src/*.loom`. `once` adds up to the line. `it alone` is
   what goes if that field lets go. When it is small and `reaches` is large, mending
   that field by itself gains almost nothing, and `HELD MORE THAN ONE WAY` says what
   else has it. `older things` were there before, and gain entries: how many is said. A table that
   `moved out of the loaded state` did so once, at twice the size, and is no leak.

   **A table of facts is no holder.** `Compiler.expansions`, `mark_sites`,
   `node_types` and their like (`loom::facts`) file what is known of a node, a
   number or a mark, and an entry goes when that does. So never take entries out of
   one by hand: ask what has the key, which the row and `why` say.
   - *the place of some syntax, as what is known of it*: that place has the key;
   - *of the loaded state's syntax*: no such node ever goes, so the entry stays;
   - *of keys nothing else has*: the values and their keys hold each other. `OF
     THESE, N HOLD EACH OTHER` adds them up. It is a ring that the trial missed, and
     is mended in `loom.region` (cycles), not in the tables.
6. **`why PLACE`** or `why TYPE`: one that an edit made, which edit, its names and
   numbers, and each step from a root. Of an older map, the keys it gained, which
   mostly says at once what is filed and never taken out.
7. **Mend it and look again.** The line falls by about `it alone`, or something
   else has it too.

## An example: the module that doubled

Every suite passed, and live's soak test was within its budget. The tool was
pointed at one edit of each kind live's scenarios make, and the program that
declares a trait again (`traits.scn:trait.methods`) had 17 GB before it was
killed. So it was looked at short of that, over 22 edits after 20:

- *each edit leaves 1,619 KB*; soak's struct, at its usual length, some 165;
- *still referred to, needed no longer: 1,267 KB, grows unevenly*, and in its
  list, *the last 4 edits' own: 752*. When the last few edits have most of it,
  each leaves more than the one before;
- of the 22.9 MB the last third of them made, 16.9 was lists. The largest at
  `Module.forms`, in the module `app`, had 8.5 KB after edit 20, 131 after 28,
  1,049 after 34 and 16,778 after 42. It doubled each round of two edits, and so
  did the time an edit took.

A transform's forms for a module the submission had not written were handed back
along with all that module had, and added to it, each time. Once it was known
which list doubled, the fix was a rule in `jit.logic` (`keeps_unhanded?`). The
last of those steps was read from the heaps by hand then (`build/memory` has the
last run's, and `scripts/memory/heap.py` reads them). It is what `MULTIPLIES` says
now.

## What it does not say

- Anything to three figures from one run. Five runs of one build said 144 to 167
  KB. A budget is of what an edit leaves after live's warm-up of 30: shorter runs
  say more, since the tables fill first.
- Who allocated a cell that is held: it says who holds it, and which edit made it.
- What is in a block of no type. It may be a password, and is never read. Of a
  cell, only names are written, map keys and syntax.
- That other programs are well because one is. Soak's struct was within its 200 KB
  while a sum given a variant, or a trait declared again, left some 1,180.
- That a scenario is what a person does. One with a single edit is undone by
  sending its whole source: a field added so left 1,400 KB, and 172 when only what
  changes was sent.

## How it works

A program started by the tool has a thread that answers it
(`dsls/loom/memory.coil`). A reading is taken after each edit, when no call is in
the compiler. A heap is written by a fork of the process, which is not changed by
it: every block, and each reference, by the functions the Loom compiler writes for
each type. The edits are run twice, once only read, and the page says how the two
differ. Not asked for, it costs one question when a session is made. Whether a
*count* is right, and how counting gives back, is in
[session-memory.md](session-memory.md): `LOOM_ARC_VERIFY`, `LOOM_ARC_TRIALS`, and
`LOOM_REGION_DEBUG` for a use of what was given back.

## A compile that is no session

`LOOM_MEMORY=DIR REWRITE_PHASES=PHASE coil build ...` writes the heap at the end of that
phase (`load`, `check`, `lower`, ...) into DIR, as PHASE, and stops the process there.
`scripts/memory/heap.py`'s `Heap(DIR, PHASE)` reads it. Its forms' text is not written: a
whole program has millions. What a region holds is not in it, only what malloc has, and
what is on the stack alone reads as held by nothing.
