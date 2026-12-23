#!/usr/bin/env python3
"""The first SIGINT or SIGTERM ends a tier: its running steps and what they started,
in sessions of their own too, no step after them, exit status 130, and no temporary
directory left. With one step at a time and with several, and through a process that
only forwards the signal, as dev.py does."""
from pathlib import Path
import os
import signal
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import interrupt  # noqa: E402

# A step: it writes its pid and those of two children, one in a session of its own and
# deaf to SIGTERM, and would run for five minutes.
STEP = """
import os, signal, subprocess, sys, time
plain = subprocess.Popen(["sleep", "300"])
apart = subprocess.Popen([sys.executable, "-c", "import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); print(flush=True); time.sleep(300)"],
                         start_new_session=True, stdout=subprocess.PIPE)
apart.stdout.readline()
path = os.path.join(sys.argv[1], sys.argv[2])
open(path + ".part", "w").write(f"{os.getpid()} {plain.pid} {apart.pid}")
os.rename(path + ".part", path)
time.sleep(300)
"""
TIER = """
import sys
sys.path.insert(0, sys.argv[1])
import harness
steps = [harness.Step(f"step/{n}", [sys.executable, "-c", sys.argv[2], sys.argv[3], f"started-{n}"]) for n in range(6)]
raise SystemExit(harness.run_tier("interrupted", steps, sys.executable, target_seconds=None, memory_gb=9,
                                  hang_seconds=600, refuse_whole_compiler=False, jobs=int(sys.argv[4])))
"""
FORWARD = """
import sys
sys.path.insert(0, sys.argv[1])
import interrupt
raise SystemExit(interrupt.run_forwarding([sys.executable, "-c", *sys.argv[2:]]))
"""


def check(number: signal.Signals, jobs: int, forwarded: bool) -> None:
    what = f"{number.name}, {jobs} at a time{', forwarded' if forwarded else ''}"
    with tempfile.TemporaryDirectory(prefix="interrupt-test-") as raw:
        started, scratch = Path(raw) / "started", Path(raw) / "scratch"
        started.mkdir()
        scratch.mkdir()
        tier = [TIER, str(HERE), STEP, str(started), str(jobs)]
        command = [sys.executable, "-c", *([FORWARD, str(HERE)] if forwarded else []), *tier]
        run = subprocess.Popen(command, env={**os.environ, "TMPDIR": str(scratch)}, start_new_session=True,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        pids: list[int] = []
        try:
            until = time.monotonic() + 60
            while len(list(started.glob("started-?"))) < jobs:
                assert time.monotonic() < until and run.poll() is None, f"{what}: the steps did not start"
                time.sleep(0.02)
            pids = [int(pid) for path in started.glob("started-?") for pid in path.read_text().split()]
            run.send_signal(number)
            output, _ = run.communicate(timeout=30)
            assert run.returncode == 130, f"{what}: exit status {run.returncode}\n{output}"
            assert "INTERRUPTED" in output and "FAIL" not in output, f"{what}: said\n{output}"
            assert len(list(started.iterdir())) == jobs, f"{what}: a step was started afterwards"
            left = [pid for pid in pids if interrupt.alive(pid)]
            until = time.monotonic() + 5
            while left and time.monotonic() < until:   # killed, and not yet reaped by init
                time.sleep(0.02)
                left = [pid for pid in left if interrupt.alive(pid)]
            assert not left, f"{what}: still running: {left}"
            assert not list(scratch.iterdir()), f"{what}: left {list(scratch.iterdir())}"
        finally:
            for pid in [*pids, run.pid]:
                try:
                    os.kill(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
    print(f"ok   {what}")


# A tier leaves alone a signal that was ignored when it began, and one begun in the background of a
# shell script has SIGINT ignored: here they are to be as usual, whatever this test was begun by.
signal.signal(signal.SIGINT, signal.default_int_handler)
signal.signal(signal.SIGTERM, signal.SIG_DFL)
for each in (signal.SIGINT, signal.SIGTERM):
    check(each, 2, False)
    check(each, 1, False)
    check(each, 2, True)
