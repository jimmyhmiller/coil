#!/bin/bash
# The compiler's sources in its own languages (src/ and dsls/: .loom, .logic,
# .judge, .dataflow, .lowering, .pretty, .prims, .lanes, .object, .dwarf) are laid out
# as their .format files say: dsl-fmt --check names every file that is not.
# With --write, lays them out.
# Usage: compiler-tests/dsl-fmt.sh [--write]
here=$(cd "$(dirname "$0")/.." && pwd)
fmt="${DSL_FMT:-$here/src/compiler/build/debug/dsl-fmt}"
cap="$here/compiler-tests/capped.sh"
mode=--check
[ "$1" = --write ] && mode=--write
files=()
while IFS= read -r f; do files+=("$f"); done < <(cd "$here/src/compiler" && find src dsls -type f \( -name '*.loom' -o -name '*.logic' -o -name '*.judge' \
  -o -name '*.dataflow' -o -name '*.lowering' -o -name '*.pretty' -o -name '*.prims' -o -name '*.lanes' -o -name '*.object' -o -name '*.dwarf' \) | sort)
cd "$here/src/compiler" && CAP_SECONDS=300 "$cap" "$fmt" "$mode" "${files[@]}"
status=$?
if [ "$mode" = --check ]; then
  if [ $status -eq 0 ]; then echo "${#files[@]} files formatted"; else echo "dsl-fmt: the files named are not formatted (compiler-tests/dsl-fmt.sh --write)"; fi
fi
exit $status
