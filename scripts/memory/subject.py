"""The program whose memory is looked at: live's own (its soak test's), built with the compiler in question, edited over its
nREPL, and asked for readings and heaps through the two pipes loom.memory answers at."""
from __future__ import annotations

import importlib.util
import bisect
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

import guard

LIVE = Path.home() / "Documents" / "Code" / "projects" / "live-coil-2"


# the most a program looked at may take: one that runs away is stopped, and takes the machine's memory with it if it is not
LIMIT_MB = 4096
SILENCE = 15
# the longest a heap has taken to write, on a machine with a load of 100, is some 10 s
ANSWER = 180


def footprint(pid: int) -> int:
    """What process PID takes of memory (guard.py)."""
    taken = guard.footprint(pid)
    if taken is None:
        raise Refused(f"the system does not say what process {pid} takes of memory")
    return taken


class Refused(Exception):
    """What could not be done, in words for who asked for it."""


def module(path: Path):
    """live's own test module at PATH, as its tests load it (from beside it)."""
    sys.path.insert(0, str(path.parent))
    try:
        argv, sys.argv = sys.argv, [str(path)]
        spec = importlib.util.spec_from_file_location(f"live_{path.stem}", path)
        made = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(made)
        return made
    finally:
        sys.argv = argv
        sys.path.remove(str(path.parent))


def named_coil(compiler: Path) -> Path:
    """COMPILER by the name `coil`: itself, or a link to it in a folder beside it, where its library is found as from its own."""
    if compiler.name == "coil":
        return compiler
    folder = compiler.parent / f"{compiler.name}-as-coil"
    folder.mkdir(exist_ok=True)
    for ending in ("", ".toolchain"):
        link, to = folder / f"coil{ending}", compiler.with_name(compiler.name + ending)
        link.unlink(missing_ok=True)
        if to.exists():                                 # one built by itself has no stamp beside it
            link.symlink_to(to)
    return folder / "coil"


NOT_MAKERS = (r"_?(malloc|realloc|calloc|free)|_?xzm_|VM_ALLOC|stack_logging|find_zone|mmap|mach_vm|\?\?\?|start$|_pthread|thread_start|"
              r"(inherent\$)?coil\.(alloc|arraylist|hashmap|collection|core|io|str)\.|.*\$destructor")
THE_RUNTIME = r"loom\.(region|rt|blocks)\."


class Soak:
    """The program live's soak test edits: a struct in a global and ten thousand in a list, a trait object of a struct of its own, a function."""
    TOTAL = ("(total)", str(sum(range(10000)) + 3))
    # each kind of edit: what it is, its two versions, which take turns, and what of the program must be as it was after them
    KINDS = {
        "eval": ("an expression evaluated", lambda s: ["(- (total) 1)", "(+ (total) 1)"], TOTAL),
        "function": ("a function defined again", lambda s: ["(defn f [] (-> i64) 1)", "(defn f [] (-> i64) 2)"], TOTAL),
        "relayout": ("a struct laid out anew, under a global and a list of 10000", lambda s: s.POINT, TOTAL),
        "trait-object": ("a trait object's struct laid out anew", lambda s: s.DOG, ("(heard)", "3")),
    }

    def __init__(self, live: Path, kind: str):
        soak = module(live / "tests" / "running" / "soak.py")
        self.kind = kind
        self.what, versions, still = self.KINDS[kind]
        # the program is built with the first of them: the first edit is to the other
        a, b = versions(soak)
        self.edits = [("app", b), ("app", a)]
        self.ways = [self.edits]
        self.before = []
        self.first, self.still = [("(fill)", "0")], [still]
        self.files = {"app.coil": soak.APP}
        self.entry = "app.coil"


EDITS = Path(__file__).resolve().parent / "edits.scn"


def without_exports(source: str) -> str:
    """SOURCE without its module's list of what it exports, so that it exports all it has."""
    at = source.find("(export ")
    if at < 0:
        return source
    depth, i = 0, at
    while True:
        if source[i] == ";":
            i = source.index("\n", i)
        depth += (source[i] == "(") - (source[i] == ")")
        i += 1
        if depth == 0:
            return source[:at] + source[i:]


def named(live: Path, what: str, written: bool = False, steps: int | None = None, exports: bool = True):
    """The program and edits WHAT says: one of soak's, live's game, one of those here, or a scenario. WRITTEN: in the session, and not with the
    build, which a soak's program, whose `main` runs it, cannot be, and the game always is."""
    if what == "game":
        return Game(live, steps, exports)
    if steps is not None or not exports:
        raise Refused(f"--steps and --no-exports are game's, and {what} has none")
    if what in Soak.KINDS:
        if written:
            raise Refused(f"{what} is made in a program that is built: --written is for game, for those of edits.scn and for scenarios")
        return Soak(live, what)
    here = f"scenario {what}:" in EDITS.read_text()
    return Scenario(live, f"{EDITS.name}:{what}" if here else what, written)


class Game:
    """live's game (live/game), written while it runs, as a person writes one: it starts empty, every step of it that edits it or does
    something in it is sent, the first STEPS files of them, and then a
    struct of its own is laid out anew, back and forth. What a program is built with is the loaded state's, which no count sees; what is written
    in the session is counted, and may be held by what is made later. It is drawn on nothing: the canvas here has the functions of the game's. EXPORTS false: each module exports
    all it has, for a live that refuses to lay a struct out anew beside a module that says what it exports."""
    # it exports what the real one does: a module without a list exports all it has until an edit gives it one
    CANVAS = "(module game.canvas)\n(import \"live\")\n(export clear circle ring bar show rest width height)\n(defn width [] (-> i64) 800)\n(defn height [] (-> i64) 600)\n" + "".join(
        f"(defn {name} [{' '.join(f'({p} i64)' for p in params)}] (-> i64) 0)\n" for name, params in (
            ("clear", ""), ("circle", "xyrh"), ("ring", "xyrh"), ("bar", "xywhc"), ("show", ""), ("rest", "")))
    ENTRY = """(module serve)
(import "live")
(import "live.nrepl")
(import "coil.io" :use *)
(import "coil.time" :as time)
(import "game.play" :as play)
(defn* main [] (-> i64)
  (println "{}" (live/start-nrepl! "127.0.0.1" 0))
  (loop (match (time/Duration::millis 20) (Ok [d] (match (time/sleep d) (Ok [_] 0) (Err [_] 0))) (Err [_] 0)))
  (play/on-key 0 0))
"""
    PROBE = ["(defstruct Probe [(x i64) (y i64)])", "(defstruct Probe [(x i64) (y i64) (z i64 :default 7)])"]

    @staticmethod
    def stubs(body: str) -> str:
        """What an edit of the real canvas, BODY, gives the rest of the game: its exports, each function of them one that draws nothing."""
        said = re.search(r"\(export ([^)]*)\)", body)
        names = said[1].split() if said else []
        heads = {m[1]: m[2] for m in re.finditer(r"^\(defn\*? (\S+) (\[[^\]]*\]) \(-> i64\)", body, re.M)}
        made = [f"(defn {name} {params} (-> i64) 0)" for name, params in heads.items() if not said or name in names]
        return "\n".join(([said[0]] if said else []) + made) if made else ""

    def __init__(self, live: Path, upto: int | None, exports: bool):
        steps = sorted((live / "game" / "steps").glob("*.scn"))
        if not steps:
            raise Refused(f"this live has no game/steps: {live}")
        steps = steps[:upto]
        play = module(live / "game" / "play.py")
        self.kind, self.what = "scenario", (f"live's game, {len(steps)} steps of it written in the session{'' if exports else ', all exported'}, "
                                         "and a struct of it laid out anew")
        self.files = {"serve.coil": self.ENTRY, "game/canvas.coil": self.CANVAS if exports else without_exports(self.CANVAS), "game/play.coil": (live / "game/src/game/play.coil").read_text()}
        self.entry = "serve.coil"
        sent = (lambda text: text) if exports else without_exports
        self.before = []
        for path in steps:
            for _, said, lines in play.steps_of(path):
                if said == "edit":
                    module_, body = play.module_and_body(sent("\n".join(lines) + "\n"))
                    if module_ == "game.canvas":
                        body = self.stubs(body)                 # what it draws with is not here
                    if body:
                        self.before.append((module_, body))
                elif said.startswith("do "):
                    self.before.append(("game.play", said[3:]))          # what is made so may be what a later edit is of
        self.before.append(("game.play", f'(import "coil.var" :use [Var var-static])\n{self.PROBE[0]}\n(def probe (var-static Probe (Probe :x 3 :y 4)))'))
        self.edits = [("game.play", self.PROBE[1]), ("game.play", self.PROBE[0])]
        self.ways, self.first, self.still = [self.edits], [], []


class Scenario:
    """One of live's scenarios (tests/running/run.py says its format): its first edit is the program, and those after it, which it accepts, are
    made over and over. After each round the program is what it was after the one before. Where there is one alone, or the program does not
    take them twice, its own source is sent after them, which takes it back (Subject.rounds): that is much more than a person sends, and leaves
    more."""

    def __init__(self, live: Path, name: str, written: bool = False):
        running = live / "tests" / "running"
        path, _, wanted = name.partition(":")
        path = next((p for p in (Path(path), EDITS.parent / path, live / path, live / "tests" / "scenarios" / path, running / "scenarios" / path) if p.is_file()), None)
        if path is None:
            raise Refused(f"no scenarios at {name}: a file, or one of live's, and :NAME for one that is not the first of it")
        run = module(running / "run.py")
        for said, steps in run.scenarios(path):
            edits = [n for n, s in enumerate(steps) if s[1] == "edit"]
            if (not wanted or said.split(":")[0] == wanted) and len(edits) > 1:
                break
        else:
            raise Refused(f"{path} has no scenario {wanted or 'with an edit after its program'}")
        text = lambda n: "\n".join(steps[n][2]) + "\n"
        asked = lambda ns: [tuple(x.strip() for x in steps[n][1].removeprefix("expect").rsplit("=", 1)) for n in ns if steps[n][1].startswith("expect ")]
        self.kind, self.what = "scenario", f"{path.name}: {said.split(':')[0]}"
        later = [run.module_and_body(text(n)) for n in edits[1:]]
        self.ways = [later + [run.module_and_body(text(edits[0]))], later]
        if len(later) > 1:
            self.ways.reverse()
        self.edits = self.ways[0]
        self.first = asked(range(edits[0], edits[1]))
        self.still = []
        # written in the session: built empty, as run.py builds one that has no first edit, and sent
        self.before = [run.module_and_body(text(edits[0]))] if written else []
        self.what += ", written in the session" if written else ""
        self.files = {"app.coil": '(module app) (import "live")\n' if written else text(edits[0]), "serve.coil": (running / "serve.coil").read_text()}
        self.files |= {f"{s[1][7:].strip()}.coil": "\n".join(s[2]) + "\n" for s in steps if s[1].startswith("module ")}
        self.entry = "serve.coil"


class Subject:
    """A live program running. `edit` sends it one, `reading` and `heap` ask of its memory."""

    def __init__(self, compiler: Path, live: Path, work: Path, program):
        self.live, self.work, self.program = live, work, program
        self.nrepl = module(live / "tests" / "running" / "nrepl.py")
        # a live program finds the compiler it was built with as `coil` on PATH
        self.compiler = named_coil(compiler.resolve())
        config = shutil.which("llvm-config")
        path = ([str(Path(config).parent)] if config else []) + ["/usr/bin", "/bin", "/usr/sbin"]
        # no more of the environment than a build needs: what runs is the same whoever runs it, and has none of their secrets
        self.env = {"HOME": str(Path.home()), "PATH": ":".join([str(self.compiler.parent)] + path), "TMPDIR": tempfile.gettempdir(),
                    "COIL_NAMESPACE_ROOTS": f"{live / 'src'}:{work}"}
        self.process = None
        self.client = None

    def build(self) -> None:
        for name, text in self.program.files.items():
            (self.work / name).parent.mkdir(parents=True, exist_ok=True)
            (self.work / name).write_text(text)
        done = subprocess.run([str(self.compiler), "build", self.program.entry, "-o", "app", "--emit-state", "app.state"],
                              cwd=self.work, env=self.env, capture_output=True, text=True)
        if done.returncode != 0:
            raise Refused(f"the program does not build with {self.compiler}:\n{done.stdout}{done.stderr}")

    def start(self, more: dict[str, str] | None = None) -> None:
        self.folder = self.work / "asked"
        self.folder.mkdir(exist_ok=True)
        for pipe in ("ask", "answer"):
            if not (self.folder / pipe).exists():
                os.mkfifo(self.folder / pipe)
        env = dict(self.env, LOOM_MEMORY=str(self.folder), **(more or {}))
        self.why_stopped, self.edits_sent = "", 0
        port = self.work / ".nrepl-port"
        port.unlink(missing_ok=True)
        self.said = open(self.work / "said", "w")
        self.process = subprocess.Popen([str(self.work / "app")], cwd=self.work, env=env, stdin=subprocess.PIPE, stdout=self.said, stderr=self.said)
        self.guard = subprocess.Popen([sys.executable, str(Path(guard.__file__)), str(self.process.pid), str(LIMIT_MB)],
                                      stdout=subprocess.PIPE, text=True)
        self.looked = time.monotonic()
        threading.Thread(target=self.hear, args=(self.process, self.guard), daemon=True).start()
        threading.Thread(target=self.heard, args=(self.process,), daemon=True).start()
        for _ in range(1200):
            if port.exists() and port.read_text().strip():
                break
            if self.process.poll() is not None:
                raise Refused(f"the program ended as it started ({self.process.returncode}): {(self.work / 'said').read_text()[-2000:]}")
            time.sleep(0.05)
        else:
            raise Refused("the program did not start serving in 60 s")
        self.client = self.nrepl.Client(int(port.read_text().strip()), timeout=300)
        for ns, code in self.program.before:
            self.evaluate(code, ns=ns)
        for code, want in self.program.first or [("(+ 1 1)", "2")]:
            self.evaluate(code, want)

    def hear(self, process: subprocess.Popen, guarding: subprocess.Popen) -> None:
        """What the guard says: each time it looked, and why it stopped PROCESS if it did. A guard that ends before it does leaves none."""
        for line in guarding.stdout:
            self.looked = time.monotonic()
            if line.strip() != "looked":
                self.why_stopped = f"{line.strip()}, in edit {self.edits_sent}"
        guarding.wait()
        time.sleep(0.5)
        if process.poll() is None:
            self.why_stopped = self.why_stopped or "what watches the program's memory ended, so it was stopped"
            process.kill()

    def heard(self, process: subprocess.Popen) -> None:
        """PROCESS stopped when nothing was heard of what it takes for SILENCE seconds: asking may be what hangs."""
        while process.poll() is None:
            if time.monotonic() - self.looked > SILENCE:
                self.why_stopped = f"nothing said for {SILENCE} s what the program takes of memory, so it was stopped, in edit {self.edits_sent}"
                process.kill()
                self.guard.kill()
                return
            time.sleep(0.5)

    def rounds(self) -> None:
        """Which of the program's ways of going round it accepts, twice over: edits that are for a change once made are refused the next time."""
        if len(self.program.ways) == 1:
            return
        for way in self.program.ways:
            self.program.edits = way
            try:
                self.start()
                for i in range(2 * len(way)):
                    self.edit(i)
                return
            except Refused as no:
                why = no
            finally:
                self.stop()
        raise Refused(f"{self.program.what}: its edits cannot be made over and over, so what one leaves behind cannot be told from what it changes. {why}")

    def edit(self, i: int) -> None:
        """The edit numbered I, from 0, of those that take turns."""
        ns, code = self.program.edits[i % len(self.program.edits)]
        self.edits_sent = i + 1
        self.evaluate(code, ns=ns)

    def evaluate(self, code: str, want: str | None = None, ns: str = "app") -> str:
        try:
            reply = self.client.eval(code, ns=ns)
        except (OSError, TimeoutError) as gone:
            # it was stopped just before it is said why
            for _ in range(20):
                if self.why_stopped:
                    break
                time.sleep(0.1)
            raise Refused(self.why_stopped or f"the program did not answer, in edit {self.edits_sent} ({gone!r}): {' '.join(code.split())[:200]}") from None
        if "eval-error" in reply.get("status", []):
            raise Refused(f"the program refused an edit of {ns}:\n  {code}\n  {reply.get('err', '')}")
        if want is not None and reply.get("value") != want:
            raise Refused(f"{code} is {reply.get('value')!r} in the program, and should be {want!r}")
        return reply.get("value", "")

    def ask(self, what: str) -> str:
        if self.process.poll() is not None:
            raise Refused(self.why_stopped or f"the program ended ({self.process.returncode}): {(self.work / 'said').read_text()[-2000:]}")
        # opening the pipe waits for the thread that answers, which a compiler without loom.memory has not
        for _ in range(200):
            try:
                pipe = os.open(self.folder / "ask", os.O_WRONLY | os.O_NONBLOCK)
                break
            except OSError:
                time.sleep(0.05)
        else:
            raise Refused(f"the program does not answer: {self.compiler} was built from sources without loom.memory, or no session was made")
        os.write(pipe, what.encode() + b"\n")
        os.close(pipe)
        # a line too, and looked for and not waited for: neither side is to hang on the other
        answer, said, until = os.open(self.folder / "answer", os.O_RDONLY | os.O_NONBLOCK), b"", time.monotonic() + ANSWER
        try:
            while not said.endswith(b"\n"):
                try:
                    more = os.read(answer, 1 << 20)
                except BlockingIOError:
                    more = b""
                said += more
                if not more:
                    if self.process.poll() is not None:
                        raise Refused(self.why_stopped or f"the program ended ({self.process.returncode}) as it was asked for a {what.split()[0]}")
                    if time.monotonic() > until:
                        raise Refused(f"the program did not answer in {ANSWER} s when it was asked for: {what[:60]}")
                    time.sleep(0.002)
        finally:
            os.close(answer)
        return said.decode().strip()

    def reading(self) -> dict[str, int]:
        words = self.ask("reading").split()
        said = {words[i]: int(words[i + 1]) for i in range(0, len(words) - 1, 2)}
        said["footprint"] = footprint(self.process.pid)
        return said

    def heap(self, name: str) -> float:
        """The heap written as NAME in the folder; how many seconds it took."""
        started = time.monotonic()
        said = self.ask(name)
        if said != "written":
            raise Refused(f"the heap was not written: {said}; {(self.work / 'said').read_text()[-2000:]}")
        return time.monotonic() - started

    def own(self, blocks: list[tuple[int, int]]) -> list[int]:
        """How much of each of BLOCKS, an address and a size, is in pages the process wrote in and has."""
        out = []
        for k in range(0, len(blocks), 50):
            out += [int(n) for n in self.ask("own " + " ".join(f"{at} {size}" for at, size in blocks[k:k + 50])).split()]
        return out

    def makers(self, addresses: list[int], runtime: bool = False) -> dict[int, tuple[str, str]]:
        """Who had the block at or around each of ADDRESSES last, and who freed it, "" if no one did: functions only, of a process started with
        MallocStackLogging=full, which notes every one. Where a block that is gone is not known by an address within it, who had malloc take the
        pages from the system, "TOOK" for who freed it. Not the library and the runtime's allocator, unless RUNTIME, but who asked them."""
        skip = re.compile(NOT_MAKERS + ("" if runtime else "|" + THE_RUNTIME))
        out = {}
        for k in range(0, len(addresses), 40):
            some = addresses[k:k + 40]
            said = subprocess.run(["malloc_history", str(self.process.pid), *map(hex, some)], capture_output=True, text=True, timeout=900).stdout
            for line in said.splitlines():
                m = re.match(r"(VM_ALLOC|ALLOC|FREE) +(0x[0-9a-f]+)-(0x[0-9a-f]+)", line)
                if not m or " | " not in line:
                    continue
                frames = [self.jit_name(f) or re.sub(r"^.*0x[0-9a-f]+ \([^)]*\) ", "", f.strip()).split("  ")[0] for f in line.split(" | ")]
                # when the runtime is all there is, it is who asked
                # JIT code is named as the library's and the runtime's are, for what is skipped
                bare = lambda f: f.removeprefix("jit ")
                asked = [f for f in frames if f and not skip.match(bare(f))] or [f for f in frames if f and not re.match(NOT_MAKERS, bare(f))] or frames
                who = " < ".join(reversed(asked[-3:]))
                lo, hi = int(m[2], 16), int(m[3], 16)
                for at in some:
                    if lo <= at <= hi and who:
                        had = out.get(at, ("", "TOOK"))
                        if m[1] == "ALLOC":
                            out[at] = (who, "")
                        elif m[1] == "VM_ALLOC":
                            out[at] = (who, "TOOK") if had[1] == "TOOK" else had
                        else:
                            out[at] = (had[0], who)
        return out

    def jit_name(self, frame: str) -> str:
        """The symbol of the JIT code at FRAME's address, if it is code the process loaded (it was started with COIL_PERF_MAP, and the JIT
        wrote each function it loaded to /tmp/perf-<pid>.map: declarative/rt/jit.coil), as "jit NAME"; else "". Macros' and the program's
        code have no other name malloc_history knows."""
        if "???" not in frame:
            return ""
        found = re.findall(r"0x[0-9a-f]+", frame)
        if not found:
            return ""
        at = int(found[0], 16)
        path = Path(f"/tmp/perf-{self.process.pid}.map")
        if not path.exists():
            return ""
        size = path.stat().st_size
        if getattr(self, "perf_read", -1) != size:
            spans = []
            for line in path.read_text(errors="replace").splitlines():
                parts = line.split(" ", 2)
                if len(parts) == 3:
                    spans.append((int(parts[0], 16), int(parts[1], 16), parts[2]))
            spans.sort(key=lambda x: x[0])
            self.perf_spans, self.perf_starts, self.perf_read = spans, [x[0] for x in spans], size
        # the function that starts last at or before AT and reaches past it; of two at one start (code loaded again where code was let
        # go), the later line, which sort keeps after the other
        i = bisect.bisect_right(self.perf_starts, at) - 1
        for j in range(i, max(i - 64, -1), -1):
            start, length, name = self.perf_spans[j]
            if at < start + length:
                return f"jit {name}"
        return ""

    def stop(self) -> None:
        if self.client is not None:
            self.client.close()
        if self.process is not None:
            self.process.kill()
            self.process.wait()
            self.said.close()
            shutil.copy(self.work / "said", Path(tempfile.gettempdir()) / f"names-said-{self.process.pid}.txt")
