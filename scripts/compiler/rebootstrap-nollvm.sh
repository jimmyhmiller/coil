#!/usr/bin/env bash
# The LLVM-free bootstrap: build the compiler with no LLVM, prove it reproduces
# itself, and run the runtime corpus with it.
#
# The compiler built --jit=native links no libLLVM: compile-time code runs on the
# native backend (engine.loom: native_library), objects come from the native
# backend (cli.logic: default_backend), and a build that asks for LLVM is refused
# (no-llvm-object.loom). It needs only a C toolchain (cc) to link.
#
# Stage zero is any compiler that builds the compiler package:
#   1. $STAGE0, when set;
#   2. the committed LLVM-free seed for this host, bootstrap/seeds/native/
#      coil-seed-nollvm (macOS arm64) or coil-seed-nollvm-linux-x86_64, when it
#      builds this tree (scripts/compiler/refresh-seed.sh nollvm keeps it able to);
#   3. the `coil` on PATH.
# Stage zero is not trusted. Stage 1, which it builds, builds stage 2, and:
#   * NO-LLVM : stage 2 links no libLLVM (otool -L, or ldd on Linux);
#   * FIXPOINT: the objects stage 1 and stage 2 make of the compiler are the same bytes;
#   * GATE    : the runtime corpus passes on the native lanes with stage 2.
#
# With --short, for CI, there is no second stage and no fixpoint: what is asked of stage 2
# is asked of the compiler stage zero makes. `dev.py build full` proves the fixpoint there.
#
# Usage: scripts/compiler/rebootstrap-nollvm.sh [--short] [install-dest]   (default: build/bin/coil-nollvm)
#        STAGE0=/path/to/coil scripts/compiler/rebootstrap-nollvm.sh
set -uo pipefail
SHORT=
if [ "${1:-}" = --short ]; then SHORT=1; shift; fi
. "$(dirname "$0")/./clear-project-config.sh"
cd "$(dirname "$0")/../.."
TOOLCHAIN_STAMP=$(python3 scripts/compiler/toolchain_stamp.py stamp)
case "$(uname -s):$(uname -m)" in
  Darwin:arm64) SEED=bootstrap/seeds/native/coil-seed-nollvm; LINKS="otool -L" ;;
  Linux:x86_64) SEED=bootstrap/seeds/native/coil-seed-nollvm-linux-x86_64; LINKS="ldd" ;;
  *) echo "the LLVM-free bootstrap is unsupported on $(uname -s) $(uname -m)" >&2; exit 2 ;;
esac
RUN_DIR=$(mktemp -d /tmp/coil-rebootstrap-nollvm.XXXXXX) \
  || { echo "cannot create bootstrap stage directory"; exit 1; }
S1="$RUN_DIR/bin/coil-nl1"
S2="$RUN_DIR/bin/coil-nl2"
cleanup_run_dir() {
  rm -rf "$RUN_DIR"
}
trap cleanup_run_dir EXIT
bash scripts/compiler/stage-lib.sh "$RUN_DIR" || exit 1

# A build of the compiler's package by COMPILER, optimized and LLVM-free, to OUT.
build_with() {
  local compiler="$1" out="$2" stdlib="$PWD/src/stdlib"
  (cd src/compiler && COIL_STDLIB="$stdlib" "$compiler" build . --release --jit=native -o "$out" --quiet)
}

echo "=== stage1: stage0 builds the LLVM-free compiler ==="
STAGE0_SOURCE=
if [ -n "${STAGE0:-}" ]; then
  STAGE0_SOURCE=explicit
  build_with "$STAGE0" "$S1" || { echo "stage1 FAILED (stage0 $STAGE0)"; exit 1; }
else
  if [ -x "$SEED" ] && build_with "$PWD/$SEED" "$S1" > "$RUN_DIR/seed.log" 2>&1; then
    STAGE0="$PWD/$SEED"
    STAGE0_SOURCE=seed
  else
    echo "committed seed $SEED cannot build this tree: the seed is stale." >&2
    [ -f "$RUN_DIR/seed.log" ] && head -5 "$RUN_DIR/seed.log" >&2
    echo "Refresh it with scripts/compiler/refresh-seed.sh nollvm and commit it." >&2
    if [ "${CI:-}" = true ] || [ "${COIL_REQUIRE_FRESH_SEED:-0}" = 1 ]; then exit 1; fi
    STAGE0=$(command -v coil 2>/dev/null || true)
    [ -n "$STAGE0" ] || { echo "no stage0: no usable seed and no coil on PATH"; exit 1; }
    STAGE0_SOURCE=installed
    build_with "$STAGE0" "$S1" || { echo "stage1 FAILED (stage0 $STAGE0)"; exit 1; }
  fi
fi
echo "stage0 = $STAGE0 ($STAGE0_SOURCE)"

if [ -n "$SHORT" ]; then
  mv "$S1" "$S2"
else
  echo "=== stage2: stage1 rebuilds the LLVM-free compiler ==="
  build_with "$S1" "$S2" || { echo "stage2 FAILED"; exit 1; }
fi

echo "=== NO-LLVM: stage2 links no libLLVM ==="
links=$($LINKS "$S2") || { echo "  FAIL: $LINKS could not inspect stage2"; exit 3; }
case "$links" in
  *libLLVM*) echo "  FAIL: libLLVM is linked:"; printf '%s\n' "$links"; exit 3 ;;
esac
echo "  ok: links only$(printf '%s\n' "$links" | tail -n +2 | awk '{printf " %s", $1}')"

if [ -z "$SHORT" ]; then
echo "=== FIXPOINT: the objects stage1 and stage2 make of the compiler ==="
(cd src/compiler && "$S1" emit-obj . -o "$RUN_DIR/stage2.o" --backend native --jit=native --quiet) & stage2_pid=$!
(cd src/compiler && "$S2" emit-obj . -o "$RUN_DIR/stage3.o" --backend native --jit=native --quiet) & stage3_pid=$!
wait "$stage2_pid" || { wait "$stage3_pid"; echo "stage2 object emission FAILED"; exit 1; }
wait "$stage3_pid" || { echo "stage3 object emission FAILED"; exit 1; }
cmp "$RUN_DIR/stage2.o" "$RUN_DIR/stage3.o" \
  || { echo "FIXPOINT FAIL: the objects differ"; exit 2; }
echo "  fixed point: PASS ($(wc -c < "$RUN_DIR/stage2.o") bytes)"
fi

echo "=== GATE: the runtime corpus with the LLVM-free compiler ==="
for lane in native native-quick; do
  python3 scripts/oracle.py corpus "$lane" --compiler "$S2" \
    || { echo "corpus $lane FAILED"; exit 1; }
done

# No optimizer, assembler or linker can be found. Generating this module
# is part of the native-only build even on a host without a Wasm runtime.
echo "=== DIRECT WASM: stage2 builds wasm32 without external tools ==="
# This fixture only imports the standard library. Build a copy outside
# the Git-pinned workspace so package discovery itself needs no git.
cp tests/wasm/wasm32.coil "$RUN_DIR/wasm32.coil" || exit 1
(cd "$RUN_DIR" && PATH=/nonexistent LLVM_CONFIG=/nonexistent "$S2" build wasm32.coil \
  --backend wasm -O2 --print-backend -o direct.wasm) \
  || { echo "direct Wasm emission FAILED"; exit 1; }
[ -s "$RUN_DIR/direct.wasm" ] || { echo "no direct module written"; exit 1; }
if command -v wasm-tools >/dev/null && command -v node >/dev/null; then
  wasm-tools validate "$RUN_DIR/direct.wasm" && \
    node tests/wasm/run.mjs "$RUN_DIR/direct.wasm" arraylist_record=6 dyn_aggregate_return=42 \
      externref_roundtrip=7 use_stack=5 aliased=42 aliased_too=42 wide_arith=-5961364165845032648 \
      niche_layout=8107 thread_local=43 tail_calls=500 || exit 1
else
  echo "  emission only. Run FAST with wasm-tools and Node for runtime validation."
fi

# C code linked with compile-time code calls what the program exports, which is there
# once the program is: until then a stub the native backend compiles is (lower.loom:
# lower_absent_export). On Linux cc is gcc, on macOS clang.
echo "=== CALLBACKS: C code that calls the program's exports, linked with compile-time code ==="
cc -fPIC -c tests/bootstrap/callbacks/calls.c -o "$RUN_DIR/calls.o" || exit 1
cp tests/bootstrap/callbacks/callbacks.coil tests/bootstrap/callbacks/called.coil "$RUN_DIR/" || exit 1
(cd "$RUN_DIR" && "$S2" build callbacks.coil --link-flag "$RUN_DIR/calls.o" -o callbacks) \
  || { echo "  FAIL: callbacks.coil did not build"; exit 1; }
"$RUN_DIR/callbacks"; status=$?
[ "$status" = 33 ] || { echo "  FAIL: callbacks exited $status, not 33"; exit 1; }
called=$(cd "$RUN_DIR" && "$S2" build called.coil --link-flag "$RUN_DIR/calls.o" -o called 2>&1)
case "$called" in
  *"C code called coil_said, a function this program exports, while the program is being compiled"*) echo "  ok" ;;
  *) echo "  FAIL: an export called at compile time was not refused:"; printf '%s\n' "$called"; exit 1 ;;
esac

echo "=== REFUSAL: a build through LLVM says the compiler links none ==="
printf '(defn main [] (-> i64) 0)\n' > "$RUN_DIR/llvm.coil"
refusal=$("$S2" build "$RUN_DIR/llvm.coil" --backend llvm -o "$RUN_DIR/llvm" 2>&1)
case "$refusal" in
  *"links no LLVM"*) echo "  ok" ;;
  *) echo "  FAIL: --backend llvm was not refused as linking no LLVM:"; printf '%s\n' "$refusal"; exit 1 ;;
esac

DEST="${1:-build/bin/coil-nollvm}"
mkdir -p "$(dirname "$DEST")"
cp "$S2" "$DEST"
printf '%s\n' "$TOOLCHAIN_STAMP" > "$DEST.toolchain"
# Re-sign after copy: macOS invalidates a Mach-O's ad-hoc signature on cp.
codesign -s - --force "$DEST" >/dev/null 2>&1 || true
echo "=== VERIFIED LLVM-free compiler installed -> $DEST ==="
