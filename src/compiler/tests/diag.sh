#!/bin/bash
# The reference's own diagnostic tests (tests/diag/compile): each
# file is a program the reference rejects, checked by both compilers. The
# reference reports every mistake and this compiler the first, so the first
# error each gives is compared. A program this compiler accepts is listed.
# Usage: src/compiler/tests/diag.sh [-q]
here=$(cd "$(dirname "$0")/../../.." && pwd)
rewrite="${REWRITE:-$here/src/compiler/build/debug/rewrite}"
# Every run of this compiler, and of what it built, under a memory and time ceiling.
cap="$here/src/compiler/tests/capped.sh"
quiet=${1:-}
cd "$here/tests/diag" || exit 1
same=0; differ=0; accepted=0
for f in compile/*.coil; do
  r=$(timeout 120 coil check "$f" 2>&1 | grep -m1 "^error" | sed 's/^error: //')
  o=$(CAP_SECONDS=120 "$cap" "$rewrite" check "$f" 2>&1 | grep -m1 "^error" | sed 's/^error: //')
  if [ -z "$o" ]; then accepted=$((accepted+1)); [ "$quiet" = -q ] || echo "ACCEPTED $f: the reference says ${r:0:120}"
  elif [ "$r" = "$o" ]; then same=$((same+1)); [ "$quiet" = -q ] || echo "ok   $f"
  else differ=$((differ+1)); echo "DIFF $f"; echo "  reference: ${r:0:160}"; echo "  rewrite:   ${o:0:160}"; fi
done
echo "$same same, $differ differ, $accepted accepted"
