#!/usr/bin/env bash
# Rebuild + verify the compiler, then UPDATE this host's committed native seed.
#
# Run this whenever the compiler's sources (src/compiler) come to need something
# the current seed does not accept, so the seed can always build the next
# revision (scripts/compiler/rebootstrap.sh starts from it). The seed is only
# updated if the rebootstrap fully verifies, so a broken seed is never written.
# A refresh never installs anything globally.
#
# The seed refreshed is this host's: bootstrap/seeds/native/coil-seed on macOS
# arm64, coil-seed-linux-x86_64 on Linux x86-64. With `nollvm`, this host's
# LLVM-free seed instead (coil-seed-nollvm, coil-seed-nollvm-linux-x86_64),
# verified by scripts/compiler/rebootstrap-nollvm.sh.
#
# Usage: scripts/compiler/refresh-seed.sh [nollvm]
set -uo pipefail
cd "$(dirname "$0")/../.."
RUN_DIR=$(mktemp -d /tmp/coil-refresh-seed.XXXXXX) \
  || { echo "cannot create seed-refresh directory"; exit 1; }
NEWSEED="$RUN_DIR/coil-newseed"
trap 'rm -rf "$RUN_DIR"' EXIT
variant="${1:-llvm}"
case "$variant:$(uname -s):$(uname -m)" in
  llvm:Darwin:arm64)
    seed=bootstrap/seeds/native/coil-seed
    version=bootstrap/seeds/native/SEED_VERSION
    source="src/compiler (the compiler's package; LLVM + arm64)"
    proof="native-backend fixed point (stage1 and stage2 objects identical)"
    rebootstrap=scripts/compiler/rebootstrap.sh
    ;;
  llvm:Linux:x86_64)
    seed=bootstrap/seeds/native/coil-seed-linux-x86_64
    version=bootstrap/seeds/native/SEED_VERSION_LINUX
    source="src/compiler (the compiler's package; LLVM + x64)"
    proof="native-backend fixed point (stage1 and stage2 objects identical)"
    rebootstrap=scripts/compiler/rebootstrap.sh
    ;;
  nollvm:Darwin:arm64)
    seed=bootstrap/seeds/native/coil-seed-nollvm
    version=bootstrap/seeds/native/SEED_VERSION_NOLLVM
    source="src/compiler built --jit=native (LLVM-free; arm64)"
    proof="no libLLVM linked + native-backend fixed point + corpus native and native-quick"
    rebootstrap=scripts/compiler/rebootstrap-nollvm.sh
    ;;
  nollvm:Linux:x86_64)
    seed=bootstrap/seeds/native/coil-seed-nollvm-linux-x86_64
    version=bootstrap/seeds/native/SEED_VERSION_NOLLVM_LINUX
    source="src/compiler built --jit=native (LLVM-free; x64)"
    proof="no libLLVM linked + native-backend fixed point + corpus native and native-quick"
    rebootstrap=scripts/compiler/rebootstrap-nollvm.sh
    ;;
  *)
    echo "unsupported seed refresh: '$variant' on $(uname -s) $(uname -m) (want no argument or nollvm)" >&2
    exit 2
    ;;
esac

# What the seed was actually built FROM. A seed is built from the working tree, not
# from a commit, so recording a bare `git rev-parse HEAD` is a claim the file cannot
# back up: refreshed with uncommitted changes it names a commit that does not contain
# the source the binary was derived from, and the next reader has no way to tell.
# Say so instead. Refresh AFTER committing the source and this reduces to the hash.
# The seed artifacts are excluded from the dirty check on purpose: they are always
# dirty once the new binary is copied in.
seed_source_stamp() {
  local head; head=$(git rev-parse HEAD)
  if [ -n "$(git status --porcelain -- ':!bootstrap/seeds')" ]; then
    echo "commit: $head + UNCOMMITTED working-tree changes (re-run after committing)"
  else
    echo "commit: $head"
  fi
}

echo "=== verifying before touching the seed ==="
COIL_SKIP_INSTALL=1 "./$rebootstrap" "$NEWSEED" \
  || { echo "VERIFY FAILED — seed NOT updated"; exit 1; }
cp "$NEWSEED" "$seed"
chmod +x "$seed"
{
  seed_source_stamp
  echo "built:  $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "source: $source"
  echo "proof:  $proof"
} > "$version"

echo
echo "seed updated:"
echo "  $seed  ($(du -h "$seed" | cut -f1))"
echo "  $version"
echo "review and commit:"
echo "  git add $seed $version && git commit -m 'refresh self-host seed'"
