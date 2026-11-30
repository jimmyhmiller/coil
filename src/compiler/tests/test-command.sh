#!/bin/bash
# `rewrite test FILE` against `coil test FILE`: each file of tests/testfiles,
# whose tests pass, fail and crash, prints the same and exits the same. A
# panic's stack frames (addresses and symbols of each binary) are left out.
here=$(cd "$(dirname "$0")/../../.." && pwd)
rewrite="${REWRITE:-$here/src/compiler/build/debug/rewrite}"
# Every run of this compiler, and of what it built, under a memory and time ceiling.
cap="$here/src/compiler/tests/capped.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
pass=0; fail=0
for t in "$here"/src/compiler/tests/testfiles/*.coil; do
  name=$(basename "$t" .coil)
  (cd "$(dirname "$t")" && timeout 300 coil test "$(basename "$t")" > "$tmp/ref.out" 2>&1); r=$?
  (cd "$(dirname "$t")" && CAP_SECONDS=300 "$cap" "$rewrite" test "$(basename "$t")" > "$tmp/ours.out" 2>&1); o=$?
  for f in ref ours; do grep -Ev '^[0-9]+ +[^ ]+ +0x[0-9a-f]+ ' "$tmp/$f.out" > "$tmp/$f.kept"; done
  if [ $r = $o ] && cmp -s "$tmp/ref.kept" "$tmp/ours.kept"; then echo "ok   $name"; pass=$((pass+1));
  else echo "FAIL $name: exit $o (reference $r)"; diff "$tmp/ref.kept" "$tmp/ours.kept" | head -6; fail=$((fail+1)); fi
done
# The runner's options, before or after the file, spaced or inline.
while read -r line; do
  read -r -a argv <<< "$line"
  (cd "$here/src/compiler/tests/testfiles" && timeout 300 coil test "${argv[@]}" > "$tmp/ref.out" 2>&1); r=$?
  (cd "$here/src/compiler/tests/testfiles" && CAP_SECONDS=300 "$cap" "$rewrite" test "${argv[@]}" > "$tmp/ours.out" 2>&1); o=$?
  if [ $r = $o ] && cmp -s "$tmp/ref.out" "$tmp/ours.out"; then echo "ok   test $line"; pass=$((pass+1));
  else echo "FAIL test $line: exit $o (reference $r)"; diff "$tmp/ref.out" "$tmp/ours.out" | head -6; fail=$((fail+1)); fi
done <<'CASES'
--filter clamp clamp_test.coil
clamp_test.coil --filter=another
--list clamp_test.coil
clamp_test.coil --filter keeps
CASES
echo "$pass passed, $fail failed"
[ $fail = 0 ]
