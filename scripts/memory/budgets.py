"""What each kind of edit may leave behind, in KB, and what it may leave for good.

live's soak test says it (tests/running/soak.py: FUNCTION_BUDGET_KB, TYPE_BUDGET_KB), and is asked: there is no number here that it has.
An expression evaluated may leave what a function defined again may (compiler-tests/jit/edits_kept.coil), and a scenario what a type may."""
from __future__ import annotations

# What may differ between two states of the same program, and why. Nothing else may.
ALLOWED = {
    "trait-object": (16 / 1024, "the value a trait object points at is built again in memory of its own, and the one it had is left as it was: "
                                "16 bytes of the program's (live's ruling 7, 2026-11-28)"),
}


def budget(kind: str, soak) -> float:
    """KB an edit of KIND may leave."""
    least = soak.FUNCTION_BUDGET_KB if kind in ("eval", "function") else soak.TYPE_BUDGET_KB
    return least + ALLOWED.get(kind, (0, ""))[0]
