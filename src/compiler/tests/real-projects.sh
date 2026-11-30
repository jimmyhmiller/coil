#!/bin/bash
# Real Coil projects next to this one, each built by the reference (`coil
# build`) and by the rewrite, and run where running them only prints:
# their outputs must be the same; and the projects' own test suites, run by
# `coil test` and by `rewrite test`. GUI apps and daemons are built, not run.
# Usage: src/compiler/tests/real-projects.sh [NAME-SUBSTRING]
here=$(cd "$(dirname "$0")/../../.." && pwd)
projects=$(cd "$here/.." && pwd)
rewrite="${REWRITE:-$here/src/compiler/build/debug/rewrite}"
# Every run of this compiler, and of what it built, under a memory and time ceiling.
cap="$here/src/compiler/tests/capped.sh"
# A whole project builds in more than a test program.
export CAP_MB=${CAP_MB:-6144}
filter=${1:-}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
pass=0; fail=0

# build NAME: both compilers build ../NAME into $tmp/NAME-ref and $tmp/NAME-ours.
build() {
  local name=$1
  (cd "$projects/$name" && coil build -o "$tmp/$name-ref" > "$tmp/$name-ref.log" 2>&1) || { echo "FAIL $name: the reference does not build it"; return 1; }
  (cd "$projects/$name" && CAP_SECONDS=900 "$cap" "$rewrite" build . -o "$tmp/$name-ours" > "$tmp/$name-ours.log" 2>&1) || { echo "FAIL $name: $(head -1 "$tmp/$name-ours.log")"; return 1; }
}

# same NAME LABEL ARGS...: both builds run with ARGS in the project, the same output.
same() {
  local name=$1 label=$2; shift 2
  (cd "$projects/$name" && "$tmp/$name-ref" "$@" > "$tmp/out-ref" 2>&1); local r=$?
  (cd "$projects/$name" && "$cap" "$tmp/$name-ours" "$@" > "$tmp/out-ours" 2>&1); local o=$?
  if [ $r = $o ] && cmp -s "$tmp/out-ref" "$tmp/out-ours"; then return 0; fi
  echo "FAIL $name $label: exit $o (reference $r), output $(cmp -s "$tmp/out-ref" "$tmp/out-ours" && echo same || echo differs)"
  return 1
}

check() {
  local name=$1; shift
  case "$name" in *"$filter"*) ;; *) return ;; esac
  # A suite check builds nothing itself: `test` builds the project's tests.
  if [ "$1" = suite_of ]; then
    if suite "$2"; then echo "ok   $name"; pass=$((pass+1)); else fail=$((fail+1)); fi
    return
  fi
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
# suite NAME: the project's own tests, `coil test` against `rewrite test`
# (a panic's stack frames left out).
suite() {
  local name=$1
  (cd "$projects/$name" && timeout 900 coil test > "$tmp/suite-ref" 2>&1); local r=$?
  (cd "$projects/$name" && CAP_SECONDS=900 "$cap" "$rewrite" test > "$tmp/suite-ours" 2>&1); local o=$?
  grep -Ev '^[0-9]+ +[^ ]+ +0x[0-9a-f]+ ' "$tmp/suite-ref" > "$tmp/suite-ref.kept"
  grep -Ev '^[0-9]+ +[^ ]+ +0x[0-9a-f]+ ' "$tmp/suite-ours" > "$tmp/suite-ours.kept"
  if [ $r = $o ] && cmp -s "$tmp/suite-ref.kept" "$tmp/suite-ours.kept"; then return 0; fi
  echo "FAIL $name tests: exit $o (reference $r); $(grep 'test result' "$tmp/suite-ours" | tail -1) vs $(grep 'test result' "$tmp/suite-ref" | tail -1)"
  return 1
}

check difflang difflang
# high-level-lang needs about 9 GB to build, with either compiler (the
# reference peaks at 9 GB): it runs only when asked for by name, with
# CAP_MB raised to suit the machine.
case "$filter" in high-level-lang*) check high-level-lang bundler ;; *) ;; esac
check coil-stogir-declarative fuzzer
check coil-factory factory
check coil-factory-tests suite_of coil-factory
check async-rust-debugger built
check async-rust-debugger-tests suite_of async-rust-debugger
check ai-markdown built
check lith built
check lith-tests suite_of lith
check term-rewriting built
check term-rewriting-tests suite_of term-rewriting
check live-coil built
echo "$pass passed, $fail failed"
[ $fail = 0 ]
