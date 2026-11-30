#!/bin/bash
# The reference's own test programs (tests): each program with a main
# is built by both compilers and run, and must exit and print the same, or
# both must reject it with the same first error; each test file runs under
# `coil test` and `rewrite test`, whose summaries must be the same.
# Usage: src/compiler/tests/reference-programs.sh [-q] [PATH-SUBSTRING]
here=$(cd "$(dirname "$0")/../../.." && pwd)
rewrite="${REWRITE:-$here/src/compiler/build/debug/rewrite}"
# Every run of this compiler, and of what it built, under a memory and time ceiling.
cap="$here/src/compiler/tests/capped.sh"
quiet=
if [ "${1:-}" = -q ]; then quiet=1; shift; fi
filter=${1:-}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$here/tests" || exit 1
pass=0; fail=0
ok() { pass=$((pass+1)); [ -n "$quiet" ] || echo "ok   $1"; }
bad() { fail=$((fail+1)); echo "FAIL $1: $2"; }
for f in $(find meta simd stdlib prop readers cabi backend comprehensive diag/link diag/no-hang -maxdepth 1 -name '*.coil' | sort); do
  case "$f" in *"$filter"*) ;; *) continue ;; esac
  if grep -q "(deftest\|(defprop" "$f"; then
    timeout 600 coil test "$f" > "$tmp/ref" 2>&1; r=$?
    CAP_SECONDS=600 "$cap" "$rewrite" test "$f" > "$tmp/ours" 2>&1; o=$?
    rs=$(grep "test result" "$tmp/ref" | tail -1); os=$(grep "test result" "$tmp/ours" | tail -1)
    if [ $r = $o ] && [ "$rs" = "$os" ]; then ok "$f"; else bad "$f" "exit $o (reference $r): ${os:-$(head -1 "$tmp/ours")} vs ${rs:-$(head -1 "$tmp/ref")}"; fi
  elif grep -q "(defn main" "$f"; then
    timeout 300 coil build "$f" -o "$tmp/ref-bin" > "$tmp/ref-build" 2>&1; rb=$?
    CAP_SECONDS=300 "$cap" "$rewrite" build "$f" -o "$tmp/ours-bin" > "$tmp/ours-build" 2>&1; ob=$?
    if [ $rb != 0 ] || [ $ob != 0 ]; then
      re=$(grep -m1 "^error" "$tmp/ref-build"); oe=$(grep -m1 "^error" "$tmp/ours-build")
      if [ $rb != 0 ] && [ $ob != 0 ] && [ "$re" = "$oe" ]; then ok "$f (rejected alike)"
      else bad "$f" "build: ours $ob [${oe:0:150}] reference $rb [${re:0:150}]"; fi
      continue
    fi
    (cd "$(dirname "$f")" && timeout 60 "$tmp/ref-bin" > "$tmp/ref-out" 2>&1); r=$?
    (cd "$(dirname "$f")" && CAP_SECONDS=60 "$cap" "$tmp/ours-bin" > "$tmp/ours-out" 2>&1); o=$?
    if [ $r = $o ] && cmp -s "$tmp/ref-out" "$tmp/ours-out"; then ok "$f"
    else bad "$f" "exit $o (reference $r), output $(cmp -s "$tmp/ref-out" "$tmp/ours-out" && echo same || echo differs)"; fi
  fi
done
echo "$pass passed, $fail failed"
[ $fail = 0 ]
