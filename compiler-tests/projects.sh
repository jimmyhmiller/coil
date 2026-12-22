#!/bin/bash
# Each project under tests/projects, built from its Coil.toml by the
# reference and by the rewrite: exit status and output must agree. A project
# with a tests directory is also tested (`coil test`) by both. One with a
# file provider (a reader, MODULE/NAME) is also run through the reader artifact
# each compiler builds of that reader (build-provider, --reader-artifact);
# one with a file emit-state is also built with --emit-state and run.
here=$(cd "$(dirname "$0")/.." && pwd)
rewrite="${REWRITE:-$here/src/compiler/build/debug/rewrite}"
# Every run of this compiler, and of what it built, under a memory and time ceiling.
cap="$here/compiler-tests/capped.sh"
tmp=$(mktemp -d)
pass=0; fail=0
# Whether two outputs agree, but for how long each build in them took.
same() { cmp -s <(sed -E 's/  [0-9.]+s$//' "$1") <(sed -E 's/  [0-9.]+s$//' "$2"); }
for dir in "$here"/compiler-tests/projects/*/; do
  name=$(basename "$dir")
  (cd "$dir" && coil run > "$tmp/ref.out" 2>&1); r=$?
  (cd "$dir" && "$cap" "$rewrite" run . > "$tmp/mine.out" 2>&1); m=$?
  if [ $r -ne $m ]; then echo "FAIL $name: exit $m, want $r"; head -5 "$tmp/mine.out"; fail=$((fail + 1)); continue; fi
  if ! same "$tmp/ref.out" "$tmp/mine.out"; then echo "FAIL $name: output differs"; fail=$((fail + 1)); continue; fi
  echo "ok   $name"; pass=$((pass + 1))
  if [ -f "$dir/provider" ]; then
    read -r preader < "$dir/provider"
    mkdir -p "$tmp/ref-art" "$tmp/mine-art"
    # An artifact is good for the configuration it was built in: both with
    # --meta-opt=2, as hl's readers.sh builds one (a project run builds in a
    # child, whose configuration is another).
    ra=$(cd "$dir" && coil build-provider "$preader" -o "$tmp/ref-art" --meta-opt=2 2>&1 | tail -1)
    ma=$(cd "$dir" && "$cap" "$rewrite" build-provider "$preader" -o "$tmp/mine-art" --meta-opt=2 2>&1 | tail -1)
    (cd "$dir" && coil build --meta-opt=2 --reader-artifact "$ra" -o "$tmp/ref-bin" > /dev/null 2>&1 && "$tmp/ref-bin" > "$tmp/ref.out" 2>&1); r=$?
    (cd "$dir" && "$cap" "$rewrite" build . --meta-opt=2 --reader-artifact "$ma" -o "$tmp/mine-bin" > "$tmp/mine.out" 2>&1 && "$tmp/mine-bin" > "$tmp/mine.out" 2>&1); m=$?
    if [ $r -ne $m ]; then echo "FAIL $name artifact: exit $m, want $r"; head -5 "$tmp/mine.out"; fail=$((fail + 1)); continue; fi
    if ! same "$tmp/ref.out" "$tmp/mine.out"; then echo "FAIL $name artifact: output differs"; fail=$((fail + 1)); continue; fi
    echo "ok   $name artifact"; pass=$((pass + 1))
  fi
  if [ -f "$dir/emit-state" ]; then
    # Built as a state's program: checked as a session's first submission,
    # its imports read with the project's readers and modules.
    (cd "$dir" && coil build -o "$tmp/ref-state" --emit-state "$tmp/ref.state" > /dev/null 2>&1 && "$tmp/ref-state" > "$tmp/ref.out" 2>&1); r=$?
    (cd "$dir" && "$cap" "$rewrite" build . -o "$tmp/mine-state" --emit-state "$tmp/mine.state" > "$tmp/mine.out" 2>&1 && "$tmp/mine-state" > "$tmp/mine.out" 2>&1); m=$?
    if [ $r -ne $m ]; then echo "FAIL $name emit-state: exit $m, want $r"; head -5 "$tmp/mine.out"; fail=$((fail + 1)); continue; fi
    if ! same "$tmp/ref.out" "$tmp/mine.out"; then echo "FAIL $name emit-state: output differs"; fail=$((fail + 1)); continue; fi
    echo "ok   $name emit-state"; pass=$((pass + 1))
  fi
  [ -d "$dir/tests" ] || continue
  (cd "$dir" && coil test > "$tmp/ref.out" 2>&1); r=$?
  (cd "$dir" && "$cap" "$rewrite" test > "$tmp/mine.out" 2>&1); m=$?
  if [ $r -ne $m ]; then echo "FAIL $name test: exit $m, want $r"; head -5 "$tmp/mine.out"; fail=$((fail + 1)); continue; fi
  if ! same "$tmp/ref.out" "$tmp/mine.out"; then echo "FAIL $name test: output differs"; fail=$((fail + 1)); continue; fi
  echo "ok   $name test"; pass=$((pass + 1))
done
rm -rf "$tmp"
echo "$pass passed, $fail failed"
[ $fail -eq 0 ]
