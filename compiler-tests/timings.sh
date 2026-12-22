#!/bin/bash
# --timings (timings.loom, timings.logic): the table on standard error is the
# reference's shape (its numbers are the machine's): a title with the wall
# time, the header, rows of milliseconds to two places, a percent, a count
# and an indented span name, the phases in order. A compile that fails still
# prints it; without the flag nothing is printed; a check of several files
# prints each child's table, not its own as well.
# Usage: compiler-tests/timings.sh
here=$(cd "$(dirname "$0")/.." && pwd)
rewrite="${REWRITE:-$here/src/compiler/build/debug/rewrite}"
cap="$here/compiler-tests/capped.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
pass=0; fail=0
check() { if [ "$2" = 0 ]; then echo "ok   $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi; }
printf '(module hello)\n(defn main [] (-> i64) (when (> 2 1) 0) 0)\n' > "$work/hello.coil"
printf '(module broken)\n(defn main [] (-> i64) missing)\n' > "$work/broken.coil"
cd "$work" || exit 1

"$cap" "$rewrite" build hello.coil -o hello --timings > out 2> err
status=$?
check "a build with --timings succeeds and says what it wrote" $([ $status = 0 ] && grep -Eq "^ +Built  hello  " err; echo $?)
# The table comes after what the build says it wrote.
sed -i.said '/^ *Built  hello  /d' err
check "the table opens with a blank line, the title and the header" \
  $([ "$(sed -n 1p err)" = "" ] && sed -n 2p err | grep -Eq '^coil timings \(inclusive; wall [0-9]+\.[0-9]{2}ms; threaded spans can exceed wall\)$' \
    && [ "$(sed -n 3p err)" = "      ms     %  calls  phase" ]; echo $?)
rows=$(sed -n '4,$p' err | grep -v ' spans under 0.01 ms not shown$')
check "every row is milliseconds, percent, calls and an indented name" \
  $(echo "$rows" | grep -Evq '^ {0,4}[0-9]+\.[0-9]{2} {1,4}[0-9]+%  {1,5}[0-9]+  ( {2})*[a-z.-]+$'; [ $? = 1 ]; echo $?)
phases=$(echo "$rows" | sed -E 's/^.*[0-9]+  ([a-z])/\1/' | tr '\n' ' ')
check "the phases come in order, at the top level" \
  $(echo "$phases" | grep -q 'driver.setup .*frontend.load .*frontend.check .*backend.lower .*backend.codegen .*driver.link'; echo $?)
check "the library's macros expanding are a span inside loading" \
  $(echo "$rows" | grep -Eq '^ *[0-9.]+ +[0-9]+% +[0-9]+    meta\.macros$'; echo $?)

"$cap" "$rewrite" build broken.coil -o broken --timings > out 2> err
status=$?
check "a failing compile still prints its table after its mistake" \
  $([ $status = 1 ] && grep -q "unbound variable" err && grep -q '^      ms     %  calls  phase$' err && grep -q 'frontend.load$' err; echo $?)

"$cap" "$rewrite" build hello.coil -o hello > out 2> err
check "without --timings no table is printed" \
  $(grep -Eq "^ +Built  hello  " err && [ "$(wc -l < err)" -eq 1 ]; echo $?)

cp hello.coil other.coil
"$cap" "$rewrite" check hello.coil other.coil --timings > out 2> err
check "each file checked alone prints a table of its own, its parent none" \
  $([ "$(grep -c '^      ms     %  calls  phase$' err)" = 2 ]; echo $?)

echo "timings: $pass passed, $fail failed"
[ $fail -eq 0 ]
