#!/bin/bash
# The reference's diagnostic goldens (../coil/tests/diag) checked against this
# compiler by the reference's own oracle, one input or a set at a time.
# Usage: tests/golden.sh [compile|link|no-hang|all] [STEM...]
here=$(cd "$(dirname "$0")/.." && pwd)
set_name=${1:-all}; shift
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat > "$work/coil" <<WRAP
#!/bin/bash
CAP_ARGV0="\$0" exec "$here/tests/capped.sh" "${REWRITE:-$here/build/debug/rewrite}" "\$@"
WRAP
chmod +x "$work/coil"
only=()
for stem in "$@"; do only+=(--only "$stem"); done
cd "$here/../coil" && COIL="$work/coil" python3 scripts/oracle.py diag gate "$set_name" --compiler "$work/coil" "${only[@]}"
