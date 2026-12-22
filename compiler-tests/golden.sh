#!/bin/bash
# The reference's diagnostic goldens (tests/diag) checked against this
# compiler by the reference's own oracle, one input or a set at a time; and
# this repository's own diagnostic cases (tests/parity/*.coil), each checked
# by the reference (`coil`) and by this compiler, whose output and exit
# status must be the same, byte for byte. A case with a STEM.expected beside
# it is one this compiler says better than the reference by design (a type
# said at the type, with what to write): its output and exit status must be
# that file's, and the reference is not asked. A place in the library is held
# there by the text it is of, not its line (located.py). With BLESS=1, such a
# file is written anew from what this compiler says, to be read before it is kept.
# Usage: compiler-tests/golden.sh [compile|link|no-hang|parity|all] [STEM...]
here=$(cd "$(dirname "$0")/.." && pwd)
set_name=${1:-all}; shift
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat > "$work/coil" <<WRAP
#!/bin/bash
CAP_ARGV0="\$0" exec "$here/compiler-tests/capped.sh" "${REWRITE:-$here/src/compiler/build/debug/rewrite}" "\$@"
WRAP
chmod +x "$work/coil"
status=0
if [ "$set_name" != parity ]; then
  only=()
  for stem in "$@"; do only+=(--only "$stem"); done
  (cd "$here" && COIL="$work/coil" python3 scripts/oracle.py diag gate "$set_name" --compiler "$work/coil" "${only[@]}") || status=1
fi
if [ "$set_name" = parity ] || [ "$set_name" = all ]; then
  # Each case is checked from its directory, so both name it alike.
  cd "$here/compiler-tests/parity" || exit 1
  passed=0; failed=0
  for f in *.coil; do
    stem=${f%.coil}
    if [ $# -gt 0 ]; then
      wanted=0
      for s in "$@"; do [ "$s" = "$stem" ] && wanted=1; done
      [ $wanted = 1 ] || continue
    fi
    got=$("$work/coil" check "$f" 2>&1; echo "exit: $?")
    if [ -f "$stem.expected" ]; then
      case $got in *'<bundled '*) got=$(printf '%s\n' "$got" | python3 "$here/compiler-tests/located.py") ;; esac
      [ "${BLESS:-}" = 1 ] && printf '%s\n' "$got" > "$stem.expected"
      want=$(cat "$stem.expected")
    else
      want=$(timeout 120 coil check "$f" 2>&1; echo "exit: $?")
    fi
    if [ "$want" = "$got" ]; then
      passed=$((passed+1)); echo "ok   tests/parity/$f"
    else
      failed=$((failed+1)); status=1
      echo "FAIL tests/parity/$f"
      diff <(echo "$want") <(echo "$got") | sed 's/^/    /' | head -40
    fi
  done
  echo "diag parity: $passed passed, $failed failed"
fi
exit $status
