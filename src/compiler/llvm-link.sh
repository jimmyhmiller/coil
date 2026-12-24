#!/bin/sh
# The linker flags for libLLVM, which the compiler links to make the LLVM
# backend's objects in its own process (src/llvm-object.loom). Coil.toml's
# [native-dependencies] runs this in the package's directory.
#
# COIL_LLVM_LINK picks how:
#   dynamic (the default)  libLLVM's shared library, as llvm-config reports it:
#                          the compiler runs only where that library is.
#   static                 LLVM's component archives: the compiler depends on the
#                          system's own libraries only, as a release must, the way
#                          rustc and zig carry their LLVM.
# LLVM_CONFIG names the llvm-config (default: the one on PATH).
set -eu

LLVM_CONFIG="${LLVM_CONFIG:-llvm-config}"

case "${COIL_LLVM_LINK:-dynamic}" in
  dynamic)
    exec "$LLVM_CONFIG" --ldflags --libs --system-libs
    ;;
  static)
    # What the compiler calls: IR, the pass pipeline, the IR parser and the
    # targets it emits for (src/llvm-object.loom).
    components="core target analysis passes irreader aarch64 x86 riscv arm webassembly"
    flags="$("$LLVM_CONFIG" --link-static --ldflags --libs $components)"
    case "$(uname -s)" in
      Darwin)
        # Homebrew's `--system-libs` names libz3 and libzstd, which have no copy in
        # /usr/lib. z3 is the static analyzer's and nothing in these components
        # calls it; zstd is linked from its archive, so no Homebrew library is
        # needed at run time.
        zstd="$(brew --prefix zstd 2>/dev/null || true)/lib/libzstd.a"
        [ -f "$zstd" ] || { echo "llvm-link.sh: a static link needs zstd's archive ($zstd)" >&2; exit 1; }
        echo "$flags -lm -lz $zstd -lxml2 -lc++"
        ;;
      *)
        echo "$flags $("$LLVM_CONFIG" --link-static --system-libs $components) -lstdc++ -lpthread -ldl"
        ;;
    esac
    ;;
  *)
    echo "llvm-link.sh: COIL_LLVM_LINK is '${COIL_LLVM_LINK}'; want dynamic or static" >&2
    exit 1
    ;;
esac
