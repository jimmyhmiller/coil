#!/bin/bash
# The compiler's sources in its own languages (src/ and dsls/: .loom, .logic,
# .judge, .dataflow, .pretty, .prims, .lanes, .object, .dwarf) are laid out
# as their .format files say: dsl-fmt --check names every file that is not.
# With --write, lays them out. The formatter is $DSL_FMT, else built here from
# these sources by $REWRITE: one built before kept to the rules of its day.
# Usage: compiler-tests/dsl-fmt.sh [--write]
here=$(cd "$(dirname "$0")/.." && pwd)
cap="$here/compiler-tests/capped.sh"
fmt="${DSL_FMT:-}"
if [ -z "$fmt" ]; then
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  fmt=$work/dsl-fmt
  (cd "$here/src/compiler" && COIL_STDLIB="$here/src/stdlib" CAP_SECONDS=600 "$cap" "${REWRITE:-$here/src/compiler/build/debug/rewrite}" \
    build dsls/dslfmt-entry.coil --release -o "$fmt" --quiet) || { echo "dsl-fmt: the formatter does not build"; exit 1; }
fi
mode=--check
[ "$1" = --write ] && mode=--write
files=()
while IFS= read -r f; do files+=("$f"); done < <(cd "$here/src/compiler" && find src dsls -type f \( -name '*.loom' -o -name '*.logic' -o -name '*.judge' \
  -o -name '*.dataflow' -o -name '*.pretty' -o -name '*.prims' -o -name '*.lanes' -o -name '*.object' -o -name '*.dwarf' \) | sort)
cd "$here/src/compiler" && CAP_SECONDS=300 "$cap" "$fmt" "$mode" "${files[@]}"
status=$?
if [ "$mode" = --check ]; then
  if [ $status -eq 0 ]; then echo "${#files[@]} files formatted"; else echo "dsl-fmt: the files named are not formatted (compiler-tests/dsl-fmt.sh --write)"; fi
fi
exit $status
