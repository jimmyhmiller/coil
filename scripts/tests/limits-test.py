#!/usr/bin/env python3
"""A command that spins and one that waits for ever are ended, with what they started;
one that is only slow is not, and its output, input and status are as they were."""
from pathlib import Path
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
import interrupt  # noqa: E402
import limits  # noqa: E402

limits.POLL = 0.2
PY = sys.executable
CHILD = "import subprocess, sys; p = subprocess.Popen([sys.executable, '-c', {!r}]); print(p.pid, flush=True); p.wait()"


def hung(code: str, said: str, **bounds) -> None:
    try:
        limits.run([PY, "-c", CHILD.format(code)], **bounds)
    except limits.Hung as e:
        text = str(e)
        assert said in text, text
        pid = int(text.splitlines()[-1])
        until = time.monotonic() + 10
        while interrupt.alive(pid) and time.monotonic() < until:
            time.sleep(0.05)
        assert not interrupt.alive(pid), f"{pid} was left running"
        return
    raise AssertionError(f"not ended: {code}")


assert limits.seconds("1-02:03:04") == 93784 and limits.seconds("12:03.50") == 723.5
hung("while True: pass", "over its limit", cpu=2, idle=60)
hung("import time; time.sleep(600)", "in the last", cpu=60, idle=3)
slow = limits.run([PY, "-c", "import sys, time; time.sleep(3); print(sys.stdin.read()); sys.exit(7)"],
                  cpu=2, idle=60, input="given")
assert (slow.returncode, slow.stdout) == (7, "given\n"), slow
print("ok limits")
