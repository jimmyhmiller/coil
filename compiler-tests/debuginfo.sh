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
# Where an executable's DWARF is, and what reads it: on Darwin a .dSYM beside
# it, read by dwarfdump; elsewhere the executable itself, read by
# llvm-dwarfdump.
if [ "$(uname)" = Darwin ]; then
  dwarfdump=dwarfdump; dwarf() { echo "$1.dSYM"; }
else
  dwarfdump=$(command -v llvm-dwarfdump || command -v dwarfdump) \
    || { echo "debuginfo: neither llvm-dwarfdump nor dwarfdump is on PATH"; exit 1; }
  dwarf() { echo "$1"; }
fi
# Each function's rows as text: "FUNCTION entry FILE LINE COL", "FUNCTION
# prologue FILE LINE COL", then "FUNCTION place FILE LINE COL" for each
# place, sorted.
rows() {   # EXE
  local exe=$1
  nm -n "$exe" | awk '$2 ~ /^[tT]$/ {print $1, $3}' > "$work/syms"
  "$dwarfdump" --debug-line "$(dwarf "$exe")" > "$work/lines"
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
    if [ "$(uname)" = Darwin ] && [ ! -d "$work/mine.dSYM" ]; then echo "FAIL $stem $level: no .dSYM"; fail=$((fail+1)); continue; fi
    if ! "$dwarfdump" --verify "$(dwarf "$work/mine")" > "$work/verify" 2>&1; then echo "FAIL $stem $level: dwarfdump --verify"; tail -5 "$work/verify"; fail=$((fail+1)); continue; fi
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
    # Darwin's symbols begin with an underscore, ELF's do not.
    if grep -q '^_\{0,1\}arguments.seen prologue .*arguments.coil 5 3$' "$work/llvm.rows"; then echo "ok   llvm/arguments"; pass=$((pass+1))
    else echo "FAIL llvm/arguments: $(grep '^_\{0,1\}arguments.seen prologue' "$work/llvm.rows")"; fail=$((fail+1)); fi
  fi
fi
# A Loom program's code is at the text it was written as: every place the line
# table has in the file is the start of a word or a form, on no blank line and in
# no comment, and each statement of a function has one (coil.langkit.reader:
# finish).
if [ $# -eq 0 ]; then
  loom=$here/compiler-tests/loom-maps
  if ! (cd "$loom" && COIL_STDLIB="$here/src/stdlib" CAP_MB=6144 "$cap" "$rewrite" build -g -o "$work/loom" --quiet) > "$work/loom.log" 2>&1; then
    echo "FAIL loom places: $(head -1 "$work/loom.log")"; fail=$((fail+1))
  else
    rows "$work/loom" > "$work/loom.rows"
    if python3 -I - "$work/loom.rows" "$loom/maps.loom" "$loom/lists.loom" <<'PY'
import os, re, sys
bad = []
rows = open(sys.argv[1]).read().split('\n')
for path in sys.argv[2:]:
    name = os.path.basename(path)
    text = open(path).read().split('\n')
    places = set()
    for row in rows:
        m = re.search(r' (\S+) (\d+) (\d+)$', row)
        if m and os.path.basename(m.group(1)) == name: places.add((int(m.group(2)), int(m.group(3))))
    if not places: bad.append('%s: no places' % name)
    for line, column in sorted(places):
        written = text[line - 1] if 0 < line <= len(text) else ''
        rest = written[column - 1:] if column > 0 else ''
        if not rest or rest[0].isspace() or written.lstrip().startswith('//') or (column > 1 and rest[0].isalnum() and written[column - 2].isalnum()):
            bad.append('%s:%d:%d is no text of its own' % (name, line, column))
    lines = {line for line, _ in places}
    for n, written in enumerate(text, 1):
        if re.match(r'\s+(let|if|for|match|[a-z_:.]+\() ?.*[;}]$', written) and n not in lines:
            bad.append('%s: nothing is at line %d: %s' % (name, n, written.strip()))
for b in bad: print('    ' + b)
sys.exit(1 if bad else 0)
PY
    then echo "ok   loom places"; pass=$((pass+1)); else echo "FAIL loom places"; fail=$((fail+1)); fi
  fi
fi
echo "debuginfo: $pass passed, $fail failed"
[ $fail -eq 0 ]
