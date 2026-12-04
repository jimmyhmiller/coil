#!/bin/sh
# Differential tests. Each tests/programs/NAME.coil starts with comment lines:
#   ;; expect: N          the program exits with status N, printing what the
#                         reference's build prints
#   ;; ours: N            a reference bug (filed in coil-bugs) not copied: the
#                         reference refuses it or runs it wrong and is not asked;
#                         the rewrite's exits with status N, printing the lines
#                         given, each as
#   ;; prints: LINE
#   ;; error: TEXT        checking fails with a diagnostic containing TEXT
#   ;; build-error: TEXT  building fails so (static assertions run only then)
#   ;; run-error: TEXT    `run` fails so (both compilers; the rewrite's says TEXT)
#   ;; build-same         building fails, and both compilers say the same, byte for byte
#   ;; flags: ...         extra flags for the rewrite compiler
#   ;; reference-flags: ...  extra flags for the reference's build, of a program
#                         its default backend does not build
#   ;; refused: TEXT      a reference bug (filed in coil-bugs) not copied: the
#                         reference accepts it, the rewrite refuses it saying TEXT
#   ;; refused-at: L:C    ... at line L, column C
#   ;; reference-dies: TEXT  a reference bug (filed in coil-bugs) not copied:
#                         the reference's check dies of a signal, and the
#                         rewrite's refuses the program saying TEXT, at
#                         refused-at when given
# The reference compiler (`coil`) must agree with the expectation (but for
# `refused`); the rewrite must match it with the native backend and, for
# `expect`, the LLVM backend,
# both as one module and optimized in partitions (src/partitions.logic), each
# program split however few functions it has.
# Usage: compiler-tests/run.sh [-q] [NAME-SUBSTRING]
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
rewrite="${REWRITE:-$root/src/compiler/build/debug/rewrite}"
# Every run of this compiler, and of what it built, under a memory and time ceiling.
cap="$root/compiler-tests/capped.sh"
quiet=0
if [ "${1:-}" = "-q" ]; then quiet=1; shift; fi
filter=${1:-}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
pass=0; fail=0; failed=""
for t in "$root"/compiler-tests/programs/*.coil; do
  name=$(basename "$t" .coil)
  case "$name" in *"$filter"*) ;; *) continue ;; esac
  expect=$(sed -n 's/^;; expect: //p' "$t" | head -1)
  ours=$(sed -n 's/^;; ours: //p' "$t" | head -1)
  [ -z "$ours" ] || expect=$ours
  error=$(sed -n 's/^;; error: //p' "$t" | head -1)
  build_error=$(sed -n 's/^;; build-error: //p' "$t" | head -1)
  run_error=$(sed -n 's/^;; run-error: //p' "$t" | head -1)
  flags=$(sed -n 's/^;; flags: //p' "$t" | head -1)
  ref_flags=$(sed -n 's/^;; reference-flags: //p' "$t" | head -1)
  refused=$(sed -n 's/^;; refused: //p' "$t" | head -1)
  refused_at=$(sed -n 's/^;; refused-at: //p' "$t" | head -1)
  reference_dies=$(sed -n 's/^;; reference-dies: //p' "$t" | head -1)
  build_same=$(grep -c '^;; build-same' "$t")
  ok=1; why=""
  if [ -n "$expect" ]; then
    if [ -n "$ours" ]; then sed -n 's/^;; prints: //p' "$t" >"$tmp/ref.out"
    else
      coil build "$t" -o "$tmp/ref" $ref_flags >"$tmp/ref.log" 2>&1 && "$tmp/ref" >"$tmp/ref.out" 2>&1; got=$?
      [ "$got" = "$expect" ] || { ok=0; why="reference exited $got"; }
    fi
    for backend in native llvm partitions; do
      [ $ok = 1 ] || break
      lane="--backend $backend"; [ $backend = partitions ] && lane="--backend llvm --release"
      if COIL_PARALLEL_CODEGEN_MIN_FUNCTIONS=1 "$cap" $rewrite build "$t" -o "$tmp/$backend" $lane $flags >"$tmp/$backend.log" 2>&1; then
        "$tmp/$backend" >"$tmp/$backend.out" 2>&1; got=$?
        [ "$got" = "$expect" ] || { ok=0; why="$backend exited $got"; }
        [ $ok = 0 ] || cmp -s "$tmp/ref.out" "$tmp/$backend.out" || { ok=0; why="$backend printed $(head -c 200 "$tmp/$backend.out" | tr '\n' ' ') instead of $(head -c 200 "$tmp/ref.out" | tr '\n' ' ')"; }
      else
        ok=0; why="$backend failed to build: $(head -3 "$tmp/$backend.log" | tr '\n' ' ')"
      fi
    done
  elif [ -n "$run_error" ]; then
    if (cd "$tmp" && coil run "$t" >"$tmp/ref.log" 2>&1); then ok=0; why="reference ran it"; fi
    if (cd "$tmp" && "$cap" $rewrite run "$t" $flags >"$tmp/rw.log" 2>&1); then ok=0; why="rewrite ran it";
    elif ! grep -qF -- "$run_error" "$tmp/rw.log"; then ok=0; why="rewrite said: $(head -1 "$tmp/rw.log")"; fi
  elif [ "$build_same" != 0 ]; then
    coil build "$t" -o "$tmp/ref" >"$tmp/ref.log" 2>&1; ref_status=$?
    "$cap" $rewrite build "$t" -o "$tmp/rw" $flags >"$tmp/rw.log" 2>&1; rw_status=$?
    if [ $ref_status = 0 ]; then ok=0; why="reference built it";
    elif [ $rw_status != $ref_status ]; then ok=0; why="rewrite exited $rw_status, the reference $ref_status";
    elif ! cmp -s "$tmp/ref.log" "$tmp/rw.log"; then ok=0; why="rewrite said: $(head -c 300 "$tmp/rw.log" | tr '\n' ' ') instead of $(head -c 300 "$tmp/ref.log" | tr '\n' ' ')"; fi
  elif [ -n "$build_error" ]; then
    if coil build "$t" -o "$tmp/ref" >"$tmp/ref.log" 2>&1; then ok=0; why="reference built it"; fi
    if "$cap" $rewrite build "$t" -o "$tmp/rw" $flags >"$tmp/rw.log" 2>&1; then ok=0; why="rewrite built it";
    elif ! grep -qF -- "$build_error" "$tmp/rw.log"; then ok=0; why="rewrite said: $(head -1 "$tmp/rw.log")"; fi
  elif [ -n "$refused" ]; then
    # A reference bug filed in coil-bugs, not copied: the reference accepts
    # the program, and the rewrite refuses it, saying REFUSED (at REFUSED_AT,
    # LINE:COL, when given).
    if ! coil check "$t" >"$tmp/ref.log" 2>&1; then ok=0; why="reference refused it too: $(head -1 "$tmp/ref.log")"; fi
    if "$cap" $rewrite check "$t" $flags >"$tmp/rw.log" 2>&1; then ok=0; why="rewrite accepted it";
    elif ! grep -qF -- "$refused" "$tmp/rw.log"; then ok=0; why="rewrite said: $(head -1 "$tmp/rw.log")";
    elif [ -n "$refused_at" ] && ! grep -qF -- "$name.coil:$refused_at" "$tmp/rw.log"; then ok=0; why="rewrite said it at: $(grep -- '-->' "$tmp/rw.log" | head -1)"; fi
  elif [ -n "$reference_dies" ]; then
    # (its shell's report of the signal is not the test's)
    ref_status=$( (timeout 300 coil check "$t" >"$tmp/ref.log" 2>&1; echo $?) 2>/dev/null )
    if [ $ref_status -le 128 ] || [ $ref_status = 137 ]; then ok=0; why="reference exited $ref_status, not of a signal"; fi
    "$cap" $rewrite check "$t" $flags >"$tmp/rw.log" 2>&1; rw_status=$?
    if [ $rw_status = 0 ]; then ok=0; why="rewrite accepted it";
    elif [ $rw_status != 1 ]; then ok=0; why="rewrite exited $rw_status: $(head -1 "$tmp/rw.log")";
    elif ! grep -qF -- "$reference_dies" "$tmp/rw.log"; then ok=0; why="rewrite said: $(head -1 "$tmp/rw.log")";
    elif [ -n "$refused_at" ] && ! grep -qF -- "$name.coil:$refused_at" "$tmp/rw.log"; then ok=0; why="rewrite said it at: $(grep -- '-->' "$tmp/rw.log" | head -1)"; fi
  elif [ -n "$error" ]; then
    if coil check "$t" >"$tmp/ref.log" 2>&1; then ok=0; why="reference accepted it"; fi
    if "$cap" $rewrite check "$t" $flags >"$tmp/rw.log" 2>&1; then ok=0; why="rewrite accepted it";
    elif ! grep -qF -- "$error" "$tmp/rw.log"; then ok=0; why="rewrite said: $(head -1 "$tmp/rw.log")"; fi
  else
    ok=0; why="no expectation"
  fi
  if [ $ok = 1 ]; then pass=$((pass+1)); [ $quiet = 1 ] || echo "ok   $name";
  else fail=$((fail+1)); failed="$failed $name"; echo "FAIL $name: $why"; fi
done
echo "$pass passed, $fail failed"
[ $fail = 0 ]
