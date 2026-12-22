#!/bin/bash
# Command lines over several files, run by the reference (`coil`) and by the
# rewrite on a copy of each directory tests/commands/NAME: every line of its
# `cmds` is one command line (leading NAME=VALUE words set the environment);
# output and exit status must be the same, byte for byte. Each command runs
# on a fresh copy at the same path, so what it writes is gone after and the
# paths it says are the same. How long a build took (`Built  app  0.27s`) is the
# machine's to say, and is compared as `Ts`.
# Usage: compiler-tests/commands.sh [NAME-SUBSTRING]
here=$(cd "$(dirname "$0")/.." && pwd)
rewrite="${REWRITE:-$here/src/compiler/build/debug/rewrite}"
cap="$here/compiler-tests/capped.sh"
filter=${1:-}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
pass=0; fail=0
untimed() { sed -E 's/^( +(Built|Saved)  .*  )[0-9]+\.[0-9]{2}s$/\1Ts/' "$1" > "$1.untimed" && mv "$1.untimed" "$1"; }
for dir in "$here"/compiler-tests/commands/*/; do
  name=$(basename "$dir")
  case "$name" in *"$filter"*) ;; *) continue ;; esac
  work="$tmp/$name"
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    read -r -a words <<< "$line"
    vars=()
    while [ ${#words[@]} -gt 0 ] && [[ "${words[0]}" == *=* ]]; do vars+=("${words[0]}"); words=("${words[@]:1}"); done
    rm -rf "$work"; cp -R "$dir" "$work"
    (cd "$work" && env "${vars[@]}" timeout 300 coil "${words[@]}" > "$tmp/ref.out" 2>&1); r=$?
    rm -rf "$work"; cp -R "$dir" "$work"
    (cd "$work" && env "${vars[@]}" "$cap" "$rewrite" "${words[@]}" > "$tmp/ours.out" 2>&1); o=$?
    untimed "$tmp/ref.out"; untimed "$tmp/ours.out"
    if [ $r = $o ] && cmp -s "$tmp/ref.out" "$tmp/ours.out"; then echo "ok   $name: $line"; pass=$((pass+1))
    else echo "FAIL $name: $line: exit $o (reference $r)"; diff "$tmp/ref.out" "$tmp/ours.out" | head -10; fail=$((fail+1)); fi
  done < "$dir/cmds"
done
echo "commands: $pass passed, $fail failed"
[ $fail -eq 0 ]
