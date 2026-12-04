#!/bin/bash
# `rewrite test FILE` against `coil test FILE`: each file of tests/testfiles,
# whose tests pass, fail and crash, prints the same and exits the same. A
# panic's stack frames (addresses and symbols of each binary) are left out.
here=$(cd "$(dirname "$0")/.." && pwd)
rewrite="${REWRITE:-$here/src/compiler/build/debug/rewrite}"
# Every run of this compiler, and of what it built, under a memory and time ceiling.
cap="$here/compiler-tests/capped.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
pass=0; fail=0
for t in "$here"/compiler-tests/testfiles/*.coil; do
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
  (cd "$here/compiler-tests/testfiles" && timeout 300 coil test "${argv[@]}" > "$tmp/ref.out" 2>&1); r=$?
  (cd "$here/compiler-tests/testfiles" && CAP_SECONDS=300 "$cap" "$rewrite" test "${argv[@]}" > "$tmp/ours.out" 2>&1); o=$?
  if [ $r = $o ] && cmp -s "$tmp/ref.out" "$tmp/ours.out"; then echo "ok   test $line"; pass=$((pass+1));
  else echo "FAIL test $line: exit $o (reference $r)"; diff "$tmp/ref.out" "$tmp/ours.out" | head -6; fail=$((fail+1)); fi
done <<'CASES'
--filter clamp clamp_test.coil
clamp_test.coil --filter=another
--list clamp_test.coil
clamp_test.coil --filter keeps
CASES
# Run by its name, from a folder that has no such file, the compiler finds itself: a
# lint's first run builds the profile by a compiler of its own (coil-bugs c86fhxv8m3r).
mkdir -p "$tmp/bin" "$tmp/named"
ln -s "$rewrite" "$tmp/bin/coil"
printf '(module one)\n(defn main [] (-> i64) 0)\n' > "$tmp/named/one.coil"
(cd "$tmp/named" && PATH="$tmp/bin:$PATH" COIL_STDLIB="${COIL_STDLIB:-$here/src/stdlib}" CAP_SECONDS=300 "$cap" coil lint one.coil > "$tmp/named.out" 2>&1); o=$?
if [ $o = 0 ] && ! [ -s "$tmp/named.out" ]; then echo "ok   lint by name"; pass=$((pass+1));
else echo "FAIL lint by name: exit $o"; head -3 "$tmp/named.out"; fail=$((fail+1)); fi
# C code that calls back what the program exports, linked with compile-time code too
# (coil-bugs elf-comptime-runtime-callbacks).
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; pass=$((pass+1)); else echo "FAIL $1: $3"; fail=$((fail+1)); fi; }
cc -fPIC -c "$here/compiler-tests/callbacks/calls.c" -o "$tmp/calls.o"
(cd "$here/compiler-tests/callbacks" && CAP_SECONDS=300 "$cap" "$rewrite" build callbacks.coil --link-flag "$tmp/calls.o" -o "$tmp/callbacks" > "$tmp/callbacks.out" 2>&1)
"$tmp/callbacks"; check "a program C calls back" 33 $?
said=$(cd "$here/compiler-tests/callbacks" && CAP_SECONDS=300 "$cap" "$rewrite" build called.coil --link-flag "$tmp/calls.o" -o "$tmp/called" 2>&1 | head -1)
check "an export called at compile time" "error: C code called coil_said, a function this program exports, while the program is being compiled: it is there only once the program is" "$said"
echo "$pass passed, $fail failed"
[ $fail = 0 ]
