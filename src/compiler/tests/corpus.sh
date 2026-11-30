#!/bin/sh
# Run the reference compiler's runtime corpus (tests/corpus) through the
# rewrite, natively and through LLVM (as one module, and optimized in
# partitions, src/partitions.logic), comparing stdout and exit status with
# the reference outputs recorded there.
# Usage: src/compiler/tests/corpus.sh [NAME-SUBSTRING]
root=$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)
corpus="$root/tests/corpus"
rewrite="${REWRITE:-$root/src/compiler/build/debug/rewrite}"
# Every run of this compiler, and of what it built, under a memory and time ceiling.
cap="$root/src/compiler/tests/capped.sh"
filter=${1:-}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
pass=0; fail=0
for t in "$corpus"/*.coil; do
  name=$(basename "$t" .coil)
  case "$name" in *"$filter"*) ;; *) continue ;; esac
  want_out="$corpus/reference/$name.stdout"
  want_exit=$(cat "$corpus/reference/$name.exit" 2>/dev/null || echo 0)
  for backend in native llvm partitions; do
    lane="--backend $backend"; [ $backend = partitions ] && lane="--backend llvm --release"
    if ! COIL_PARALLEL_CODEGEN_MIN_FUNCTIONS=1 "$cap" $rewrite build "$t" -o "$tmp/$name-$backend" $lane >"$tmp/build.log" 2>&1; then
      fail=$((fail+1)); echo "FAIL $name/$backend: build: $(head -2 "$tmp/build.log" | tr '\n' ' ')"; continue
    fi
    # Arguments the corpus list gives a program, after `--`.
    args=$(sed -n "s/^$name\.coil.* -- //p" "$corpus/corpus.txt" | head -1)
    (cd "$corpus" && "$tmp/$name-$backend" $args >"$tmp/out" 2>/dev/null); got=$?
    if [ "$got" != "$want_exit" ]; then
      fail=$((fail+1)); echo "FAIL $name/$backend: exit $got, want $want_exit"; continue
    fi
    if ! cmp -s "$tmp/out" "$want_out"; then
      fail=$((fail+1)); echo "FAIL $name/$backend: stdout differs"; diff "$tmp/out" "$want_out" | head -5; continue
    fi
    pass=$((pass+1)); echo "ok   $name/$backend"
  done
done
echo "$pass passed, $fail failed"
[ $fail = 0 ]
