#!/bin/bash
# Every error of the reference's diagnostic programs, not only the first:
# each round compares the first error both compilers give, then removes the
# function it names, `in 'module.f'`, and checks again, until the reference
# accepts what is left, or names no function, or the two name different
# ones. Prints each message the two disagree on.
# Usage: src/compiler/tests/diag-all.sh [-q] [FILE-SUBSTRING]
here=$(cd "$(dirname "$0")/../../.." && pwd)
rewrite="${REWRITE:-$here/src/compiler/build/debug/rewrite}"
# Every run of this compiler, and of what it built, under a memory and time ceiling.
cap="$here/src/compiler/tests/capped.sh"
quiet=
if [ "${1:-}" = -q ]; then quiet=1; shift; fi
filter=${1:-}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$here/tests/diag" || exit 1
same=0; differ=0; missed=0
for f in compile/*.coil; do
  case "$f" in *"$filter"*) ;; *) continue ;; esac
  # Checked in place, so the support modules beside it are found.
  work="compile/.diag-all-$$-$(basename "$f")"
  cp "$f" "$work"
  for round in $(seq 1 60); do
    r=$(timeout 120 coil check "$work" 2>&1 | grep -m1 "^error" | sed 's/^error: //')
    [ -z "$r" ] && break
    o=$(CAP_SECONDS=120 "$cap" "$rewrite" check "$work" 2>&1 | grep -m1 "^error" | sed 's/^error: //')
    if [ "$r" = "$o" ]; then same=$((same+1)); [ -n "$quiet" ] || echo "ok   $f: ${r:0:100}"
    elif [ -z "$o" ]; then missed=$((missed+1)); echo "MISSED $f"; echo "  reference: ${r:0:200}"
    else differ=$((differ+1)); echo "DIFF $f"; echo "  reference: ${r:0:200}"; echo "  rewrite:   ${o:0:200}"; fi
    fn=$(printf '%s' "$r" | sed -n "s/^in '\([^']*\)'.*/\1/p; s/^function '\([^']*\)'.*/\1/p" | head -1)
    [ -z "$fn" ] && break
    # The function's own name: what follows the module's last dot.
    name=${fn##*.}
    python3 -I "$here/src/compiler/tests/remove-defn.py" "$work" "$name" || break
  done
  rm -f "$work"
done
echo "$same same, $differ differ, $missed missed"
