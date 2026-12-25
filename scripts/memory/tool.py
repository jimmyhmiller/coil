"""dev.py memory: what each edit of a running program leaves behind, and which field of the compiler holds it."""
from __future__ import annotations

import fcntl
import json
import shutil
import subprocess
import sys
import tempfile
import time
import tomllib
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from heap import AT, BYTES, GARBAGE, IMAGE, NOTES, PARENT, UNREACHED, Heap, Why, gaps  # noqa: E402
from report import KB, Report, idle_page  # noqa: E402
from budgets import budget  # noqa: E402
from subject import Refused, Subject, module, named  # noqa: E402
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "compiler"))
from native_backend import git_environment  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
LAST = ROOT / "build" / "memory"
NAMES = ("first", "second", "third", "last")

def commit(of: Path) -> str:
    env = git_environment()
    said = subprocess.run(["git", "-C", str(of), "log", "-1", "--format=%h"], capture_output=True, text=True, env=env).stdout.strip()
    dirty = subprocess.run(["git", "-C", str(of), "status", "--porcelain", "--untracked-files=no"], capture_output=True, text=True, env=env).stdout.strip()
    return said + (" with changes" if dirty else "") if said else of.name


def sent(subject: Subject, warm: int, edits: int, heaps: bool) -> tuple[list[dict], list[float]]:
    """Every edit sent, and a reading after each: WARM first, then EDITS, with the heap written, if asked, after the last of those to warm
    up and after each third of the rest."""
    readings, took = [], []
    at = heaps_at(warm, edits, len(subject.program.edits))
    for i in range(warm + edits):
        subject.edit(i)
        readings.append(subject.reading())
        if heaps and i in at:
            took.append(subject.heap(NAMES[at.index(i)]))
    for code, want in subject.program.still:
        subject.evaluate(code, want)
    return readings, took


def as_it_is(live: Path, to: Path) -> tuple[Path, str]:
    """A copy of live in TO, and which it is: a program follows live's own files, and a checkout others work in moves while one is looked at."""
    while True:
        of = commit(live)
        shutil.rmtree(to, ignore_errors=True)
        for part in ("src", "tests", "game"):
            if (live / part).is_dir():
                shutil.copytree(live / part, to / part, ignore=shutil.ignore_patterns("__pycache__", "build"))
        # what live itself imports, each package beside it that its manifest names
        manifest = tomllib.loads((live / "Coil.toml").read_text())
        for name, given in manifest.get("dependencies", {}).items():
            package = live / given["path"]
            for root in tomllib.loads((package / "Coil.toml").read_text())["package"].get("source-roots", ["src"]):
                shutil.copytree(package / root, to / "dependencies" / name / root, ignore=shutil.ignore_patterns("build"))
        if commit(live) == of:
            return to, of


def heaps_at(warm: int, edits: int, cycle: int) -> list[int]:
    # each after as many edits as leave the program in the same version
    return [warm - 1 + cycle * round(edits * k / (3 * cycle)) for k in range(4)]


def before_any(subject: Subject) -> tuple[dict, list[tuple[int, int]]]:
    """A reading before the first edit, and how much of each large block is the process's own."""
    reading = subject.reading()
    subject.heap("idle")
    h = Heap(subject.folder, "idle")
    big = [i for i in h.mine if h.word(i, BYTES) >= 256 * KB]
    return reading, list(zip(big, subject.own([(h.word(i, AT), h.word(i, BYTES)) for i in big])))


def without(runs: list[tuple[int, int]], gone: list[tuple[int, int]]) -> list[tuple[int, int]]:
    """RUNS, each where it is and its size, in order, without what GONE has of them."""
    out, gone = [], sorted(gone)
    for at, size in sorted(runs):
        hi = at + size
        for g, n in gone:
            if g + n <= at:
                continue
            if g >= hi:
                break
            if g > at:
                out.append((at, g - at))
            at = g + n
        if at < hi:
            out.append((at, hi - at))
    return out


class Makers:
    """Who made what no field says the maker of: asked of a run whose every allocation is noted, which says functions' names and nothing of what
    is in a block. Of blocks of no type by their SIZES, of cells nothing refers to by their types, DEAD, and of what is freed and KEPT by malloc,
    who had it last, by how many bytes of pages."""

    def __init__(self, subject: Subject, sizes: list[int], dead: list[str], kept: bool, warm: int, edits: int):
        self.lost, self.dead, self.kept, self.edits = {}, {}, [], edits
        # what malloc keeps may come late: as many edits as were looked at. The others are made by each of them
        early, last = (warm, warm + edits) if kept else (4, 16)
        subject.start(more={"MallocStackLogging": "full", "COIL_PERF_MAP": "1"})
        try:
            for i in range(early):
                subject.edit(i)
            subject.heap("makers")
            h = Heap(subject.folder, "makers")
            before = gaps(h) if kept else []
            there = {h.word(i, AT) for i in h.mine}
            for i in range(early, last):
                subject.edit(i)
            subject.heap("makers")
            h = Heap(subject.folder, "makers")
            asked: dict[int, tuple[str, object]] = {}
            for kind, wanted, name in (("lost", sizes, lambda i: h.word(i, BYTES)), ("dead", dead, h.type_name)):
                found: dict[object, list[int]] = {}
                for i in h.mine if wanted else ():
                    mine = h.word(i, PARENT) == (GARBAGE if kind == "dead" else UNREACHED) and h.kind(i) not in (IMAGE, NOTES)
                    if mine and name(i) in wanted:
                        found.setdefault(name(i), []).append(h.word(i, AT))
                # those no earlier heap had, all over where they are: blocks of one size have several makers
                for what, ats in found.items():
                    fresh = [at for at in ats if at not in there] or ats
                    asked |= {at: (kind, what) for at in fresh[:: max(1, len(fresh) // 24)][:24]}
            votes: dict[tuple[str, object], Counter] = {}
            for at, (who, how) in subject.makers(list(asked)).items():
                if who and how != "TOOK":
                    votes.setdefault(asked[at], Counter())[who] += 1
            for (kind, what), n in votes.items():
                all_ = n.total()
                getattr(self, kind)[what] = "; ".join(f"{who} ({k} of {all_} asked of)" if len(n) > 1 else who for who, k in n.most_common(3))
            if kept:
                runs = without(gaps(h), before)
                all_ = sorted(zip(subject.own(runs), runs), reverse=True)
                own = all_[:40]
                # a long run of free pages was many blocks: some of it stands for the rest
                parts = {at + k * size // 4 + 64: n / 4 for n, (at, size) in own if n for k in range(4)}
                # by the function that asked, whoever called it
                sites, ways = Counter(), {}
                for at, (who, freed) in subject.makers(list(parts), runtime=True).items():
                    if who:
                        ways.setdefault(who.split(" < ")[0], (who, freed))
                        sites[ways[who.split(" < ")[0]]] += parts[at]
                self.kept, self.kept_all = sites.most_common(5), sum(n for n, _ in all_)
        finally:
            subject.stop()
            for old in subject.folder.glob("makers.*"):
                old.unlink()


def look(what: str, edits: int, warm: int, compiler: Path, live: Path, short: bool = False, **how) -> Report:
    """Runs of the same edits: one only read, for how it grows, one whose heap is written, for what of, and, when there is what no type says
    the maker of, a third whose allocations are noted; not if SHORT, which says what --check says and no more. HOW: how the program is made (subject.named)."""
    LAST.mkdir(parents=True, exist_ok=True)
    started = time.monotonic()
    with tempfile.TemporaryDirectory(prefix="memory-") as made:
        work = Path(made).resolve() / "work"
        work.mkdir()
        live, of_live = as_it_is(live, work.parent / "live")
        program = named(live, what, **how)
        subject = Subject(compiler, live, work, program)
        subject.build()
        subject.rounds()
        cycle = len(program.edits)
        warm, edits = -(-warm // cycle) * cycle, max(3 * cycle, -(-edits // cycle) * cycle)
        built = time.monotonic()
        runs, idle = [], None
        for heaps in (False, True):
            try:
                subject.start()
                if heaps and not short:
                    idle = before_any(subject)
                runs.append(sent(subject, warm, edits, heaps))
            finally:
                subject.stop()
        for old in LAST.glob("*.*"):
            old.unlink()
        for f in subject.folder.iterdir():
            if f.is_file():
                shutil.move(str(f), LAST / f.name)
        (plain, _), (run, took) = runs
        edited = time.monotonic()
        report = Report(plain, run, LAST, heaps_at(warm, edits, cycle), NAMES, cycle)
        (LAST / "run.json").write_text(json.dumps({"plain": plain, "run": run, "at": report.at, "edits": [code for _, code in program.edits], "live": of_live}))
        report.live = of_live
        if short:
            return report
        read = time.monotonic()
        before = Heap(LAST, "idle")
        sizes = [before.word(i, BYTES) for i, n in idle[1] if n >= KB * KB and before.word(i, PARENT) == UNREACHED]
        if abs(report.mean(report.lines["lost"])) >= 0.5 * KB:
            sizes += [size for size, more in sorted(report.between.lost().items(), key=lambda r: -r[0] * r[1])[:6] if more > 0]
        dead = [t for t, (n, _) in report.between.dead.items() if n > 0]
        kept = report.mean(report.lines["malloc kept"]) >= max(4 * KB, 0.05 * report.growth)
        report.makers = Makers(subject, sizes, dead, kept, warm, edits) if sizes or dead or kept else None
    report.idle = idle_page(idle[0], before, dict(idle[1]), report.makers.lost if report.makers else {})
    report.title = (f"{program.what.upper()}, {edits} edits after {warm} to warm up. live {of_live}, coil {commit(ROOT)}")
    report.times = (f"The tool: {built - started:.0f} s to build the program, {edited - built:.0f} s to run it twice, {read - edited:.0f} s to read its heaps"
                    + (f", {time.monotonic() - read:.0f} s to run it once more for who made what has no type" if report.makers else "")
                    + f".\nWhat it keeps is in a copy of the process, which writes a heap in {sum(took) / len(took):.1f} s and is gone; the run whose "
                    f"heaps were written grew {report.disturbed / KB:+.1f} KB an edit more than the one that was not.")
    return report


def why(wanted: str) -> str:
    """What the last run's heaps say of WANTED."""
    said = LAST / "run.json"
    if not said.exists():
        raise Refused("nothing was looked at yet: first `dev.py memory` of a kind of edit, and then why of what its page names")
    last = json.loads(said.read_text())
    report = Report(last["plain"], last["run"], LAST, last["at"], NAMES, len(last["edits"]))
    return Why(report.between, last["run"], last["edits"]).page(wanted)


def run(args) -> int:
    compiler = Path(args.compiler).expanduser()
    compiler = compiler if compiler.is_absolute() else ROOT / compiler
    try:
        if args.what[0] == "why":
            if len(args.what) < 2:
                raise Refused("why what? A place the page names, such as Session.generations, or a type")
            print(why(" ".join(args.what[1:])))
            return 0
        if not compiler.is_file():
            raise Refused(f"no compiler at {compiler}: build one with `python3 scripts/dev.py build candidate`, or say which with --compiler")
        # one at a time in a checkout: each replaces the last one's heaps
        LAST.mkdir(parents=True, exist_ok=True)
        alone = open(LAST / "lock", "w")
        try:
            fcntl.flock(alone, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Refused(f"another `dev.py memory` is running in {ROOT}") from None
        live = Path(args.live).expanduser()
        if not (live / "tests" / "running" / "soak.py").is_file():
            raise Refused(f"no checkout of live at {live}: say where with --live")
        how = {"written": args.written, "steps": args.steps, "exports": not args.no_exports}
        if args.check:
            soak, failed = module(live / "tests" / "running" / "soak.py"), 0
            for what in args.what:
                report = look(what, args.edits, args.warm, compiler, live, short=True, **how)
                ok, said = report.verdict(what, budget(what, soak))
                print(f"{said} [live {report.live}]", flush=True)
                if report.early():
                    print(report.early().format(what), flush=True)
                failed += not ok
            return 1 if failed else 0
        for what in args.what:
            report = look(what, args.edits, args.warm, compiler, live, **how)
            print(report.page(report.title) + "\n\n" + report.times, flush=True)
        return 0
    except Refused as no:
        print(f"memory: {no}", file=sys.stderr)
        return 2
