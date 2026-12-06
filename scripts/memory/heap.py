"""A heap loom.memory wrote (src/compiler/dsls/loom/memory.coil says the files' words), and what two of them say of the edits between:
what was made by an edit and is still there, and which field of something older it is held by."""
from __future__ import annotations

import re
from array import array
from bisect import bisect_left
from collections import Counter, defaultdict
from pathlib import Path

WORDS = 10
AT, BYTES, KIND, TYPE, IDENTITY, COUNT, PARENT, LABEL, SPARE, AUX = range(WORDS)
RAW, RECORD, LIST, MAP, TEXT, NODES, HEADER, ELEMENTS, KEYS, IMAGE, TABLE, NOTES = range(12)
IN_IMAGE = 256
ROOT, UNREACHED, GARBAGE = -1, -2, -3           # what reaches an object when no other does: a root; nothing; nothing, and it is a cell
FIELD, ELEMENT, STORAGE, VALUES, UNDER, KEY, WORD, STATIC, FACT, NUMBER, FORM = range(11)
GARBAGE_ROUND = 5
LOADED, ALONE = "loaded", "alone"
ALONE_SAID = ", of keys nothing else has"
CELLS = (RECORD, LIST, MAP)
SYNTAX = (NODES, HEADER)
OURS = ("loom.", "rewrite.", "coil.reader", "native-backend.", "coil.compiler.")          # whose static words are the compiler's
STORES = (ELEMENTS, KEYS, TABLE)


def words(path: Path) -> array:
    made = array("q")
    made.frombytes(path.read_bytes())
    return made


class Types:
    """The records' and data types' fields, as the compiler that has them said."""

    def __init__(self, path: Path):
        self.names: dict[int, str] = {}
        self.by_evacuator: dict[int, int] = {}
        self.parts: dict[int, list[tuple[int, str, str, int, int]]] = defaultdict(list)
        now = -1
        # up to where a node's number and a mark may be of the state a program was built with
        self.floors = (0, 0)
        for line in path.read_text().splitlines():
            w = line.split(" ")
            if w[0] == "floors":
                self.floors = int(w[1]), int(w[2])
            elif w[0] == "type":
                now = int(w[1])
                self.by_evacuator[int(w[2])] = now
                self.names[now] = w[3].removesuffix("--fields")
            elif w[0] == "part":
                self.parts[now].append((int(w[1]), w[2], w[3], int(w[4]), int(w[5])))

    def short(self, t: int) -> str:
        """Its name without its module: `Session`."""
        return self.names.get(t, "?").rsplit(".", 1)[-1]

    def field(self, t: int, offset: int, tag: int) -> str:
        """The field of type T at OFFSET, of the variant TAG in a data type."""
        best = None
        for part in self.parts.get(t, ()):
            if part[0] in (-1, tag) and part[3] <= offset and (best is None or part[3] >= best[3]):
                best = part
        if best is None:
            return f"+{offset}"
        # as Loom writes it: what Coil calls type-refs
        name = (best[2] if best[0] == -1 else f"{best[1]}.{best[2]}").replace("-", "_")
        inner = self.by_evacuator.get(best[4])
        if inner is not None and self.parts.get(inner):
            return f"{name}.{self.field(inner, offset - best[3], 0)}"
        return name


class Heap:
    def __init__(self, folder: Path, name: str):
        self.o = words(folder / f"{name}.objects")
        self.e = words(folder / f"{name}.edges")
        self.n = len(self.o) // WORDS
        self.types = Types(folder / f"{name}.types")
        self.folder, self.name = folder, name
        self.roots = {}
        for line in (folder / f"{name}.roots").read_text(errors="replace").splitlines():
            address, offset, symbol = line.split(" ", 2)
            self.roots.setdefault(int(address), (symbol, int(offset)))        # the name it was given is before its symbol
        self._texts = self._numbers = None
        self._owner = {}
        self._facts, self._places, self._loaded = {}, None, None
        self._into = None
        o = self.o
        # what is no image's cell: the program's own blocks and the compiler's, of which there are far fewer
        self.kinds = o[KIND::WORDS]
        self.mine = [i for i, k in enumerate(self.kinds) if not k & IN_IMAGE]

    def kind(self, i: int) -> int:
        return self.kinds[i] & 255

    def word(self, i: int, w: int) -> int:
        return self.o[i * WORDS + w]

    def dead(self, i: int) -> bool:
        """Whether I is a cell nothing refers to, or what only such cells do."""
        return self.kinds[i] >> 16 == GARBAGE_ROUND or self.word(i, PARENT) == GARBAGE

    def holds(self, i: int) -> bool:
        return self.word(i, PARENT) != UNREACHED and not self.dead(i)

    def cell(self, i: int) -> bool:
        return self.kind(i) in CELLS

    def dated(self, i: int) -> bool:
        """Whether I says itself when it was made: a cell by its identity, syntax by its first node's number."""
        k = self.kind(i)
        return k in CELLS or k == NODES and self.word(i, IDENTITY) > 0

    def key(self, i: int) -> tuple[int, int]:
        """What dated object I is known by in another heap of the same process: nodes share numbers, and do not move."""
        return (self.word(i, IDENTITY), 0) if self.cell(i) else (self.word(i, IDENTITY), self.word(i, AT))

    @property
    def into(self) -> dict[int, list[tuple[int, int]]]:
        """What refers to each object: the object it does from (-1 for a root) and how."""
        if self._into is None:
            into = defaultdict(list)
            e = self.e
            for k in range(0, len(e), 3):
                into[e[k + 1]].append((e[k], e[k + 2]))
            self._into = into
        return self._into

    # ---- names -----------------------------------------------------------------------
    def label(self, i: int, label: int) -> str:
        """The place LABEL says in object I, as the compiler's source names it: `Session.reported{}`."""
        how, n = label >> 56, label & ((1 << 56) - 1)
        if i == ROOT:
            return self.root(n)
        k = self.kind(i)
        if how == FIELD:
            return f"{self.types.short(self.word(i, TYPE))}.{self.types.field(self.word(i, TYPE), n, self.word(i, AUX))}"
        if how == ELEMENT:
            return self.contents(i) + self.inner(i, n % 65536) + {"": "", LOADED: ", of the loaded state's syntax", ALONE: ALONE_SAID}[self.fact(i, n >> 16)]
        if how in (STORAGE, VALUES, UNDER):
            return self.place(i)
        if how == KEY:
            return self.place(i) + "{} as a key"
        if how == FACT:
            return f"{self.place(i)}, as what is known of that syntax"
        if how == NUMBER:
            if k == RECORD:
                off = n - 24                                          # past the cell's header (loom.region: header-bytes)
                return f"{self.types.short(self.word(i, TYPE))}.{self.types.field(self.word(i, TYPE), off, self.word(i, AUX))} as a number"
            return f"{self.place(i)} as a number"
        return self.place(i)

    def table(self, i: int) -> int:
        """The map whose values list I is, or I: what a map has is its keys, and the list keeps the places of those removed until it is packed."""
        return self.word(i, PARENT) if self.kind(i) == LIST and self.word(i, LABEL) >> 56 == VALUES and self.word(i, PARENT) >= 0 else i

    def length(self, i: int) -> int | None:
        """How many list or map I has; None of one too small to have been asked."""
        return next((n for at, n in self.numbers.get(i, ()) if at == -1), None)

    @property
    def loaded(self) -> dict[int, int]:
        """The loaded state's lists and maps, by identity."""
        if self._loaded is None:
            o = self.o
            self._loaded = {o[i * WORDS + IDENTITY]: i for i, k in enumerate(self.kinds) if k & IN_IMAGE and k & 255 in (LIST, MAP)}
        return self._loaded

    def fact_key(self, i: int, index: int) -> tuple[int, int] | None:
        """When list I is the values of a table of facts, the key of the one at INDEX and what it is: 1 a node's number, 2 a node, 3 or 5 a mark."""
        up, l = self.word(i, PARENT), self.word(i, LABEL)
        if up < 0 or l >> 56 != VALUES or self.kind(up) != MAP or not self.word(up, AUX):
            return None
        if up not in self._facts:
            self._facts[up] = {at: k for at, k in self.numbers.get(up, ()) if at >= 0}
        key = self._facts[up].get(index)
        return None if key is None else (self.word(up, AUX), key)

    def fact(self, i: int, index: int) -> str:
        """Why the value at INDEX of list I is there when its key was found nowhere, if I is a table of facts' values: its key may be the loaded
        state's, which is never given back (LOADED), or nothing has it but what such values refer to themselves (ALONE)."""
        key = self.fact_key(i, index)
        if key is None:
            return ""
        kind, k = key
        if kind == 2:
            return ALONE if self.at(k) >= 0 else LOADED
        return LOADED if k <= self.types.floors[kind != 1] else ALONE

    def at(self, address: int) -> int:
        """The syntax ADDRESS is in, -1 for none a count sees."""
        if self._places is None:
            self._places = sorted((self.word(i, AT), i) for i in self.mine if self.kind(i) == NODES)
        k = bisect_left(self._places, (address + 1, -1)) - 1
        if k < 0:
            return -1
        at, i = self._places[k]
        return i if address < at + self.word(i, BYTES) else -1

    def inner(self, i: int, offset: int) -> str:
        """Where in a list's element, a record or data value it holds in place."""
        t = self.types.by_evacuator.get(self.word(i, AUX))
        if t is None or not self.types.parts.get(t):
            return ""
        return f".{self.types.field(t, offset, 0)}"

    def contents(self, i: int) -> str:
        """List I's elements, by what has the list: `Module.forms[]`, or a map's values: `Compiler.node_types{}`."""
        p, l = self.word(i, PARENT), self.word(i, LABEL)
        return self.place(p) + "{}" if p >= 0 and l >> 56 == VALUES else self.place(i) + "[]"

    def root(self, address: int) -> str:
        if address in self.roots:
            symbol, offset = self.roots[address]
            symbol = symbol.removesuffix(".static.0")
            return f"{symbol}+{offset}" if offset else symbol
        return "a library's memory"

    def place(self, i: int) -> str:
        """Where object I is: what first reaches it, named."""
        if i == ROOT:
            return "a root"
        p, l = self.word(i, PARENT), self.word(i, LABEL)
        if p in (UNREACHED, GARBAGE) and self.kind(i) != RECORD:
            return "what nothing refers to"
        if self.kind(i) == RECORD:
            return self.types.short(self.word(i, TYPE))
        seen = 0
        while p >= 0 and not self.cell(p) and seen < 64:
            # blocks no evacuator knows, and syntax within syntax, are said by what has the first of them
            p, l, seen = self.word(p, PARENT), self.word(p, LABEL), seen + 1
        return self.label(p, l) if p not in (UNREACHED, GARBAGE) else "what nothing refers to"

    def type_name(self, i: int) -> str:
        k = self.kind(i)
        if k == RECORD:
            return self.types.short(self.word(i, TYPE))
        return {LIST: "a list", MAP: "a map", TEXT: "text", NODES: "syntax", HEADER: "syntax", ELEMENTS: "a list's elements", KEYS: "a map's keys",
                TABLE: "a table", IMAGE: "the loaded state"}.get(k, "bytes")

    # ---- whose ---------------------------------------------------------------------------
    def owner(self, i: int) -> int:
        """The nearest thing that says when it was made that I is reached through, itself when it is one: a cell, or syntax. -1 when there is none
        (the program's own), -2 not reached."""
        path = []
        while True:
            if i in self._owner:
                found = self._owner[i]
                break
            if i < 0:
                found = i
                break
            if self.dated(i):
                found = i
                break
            path.append(i)
            i = self.word(i, AUX) - 1 if self.kinds[i] & 255 in STORES and self.word(i, AUX) > 0 else self.word(i, PARENT)
        for p in path:
            self._owner[p] = found
        return found

    def compilers(self, i: int) -> bool:
        """Whether block I, reached through no cell, is the compiler's: what first has it is a static word of its."""
        while i >= 0:
            last, i = i, self.word(i, PARENT)
        if i != ROOT:
            return False
        name = self.root(self.word(last, LABEL) & ((1 << 56) - 1))
        return name.startswith(OURS)

    @property
    def texts(self) -> dict[int, list[tuple[int, str]]]:
        """What each cell's texts are, and each form's."""
        if self._texts is None:
            t = words(self.folder / f"{self.name}.texts")
            raw, found, at = memoryview(t).cast("B"), defaultdict(list), 0
            while at < len(t):
                of, label, n = t[at], t[at + 1], t[at + 2]
                found[of].append((label, bytes(raw[(at + 3) * 8:(at + 3) * 8 + n]).decode(errors="replace")))
                at += 3 + (n + 7) // 8
            self._texts = found
        return self._texts

    def stores(self) -> dict[int, tuple[int, int, int]]:
        """What each list keeps its elements in and each map its keys, by the identity of the one that has it: its bytes, how many are room for
        more, and which object it is. A cell made anew each edit has another each time, and is none of these."""
        out = {}
        for i in self.mine:
            if self.kind(i) in STORES and self.word(i, AUX) > 0:
                out[self.word(self.word(i, AUX) - 1, IDENTITY)] = (self.word(i, BYTES), self.word(i, SPARE), i)
        return out

    def largest(self) -> dict[str, int]:
        """By place, the bytes in use of the largest list or map there: one made anew each edit is another each time, and has the same place."""
        out: dict[str, int] = {}
        for size, spare, i in self.stores().values():
            where = self.place(i)
            out[where] = max(out.get(where, 0), size - spare)
        return out

    @property
    def numbers(self) -> dict[int, list[tuple[int, int]]]:
        """Each record's fields that are numbers: where each is and what."""
        if self._numbers is None:
            t, found = words(self.folder / f"{self.name}.words"), defaultdict(list)
            for k in range(0, len(t), 3):
                found[t[k]].append((t[k + 1], t[k + 2]))
            self._numbers = found
        return self._numbers

    def path(self, i: int) -> list[tuple[int, int, int]]:
        """From a root to I: each step what refers, how, and to what."""
        steps = []
        while i >= 0:
            p, l = self.word(i, PARENT), self.word(i, LABEL)
            if p < ROOT:
                break
            steps.append((p, l, i))
            i = p
        return steps[::-1]


MALLOCS = (2, 3, 4, 6, 7, 8, 9, 12)                      # the tags of what malloc gives out of, its own words for it apart (mach/vm_statistics.h)


def gaps(h: Heap) -> list[tuple[int, int]]:
    """Where malloc has pages and no block: each run of them, a page of 16 KB or more."""
    regions = words(h.folder / f"{h.name}.regions")
    blocks = sorted((h.word(i, AT), h.word(i, BYTES)) for i in h.mine)
    at, out = [b[0] for b in blocks], []
    for k in range(0, len(regions), 5):
        lo, size, tag, protection, _ = regions[k:k + 5]
        if tag not in MALLOCS or not protection & 2:
            continue
        here, j, hi = lo, bisect_left(at, lo), lo + size
        while j < len(at) and at[j] < hi:
            if at[j] - here >= 16384:
                out.append((here, at[j] - here))
            here = max(here, at[j] + blocks[j][1])
            j += 1
        if hi - here >= 16384:
            out.append((here, hi - here))
    return out


class Kinds(Counter):
    """The bytes a heap has of each kind of thing that has a fix of its own:
    held      what a session's state refers to
    spare     room for more in its lists' and maps' storage
    unheld    cells nothing refers to, with what only they refer to
    notes     the lists the runtime keeps of the heap for itself
    program   what the program's or a library's static words refer to
    lost      blocks nothing was found to refer to that are no cell's: text and syntax let go of, or the program's own (a stack is not read)
    fixed     the state the program was built with, loaded whole"""

    @staticmethod
    def kind(h: Heap, i: int) -> str:
        k = h.kind(i)
        if k == IMAGE:
            return "fixed"
        if k == NOTES:
            return "notes"
        if h.dead(i):
            return "unheld"
        # reached only through what a list or a map no one has keeps its own in is reached by no one
        if h.word(i, PARENT) == UNREACHED or h.owner(i) == UNREACHED:
            return "lost"
        return "program" if h.owner(i) == ROOT and not h.compilers(i) else "held"

    @classmethod
    def of(cls, h: Heap) -> "Kinds":
        out = cls()
        for i in h.mine:
            what, n = cls.kind(h, i), h.word(i, BYTES)
            if what == "held":
                out["spare"] += h.word(i, SPARE)
                n -= h.word(i, SPARE)
            out[what] += n
        return out


class Between:
    """What was made after heap A and before identity UNTIL, and is in heap D: by what it is held. And every byte more that D has than A, of
    what is held, of room, of what nothing refers to, in lists that come to just that.

    A cell has an identity and a node a number, so one made then is known for good, and a copy of older syntax by not having been there. A block that has neither (text, a list's elements) is the
    cell's or the syntax's that has it: it was made then if that was, and else is in how much the older thing grew.

    SINCE and UNTIL are readings, which say how far both had come."""

    def __init__(self, a: Heap, d: Heap, since: dict, until: dict, edits: int):
        self.a, self.c = a, d
        self.since, self.until, self.edits = since, until, edits
        self.syntax = {a.key(i) for i in a.mine if a.kind(i) == NODES and a.word(i, IDENTITY) > 0}
        self.new = {i for i in d.mine if d.dated(i) and d.holds(i) and self.age(d, i) == 1}
        self.members = defaultdict(list)                      # of each survivor, itself and its blocks
        for i in d.mine:
            w = d.owner(i)
            if w in self.new:
                self.members[w].append(i)
        self.bytes = {w: sum(d.word(i, BYTES) - d.word(i, SPARE) for i in xs) for w, xs in self.members.items()}
        self._hold()
        self._grow()

    def age(self, h: Heap, i: int) -> int:
        """When dated object I was made: 0 before, 1 by the edits looked at, 2 by the last ones."""
        n, what = h.word(i, IDENTITY), "identity" if h.cell(i) else "node"
        # syntax that was there is old, whatever its first node's number is now
        if n > self.since[what] and (h.cell(i) or h is self.a or h.key(i) not in self.syntax):
            return 1 if n <= self.until[what] else 2
        # syntax copied has the number of what it is a copy of: it is as old as that only if it was there
        return 0 if h.cell(i) or h is self.a or h.key(i) in self.syntax else 1

    def _hold(self) -> None:
        """Each survivor by the places, outside them, that it is reached from."""
        c, new = self.c, self.new
        to, names, self.entries = defaultdict(set), {}, defaultdict(list)
        mask, perhaps = Counter(), defaultdict(list)
        for w, members in self.members.items():
            for m in members:
                for f, l in c.into.get(m, ()):
                    x = c.owner(f) if f >= 0 else f
                    if x == w:
                        continue
                    if x in new:
                        to[x].add(w)
                        continue
                    if f >= 0 and not c.holds(f):
                        continue
                    if f < 0 and not c.root(l & ((1 << 56) - 1)).startswith(OURS) or f >= 0 and x == ROOT and not c.compilers(f):
                        # a word of the program's own that is its address, or only looks it, or was noted once: who has it if no field does
                        perhaps[w].append((f, l, m, w))
                        continue
                    name = c.label(f, l)
                    bit = names.setdefault(name, len(names))
                    mask[w] |= 1 << bit
                    self.entries[name].append((f, l, m, w))

        def spread(going: list[int]) -> None:
            while going:
                x = going.pop()
                mx = mask[x]
                for y in to[x]:
                    if mx & ~mask[y]:
                        mask[y] |= mx
                        going.append(y)
        spread([w for w in new if mask[w]])
        held = []
        for w, found in perhaps.items():
            if not mask[w]:
                held.append((w, found))
        for w, found in held:
            for f, l, m, _ in found:
                name = c.label(f, l)
                mask[w] |= 1 << names.setdefault(name, len(names))
                self.entries[name].append((f, l, m, w))
        spread([w for w, _ in held])
        self.labels = list(names)
        self.mask = mask

    def _ledger(self, h: Heap) -> tuple[dict, dict, dict]:
        """Of heap H: each held cell's bytes and room with its blocks', by identity; the bytes and room of blocks the compiler's static words
        have; and what nothing refers to, by what it is."""
        cells, statics, dead = {}, defaultdict(lambda: [0, 0]), defaultdict(lambda: [0, 0])
        for i in h.mine:
            k = h.kind(i)
            if k in (IMAGE, NOTES):
                continue
            n, spare = h.word(i, BYTES), h.word(i, SPARE)
            if h.dead(i):
                w = h.owner(i)
                row = dead[h.type_name(w) if w >= 0 else h.type_name(i)]
                row[0] += n
                row[1] += w == i
                continue
            if h.word(i, PARENT) == UNREACHED:
                continue
            w = h.owner(i)
            if w >= 0:
                row = cells.setdefault(h.key(w), [0, 0, w])
                row[0] += n - spare
                row[1] += spare
            elif h.compilers(i):
                statics[h.place(i)][0] += n - spare
                statics[h.place(i)][1] += spare
        return cells, statics, dead

    def _grow(self) -> None:
        was, s0, dead0 = self._ledger(self.a)
        now, s1, dead1 = self._ledger(self.c)
        self.older = defaultdict(lambda: [0, 0, 0, []])        # by place: bytes, room, how many cells, and which, each with how much it grew
        # Of the loaded state's lists and maps, those that first outgrew it: what each had there is no block, and all it has is one now.
        # By place: bytes, room, entries before and after, and which cell
        self.moved: dict[str, list] = {}
        self.last, self.gone = [0, 0], [0, 0]
        self.made = [0, 0]
        for ident, (b, spare, w) in now.items():
            age = 0 if ident in was else self.age(self.c, w)
            if age == 2:
                self.last[0] += b
                self.last[1] += spare
            elif age == 1:
                self.made[0] += b
                self.made[1] += spare
            elif (before := was.get(ident) or self._outgrew(ident, w, b, spare)) and (b != before[0] or spare != before[1]):
                row = self.older[self.c.place(w)]
                row[0] += b - before[0]
                row[1] += spare - before[1]
                row[2] += 1
                row[3].append((b - before[0], w))
        for ident, (b, spare, _) in was.items():
            if ident not in now:
                self.gone[0] += b
                self.gone[1] += spare
        # the blocks the compiler's static words have, by which word
        self.statics = {p: [s1[p][0] - s0[p][0], s1[p][1] - s0[p][1]] for p in {*s0, *s1} if s1[p] != s0[p]}
        # what nothing refers to, by type: bytes more than there were, and things
        self.dead = {t: (dead1[t][0] - dead0[t][0], dead1[t][1] - dead0[t][1]) for t in {*dead0, *dead1} if dead1[t] != dead0[t]}

    def ring(self) -> int:
        """The bytes of what was made that only tables of facts have, by keys nothing else has: such values and their keys hold each other."""
        alone = sum(1 << k for k, name in enumerate(self.labels) if name.endswith(ALONE_SAID))
        return sum(self.bytes.get(w, 0) for w in self.new if self.mask[w] and not self.mask[w] & ~alone)

    def _outgrew(self, ident: tuple[int, int], w: int, b: int, spare: int) -> tuple[int, int]:
        """What older thing W had in heap A, where it was no block. Of one of the loaded state's lists and maps that has outgrown it, what it had
        there was as much an entry as it is now: it moved, and is said apart, and only what it gained since is growth."""
        had = self.a.loaded.get(ident[0]) if self.c.kinds[w] & IN_IMAGE else None
        had, has = (self.a.length(had) if had is not None else None), self.c.length(w)
        if not had or not has:
            return 0, 0
        stayed = min(had, has) * b // has
        row = self.moved.setdefault(self.c.place(w), [0, 0, 0, 0, w])
        for k, n in enumerate((stayed, spare, had, has)):
            row[k] += n
        return stayed, spare

    def before(self, w: int) -> int | None:
        """Cell W of the last heap, in the first."""
        n, a = self.c.word(w, IDENTITY), self.a
        # the loaded state's own are no objects of mine
        return next((i for i in a.mine if a.cell(i) and a.word(i, IDENTITY) == n), a.loaded.get(n))

    def lengths(self, w: int) -> tuple[int, int] | None:
        """How many older list or map W had in the first heap, and has in the last; of a map's values, how many the map had."""
        before = self.before(w)
        had = None if before is None else self.a.length(self.a.table(before))
        has = self.c.length(self.c.table(w))
        return None if had is None or has is None else (had, has)

    # ---- what is said of it ------------------------------------------------------------------
    def rows(self) -> list[dict]:
        """The places that hold what was made, those that reach most first, each with what it adds to those before it."""
        left = {w for w in self.new if self.mask[w]}
        reaches = {name: {w for w in left if self.mask[w] >> k & 1} for k, name in enumerate(self.labels)}
        out, size = [], lambda ws: sum(self.bytes.get(w, 0) for w in ws)
        while left:
            name = max(reaches, key=lambda n: (size(reaches[n] & left), n))
            mine = reaches.pop(name)
            adds = mine & left
            if not adds:
                break
            left -= adds
            alone = {w for w in mine if self.mask[w] & (self.mask[w] - 1) == 0}
            others, types = Counter(), Counter()
            for w in mine:
                types[self.c.type_name(w)] += self.bytes.get(w, 0)
                if w not in alone:
                    for k, other in enumerate(self.labels):
                        if self.mask[w] >> k & 1 and other != name:
                            others[other] += self.bytes.get(w, 0)
            out.append({"place": name, "bytes": size(mine), "cells": len(adds), "alone": size(alone), "adds": size(adds),
                        "with": others.most_common(3), "types": types.most_common(3)})
        return out

    def room(self) -> Counter:
        """By place, how much more room for more there is, in older things and in those made."""
        out = Counter({place: row[1] for place, row in self.older.items()})
        for place, row in self.statics.items():
            out[place] += row[1]
        for place, row in self.moved.items():
            out[f"{place}, outgrown the loaded state"] += row[1]
        for w, members in self.members.items():
            spare = sum(self.c.word(i, SPARE) for i in members)
            if spare:
                out[self.c.place(w)] += spare
        return out

    def lost(self) -> Counter:
        """Of the blocks of no type nothing refers to, how many more there are of each size."""
        def blocks(h: Heap) -> Counter:
            return Counter(h.word(i, BYTES) for i in h.mine if Kinds.kind(h, i) == "lost")
        was, now = blocks(self.a), blocks(self.c)
        return Counter({size: now[size] - was[size] for size in {*was, *now} if now[size] != was[size]})


class Why:
    """One thing an edit made that is still there, and the whole way from a root to it."""

    def __init__(self, between: Between, readings: list[dict], versions: list[str]):
        self.b, self.c = between, between.c
        self.ids = {what: [r[what] for r in readings] for what in ("identity", "node")}
        self.versions = versions
        self.sources = {}
        c = self.c
        for i in c.mine:
            if c.kind(i) == RECORD and c.types.short(c.word(i, TYPE)) == "Source":
                self.sources[c.word(i, AUX)] = dict((c.types.field(c.word(i, TYPE), l, 0), t) for l, t in c.texts.get(i, ()) if l >> 56 == FIELD)

    def edit(self, i: int) -> int:
        """The edit, from 1, that made cell I; 0 for one there before the first."""
        n = self.c.word(i, IDENTITY)
        return 0 if n <= 0 else bisect_left(self.ids["identity" if self.c.cell(i) else "node"], n) + 1

    def since(self, i: int) -> bool:
        """Whether I's number says which of the edits looked at made it: a copy of older syntax has its number."""
        return self.c.word(i, IDENTITY) > self.b.since["identity" if self.c.cell(i) else "node"]

    def made(self, i: int) -> str:
        n, all_ = self.edit(i), len(self.ids["node"])
        if not self.since(i):
            return f"A copy, made by one of the last {self.b.edits} edits, of syntax there before them."
        code = " ".join(self.versions[(n - 1) % len(self.versions)].split())
        return f"Made by edit {n} of {all_}, `{code[:150]}{'...' if len(code) > 150 else ''}`, and there after the last."

    def said(self, i: int) -> str:
        """What object I is, in the source's terms."""
        c, k = self.c, self.c.kind(i)
        words = [c.type_name(i) if k in CELLS or k in SYNTAX + (TEXT,) else f"{c.type_name(i)}, {c.word(i, BYTES)} of them"]
        for l, t in c.texts.get(i, ())[:3] if k != MAP else ():
            if l >> 56 == FIELD and k == RECORD:
                words.append(f"{c.types.field(c.word(i, TYPE), l & 0xffffffff, c.word(i, AUX))} {t!r}")
            elif l >> 56 == FORM:
                words.append(self.form(t))
            else:
                words.append(repr(t))
        return ", ".join(dict.fromkeys(words))                   # what several slots have is said once

    def more(self, i: int) -> list[str]:
        """Record I's numbers, and the first keys of its maps and how many its lists have."""
        c, t, tag = self.c, self.c.word(i, TYPE), self.c.word(i, AUX)
        out = []
        # an address kept as a number says nothing
        numbers = [f"{c.types.field(t, at, tag)} {n}" for at, n in sorted(c.numbers.get(i, ())) if abs(n) < 1 << 32]
        if numbers:
            out.append(", ".join(numbers))
        e = c.e
        for k in range(0, len(e), 3):
            if e[k] == i and c.kind(e[k + 1]) in (MAP, LIST) and e[k + 2] >> 56 == FIELD:
                names = [x for l, x in c.texts.get(e[k + 1], ()) if l >> 56 in (KEY, ELEMENT)]
                few = [n for at, n in sorted(c.numbers.get(e[k + 1], ())) if at >= 0] if c.kind(e[k + 1]) == LIST else []
                if few and all(abs(n) < 1 << 32 for n in few):
                    out.append(f"{c.types.field(t, e[k + 2], tag)} has {', '.join(map(str, few))}" + (", ..." if len(few) == 8 else ""))
                if names:
                    out.append(f"{c.types.field(t, e[k + 2], tag)} has " + ", ".join(names[:6]) + (", ..." if len(names) > 6 else ""))
        return out

    def form(self, said: str) -> str:
        source, lo, text = said.split(" ", 2)
        where = self.sources.get(int(source), {}).get("path")
        return f"`{text}`" + (f" at byte {lo} of {where}" if where else "")

    def key(self, p: int, label: int) -> str:
        """Which of list or map P's an element is: its index, or the key it is filed by."""
        how, n = label >> 56, label & ((1 << 56) - 1)
        c = self.c
        if how == FACT:
            p, how = n, ELEMENT
            return f", in {c.contents(n)}"
        if how != ELEMENT:
            return ""
        index, up, l = n >> 16, c.word(p, PARENT), c.word(p, LABEL)
        if up >= 0 and l >> 56 == VALUES:
            return next((f" under {t!r}" for x, t in c.texts.get(up, ()) if x >> 56 == KEY and x & 0xffffffff == index), f", value {index}")
        return f", number {index}"

    def filed(self, p: int, label: int) -> str:
        """Of a value of a table of facts, its key and what has that: the table does not hold it."""
        how, n = label >> 56, label & ((1 << 56) - 1)
        c = self.c
        if how == FACT:
            return "filed by syntax that is there, which holds it: what has that is the way to it"
        key = c.fact_key(p, n >> 16) if how == ELEMENT else None
        if key is None:
            return ""
        kind, k = key
        what = {1: f"the node numbered {k}", 2: "a node"}.get(kind, f"the mark {k} of an expansion")
        if c.fact(p, n >> 16) == LOADED:
            return f"filed by {what} of the state the program was built with, which is never given back: it stays until the table is told otherwise"
        node = c.at(k) if kind == 2 else -1
        return f"filed by {what}" + (f", {self.said(node)}" if node >= 0 else "") + ", which nothing else has: only what such values refer to"

    def find(self, wanted: str) -> tuple[str, int, list]:
        """What WANTED names, a place or a type: the place, a survivor held there, and the way to it."""
        b, c = self.b, self.c
        low = wanted.lower()
        places = [p for p in b.entries if p.lower() == low] or [p for p in b.entries if p.lower().strip("{}[]") == low.strip("{}[]")] \
            or sorted((p for p in b.entries if low in p.lower()), key=len)
        if places:
            # one whose number says which edit made it, and that is most of what is held so, before a copy of older syntax
            xs = sorted(b.entries[places[0]], key=lambda e: (not self.since(e[3]), e[3]))
            dated = [e for e in xs if self.since(e[3])] or xs
            f, l, m, w = dated[len(dated) // 2]
            return places[0], w, (c.path(f) if f >= 0 else []) + [(f, l, m)] + ([(m, 0, w)] if m != w else [])
        of_type = [w for w in b.new if c.type_name(w).lower() == low]
        if of_type:
            held = [w for w in of_type if b.mask[w]]
            xs = sorted(held or of_type, key=lambda w: c.word(w, IDENTITY))
            w = xs[len(xs) // 2]
            return "", w, c.path(w)
        return "", -1, []

    def page(self, wanted: str) -> str:
        b, c = self.b, self.c
        place, w, way = self.find(wanted)
        if w < 0:
            if moved := [p for p in b.moved if wanted.lower() in p.lower()]:
                size, _, had, has, _ = b.moved[moved[0]]
                return (f"{moved[0]} outgrew the loaded state and was made anew in the process, {size / 1024:,.1f} KB of it in use: {had:,} entries then and {has:,} now. "
                        "That is once, and not an edit's. A table whose entries grow is under older things too.")
            older = [p for p in b.older if wanted.lower() in p.lower()]
            if older:
                return self.grown(older[0])
            return (f"Nothing the edits made is held by {wanted} or is a {wanted}, in the last run. Held by:\n  " + "\n  ".join(r["place"] for r in b.rows())
                    + "\nOlder things that grew:\n  " + "\n  ".join(p for p, r in sorted(b.older.items(), key=lambda pr: -pr[1][0])[:12] if r[0] > 0))
        out = [f"{self.said(w)}.", *(f"  {x}" for x in (self.more(w) if c.kind(w) == RECORD else ())),
               self.made(w), ""]
        if not way or not c.holds(w):
            counts = c.word(w, COUNT) & 0xffffffffffff
            out += ["Nothing refers to it." + ("" if c.word(w, COUNT) == 0x4000000000000000 else f" Its count says {counts} do: a count that was not let go of, if any.")]
            top = way[0][0] if way and way[0][0] >= 0 else (way[0][2] if way else w)
            if top != w:
                out += [f"It is in what was let go of with: {self.said(top)}, made by edit {self.edit(top)}."]
            return "\n".join(out)
        out.append("The way to it, from a root:")
        depth, within = 0, 0
        for p, l, to in way:
            if p >= 0 and to != w and c.kind(p) in SYNTAX and c.kind(to) in SYNTAX + (RAW,):
                within += 1                                     # syntax in syntax: only how far is said
                continue
            if c.kind(to) in (LIST, MAP, ELEMENTS, KEYS, TABLE) and to != w and l >> 56 != ELEMENT:
                continue                                        # said with what it holds
            name = c.label(p, l) + self.key(p, l)
            made = f" (edit {self.edit(to)})" if c.dated(to) and self.since(to) else ""
            if within:
                out.append(f"  {'  ' * depth}... {within} more, each in or known of the one before")
                within = 0
            out.append(f"  {'  ' * depth}{name}")
            out.append(f"  {'  ' * depth}  is {self.said(to)}{made}")
            if self.filed(p, l):
                out.append(f"  {'  ' * depth}  {self.filed(p, l)}")
            depth += 1
        holds = [b.labels[k] for k in range(len(b.labels)) if b.mask[w] >> k & 1]
        others = [o for o in holds if o != place]
        out.append("")
        if holds and all(o.endswith(ALONE_SAID) for o in holds):
            out.append("NOTHING HOLDS IT BUT ITSELF: it is in tables of facts, which hold none of their keys, by keys that only such values refer to: "
                       + ", ".join(holds) + ". A ring, which a trial is to find (loom.region: cycles). No one is to take entries out of the tables by hand.")
        elif others:
            out.append("HELD MORE THAN ONE WAY: it is reached as well by " + ", ".join(others) + ". Mending one of them alone frees nothing of it.")
        else:
            out.append("Nothing else holds it.")
        if any("of the loaded state's syntax" in o for o in holds):
            out.append("What is filed by the loaded state's syntax goes only when it is filed anew or taken out: no node of it ever goes.")
        return "\n".join(out)

    def grown(self, place: str) -> str:
        """An older thing that has more in it: which it is, and what of it the edits put there."""
        b, c = self.b, self.c
        bytes_, spare, n, cells = b.older[place]
        # the one of them that grew the most, and its own figures: those of a place are of all that are there
        most, w = max(cells, default=(0, -1))
        out = [f"{place}, made before the edits looked at, has {bytes_ / 1024:,.1f} KB more in use than it had {b.edits} edits before, {bytes_ / b.edits / 1024:,.1f} an edit, "
               f"and {spare / 1024:,.1f} KB more room." + (f" They are {n} lists or maps there, of which one has {most / 1024:,.1f} KB of that:" if n > 1 else "")]
        if w >= 0 and (has := b.lengths(w)):
            out.append(f"It had {has[0]:,} entries, and has {has[1]:,}: {(has[1] - has[0]) / b.edits:,.1f} more an edit.")
        if w < 0:
            return out[0]
        was, table = b.before(w), c.table(w)
        if table != w:
            places = None if was is None else b.a.length(was), c.length(w)
            if None not in places and places != b.lengths(w):
                out.append(f"What grew is the list of its values, from {places[0]:,} places to {places[1]:,}: those of entries removed stay empty until the list is packed.")
            was, w = None if was is None else b.a.table(was), table
        out.append("The way to it, from a root:")
        seen = []
        for p, l, to in c.path(w):
            name = c.label(p, l)
            if not seen or seen[-1] != name:
                seen.append(name)
        out += [f"  {'  ' * k}{s}" for k, s in enumerate(seen)]
        if c.kind(w) == MAP:
            before = {t for l, t in b.a.texts.get(was, ()) if l >> 56 == KEY} if was is not None else set()
            new = [t for l, t in c.texts.get(w, ()) if l >> 56 == KEY and t not in before]
            if new:
                gone = len(before - {t for l, t in c.texts.get(w, ()) if l >> 56 == KEY})
                # of a map still as the loaded state had it no key is written
                unsaid = not before and was is not None and b.a.length(was)
                out.append((f"Its keys now, {len(new)}; which of them are new is not known, as it was the loaded state's then, whose keys are not written. " if unsaid else
                            f"Keys it has now and had not: {len(new)}, {len(new) / b.edits:.1f} an edit; {gone} it had and has not. ")
                           + "By what they are but for their numbers, the most first, and one of each:")
                like: dict[str, list[str]] = defaultdict(list)
                for t in new:
                    like[re.sub(r"[0-9]+", "#", t)].append(t)
                for shape, ts in sorted(like.items(), key=lambda kv: -len(kv[1]))[:12]:
                    out.append(f"  {len(ts):>6}  {shape[:120]}   {ts[-1][:80]!r}")
                if len(like) > 12:
                    out.append(f"  and {len(like) - 12} other kinds, of {sum(map(len, like.values())) - sum(sorted(map(len, like.values()))[-12:])} keys")
        return "\n".join(out)
