"""What a run's readings and heaps say, as the page `dev.py memory` prints (docs/rewrite/memory-tool.md reads one line by line)."""
from __future__ import annotations

from heap import BYTES, Between, Heap, Kinds

KB = 1024
MALLOC_TAGS = range(1, 14)
REGIONS, SPANS, SCRATCH, CHUNK_WORDS, PUBLISHED = 240, 241, 242, 243, 244


def pages(reading: dict[str, int], tags) -> int:
    return sum(reading.get(f"{kind}:{t}", 0) for kind in ("pages", "code") for t in tags)


def all_pages(reading: dict[str, int]) -> int:
    return sum(n for what, n in reading.items() if ":" in what)


# each kind of thing pages go to, what it is, and what a growth of it asks for
LINES = [
    ("held", "still referred to, needed no longer", "who has it is below"),
    ("spare", "room for more in the compiler's tables", "grow them by less, or make them anew smaller"),
    ("unheld", "nothing refers to it, never freed", "free it: what it is is below"),
    ("notes", "the runtime's own lists of the heap", "loom.region and loom.blocks: give their room back when emptied"),
    ("malloc kept", "freed, and kept by malloc", "fewer sizes of block at once, or spans of their own (loom.blocks)"),
    ("spans kept", "freed, and kept by loom.blocks", "give empty spans' pages back"),
    ("regions", "regions' chunks and metaprograms' scratch", "give the chunks' pages back as the compiler is left"),
    ("published", "code and data published", "reclaim the generations no one runs"),
    ("lost", "blocks of no type nothing refers to", "free them: text, syntax or the program's own, below"),
    ("program", "the program's own", "not the compiler's"),
    ("rest", "stacks, libraries and the system's", "not the compiler's"),
]


def shape(deltas: list[float], whole: float) -> str:
    """What three thirds' growth an edit, in bytes, are like. WHOLE: the footprint's growth an edit, to say what is nothing by."""
    mean = sum(deltas) / len(deltas)
    small = max(0.5 * KB, abs(whole) * 0.01)
    if all(abs(d) <= small for d in deltas):
        return "level"
    if mean > 0 and all(0.5 * mean <= d <= 1.6 * mean for d in deltas):
        return "linear"
    up = [d for d in deltas if d > small]
    if mean > small and len(up) == 1:
        return "stepped, " + ("first", "second", "last")[deltas.index(up[0])] + " third"
    if mean > small:
        return "grows, unevenly"
    return "rises and falls" if abs(mean) <= small or min(deltas) < 0 < max(deltas) else "falls"


def kb(n: float) -> str:
    return f"{n / KB:,.1f}"


def idle_page(reading: dict[str, int], heap: Heap, own: dict[int, int], makers: dict[int, str]) -> list[str]:
    """What the program holds before any edit: READING was taken then, and HEAP written; OWN: how much of each large block is the process's."""
    kinds, big, mb = Kinds(), [], lambda n: f"{n / KB / KB:,.1f}"
    for i in heap.mine:
        size = heap.word(i, BYTES)
        what = Kinds.kind(heap, i)
        kinds[what] += own.get(i, size)
        if own.get(i, 0) >= KB * KB:
            big.append((own[i], size, what, i))
    blocks = sum(kinds.values())
    malloc_pages = pages(reading, MALLOC_TAGS) + pages(reading, [SPANS])
    names = {"held": "the compiler's, referred to, its tables' room with it", "unheld": "cells nothing refers to", "notes": "the runtime's own lists of the heap",
             "lost": "blocks of no type nothing refers to", "program": "the program's own", "fixed": "the state it was built with, loaded whole"}
    out = ["", f"BEFORE ANY EDIT the process takes {mb(reading['footprint'])} MB, once it has the state it was built with (MB):"]
    rows = [(n, names[k]) for k, n in kinds.items()]
    rows += [(malloc_pages - blocks, "freed and kept, and what malloc and loom.blocks take for themselves"),
             (pages(reading, [PUBLISHED]), "code and data published"),
             (reading["footprint"] - malloc_pages - pages(reading, [PUBLISHED]), "regions, stacks, libraries and the system's")]
    out += [f"  {mb(n):>8}  {what}" for n, what in sorted(rows, reverse=True)]
    out.append("  of which the largest single blocks:")
    for n, size, what, i in sorted(big, reverse=True)[:6]:
        name = {"lost": "a block nothing refers to", "unheld": "a block only cells nothing refers to have", "fixed": "the loaded state"}.get(what, heap.place(i))
        out.append(f"  {mb(n):>8}  {name} ({mb(size)} MB allocated)" + (f", made by {makers[size]}" if size in makers and what == "lost" else ""))
    return out


class Report:
    """PLAIN: readings after each edit of a run that was asked for nothing else. RUN: those of a run as long whose heaps were written at the
    edits AT, four of them, whose names are NAMES."""

    def __init__(self, plain, run, folder, at, names, cycle=2):
        self.plain, self.run, self.at = plain, run, at
        self.heaps = [Heap(folder, n) for n in names]
        self.kinds = [Kinds.of(h) for h in self.heaps]
        a, b, c, d = at
        self.edits = d - a
        self.lag = 2 * cycle
        self.between = Between(self.heaps[0], self.heaps[3], run[a], run[d - self.lag], self.edits)
        self.lines = self._lines()
        self.idle: list[str] = []
        self.makers = None                                     # who made what no field says the maker of (tool.Makers)

    def each(self, f, readings=None) -> list[float]:
        """F of a reading: how much it grew an edit, by thirds."""
        xs = [f((readings or self.plain)[i]) for i in self.at]
        return [(xs[k + 1] - xs[k]) / (self.at[k + 1] - self.at[k]) for k in range(3)]

    def of_kind(self, what: str) -> list[float]:
        return [(self.kinds[k + 1][what] - self.kinds[k][what]) / (self.at[k + 1] - self.at[k]) for k in range(3)]

    def _lines(self) -> dict[str, list[float]]:
        out = {k: self.of_kind(k) for k in ("held", "spare", "unheld", "notes", "lost", "program")}
        out["malloc kept"] = self.each(lambda r: pages(r, MALLOC_TAGS) - r["malloc"])
        out["spans kept"] = self.each(lambda r: pages(r, [SPANS]) - r["blocks"] - r["tables"])
        out["regions"] = self.each(lambda r: pages(r, [REGIONS, SCRATCH, CHUNK_WORDS]))
        out["published"] = self.each(lambda r: pages(r, [PUBLISHED]))
        known = [*MALLOC_TAGS, REGIONS, SPANS, SCRATCH, CHUNK_WORDS, PUBLISHED]
        out["rest"] = self.each(lambda r: all_pages(r) - pages(r, known))
        return out

    @property
    def growth(self) -> float:
        a, _, _, d = self.at
        return (self.plain[d]["footprint"] - self.plain[a]["footprint"]) / self.edits

    @property
    def disturbed(self) -> float:
        """How much more an edit the run whose heaps were written grew than the one that was let be."""
        a, _, _, d = self.at
        return (self.run[d]["footprint"] - self.run[a]["footprint"]) / self.edits - self.growth

    def mean(self, xs: list[float]) -> float:
        return sum(x * (self.at[k + 1] - self.at[k]) for k, x in enumerate(xs)) / self.edits

    @property
    def moved(self) -> float:
        """What was in use in the loaded state, and is now in the process's own, an edit."""
        return sum(row[0] for row in self.between.moved.values()) / self.edits

    @property
    def steady(self) -> float:
        """What an edit adds that is in use. Not the footprint less room: room may never have been touched, and a table that moves gives back the
        pages it had, so that figure was below nothing for an edit that adds 90 KB."""
        return sum(self.mean(self.lines[k]) for k in ("held", "unheld", "notes", "lost", "published", "regions", "program", "rest")) - self.moved

    @property
    def unexplained(self) -> float:
        return self.growth - sum(self.mean(v) for v in self.lines.values())

    @property
    def trusted(self) -> bool:
        # a page an edit is as fine as a footprint says anything
        return abs(self.unexplained) <= max(0.1 * abs(self.growth), 4 * KB)

    def page(self, title: str, top: int = 12) -> str:
        g, b, out = self.growth, self.between, []
        a, _, c, d = self.at
        say = out.append
        say(title)
        say("")
        say(f"Each edit leaves the process {kb(g)} KB larger: {self.plain[a]['footprint'] / KB / KB:,.1f} MB after edit {a + 1}, "
            f"{self.plain[d]['footprint'] / KB / KB:,.1f} MB after edit {d + 1}.")
        leaks, later = self.leaked()
        out += leaks + self.multiplies() + self.dropped() + self.steps()
        say("")
        say(f"  {'KB an edit':>10}  {'what':42} {'over the run':26} what to do")
        for key, what, ask in LINES:
            xs = self.lines[key]
            m = self.mean(xs)
            s = shape(xs, g)
            say(f"  {kb(m):>10}  {what:42} {s:26} {ask if m > max(0.5 * KB, abs(g) * 0.01) else ''}".rstrip())
        say(f"  {kb(self.unexplained):>10}  {'unexplained':42} {abs(self.unexplained) / max(abs(g), 1):.0%} of the growth")
        say(f"  {kb(g):>10}  {'the growth':42} {shape(self.each(lambda r: r['footprint']), g)}")
        if not self.trusted:
            say("")
            say("  MORE THAN A TENTH OF THE GROWTH IS UNEXPLAINED: DO NOT TRUST THIS PAGE.")
        out += self.idle
        out += self.sites()
        out += self.holders(top) + later
        for part in (self.room, self.unheld, self.lost):
            out += part(top)
        return "\n".join(out)

    def leaked(self) -> tuple[list[str], list[str]]:
        """What nothing refers to and no one freed, in two parts: what comes before anything else, and what comes after who holds the rest. It is
        a bug however small, so that there is any is said first; its list is too only when it is a twentieth of the growth or more, so that the
        first list is of what matters most."""
        b, n = self.between, self.edits
        dead = [(x, cells, t) for t, (x, cells) in b.dead.items() if x > 0]
        blocks = [(size * more, more, size) for size, more in b.lost().items() if more >= n / 2]       # one every other edit or more
        if not dead and not blocks:
            return ["", "NOTHING WAS LEAKED: all an edit made that is still there is referred to."], []
        made = lambda said, what: f", made by {said[what]}" if said and what in said else ""
        out = ["", "LEAKED, which is a bug however small: nothing refers to it, and no one freed it (KB, and how many, an edit)."]
        out += [f"  {kb(x / n):>8} {cells / n:>7.1f}  {t}{made(self.makers and self.makers.dead, t)}" for x, cells, t in sorted(dead, reverse=True)[:8]]
        out += [f"  {kb(x / n):>8} {more / n:>7.1f}  a block of {size} bytes, of no type{made(self.makers and self.makers.lost, size)}"
                for x, more, size in sorted(blocks, reverse=True)[:6]]
        all_ = sum(x for x, _, _ in dead + blocks) / n
        if all_ >= 0.05 * self.growth:
            return out, []
        # a type is said before a size: it is the compiler's own, and has a name
        x, _, what = max(dead) if dead else max(blocks)
        most = f"{what}{made(self.makers and self.makers.dead, what)}" if dead else f"a block of {what} bytes{made(self.makers and self.makers.lost, what)}"
        return ["", f"LEAKED: {kb(all_)} KB an edit, {all_ / self.growth:.1%} of the growth, which is a bug however small and is listed below. "
                    f"First, {kb(x / n)}: {most}"], out

    def multiplies(self) -> list[str]:
        """The lists and maps that are half as large again or more at each heap than at the one before: what has more the more it has takes the
        machine in the end, however little it is now."""
        sizes = [h.largest() for h in self.heaps]
        rows = [(sizes[3][place], place) for place in sizes[3]
                if sizes[3][place] >= 16 * KB and all(place in x for x in sizes) and all(sizes[k + 1][place] >= 1.5 * sizes[k][place] for k in range(3))]
        if not rows:
            return []
        out = ["", "MULTIPLIES: each is half as large again or more at each heap than at the last, so it will take all there is (KB in use):"]
        for _, place in sorted(rows, reverse=True)[:6]:
            out.append(f"  {place}: " + ", ".join(f"{sizes[k][place] / KB:,.0f} after edit {self.at[k] + 1}" for k in range(4)))
        return out

    def dropped(self) -> list[str]:
        """How many declarations that their states dropped something has still, at each heap, and what finding the rings among them takes."""
        if "dropped" not in self.run[-1]:
            return []
        n = [self.run[i]["dropped"] for i in self.at]
        each = lambda what: (self.run[self.at[3]][what] - self.run[self.at[0]][what]) / self.edits
        grows = n[3] - n[0] >= self.edits / 2
        return ["", ("DROPPED DECLARATIONS STAY: " if grows else "Declarations that were dropped and something has still: ")
                + ", ".join(f"{x:,} after edit {self.at[k] + 1}" for k, x in enumerate(n))
                + (f". {each('dropped'):,.1f} more an edit: a state dropped each, and something else has it. `why Func`, or a StructDef, says what." if grows else ".")
                + f" Trials for rings: {each('trials'):,.1f} an edit, through {each('through'):,.0f} things."]

    def outgrown(self) -> list[str]:
        """The loaded state's lists and maps that moved to the process between the heaps: how many entries each had and has, and when."""
        b, rows = self.between, []
        for place, (size, _, had, has, w) in sorted(b.moved.items(), key=lambda pr: -pr[1][0]):
            ident = b.c.word(w, 4)
            k = next((k for k in range(1, 4) if ident in self.heaps[k].stores()), 3)
            i = self.heaps[k].stores()[ident][2] if ident in self.heaps[k].stores() else -1
            at = self.heaps[k].word(i, 0) if i >= 0 else 0
            seen = [r for r in range(self.at[k - 1] + 1, self.at[k] + 1) if f"table@{at}" in self.run[r] and f"table@{at}" not in self.run[r - 1]]
            when = f"at edit {seen[0] + 1}" if seen else f"between edits {self.at[k - 1] + 2} and {self.at[k] + 1}"
            rows.append((size, f"  {kb(size / self.edits):>8}  {place}, {when}: {had:,} entries, and {has:,} now"))
        out = [line for _, line in rows[:8]]
        self.rest(out, [size for size, _ in rows[8:]], "smaller ones")
        return out

    def resized(self) -> list[tuple[str, int, int, float, int, int]]:
        """The tables that were made anew of another size, half as large again or more, between two heaps: where each is, its bytes before and
        after, how much of the difference is room, and between which edits, or at which, where the readings say it."""
        out = []
        for k in range(3):
            was, now = self.heaps[k].stores(), self.heaps[k + 1].stores()
            lo, hi = self.at[k], self.at[k + 1]
            for key, (size, spare, i) in now.items():
                if key not in was or was[key][0] >= size * 2 / 3 or size - was[key][0] < 4 * KB:
                    continue
                before = was[key][0]
                at = self.heaps[k + 1].word(i, 0)
                # a large one is said at each reading by where it is
                seen = [r for r in range(lo + 1, hi + 1) if self.run[r].get(f"table@{at}") == size and self.run[r - 1].get(f"table@{at}") != size]
                first, last = (seen[-1], seen[-1]) if seen else (lo + 1, hi)
                out.append((self.heaps[k + 1].place(i), before, size, spare - was[key][1], first + 1, last + 1))
        return out

    def steps(self) -> list[str]:
        """What of the growth came in steps, and what it is without."""
        rows = sorted(self.resized(), key=lambda r: r[1] - r[2])
        room, moved, kept = self.mean(self.lines["spare"]), self.moved, self.mean(self.lines["malloc kept"]) + self.mean(self.lines["spans kept"])
        out = ["", f"STEADILY, each edit adds {kb(self.steady)} KB that is in use. The rest is another figure over other edits: room in tables ({kb(room)}), "
               f"what moved out of the loaded state once ({kb(moved)}), and what malloc and loom.blocks keep of what was freed, less room never touched ({kb(kept)})."]
        for place, before, size, more, first, last in rows[:8]:
            when = f"at edit {first}" if first == last else f"between edits {first} and {last}"
            out.append(f"  {place} grew from {before / KB:,.0f} to {size / KB:,.0f} KB {when}: {kb(more / self.edits)} of the room, an edit")
        if len(rows) > 8:
            out.append(f"  and {len(rows) - 8} smaller ones: {kb(sum(r[3] for r in rows[8:]) / self.edits)}")
        return out

    def sites(self) -> list[str]:
        """Who had last what malloc has kept the pages of."""
        kept = self.mean(self.lines["malloc kept"])
        if kept < max(4 * KB, 0.05 * self.growth):
            return []
        out = ["", f"FREED, AND KEPT BY MALLOC ({kb(kept)} KB an edit). Nothing holds it."]
        found = self.makers.kept_all / self.edits if self.makers else 0
        if not self.makers or not self.makers.kept or found < kept / 2:
            return out + [f"  Who had it cannot be said: the same edits, with every allocation noted, kept {kb(found)} KB an edit. More --edits may show it."]
        out.append("  Whose the pages were last, in the same edits again with every allocation noted (KB an edit):")
        n = self.edits
        for (who, freed), x in self.makers.kept:
            out.append(f"  {kb(x / n):>8}  " + (f"first taken from the system for a block allocated by {who}" if freed == "TOOK" else
                                                f"allocated by {who}" + (f"; freed by {freed}" if freed else "")))
        out.append(f"  {kb(found - sum(x for _, x in self.makers.kept) / n):>8}  others', or no one's the history has")
        out.append(f"  {kb(found):>8}  in all; the line above says {kb(kept)}, in the run that was let be")
        return out

    # Each list below is what one line above is made of, and comes to it.
    def total(self, out: list[str], said: float, key: str) -> None:
        line = self.mean(self.lines[key])
        out.append(f"  {kb(said / self.edits):>8}  in all; the line above says {kb(line)}" + ("" if abs(said / self.edits - line) < 100 else ": THEY DIFFER"))

    def rest(self, out: list[str], amounts: list[float], what: str) -> None:
        if amounts:
            out.append(f"  {kb(sum(amounts) / self.edits):>8}  {len(amounts)} other {what}")

    def holders(self, top: int) -> list[str]:
        b, n, (a, _, _, d) = self.between, self.edits, self.at
        rows = b.rows()
        least = max(50, abs(self.growth) * 0.002) * n
        shown = [r for r in rows if r["adds"] >= least][:top]
        out = ["", "STILL REFERRED TO, NEEDED NO LONGER (KB an edit)",
               f"Each time its edits have come round the program is what it was, so after edit {d + 1} nothing edits {a + 2} to {d + 1 - self.lag} "
               "made is needed. Held by:", "", f"  {'once':>8}  {'reaches':>8} {'it alone':>9} {'cells':>7}"]
        for r in shown:
            out.append(f"  {kb(r['adds'] / n):>8}  {kb(r['bytes'] / n):>8} {kb(r['alone'] / n):>9} {r['cells'] / n:>7.1f}   {r['place']}: "
                       + ", ".join(f"{t} {kb(x / n)}" for t, x in r["types"]))
            if r["bytes"] - r["alone"] > 0.1 * r["bytes"]:
                little = "mending this one alone frees next to nothing. " if r["alone"] < 0.2 * r["bytes"] else ""
                out.append(f"  {'':40}HELD MORE THAN ONE WAY: {little}Also by " + ", ".join(f"{o} ({kb(x / n)})" for o, x in r["with"] if x))
        self.rest(out, [r["adds"] for r in rows[len(shown):]], "places")
        if b.ring() >= 0.5 * KB * n:
            out += ["", f"  OF THESE, {kb(b.ring() / n)} HOLD EACH OTHER, AND NOTHING ELSE HOLDS ANY: tables of facts hold none of their keys, and only such values have",
                    "  these. They are rings that the trial missed (loom.region: cycles), and no entry is to be taken out by hand."]
        out += ["", "  older things, made before, that have more in them:"]
        older = sorted([(p, r) for p, r in b.older.items() if r[0]] + [(f"{p}, a static word", [x[0], x[1], 1]) for p, x in b.statics.items() if x[0]],
                       key=lambda pr: -pr[1][0])
        shown = [(p, r) for p, r in older if r[0] >= least][:top]
        for place, r in shown:
            has = b.lengths(max(r[3])[1]) if len(r) > 3 and r[3] else None
            out.append(f"  {kb(r[0] / n):>8}  {place}" + (f", {r[2]} of them" if r[2] > 1 else "")
                       + (f": {has[0]:,} entries, and {has[1]:,} now" if has else ""))
        self.rest(out, [r[0] for _, r in older[len(shown):]], "older things, some with less")
        moved = sum(r[0] for r in b.moved.values())
        if moved:
            out += ["", "  moved out of the loaded state, once each and not an edit's: a table that outgrows it is made anew in the process, at twice the size",
                    *self.outgrown(), ""]
        out.append(f"  {kb((b.last[0] - b.gone[0]) / n):>8}  the last {self.lag} edits' own, less older things that went ({kb(b.gone[0] / n)})")
        self.total(out, sum(r["adds"] for r in rows) + sum(r[0] for _, r in older) + moved + b.last[0] - b.gone[0], "held")
        return out

    def room(self, top: int) -> list[str]:
        b, n = self.between, self.edits
        rows = b.room().most_common()
        if abs(self.mean(self.lines["spare"])) < 0.5 * KB:
            return []
        shown = [(p, x) for p, x in rows if x >= 50 * n][:top]
        out = ["", "ROOM FOR MORE IN THE COMPILER'S TABLES (KB an edit)"] + [f"  {kb(x / n):>8}  {p}" for p, x in shown]
        self.rest(out, [x for _, x in rows[len(shown):]], "places, some with less")
        out.append(f"  {kb((b.last[1] - b.gone[1]) / n):>8}  the last {self.lag} edits' own, less older things that went")
        self.total(out, sum(x for _, x in rows) + b.last[1] - b.gone[1], "spare")
        return out

    def unheld(self, top: int) -> list[str]:
        b, n = self.between, self.edits
        rows = sorted(((x, cells, t) for t, (x, cells) in b.dead.items()), reverse=True)
        if not rows:
            return []
        shown = rows[:top]
        out = ["", "NOTHING REFERS TO IT, NEVER FREED (KB, and how many, an edit)"]
        out += [f"  {kb(x / n):>8} {cells / n:>7.1f}  {t}" for x, cells, t in shown]
        self.rest(out, [x for x, _, _ in rows[len(shown):]], "types")
        self.total(out, sum(x for x, _, _ in rows), "unheld")
        return out

    def lost(self, top: int) -> list[str]:
        b, n = self.between, self.edits
        if abs(self.mean(self.lines["lost"])) < 0.5 * KB:
            return []
        rows = sorted(((size, more) for size, more in b.lost().items()), key=lambda r: -r[0] * r[1])
        shown = rows[:6]
        out = ["", "BLOCKS OF NO TYPE NOTHING REFERS TO (KB an edit). What is in them is the program's, and is not read.",
               f"  {'':8}  of bytes  blocks an edit"]
        for size, more in shown:
            out.append(f"  {kb(size * more / n):>8}  {size:>8}  {more / n:>6.1f}" + (f"   made by {self.makers.lost[size]}" if self.makers and size in self.makers.lost else ""))
        self.rest(out, [size * more for size, more in rows[len(shown):]], "sizes, some with fewer")
        self.total(out, sum(size * more for size, more in rows), "lost")
        return out

    # ---- --check ---------------------------------------------------------------------------
    def early(self, first: int = 8, last: int = 26) -> str:
        """What the first edits leave, which --check does not judge: a budget is of what a program settles to, and they are memory all the same."""
        if len(self.plain) < last or self.at[0] < last:
            return ""                                           # within what is judged, or past it
        grew = (self.plain[last - 1]["footprint"] - self.plain[first - 1]["footprint"]) / (last - first)
        return f"     {{}}: edits {first + 1} to {last} left {kb(grew)} KB each (early, not judged)"

    def verdict(self, what: str, budget: float) -> tuple[bool, str]:
        """Whether an edit left no more than BUDGET KB, and what says so; when it did, what left the most and who holds that."""
        g = self.growth / KB
        # the part that comes in steps, which another length of run has another of, beside it
        without = f"{self.steady / KB:,.1f} of it steadily"
        if not self.trusted:
            return False, f"FAIL {what}: {g:,.1f} KB an edit, of which {kb(self.unexplained)} is unexplained: the tool does not know"
        if g <= budget:
            return True, f"ok   {what}: {g:,.1f} KB an edit, {without} (budget {budget:,.0f})"
        most = max(LINES, key=lambda line: self.mean(self.lines[line[0]]))
        b, n = self.between, self.edits
        of = {"held": [(r["adds"], r["place"]) for r in b.rows()] + [(r[0], p) for p, r in b.older.items()] + [(x[0], p) for p, x in b.statics.items()],
              "spare": [(x, p) for p, x in b.room().items()], "unheld": [(x, t) for t, (x, _) in b.dead.items()],
              "lost": [(size * more, f"blocks of {size} bytes") for size, more in b.lost().items()]}.get(most[0], [])
        top = sorted(of, reverse=True)[:3]
        return False, (f"FAIL {what}: {g:,.1f} KB an edit, {without}, over its budget of {budget:,.0f}. The most of it, {kb(self.mean(self.lines[most[0]]))}: {most[1]}"
                       + (": " + ", ".join(f"{p} ({kb(x / n)})" for x, p in top) if top else "") + f". `dev.py memory {what}` says more.")
