#!/bin/bash
# What the LLVM IR this compiler writes for tests/ir/*.coil holds: each
# `;; ir: TEXT` line of a program is in its `emit-llvm` output (`%{p}` stands
# for any value name), and the program runs alike through LLVM and natively.
here=$(cd "$(dirname "$0")/../../.." && pwd)
rewrite="${REWRITE:-$here/src/compiler/build/debug/rewrite}"
cap="$here/src/compiler/tests/capped.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
pass=0; fail=0
for t in "$here"/src/compiler/tests/ir/*.coil; do
  name=$(basename "$t" .coil)
  if ! "$cap" "$rewrite" emit-llvm "$t" -o "$tmp/$name.ll" > "$tmp/$name.log" 2>&1; then
    echo "FAIL $name: emit-llvm: $(head -1 "$tmp/$name.log")"; fail=$((fail + 1)); continue
  fi
  missing=""
  while IFS= read -r want; do
    pattern=$(printf '%s' "$want" | sed -e 's/[][\.*^$()+?{}|]/\\&/g' -e 's/%\\{p\\}/%[a-z0-9]+/g')
    grep -Eq -- "$pattern" "$tmp/$name.ll" || missing="$want"
  done < <(sed -n 's/^;; ir: //p' "$t")
  if [ -n "$missing" ]; then echo "FAIL $name: the IR has no line with: $missing"; fail=$((fail + 1)); continue; fi
  a=$("$cap" "$rewrite" run "$t" --backend llvm 2>&1; echo "exit $?")
  b=$("$cap" "$rewrite" run "$t" --backend native 2>&1; echo "exit $?")
  if [ "$a" != "$b" ]; then echo "FAIL $name: LLVM and native differ: $a / $b"; fail=$((fail + 1)); continue; fi
  echo "ok   $name"; pass=$((pass + 1))
done
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
