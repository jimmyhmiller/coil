#!/usr/bin/env bash
# The repository's build and test tool. It is written in Coil (scripts/dev/), built
# by the `coil` on PATH into build/dev/coil-dev whenever its sources change, and
# run from the repository's root. `scripts/dev.sh` with no arguments lists commands.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
tool="$root/build/dev/coil-dev"
if [ ! -x "$tool" ] || [ -n "$(find "$root/scripts/dev" -type f -newer "$tool" | head -1)" ]; then
  mkdir -p "$root/build/dev"
  (cd "$root/scripts/dev" && coil build -O1 -o "$tool")
fi
cd "$root"
exec "$tool" "$@"
