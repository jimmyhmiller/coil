#!/bin/bash
# The reference compiler's own conformance scripts (scripts/tests),
# run against this compiler: each passes the compiler as COIL, here a
# wrapper that runs build/debug/rewrite under src/compiler/tests/capped.sh. Prints each
# suite's passing and failing checks; the full output is kept in OUT_DIR.
# Usage: src/compiler/tests/reference-harness.sh [SUITE...]   (meta readers projects cli:SECTION
#        oracle:diag:SET oracle:corpus:LANE ...)
here=$(cd "$(dirname "$0")/../../.." && pwd)
coil_root=$here
out_dir=${OUT_DIR:-$(mktemp -d)}
mkdir -p "$out_dir"
export COIL_STDLIB="${COIL_STDLIB:-$coil_root/src/stdlib}"
wrapper="$out_dir/coil"
# The compiler runs as the wrapper (its argv[0]), so it looks for the tools
# it runs beside the wrapper, as it would beside itself.
cat > "$wrapper" <<EOF
#!/bin/bash
CAP_ARGV0="\$0" exec "$here/src/compiler/tests/capped.sh" "${REWRITE:-$here/src/compiler/build/debug/rewrite}" "\$@"
EOF
chmod +x "$wrapper"
# The tools `coil NAME` runs beside the compiler, beside the wrapper too.
for tool in coil-fmt coil-balance; do
  printf '#!/bin/bash\nexec "%s" "%s" "$@"\n' "$here/src/compiler/tests/capped.sh" \
    "$(dirname "${REWRITE:-$here/src/compiler/build/debug/rewrite}")/$tool" > "$out_dir/$tool"
  chmod +x "$out_dir/$tool"
done
cli_sections="run usage reference new-project check fmt lint objects cross cimport cexport debuginfo sanitizers safety-traps debug-checks debug-allocator crash test-runner fuzz"
suites=${*:-"meta readers projects $(for s in $cli_sections; do printf 'cli:%s ' "$s"; done)"}
total_ok=0; total_fail=0
for suite in $suites; do
  case "$suite" in
    cli:*) script="scripts/tests/fast/cli.sh"; arg=${suite#cli:} ;;
    # The reference's oracle: its diagnostic goldens and its corpus lanes.
    oracle:*)
      log="$out_dir/${suite//:/-}.txt"
      what=${suite#oracle:}
      (cd "$coil_root" && COIL="$wrapper" timeout 3600 python3 scripts/oracle.py ${what%%:*} $([ "${what%%:*}" = diag ] && echo gate) ${what#*:} --compiler "$wrapper" > "$log" 2>&1)
      ok=$(grep -cE '^ *ok ' "$log"); fail=$(grep -cE '^ *FAIL ' "$log")
      total_ok=$((total_ok + ok)); total_fail=$((total_fail + fail))
      printf '%-22s %4d ok %4d failed\n' "$suite" "$ok" "$fail"
      continue ;;
    *) script="scripts/tests/fast/$suite.sh"; arg= ;;
  esac
  log="$out_dir/${suite//:/-}.txt"
  (cd "$coil_root" && COIL="$wrapper" timeout 3600 bash "$script" $arg > "$log" 2>&1)
  ok=$(grep -cE '^ *ok ' "$log"); fail=$(grep -cE '^ *FAIL ' "$log")
  total_ok=$((total_ok + ok)); total_fail=$((total_fail + fail))
  printf '%-22s %4d ok %4d failed\n' "$suite" "$ok" "$fail"
done
echo "total: $total_ok ok, $total_fail failed (logs in $out_dir)"
