#!/usr/bin/env python3
"""Attribute the compiler's arena memory to the code that took it.

Reads the stderr of a compiler run with COIL_SEGMENT_TRACE=1 (and, for --span,
COIL_TRACE=1):

    COIL_TRACE=1 COIL_SEGMENT_TRACE=1 coil check main.coil 2> trace.txt
    python3 scripts/benchmarks/segments.py trace.txt --span frontend.check.functions --live

Every scratch arena takes its memory from its parent in segments (geometric up
to 16 MiB, or one exact-size segment for a larger request). The trace has one
`coil-segment` line per arena initialized, segment taken and segment released,
the first two followed by the stack (backtrace_symbols_fd lines). A segment is
charged to its stack's first frame outside the allocators (`self`) and to every
distinct frame on it (`inclusive`); --by-arena charges it to the stack that
initialized its arena instead, and --by-span to the innermost span open when
it was taken. --caller FRAME prints the call chains leading into one frame.

Segments measure reservation, not requested bytes: a segment's tail may be
unused, and an arena that is reset and refilled takes no new segments. A segment
is `live` until its release line. What makes a process large is what is live at
once, so --live is usually the question to ask:

  --live            without --span: segments live at the moment the most
                    segment bytes were live (the trace's peak)
  --span NAME --live  segments taken inside NAME and still live when that
                    span instance ended (what the span left behind)
"""

import argparse
import collections
import re
import sys

# macOS:  `3   coil-candidate   0x0000000100a84334 coil.compiler.x.y + 568`
DARWIN_FRAME = re.compile(r"^\d+\s+\S+\s+0x[0-9a-fA-F]+\s+(.+?)(?: \+ \d+)?$")
# glibc:  `/path/coil(coil.compiler.x.y+0x238) [0x55d0c0a84334]`
LINUX_FRAME = re.compile(r"^\S*\((.*?)(?:\+0x[0-9a-fA-F]+)?\)\s+\[0x[0-9a-fA-F]+\]$")

# Frames that only move memory around: the arenas, the Allocator plumbing,
# and the growth paths of the collections every caller shares.
DEFAULT_SKIP = [
    r"^coil\.scratch\.",
    r"^coil\.alloc\.",
    r"^coil\.compiler\.trace\.segment-trace",
    r"^coil\.core\.Push\$",
    r"^coil\.arraylist\.",
    r"^inherent\$coil\.arraylist",
    r"^coil\.hashmap\.",
    r"^inherent\$coil\.hashmap",
    r"Allocator\$",
    r"\.box-al__",
    r"\.box__",
    r"reserve",
    r"grow",
    r"^0x",
    r"^\?\?",
]


def frame_name(line):
    m = DARWIN_FRAME.match(line) or LINUX_FRAME.match(line)
    return m.group(1) if m else None


class Segment:
    __slots__ = ("seq", "arena", "addr", "bytes", "frames", "spans", "freed")

    def __init__(self, seq, arena, addr, nbytes, spans):
        self.seq = seq
        self.arena = arena
        self.addr = addr
        self.bytes = nbytes
        self.frames = []
        self.spans = spans
        self.freed = None  # seq of the release line


class Arena:
    __slots__ = ("frames",)

    def __init__(self):
        self.frames = []


def parse(path):
    """Segments in take order, plus per-span-instance end sequence numbers."""
    segments = []
    live = {}  # segment address -> Segment
    arenas = {}  # arena address -> Arena (latest initialization)
    arena_of = {}  # Segment -> Arena it belonged to when taken
    span_stack = []  # (name, instance id)
    span_ends = {}  # instance id -> seq of its end line
    instance = 0
    seq = 0
    current = None  # the record frames attach to
    peak = (0, 0)  # (bytes, seq)
    live_bytes = 0
    with open(path, errors="replace") as f:
        for raw in f:
            line = raw.rstrip("\n")
            seq += 1
            if line.startswith("coil-segment\t"):
                parts = line.split("\t")
                kind, arena, addr, nbytes = parts[1], int(parts[2]), int(parts[3]), int(parts[4])
                if kind == "arena":
                    a = Arena()
                    arenas[arena] = a
                    current = a.frames
                elif kind == "take":
                    s = Segment(seq, arena, addr, nbytes, tuple(span_stack))
                    segments.append(s)
                    live[addr] = s
                    arena_of[s] = arenas.get(arena)
                    live_bytes += nbytes
                    if live_bytes > peak[0]:
                        peak = (live_bytes, seq)
                    current = s.frames
                elif kind == "release":
                    s = live.pop(addr, None)
                    if s is not None:
                        s.freed = seq
                        live_bytes -= s.bytes
                    current = None
                continue
            if line.startswith("coil-trace begin "):
                instance += 1
                span_stack.append((line[len("coil-trace begin "):], instance))
                continue
            if line.startswith("coil-trace end "):
                name = line[len("coil-trace end "):].rsplit(" ", 1)[0]
                for i in range(len(span_stack) - 1, -1, -1):
                    if span_stack[i][0] == name:
                        span_ends[span_stack[i][1]] = seq
                        del span_stack[i]
                        break
                continue
            if current is not None:
                name = frame_name(line)
                if name is not None:
                    current.append(name)
    return segments, arena_of, span_ends, peak


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("trace", help="stderr of a COIL_SEGMENT_TRACE=1 run")
    ap.add_argument("--span", help="only segments taken while this COIL_TRACE span was open")
    ap.add_argument("--live", action="store_true",
                    help="only segments still live at the end of the span, or at the trace's peak")
    ap.add_argument("--by-arena", action="store_true",
                    help="charge each segment to the stack that initialized its arena")
    ap.add_argument("--by-span", action="store_true",
                    help="charge each segment to the innermost span open when it was taken")
    ap.add_argument("--top", type=int, default=25, help="rows per table (default 25)")
    ap.add_argument("--skip", action="append", default=[],
                    help="extra regex of allocator frames to look past (repeatable)")
    ap.add_argument("--caller", help="print the call chains (depth --depth) leading into this frame")
    ap.add_argument("--depth", type=int, default=4)
    args = ap.parse_args()

    skip = [re.compile(p) for p in DEFAULT_SKIP + args.skip]

    def is_alloc(frame):
        return any(p.search(frame) for p in skip)

    segments, arena_of, span_ends, peak = parse(args.trace)
    total_taken = sum(s.bytes for s in segments)

    chosen = []
    for s in segments:
        if args.span:
            inst = [i for (n, i) in s.spans if n == args.span]
            if not inst:
                continue
            if args.live:
                end = span_ends.get(inst[-1])
                if s.freed is not None and (end is None or s.freed < end):
                    continue
        elif args.live:
            if s.seq > peak[1] or (s.freed is not None and s.freed < peak[1]):
                continue
        chosen.append(s)

    mb = 1 << 20
    print(f"{len(segments)} segments taken, {total_taken / mb:.0f} MB in all; "
          f"peak {peak[0] / mb:.0f} MB live at once")
    what = "live " if args.live else ""
    where = f" in {args.span}" if args.span else (" at the peak" if args.live else "")
    print(f"selected: {len(chosen)} {what}segments{where}, {sum(s.bytes for s in chosen) / mb:.1f} MB")

    def stack_of(s):
        if args.by_arena:
            a = arena_of.get(s)
            return a.frames if a is not None else ["(arena initialized before the trace)"]
        return s.frames

    if args.by_span:
        spans = collections.Counter()
        spans_n = collections.Counter()
        for s in chosen:
            key = s.spans[-1][0] if s.spans else "(no span)"
            spans[key] += s.bytes
            spans_n[key] += 1
        print("\n-- innermost span open when taken")
        for k, b in spans.most_common(args.top):
            print(f"{b / mb:9.1f} MB {spans_n[k]:7d}  {k}")
        return 0

    if args.caller:
        chains = collections.Counter()
        counts = collections.Counter()
        for s in chosen:
            fr = stack_of(s)
            if args.caller in fr:
                i = fr.index(args.caller)
                key = " < ".join(fr[i:i + args.depth])
                chains[key] += s.bytes
                counts[key] += 1
        print(f"\n-- call chains into {args.caller}")
        for k, b in chains.most_common(args.top):
            print(f"{b / mb:9.1f} MB {counts[k]:7d}  {k}")
        return 0

    own = collections.Counter()
    own_n = collections.Counter()
    incl = collections.Counter()
    for s in chosen:
        fr = stack_of(s)
        first = next((f for f in fr if not is_alloc(f)), "(only allocator frames)")
        own[first] += s.bytes
        own_n[first] += 1
        for f in set(fr):
            if not is_alloc(f):
                incl[f] += s.bytes

    label = "arena initialized by" if args.by_arena else "taken by"
    print(f"\n-- {label}: first frame outside the allocators")
    for f, b in own.most_common(args.top):
        print(f"{b / mb:9.1f} MB {own_n[f]:7d}  {f}")
    print(f"\n-- {label}: inclusive (every frame on the stack)")
    for f, b in incl.most_common(args.top):
        print(f"{b / mb:9.1f} MB  {f}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
