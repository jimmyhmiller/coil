#!/bin/bash
# Real Coil projects next to this one, each built by the reference (`coil
# build`) and by the rewrite, and run where running them only prints:
# their outputs must be the same. GUI apps and daemons are built, not run.
# Usage: tests/real-projects.sh [NAME-SUBSTRING]
here=$(cd "$(dirname "$0")/.." && pwd)
projects=$(cd "$here/.." && pwd)
rewrite="${REWRITE:-$here/build/debug/rewrite}"
filter=${1:-}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
pass=0; fail=0

# build NAME: both compilers build ../NAME into $tmp/NAME-ref and $tmp/NAME-ours.
build() {
  local name=$1
  (cd "$projects/$name" && coil build -o "$tmp/$name-ref" > "$tmp/$name-ref.log" 2>&1) || { echo "FAIL $name: the reference does not build it"; return 1; }
  (cd "$projects/$name" && "$rewrite" build . -o "$tmp/$name-ours" > "$tmp/$name-ours.log" 2>&1) || { echo "FAIL $name: $(head -1 "$tmp/$name-ours.log")"; return 1; }
}

# same NAME LABEL ARGS...: both builds run with ARGS in the project, the same output.
same() {
  local name=$1 label=$2; shift 2
  (cd "$projects/$name" && "$tmp/$name-ref" "$@" > "$tmp/out-ref" 2>&1); local r=$?
  (cd "$projects/$name" && "$tmp/$name-ours" "$@" > "$tmp/out-ours" 2>&1); local o=$?
  if [ $r = $o ] && cmp -s "$tmp/out-ref" "$tmp/out-ours"; then return 0; fi
  echo "FAIL $name $label: exit $o (reference $r), output $(cmp -s "$tmp/out-ref" "$tmp/out-ours" && echo same || echo differs)"
  return 1
}

check() {
  local name=$1; shift
  case "$name" in *"$filter"*) ;; *) return ;; esac
  if build "$name" && "$@"; then echo "ok   $name"; pass=$((pass+1)); else fail=$((fail+1)); fi
}

difflang() {
  same difflang selftest selftest && same difflang fuzz fuzz 1 200 && same difflang compile compile programs/js.dl js
}
bundler() {
  local ok=0
  for app in "named.js --minify" "d3.js --minify" "cjs.js --format=esm" "exrx.js"; do
    set -- $app
    (cd "$projects/high-level-lang" && "$tmp/high-level-lang-ref" "tests/apps/$1" "${@:2}" --outfile="$tmp/bundle.js" > /dev/null 2>&1 && mv "$tmp/bundle.js" "$tmp/bundle-ref.js")
    (cd "$projects/high-level-lang" && "$tmp/high-level-lang-ours" "tests/apps/$1" "${@:2}" --outfile="$tmp/bundle.js" > /dev/null 2>&1 && mv "$tmp/bundle.js" "$tmp/bundle-ours.js")
    cmp -s "$tmp/bundle-ref.js" "$tmp/bundle-ours.js" || { echo "FAIL high-level-lang: $app bundles differently"; ok=1; }
  done
  return $ok
}
fuzzer() { same coil-stogir-declarative fuzz 200 1; }
factory() { same coil-factory version --version && same coil-factory help --help; }
built() { return 0; }

check difflang difflang
check high-level-lang bundler
check coil-stogir-declarative fuzzer
check coil-factory factory
check async-rust-debugger built
check ai-markdown built
check lith built
check term-rewriting built
check live-coil built
echo "$pass passed, $fail failed"
[ $fail = 0 ]
