#!/bin/bash
# Each directory under tests/units holds a module ua.coil, built as a unit
# with build-unit, and a main.coil that links it with --unit: built so by
# the reference and by the rewrite, the units' interfaces must be the same,
# byte for byte, and the programs' exit status and output must agree.
here=$(cd "$(dirname "$0")/.." && pwd)
rewrite="${REWRITE:-$here/build/debug/rewrite}"
case "$rewrite" in /*) ;; *) rewrite="$PWD/$rewrite" ;; esac
cap="$here/tests/capped.sh"
tmp=$(mktemp -d)
pass=0; fail=0
for dir in "$here"/tests/units/*/; do
  name=$(basename "$dir")
  for who in ref mine; do
    if [ $who = ref ]; then compiler=coil; else compiler="$cap $rewrite"; fi
    rm -rf "$tmp/$who"; mkdir -p "$tmp/$who"
    (cd "$dir" && $compiler build-unit ua.coil -o "$tmp/$who/unit" > "$tmp/$who.log" 2>&1 \
      && $compiler build main.coil --unit "$tmp/$who/unit" -o "$tmp/$who/main" >> "$tmp/$who.log" 2>&1) \
      || { echo "build failed" >> "$tmp/$who.log"; continue; }
    "$cap" "$tmp/$who/main" > "$tmp/$who.out" 2>&1; echo "exit $?" >> "$tmp/$who.out"
  done
  if [ ! -f "$tmp/ref/main" ]; then echo "FAIL $name: the reference did not build it"; tail -5 "$tmp/ref.log"; fail=$((fail + 1)); continue; fi
  if [ ! -f "$tmp/mine/main" ]; then echo "FAIL $name: the rewrite did not build it"; tail -5 "$tmp/mine.log"; fail=$((fail + 1)); continue; fi
  if ! cmp -s "$tmp/ref/unit/interface.coil" "$tmp/mine/unit/interface.coil"; then
    echo "FAIL $name: the interfaces differ"; diff "$tmp/ref/unit/interface.coil" "$tmp/mine/unit/interface.coil" | head -10
    fail=$((fail + 1)); continue
  fi
  if ! cmp -s "$tmp/ref.out" "$tmp/mine.out"; then echo "FAIL $name: the programs differ"; diff "$tmp/ref.out" "$tmp/mine.out" | head -5; fail=$((fail + 1)); continue; fi
  echo "ok   $name"; pass=$((pass + 1))
done
rm -rf "$tmp"
echo "$pass passed, $fail failed"
[ $fail -eq 0 ]
