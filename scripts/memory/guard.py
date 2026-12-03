"""A program looked at is stopped when it takes too much memory: guard.py PID LIMIT_MB, beside it, a process of its own.

It asks the system, by libproc, and runs no `ps`, which has hung with a machine short of memory. It stops the program not only when it is over
the limit but when it cannot be told: the system does not say what a program takes that is running still, or whoever started this has gone. It
says each time it looked, so whoever started it can stop the program when this one is the one that hangs (Subject.heard)."""
from __future__ import annotations

import ctypes
import os
import signal
import sys
import time

EVERY = 0.25
LIBPROC = ctypes.CDLL("/usr/lib/libproc.dylib")


class Usage(ctypes.Structure):
    """RUSAGE_INFO_V2 (sys/resource.h)."""
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [(f, ctypes.c_uint64) for f in (
        "user system wakeups interrupts pageins wired resident footprint start exit child_user child_system child_wakeups "
        "child_interrupts child_pageins child_elapsed disk_read disk_written").split()]


def footprint(pid: int) -> int | None:
    """What the system says process PID takes of memory, as Activity Monitor does: its own pages, in memory or compressed; None when it does not
    say. What ps says is resident leaves out what was compressed and counts pages the system may take back."""
    said = Usage()
    return said.footprint if LIBPROC.proc_pid_rusage(pid, 2, ctypes.byref(said)) == 0 else None


def running(pid: int) -> bool:
    """Whether PID is a process that has not ended: one that has, and was not waited for, has no path."""
    return LIBPROC.proc_pidpath(pid, ctypes.create_string_buffer(4096), 4096) > 0


def guard(pid: int, limit_mb: int, read=footprint, say=lambda line: print(line, flush=True), parent: int | None = None) -> str:
    """Looks at PID until it ends or is stopped; why it was stopped, "" when it ended."""
    parent = os.getppid() if parent is None else parent
    while running(pid):
        taken = read(pid)
        if taken is None:
            if not running(pid):
                return ""
            why = "the system does not say what the program takes of memory, so it was stopped"
        elif taken >> 20 > limit_mb:
            why = f"the program took {taken >> 20:,} MB, over the limit of {limit_mb:,}, and was stopped"
        elif os.getppid() != parent:
            why = "what started the program has gone, so it was stopped"
        else:
            try:
                say("looked")
            except OSError:
                why = "what started the program no longer listens, so it was stopped"
            else:
                time.sleep(EVERY)
                continue
        os.kill(pid, signal.SIGKILL)
        try:
            say(why)
        except OSError:
            pass
        return why
    return ""


if __name__ == "__main__":
    # a signal to the whole group, as an interrupt is, is for the tool to act on: this goes when the program does
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    guard(int(sys.argv[1]), int(sys.argv[2]))
