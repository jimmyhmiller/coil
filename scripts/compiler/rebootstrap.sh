#!/usr/bin/env bash
# Build the compiler from a stage zero and prove it reproduces itself.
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
# Requirements: a C toolchain (cc). The compiler links no LLVM, which is asked of the
# result: its LLVM backend runs LLVM's opt and llc, and nothing here needs them.
#
# With --short, for CI, stage 2 is the object stage 1 makes, linked: it makes the
# same object again, or this fails. That proves that the compiler makes itself again, but not
# that a release build of it by itself works: the one left at dest is stage 1, which stage
# zero built. No toolchain is installed from it for a user.
#
# With --no-fixpoint, for CI's Mac, stage 1 is all there is: what stage zero built, not
# shown to make itself again.
#
# Usage: scripts/compiler/rebootstrap.sh [--short | --no-fixpoint] [dest]      (default dest: build/bin/coil)
#        STAGE0=/path/to/coil scripts/compiler/rebootstrap.sh
# The verified compiler goes to dest, with the coil-NAME tools of the same build
# beside it. `scripts/dev.py build full` runs this and installs them for the user.
set -uo pipefail
SHORT=
NO_FIXPOINT=
case "${1:-}" in
  --short) SHORT=1; shift ;;
  --no-fixpoint) NO_FIXPOINT=1; shift ;;
esac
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
# Each invocation owns its stage artifacts, so overlapping bootstraps cannot
# replace a compiler while another invocation is executing it.
RUN_DIR=$(mktemp -d /tmp/coil-rebootstrap.XXXXXX) \
  || { echo "cannot create bootstrap stage directory"; exit 1; }
RB1="$RUN_DIR/bin/coil-rb1"
RL2="$RUN_DIR/bin/coil-rl2"
cleanup_run_dir() {
  rm -rf "$RUN_DIR"
}
trap cleanup_run_dir EXIT
bash scripts/compiler/stage-lib.sh "$RUN_DIR" || exit 1

# A build of the compiler's package (src/compiler) by COMPILER, optimized, to OUT.
build_with() {
  local compiler="$1" out="$2" stdlib="$PWD/src/stdlib"
  (cd "${3:-src/compiler}" && COIL_STDLIB="$stdlib" "$compiler" build . --release -o "$out" --quiet)
}
# The package without its tools (Coil.toml's [artifacts]), which nobody runs from stage 1.
BARE="$RUN_DIR/package"
mkdir "$BARE" || exit 1
for part in src dsls prelude.coil; do ln -s "$PWD/src/compiler/$part" "$BARE/$part"; done
awk '/^\[/ { tools = /^\[artifacts\./ } !tools' src/compiler/Coil.toml > "$BARE/Coil.toml"

echo "=== stage1: stage0 builds the compiler ==="
STAGE0_SOURCE=
if [ -n "${STAGE0:-}" ]; then
  STAGE0_SOURCE=explicit
  build_with "$STAGE0" "$RB1" "$BARE" || { echo "stage1 FAILED (stage0 $STAGE0)"; exit 1; }
else
  if [ -x "$SEED" ] && build_with "$PWD/$SEED" "$RB1" "$BARE" > "$RUN_DIR/seed.log" 2>&1; then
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
    build_with "$STAGE0" "$RB1" "$BARE" || { echo "stage1 FAILED (stage0 $STAGE0)"; exit 1; }
  fi
fi
echo "stage0 = $STAGE0 ($STAGE0_SOURCE)"

# The object of the compiler that COMPILER makes, to OUT. It is of the default
# optimization level; the languages' compilers are optimized, as a release build has them.
object_with() {
  (cd src/compiler && COIL_STDLIB="$PWD/../stdlib" "$1" emit-obj . -o "$2" --backend native --meta-opt=3 --quiet)
}

if [ -n "$NO_FIXPOINT" ]; then
  echo "=== no FIXPOINT: asked for stage1 only ==="
elif [ -n "$SHORT" ]; then
  echo "=== stage2: the object stage1 makes of the compiler, linked ==="
  object_with "$RB1" "$RUN_DIR/stage2.o" || { echo "stage2 object emission FAILED"; exit 1; }
  libraries=
  [ "$(uname -s)" = Darwin ] || libraries="-lm -lpthread -ldl"
  # shellcheck disable=SC2086
  cc -o "$RL2" "$RUN_DIR/stage2.o" $libraries || { echo "stage2 link FAILED"; exit 1; }
  echo "=== FIXPOINT: the objects stage1 and stage2 make of the compiler ==="
  object_with "$RL2" "$RUN_DIR/stage3.o" || { echo "stage3 object emission FAILED"; exit 1; }
else
  echo "=== stage2: stage1 rebuilds the compiler ==="
  build_with "$RB1" "$RL2" || { echo "stage2 FAILED"; exit 1; }

  echo "=== FIXPOINT: the objects stage1 and stage2 make of the compiler ==="
  # The two emissions are independent, and each takes up to 10 GB: at once where there is
  # room for both, as there is not on GitHub's machines.
  if [ "$(uname -s)" = Darwin ]; then memory=$(($(sysctl -n hw.memsize) / 1048576))
  else memory=$(($(awk '/^MemTotal:/ { print $2 }' /proc/meminfo) / 1024)); fi
  object_with "$RB1" "$RUN_DIR/stage2.o" & stage2_pid=$!
  [ "$memory" -ge 30000 ] || wait "$stage2_pid" || { echo "stage2 object emission FAILED"; exit 1; }
  object_with "$RL2" "$RUN_DIR/stage3.o" & stage3_pid=$!
  wait "$stage2_pid" || { wait "$stage3_pid"; echo "stage2 object emission FAILED"; exit 1; }
  wait "$stage3_pid" || { echo "stage3 object emission FAILED"; exit 1; }
fi
if [ -z "$NO_FIXPOINT" ]; then
  cmp "$RUN_DIR/stage2.o" "$RUN_DIR/stage3.o" \
    || { echo "FIXPOINT FAIL: the objects differ"; exit 2; }
  echo "  fixed point: PASS ($(wc -c < "$RUN_DIR/stage2.o") bytes)"
fi

# The release build that is left at dest: stage 2, or stage 1 when --short or --no-fixpoint.
if [ -n "$SHORT$NO_FIXPOINT" ]; then RESULT="$RB1"; else RESULT="$RL2"; fi

echo "=== NO LLVM: the compiler links none ==="
if [ "$(uname -s)" = Darwin ]; then links=$(otool -L "$RESULT"); else links=$(ldd "$RESULT"); fi \
  || { echo "cannot say what the compiler links"; exit 3; }
case "$links" in
  *LLVM*) echo "  FAIL: LLVM is linked:"; printf '%s\n' "$links"; exit 3 ;;
  *libSystem*|*libc.so*) echo "  ok" ;;
  *) echo "  FAIL: no C library among what it links:"; printf '%s\n' "$links"; exit 3 ;;
esac

DEST="${1:-build/bin/coil}"
mkdir -p "$(dirname "$DEST")"
cp "$RESULT" "$DEST"
printf '%s\n' "$TOOLCHAIN_STAMP" > "$DEST.toolchain"
# Re-sign after copy: macOS invalidates a Mach-O's ad-hoc signature on cp, and the
# kernel SIGKILLs a mis-signed binary. Re-sign so the installed compiler runs.
codesign -s - --force "$DEST" >/dev/null 2>&1 || true
if [ -n "$NO_FIXPOINT" ]; then echo "=== stage1 compiler -> $DEST ==="; else echo "=== VERIFIED compiler -> $DEST ==="; fi
