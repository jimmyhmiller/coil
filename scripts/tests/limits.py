"""Ending a command that hangs, and not one that a busy machine runs slowly.

What is limited is processor time, of the command and all it started: `cpu` seconds in
all, for what never ends, and at least IDLE_CPU seconds in every `idle` seconds that
pass, for what waits for something that never comes.
"""
from __future__ import annotations

import subprocess
import time

import interrupt

IDLE_CPU = 2.0
POLL = 2.0


class Hung(Exception):
    pass


def seconds(text: str) -> float:
    """What ps says as TIME: [DD-]HH:MM:SS on Linux, MMM:SS.CC on macOS."""
    days, _, clock = text.rpartition("-")
    total = 0.0
    for part in clock.split(":"):
        total = total * 60 + float(part)
    return total + 86400 * int(days or 0)


def sample(root: int, used: dict[int, float]) -> float:
    """The processor time so far of ROOT and what is under it. USED holds the most seen
    of each process, so that one that has ended still counts."""
    pids = set(interrupt.tree(root))
    table = subprocess.run(["ps", "-axo", "pid=,time="], capture_output=True, text=True).stdout
    for line in table.splitlines():
        pid, spent = line.split()
        if int(pid) in pids:
            used[int(pid)] = max(used.get(int(pid), 0.0), seconds(spent))
    return sum(used.values())


def run(command, *, cpu: float, idle: float = 300, input: str | None = None, **options) -> subprocess.CompletedProcess:
    """As subprocess.run with its output captured as text. Raises Hung, with what the
    command had written, once it is past a limit and has been ended."""
    command = list(map(str, command))
    child = subprocess.Popen(command, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             stdin=None if input is None else subprocess.PIPE, **options)
    used: dict[int, float] = {}
    mark, since, given = 0.0, time.monotonic(), input
    try:
        while True:
            try:
                out, err = child.communicate(given, timeout=POLL)
                return subprocess.CompletedProcess(command, child.returncode, out, err)
            except subprocess.TimeoutExpired:
                given = None  # communicate goes on with what it has
            spent, now = sample(child.pid, used), time.monotonic()
            reason = ""
            if spent > cpu:
                reason = f"used {spent:.0f}s of processor time, over its limit of {cpu:.0f}s"
            elif spent - mark >= IDLE_CPU:
                mark, since = spent, now
            elif now - since > idle:
                reason = f"used {spent - mark:.1f}s of processor time in the last {now - since:.0f}s"
            if reason:
                interrupt.end_tree(child.pid)
                out, err = child.communicate()
                raise Hung(f"{' '.join(command)}\nhung: {reason}\n{out[-3000:]}{err[-3000:]}")
    except BaseException:
        if child.poll() is None:
            interrupt.end_tree(child.pid)
        raise
