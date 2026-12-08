#!/bin/bash
# The move to String's fixer (`coil check FILE --use coil.lint.string --fix`)
# on each case string-fix/CASE.coil, fixed in a copy: what it leaves must be
# CASE.fixed, byte for byte, and must check. With STRICT=COMPILER (one built
# with strings.logic's transitional? false), what it leaves must check there
# too: the fix is the move's end.
# Usage: compiler-tests/string-fix.sh [CASE-SUBSTRING]
here=$(cd "$(dirname "$0")/.." && pwd)
rewrite="${REWRITE:-$here/src/compiler/build/debug/rewrite}"
cap="$here/compiler-tests/capped.sh"
export COIL_STDLIB="$here/src/stdlib"
filter=${1:-}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
pass=0; fail=0
for f in "$here"/compiler-tests/string-fix/*.coil; do
  name=$(basename "$f" .coil)
  case "$name" in *"$filter"*) ;; *) continue ;; esac
  work="$tmp/$name"; mkdir -p "$work"; cp "$f" "$work/main.coil"
  problem=""
  (cd "$work" && "$cap" "$rewrite" check main.coil --use coil.lint.string --fix > "$tmp/fix.out" 2>&1) || problem="the fix failed"
  [ -z "$problem" ] && ! cmp -s "$work/main.coil" "${f%.coil}.fixed" && problem="it fixed otherwise"
  [ -z "$problem" ] && ! (cd "$work" && "$cap" "$rewrite" check main.coil > "$tmp/check.out" 2>&1) && problem="what it fixed does not check"
  [ -z "$problem" ] && [ -n "$STRICT" ] && ! (cd "$work" && "$cap" "$STRICT" check main.coil > "$tmp/check.out" 2>&1) && problem="what it fixed does not check once the move is over"
  if [ -z "$problem" ]; then echo "ok   $name"; pass=$((pass+1))
  else
    echo "FAIL $name: $problem"; fail=$((fail+1))
    cat "$tmp/fix.out" "$tmp/check.out" 2>/dev/null | head -10
    [ -f "${f%.coil}.fixed" ] && diff "${f%.coil}.fixed" "$work/main.coil" | head -10
  fi
done
echo "string-fix: $pass passed, $fail failed"
[ $fail -eq 0 ]
