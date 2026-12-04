#!/bin/bash
# The line programs this compiler and the reference write for the same
# programs at -O0 and -O2 with -g: for each function (by its symbol), its
# entry row, the row that ends its prologue, and the places (file, line,
# column) its rows say its code comes from. Addresses, the order functions
# are laid out in and the files' numbers are each compiler's own.
# Usage: compiler-tests/debuginfo.sh [PROGRAM.coil...]   (default: tests/debuginfo/*.coil)
here=$(cd "$(dirname "$0")/.." && pwd)
rewrite="${REWRITE:-$here/src/compiler/build/debug/rewrite}"
cap="$here/compiler-tests/capped.sh"
# The library the installed reference was built with, for both: the checkout
# beside this one may have changed since, and its line numbers with it.
installed_stdlib="$(cd "$(dirname "$(command -v coil)")/../lib/coil/stdlib" 2>/dev/null && pwd)"
[ -n "$installed_stdlib" ] && export COIL_STDLIB="$installed_stdlib"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
programs=${*:-$here/compiler-tests/debuginfo/*.coil}
pass=0; fail=0
# Each function's rows as text: "FUNCTION entry FILE LINE COL", "FUNCTION
# prologue FILE LINE COL", then "FUNCTION place FILE LINE COL" for each
# place, sorted.
rows() {   # EXE
  local exe=$1
  nm -n "$exe" | awk '$2 ~ /^[tT]$/ {print $1, $3}' > "$work/syms"
  dwarfdump --debug-line "$exe.dSYM" > "$work/lines"
  python3 -I - "$work/syms" "$work/lines" <<'PY'
import re, sys, bisect
syms = [(int(a, 16), n) for a, n in (l.split(None, 1) for l in open(sys.argv[1]) if l.strip())]
addrs = [a for a, _ in syms]
files, f, out = {}, 0, set()
current, first = None, False
for line in open(sys.argv[2]):
    m = re.match(r'^file_names\[\s*(\d+)\]', line)
    if m: f = int(m.group(1)); continue
    m = re.match(r'^\s*name: "(.*)"', line)
    if m and f: files[f] = m.group(1); f = 0; continue
    m = re.match(r'^(0x[0-9a-f]+)\s+(\d+)\s+(\d+)\s+(\d+)', line)
    if not m: continue
    if 'end_sequence' in line: current = None; continue
    a = int(m.group(1), 16)
    i = bisect.bisect_right(addrs, a) - 1
    fn = syms[i][1].strip() if i >= 0 else '?'
    where = '%s %s %s' % (files.get(int(m.group(4)), '?'), m.group(2), m.group(3))
    if fn != current:
        out.add('%s entry %s' % (fn, where)); current = fn; first = True; continue
    if first: out.add('%s prologue %s' % (fn, where)); first = False
    out.add('%s place %s' % (fn, where))
for l in sorted(out): print(l)
PY
}
for p in $programs; do
  stem=$(basename "$p" .coil)
  for level in -O0 -O2; do
    rm -rf "$work/ref" "$work/ref.dSYM" "$work/mine" "$work/mine.dSYM"
    if ! coil build "$p" $level -g -o "$work/ref" > "$work/ref.log" 2>&1; then echo "FAIL $stem $level: the reference does not build it"; fail=$((fail+1)); continue; fi
    if ! "$cap" "$rewrite" build "$p" $level -g -o "$work/mine" > "$work/mine.log" 2>&1; then echo "FAIL $stem $level: $(head -1 "$work/mine.log")"; fail=$((fail+1)); continue; fi
    if [ ! -d "$work/mine.dSYM" ]; then echo "FAIL $stem $level: no .dSYM"; fail=$((fail+1)); continue; fi
    if ! dwarfdump --verify "$work/mine.dSYM" > "$work/verify" 2>&1; then echo "FAIL $stem $level: dwarfdump --verify"; tail -5 "$work/verify"; fail=$((fail+1)); continue; fi
    rows "$work/ref" > "$work/ref.rows"
    rows "$work/mine" > "$work/mine.rows"
    if cmp -s "$work/ref.rows" "$work/mine.rows"; then
      echo "ok   $stem $level"; pass=$((pass+1))
    else
      echo "FAIL $stem $level"; diff "$work/ref.rows" "$work/mine.rows" | head -20 | sed 's/^/    /'; fail=$((fail+1))
    fi
  done
done
# LLVM's, at -O0: the prologue ends where the body begins, not on the
# function's own line before its arguments are stored (coil-bugs chg5u0l53qz).
if [ $# -eq 0 ]; then
  p=$here/compiler-tests/debuginfo/llvm/arguments.coil
  if ! "$cap" "$rewrite" build "$p" --backend llvm -O0 -g -o "$work/llvm" > "$work/llvm.log" 2>&1; then
    echo "FAIL llvm/arguments: $(head -1 "$work/llvm.log")"; fail=$((fail+1))
  else
    rows "$work/llvm" > "$work/llvm.rows"
    if grep -q '^_arguments.seen prologue .*arguments.coil 5 3$' "$work/llvm.rows"; then echo "ok   llvm/arguments"; pass=$((pass+1))
    else echo "FAIL llvm/arguments: $(grep '^_arguments.seen prologue' "$work/llvm.rows")"; fail=$((fail+1)); fi
  fi
fi
echo "debuginfo: $pass passed, $fail failed"
[ $fail -eq 0 ]
