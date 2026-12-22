#!/bin/bash
# What each form of the logic language means (compiler-tests/logic-forms/forms.logic):
# each check's line is `ok`, or what it gave and what was wanted.
# Usage: compiler-tests/logic-forms.sh COMPILER
here=$(cd "$(dirname "$0")/.." && pwd)
coil=${1:?usage: compiler-tests/logic-forms.sh COMPILER}
case $coil in /*) ;; *) [ -x "$coil" ] && coil=$PWD/$coil ;; esac
work=$(mktemp -d) || exit 1
trap 'rm -rf "$work"' EXIT
cd "$here/compiler-tests/logic-forms" || exit 1
if ! CAP_SECONDS=100 "$here/compiler-tests/capped.sh" "$coil" build -o "$work/forms" --quiet; then echo "logic-forms: does not build"; exit 1; fi
said=$("$work/forms"); status=$?
if [ $status -ne 0 ]; then printf '%s\n' "$said" | grep -v '^ok '; echo "logic-forms: FAILED (exit $status)"; exit 1; fi
checks=$(printf '%s\n' "$said" | grep -c '^ok ')
if [ "$checks" -eq 0 ]; then echo "logic-forms: no check ran"; exit 1; fi
echo "$checks forms mean what they say"
