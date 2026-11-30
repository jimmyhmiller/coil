#!/bin/bash
# The reference's standard-library test suites (tests/stdlib), each
# run by this compiler's `coil test` as the reference's fast tier runs them.
# Usage: src/compiler/tests/stdlib-suites.sh [-j N] [NAME...]   (NAME: the suite without _test.coil)
here=$(cd "$(dirname "$0")/../../.." && pwd)
coil_root=$here
rewrite="${REWRITE:-$here/src/compiler/build/debug/rewrite}"
jobs=4
if [ "$1" = "-j" ]; then jobs=$2; shift 2; fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
names=${*:-$(ls "$coil_root"/tests/stdlib/*_test.coil | xargs -n1 basename | sed 's/_test\.coil$//')}
run_suite() {
  local name=$1 log=$work/$1.log
  if (cd "$coil_root" && CAP_SECONDS=900 "$here/src/compiler/tests/capped.sh" "$rewrite" test "tests/stdlib/${name}_test.coil") > "$log" 2>&1; then
    echo "ok   $name"
  else
    echo "FAIL $name: $(grep -m1 -i 'error\|FAIL\|panic' "$log" | cut -c1-200)"
  fi
}
export -f run_suite
export here coil_root rewrite work
echo "$names" | tr ' ' '\n' | xargs -P "$jobs" -I{} bash -c 'run_suite {}' | sort > "$work/summary"
cat "$work/summary"
echo "$(grep -c '^ok' "$work/summary") passed, $(grep -c '^FAIL' "$work/summary") failed"
