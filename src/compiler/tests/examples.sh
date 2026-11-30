#!/bin/bash
# The reference repository's example programs (src/examples), built
# by the reference and by the rewrite, run with no input: exit status and
# output must agree. Each binary has the same name in its own directory, so
# a program that prints its argv[0] prints the same thing.
#   src/compiler/tests/examples.sh [name-substring] [--backend native|llvm]
here=$(cd "$(dirname "$0")/../../.." && pwd)
rewrite="${REWRITE:-$here/src/compiler/build/debug/rewrite}"
# Every run of this compiler, and of what it built, under a memory and time ceiling.
cap="$here/src/compiler/tests/capped.sh"
examples="$here/src/examples"
filter=""
backend=native
while [ $# -gt 0 ]; do
  case "$1" in
    --backend) backend=$2; shift 2 ;;
    *) filter=$1; shift ;;
  esac
done
tmp=$(mktemp -d)
mkdir -p "$tmp/ref" "$tmp/mine"
pass=0; fail=0; skip=0
cd "$examples"
for f in *.coil; do
  n=${f%.coil}
  [ -n "$filter" ] && [[ "$n" != *"$filter"* ]] && continue
  if ! timeout 120 coil build "$f" -o "$tmp/ref/$n" > "$tmp/ref.build" 2>&1; then
    echo "skip $n (the reference does not build it)"; skip=$((skip + 1)); continue
  fi
  if ! CAP_SECONDS=300 "$cap" "$rewrite" build "$f" -o "$tmp/mine/$n" --backend $backend > "$tmp/mine.build" 2>&1; then
    echo "FAIL $n build: $(grep -m1 'error\|panic' "$tmp/mine.build" | cut -c1-160)"; fail=$((fail + 1)); continue
  fi
  (cd "$tmp/ref" && timeout 20 "./$n" < /dev/null > "$tmp/ref.out" 2>&1); r=$?
  (cd "$tmp/mine" && CAP_SECONDS=20 "$cap" "./$n" < /dev/null > "$tmp/mine.out" 2>&1); m=$?
  if [ $r -ne $m ]; then echo "FAIL $n exit $m, want $r"; fail=$((fail + 1)); continue; fi
  if ! cmp -s "$tmp/ref.out" "$tmp/mine.out"; then echo "FAIL $n output differs"; fail=$((fail + 1)); continue; fi
  echo "ok   $n"; pass=$((pass + 1))
done
rm -rf "$tmp"
echo "$pass passed, $fail failed, $skip skipped"
[ $fail -eq 0 ]
