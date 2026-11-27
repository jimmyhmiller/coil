#!/bin/bash
# Each project under tests/projects, built from its Coil.toml by the
# reference and by the rewrite: exit status and output must agree. A project
# with a tests directory is also tested (`coil test`) by both.
here=$(cd "$(dirname "$0")/.." && pwd)
rewrite="${REWRITE:-$here/build/debug/rewrite}"
# Every run of this compiler, and of what it built, under a memory and time ceiling.
cap="$here/tests/capped.sh"
tmp=$(mktemp -d)
pass=0; fail=0
for dir in "$here"/tests/projects/*/; do
  name=$(basename "$dir")
  (cd "$dir" && coil run > "$tmp/ref.out" 2>&1); r=$?
  (cd "$dir" && "$cap" "$rewrite" run . > "$tmp/mine.out" 2>&1); m=$?
  if [ $r -ne $m ]; then echo "FAIL $name: exit $m, want $r"; head -5 "$tmp/mine.out"; fail=$((fail + 1)); continue; fi
  if ! cmp -s "$tmp/ref.out" "$tmp/mine.out"; then echo "FAIL $name: output differs"; fail=$((fail + 1)); continue; fi
  echo "ok   $name"; pass=$((pass + 1))
  [ -d "$dir/tests" ] || continue
  (cd "$dir" && coil test > "$tmp/ref.out" 2>&1); r=$?
  (cd "$dir" && "$cap" "$rewrite" test > "$tmp/mine.out" 2>&1); m=$?
  if [ $r -ne $m ]; then echo "FAIL $name test: exit $m, want $r"; head -5 "$tmp/mine.out"; fail=$((fail + 1)); continue; fi
  if ! cmp -s "$tmp/ref.out" "$tmp/mine.out"; then echo "FAIL $name test: output differs"; fail=$((fail + 1)); continue; fi
  echo "ok   $name test"; pass=$((pass + 1))
done
rm -rf "$tmp"
echo "$pass passed, $fail failed"
[ $fail -eq 0 ]
