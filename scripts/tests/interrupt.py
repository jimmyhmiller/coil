"""Ending a run of several processes on the first Ctrl-C.

A run whose steps are processes of their own sessions is all that can end them: a
signal from the terminal, or `work stop`, reaches only the run. After `listen()`,
SIGINT, SIGTERM and SIGHUP set STOP; what starts processes looks at it before each,
ends the ones under way with `end_tree`, and exits with STATUS.
"""
from __future__ import annotations

import os
import signal
import subprocess
import threading
import time

STOP = threading.Event()
STATUS = 130
SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)


def listen() -> None:
    for number in SIGNALS:
        # What the caller set to be ignored (nohup) stays so.
        if signal.getsignal(number) != signal.SIG_IGN:
            signal.signal(number, lambda _number, _frame: STOP.set())


def tree(root: int) -> list[int]:
    """ROOT and every process under it, whatever sessions they made."""
    children: dict[int, list[int]] = {}
    table = subprocess.run(["ps", "-axo", "pid=,ppid="], capture_output=True, text=True).stdout
    for line in table.splitlines():
        pid, parent = map(int, line.split())
        children.setdefault(parent, []).append(pid)
    found = [root]
    for pid in found:
        found.extend(children.get(pid, []))
    return found


def alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def end_tree(root: int, grace: float = 1.0) -> None:
    """End ROOT, the leader of a session, and all under it: asked first, so that each
    removes its temporary files, and killed when GRACE seconds have not been enough.
    ROOT is left for its parent to wait for."""
    pids = tree(root)
    for number in (signal.SIGTERM, signal.SIGKILL):
        for pid in pids:
            try:
                os.kill(pid, number)
            except (ProcessLookupError, PermissionError):
                pass
        try:
            os.killpg(root, number)
        except (ProcessLookupError, PermissionError):
            pass
        until = time.monotonic() + grace
        # ROOT is a zombie once it ends, and counts as alive until it is waited for.
        while number == signal.SIGTERM and time.monotonic() < until and any(alive(pid) for pid in pids[1:]):
            time.sleep(0.02)


def run_forwarding(command: list[str], **options) -> int:
    """COMMAND's exit status. It is what handles SIGNALS: one sent here is sent on to it,
    and it is waited for, where subprocess.run would kill it a quarter second later."""
    received: list[int] = []
    child: subprocess.Popen | None = None

    def forward(number, _frame):
        received.append(number)
        if child is not None:
            child.send_signal(number)

    for number in SIGNALS:
        if signal.getsignal(number) != signal.SIG_IGN:
            signal.signal(number, forward)
    child = subprocess.Popen(command, **options)
    for number in received:
        child.send_signal(number)
    status = child.wait()
    return status if status >= 0 else 128 - status
