#!/usr/bin/env python3
"""guard.py stops a program that takes too much memory, and one it cannot be told of: no program of Coil's, and none of them takes 400 MB.

    scripts/memory/guard_test.py"""
from __future__ import annotations

import subprocess
import sys
import threading
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import guard  # noqa: E402
import subject  # noqa: E402

GROWS = "import time\nb = bytearray()\nwhile len(b) < 300_000_000:\n    b += b'x' * 5_000_000\n    time.sleep(0.02)\ntime.sleep(60)"
SITS = "import time; time.sleep(60)"
GUARD = str(Path(guard.__file__))
failed = []


def check(what: str, ok: bool, said="") -> None:
    print(("ok   " if ok else "FAIL ") + what + ("" if ok else f": {said}"))
    if not ok:
        failed.append(what)


def python(code: str) -> subprocess.Popen:
    return subprocess.Popen([sys.executable, "-c", code])


def ended(p: subprocess.Popen, seconds: float = 20) -> bool:
    try:
        p.wait(seconds)
        return p.returncode < 0
    except subprocess.TimeoutExpired:
        p.kill()
        p.wait()
        return False


# over its limit
p = python(GROWS)
said = subprocess.run([sys.executable, GUARD, str(p.pid), "100"], capture_output=True, text=True, timeout=60).stdout.splitlines()
check("a program over its limit is stopped, and it is said", ended(p) and said and "over the limit of 100" in said[-1], said[-1:])

# under it, and ended by itself: nothing is said
p = python("import time; time.sleep(1.5)")
reaps = threading.Thread(target=p.wait)
reaps.start()
said = subprocess.run([sys.executable, GUARD, str(p.pid), "100"], capture_output=True, text=True, timeout=60).stdout.splitlines()
check("one that ends by itself is let be", p.returncode == 0 and said and set(said) == {"looked"}, (p.returncode, said[-1:]))

# the system does not say, though it runs
p = python(SITS)
why = guard.guard(p.pid, 100, read=lambda pid: None, say=lambda line: None)
check("one the system does not say the memory of is stopped", ended(p, 5) and "does not say" in why, why)

# who started it has gone
middle = subprocess.Popen([sys.executable, "-c", f"""import subprocess, sys, time
p = subprocess.Popen([sys.executable, "-c", {SITS!r}], stdout=subprocess.DEVNULL)
g = subprocess.Popen([sys.executable, {GUARD!r}, str(p.pid), "100"], stdout=subprocess.DEVNULL)
print(p.pid, flush=True)
time.sleep(1)"""], stdout=subprocess.PIPE, text=True)
left = int(middle.stdout.readline())
middle.wait()
for _ in range(40):
    if not guard.running(left):
        break
    time.sleep(0.25)
check("one whose tool has gone is stopped", not guard.running(left))


# asking is what hangs: a guard that says nothing, and one that ends
def watched(guarding: str):
    s = subject.Subject.__new__(subject.Subject)
    s.why_stopped, s.edits_sent = "", 3
    s.process = python(SITS)
    s.guard = subprocess.Popen([sys.executable, "-c", guarding], stdout=subprocess.PIPE, text=True)
    s.looked = time.monotonic()
    threading.Thread(target=s.hear, args=(s.process, s.guard), daemon=True).start()
    threading.Thread(target=s.heard, args=(s.process,), daemon=True).start()
    return s


subject.SILENCE = 2
s = watched(SITS)
check("one nothing is heard of is stopped", ended(s.process) and "nothing said" in s.why_stopped, s.why_stopped)
subject.SILENCE = 60
s = watched("pass")
check("one whose guard ended is stopped", ended(s.process) and "what watches" in s.why_stopped, s.why_stopped)

print(f"{6 - len(failed)} passed, {len(failed)} failed")
sys.exit(1 if failed else 0)
