#!/usr/bin/env bash
# Build the compiler from a stage zero and prove it reproduces itself, then
# install it.
#
# The compiler is the package src/compiler (its Coil.toml, src/ and dsls/,
# with the native backend it pins, scripts/compiler/native_backend.py), a package
# of its own beside the workspace.
# Stage zero is any compiler that builds it:
#   1. $STAGE0, when set;
#   2. bootstrap/seeds/native/coil-seed (coil-seed-linux-x86_64 on Linux), the
#      committed prebuilt compiler, when it builds this tree
#      (scripts/compiler/refresh-seed.sh keeps it able to);
#   3. the `coil` on PATH.
# Stage zero is not trusted: stage 1 (built by stage zero) builds stage 2, and
# the objects stage 1 and stage 2 make of the compiler must be the same bytes.
#
# Requirements: LLVM (llvm-config on PATH; the compiler links libLLVM, as
# Coil.toml's [native-dependencies] says) and a C toolchain (cc).
#
# Usage: scripts/compiler/rebootstrap.sh [install-dest]      (default dest: build/bin/coil)
#        STAGE0=/path/to/coil scripts/compiler/rebootstrap.sh
# A successful fixed-point build installs both install-dest and the user-level `coil`
# selected by `scripts/dev.py install`. Set COIL_SKIP_INSTALL=1 to keep the verified
# artifact local to the checkout and leave the user-level toolchain untouched.
set -uo pipefail
. "$(dirname "$0")/./clear-project-config.sh"
cd "$(dirname "$0")/../.."
# The sources this build starts from; recorded beside the result so an install
# can never pair the compiler with different ones.
TOOLCHAIN_STAMP=$(python3 scripts/compiler/toolchain_stamp.py stamp)
# The committed seed for this host.
case "$(uname -s):$(uname -m)" in
  Linux:x86_64) SEED=bootstrap/seeds/native/coil-seed-linux-x86_64 ;;
  *) SEED=bootstrap/seeds/native/coil-seed ;;
esac
# Stage compilers land in /tmp; give /tmp the toolchain library they resolve against.
. scripts/compiler/stage-lib.sh

# Each invocation owns its stage artifacts, so overlapping bootstraps cannot
# replace a compiler while another invocation is executing it.
RUN_DIR=$(mktemp -d /tmp/coil-rebootstrap.XXXXXX) \
  || { echo "cannot create bootstrap stage directory"; exit 1; }
RB1="$RUN_DIR/coil-rb1"
RL2="$RUN_DIR/coil-rl2"
cleanup_run_dir() {
  stage_lib_cleanup
  rm -rf "$RUN_DIR"
}
trap cleanup_run_dir EXIT

# A build of the compiler's package (src/compiler) by COMPILER, optimized, to OUT.
build_with() {
  local compiler="$1" out="$2"
  (cd src/compiler && "$compiler" build . --release -o "$out" --quiet)
}

echo "=== stage1: stage0 builds the compiler ==="
STAGE0_SOURCE=
if [ -n "${STAGE0:-}" ]; then
  STAGE0_SOURCE=explicit
  build_with "$STAGE0" "$RB1" || { echo "stage1 FAILED (stage0 $STAGE0)"; exit 1; }
else
  if [ -x "$SEED" ] && build_with "$PWD/$SEED" "$RB1" > "$RUN_DIR/seed.log" 2>&1; then
    STAGE0="$PWD/$SEED"
    STAGE0_SOURCE=seed
  else
    # A committed seed that cannot build the tree it ships with is stale. In CI
    # that is an error, never papered over with the installed compiler.
    echo "committed seed $SEED cannot build this tree: the seed is stale." >&2
    [ -f "$RUN_DIR/seed.log" ] && head -5 "$RUN_DIR/seed.log" >&2
    echo "Refresh it with scripts/compiler/refresh-seed.sh and commit it." >&2
    if [ "${CI:-}" = true ] || [ "${COIL_REQUIRE_FRESH_SEED:-0}" = 1 ]; then exit 1; fi
    STAGE0=$(command -v coil 2>/dev/null || true)
    [ -n "$STAGE0" ] || { echo "no stage0: no usable seed and no coil on PATH"; exit 1; }
    STAGE0_SOURCE=installed
    build_with "$STAGE0" "$RB1" || { echo "stage1 FAILED (stage0 $STAGE0)"; exit 1; }
  fi
fi
echo "stage0 = $STAGE0 ($STAGE0_SOURCE)"

echo "=== stage2: stage1 rebuilds the compiler ==="
build_with "$RB1" "$RL2" || { echo "stage2 FAILED"; exit 1; }

echo "=== FIXPOINT: the objects stage1 and stage2 make of the compiler ==="
# Both emissions can use the optimized reader libraries the release builds
# above put in the cache. The native object itself still uses the default
# optimization level. The two emissions are independent; run them at once.
(cd src/compiler && "$RB1" emit-obj . -o "$RUN_DIR/stage2.o" --backend native --meta-opt=3 --quiet) & stage2_pid=$!
(cd src/compiler && "$RL2" emit-obj . -o "$RUN_DIR/stage3.o" --backend native --meta-opt=3 --quiet) & stage3_pid=$!
wait "$stage2_pid" || { wait "$stage3_pid"; echo "stage2 object emission FAILED"; exit 1; }
wait "$stage3_pid" || { echo "stage3 object emission FAILED"; exit 1; }
cmp "$RUN_DIR/stage2.o" "$RUN_DIR/stage3.o" \
  || { echo "FIXPOINT FAIL: the objects differ"; exit 2; }
echo "  fixed point: PASS ($(wc -c < "$RUN_DIR/stage2.o") bytes)"

stage_lib_cleanup

DEST="${1:-build/bin/coil}"
# Install the stage-2 compiler, whose object stage 1's reproduced.
mkdir -p "$(dirname "$DEST")"
cp "$RL2" "$DEST"
printf '%s\n' "$TOOLCHAIN_STAMP" > "$DEST.toolchain"
# Re-sign after copy: macOS invalidates a Mach-O's ad-hoc signature on cp, and the
# kernel SIGKILLs a mis-signed binary. Re-sign so the installed compiler runs.
codesign -s - --force "$DEST" >/dev/null 2>&1 || true
echo "=== VERIFIED compiler installed -> $DEST ==="
if [ "${COIL_SKIP_INSTALL:-0}" = 1 ]; then
  echo "=== user-level install skipped (COIL_SKIP_INSTALL=1) ==="
else
  python3 scripts/dev.py install --source "$DEST" \
    || { echo "global install FAILED"; exit 1; }
  echo "=== VERIFIED compiler installed globally ==="
fi
