#!/bin/bash
# The compiler builds itself, and the result builds itself again: stage 2 is
# the compiler as built by build/debug/rewrite, stage 3 as built by stage 2.
# Their objects must be the same bytes (a fixpoint); then stage 2 runs the
# differential tests and the corpus.
here=$(cd "$(dirname "$0")/../../.." && pwd)
tmp=$(mktemp -d)
export COIL_STDLIB="${COIL_STDLIB:-$here/src/stdlib}"
cd "$here/src/compiler"
echo "stage 2: build/debug/rewrite builds the compiler"
build/debug/rewrite build . -o "$tmp/stage2" || exit 1
echo "stage 3: stage 2 builds the compiler"
"$tmp/stage2" build . -o "$tmp/stage3" || exit 1
# The fixpoint: the objects stage 2 and stage 3 make of the compiler.
"$tmp/stage2" emit-obj . -o "$tmp/stage2.o" --backend native --quiet || exit 1
"$tmp/stage3" emit-obj . -o "$tmp/stage3.o" --backend native --quiet || exit 1
if cmp -s "$tmp/stage2.o" "$tmp/stage3.o"; then
  echo "fixpoint: stage 2 and stage 3 objects are identical ($(wc -c < "$tmp/stage2.o") bytes)"
else
  echo "FAIL: stage 2 and stage 3 objects differ"; exit 1
fi
[ "$1" = "--quick" ] && exit 0
REWRITE="$tmp/stage2" "$here/src/compiler/tests/run.sh" -q || exit 1
REWRITE="$tmp/stage2" "$here/src/compiler/tests/corpus.sh" | tail -1
rm -rf "$tmp"
