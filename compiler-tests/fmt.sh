#!/bin/bash
# coil-fmt against the reference's formatter: the reference's expected
# layouts, then every .coil file under DIRS (default: the reference's
# library; a checkout's .worktrees left out), whose formatted text (or
# refusal) must be the reference's byte for byte.
# Usage: compiler-tests/fmt.sh [DIR...]
here=$(cd "$(dirname "$0")/.." && pwd)
fmt="${COIL_FMT:-$here/src/compiler/build/debug/coil-fmt}"
cap="$here/compiler-tests/capped.sh"
ref="$here"
same=0; differ=0
for base in layout vertical_spacing; do
  if cmp -s <(CAP_SECONDS=30 "$cap" "$fmt" --stdout "$ref/tests/cli/fmt/${base}_input.coil.in") "$ref/tests/cli/fmt/${base}_expected.coil"; then
    same=$((same+1))
  else
    differ=$((differ+1)); echo "DIFF tests/cli/fmt/${base}_input.coil.in"
  fi
done
dirs=${*:-"$ref/src/stdlib"}
while read -r f; do
  r=$(CAP_SECONDS=30 coil fmt --stdout "$f" 2>&1; echo "status $?")
  o=$(CAP_SECONDS=30 "$cap" "$fmt" --stdout "$f" 2>&1; echo "status $?")
  if [ "$r" = "$o" ]; then same=$((same+1)); else differ=$((differ+1)); echo "DIFF $f"; fi
done < <(find $dirs -name .worktrees -prune -o -name '*.coil' -print | sort)
echo "$same same, $differ differ"
