#!/usr/bin/env bash
# The ONE place that knows how to link the LLVM backend. Emits the `--link-flag …`
# arguments for `coil build`, in one of two modes. rebootstrap.sh consumes this;
# nothing else should hand-roll an LLVM link line.
#
#   llvm-link-flags.sh dynamic   # link Homebrew's libLLVM.dylib  (small, needs LLVM installed)
#   llvm-link-flags.sh static    # link LLVM's component archives (fat, self-contained)
#
# There is a third build that needs none of this: scripts/compiler/rebootstrap-nollvm.sh
# builds src/compiler/main_a64.coil, which has no LLVM backend at all and links
# only libSystem. See the table in rebootstrap.sh.
#
# DYNAMIC is the historical default and what the committed seed expects. The
# resulting compiler carries a hard dependency on
# /opt/homebrew/opt/llvm/src/stdlib/libLLVM.dylib and will not run on a machine without
# it.
#
# STATIC links LLVM's component archives, so the compiler depends on system
# libraries only. The compiler's own package says how
# (src/compiler/llvm-link.sh, which Coil.toml runs under COIL_LLVM_LINK=static);
# this mode passes those flags on.
set -uo pipefail

MODE="${1:-dynamic}"
LLVM_CONFIG="${LLVM_CONFIG:-/opt/homebrew/opt/llvm/bin/llvm-config}"
command -v "$LLVM_CONFIG" >/dev/null 2>&1 || LLVM_CONFIG=llvm-config-21
command -v "$LLVM_CONFIG" >/dev/null 2>&1 || LLVM_CONFIG=llvm-config
command -v "$LLVM_CONFIG" >/dev/null 2>&1 || {
  echo "llvm-link-flags: no llvm-config (set LLVM_CONFIG=/path/to/llvm-config)" >&2; exit 1; }
# COIL_LLVM_LIBDIR overrides where libLLVM lives, for an LLVM whose llvm-config
# reports somewhere else.
LIBDIR="${COIL_LLVM_LIBDIR:-$("$LLVM_CONFIG" --libdir)}"

emit() { for f in "$@"; do printf -- '--link-flag %s ' "$f"; done; }

case "$MODE" in
  dynamic)
    # Coil's interpreter uses libm directly (`floor`, `fmod`, ...). macOS folds
    # those symbols into libSystem, while ELF linkers require an explicit -lm.
    emit "-L$LIBDIR" -lLLVM -lm
    if [ "$(uname -s)" != Darwin ]; then
      # Load libLLVM from LIBDIR, the LLVM this compiler was linked against. The
      # compiler finds its matching clang (sanitizer and coil.jit links) beside
      # the library the loader reports for an LLVM symbol. Without an rpath the
      # loader takes the library through its cache instead: on Debian that is
      # /usr/lib/x86_64-linux-gnu/libLLVM.so.21.1, which has no bin/clang
      # beside it, and every such link fails. A Homebrew dylib's install name
      # is already its absolute path.
      emit "-Wl,-rpath,$LIBDIR" -lstdc++ -lpthread -ldl
    fi
    ;;
  static)
    # shellcheck disable=SC2046
    emit $(LLVM_CONFIG="$LLVM_CONFIG" COIL_LLVM_LINK=static \
             sh "$(dirname "$0")/../../src/compiler/llvm-link.sh") || exit 1
    ;;
  *)
    echo "llvm-link-flags: unknown mode '$MODE' (want: static | dynamic)" >&2; exit 1
    ;;
esac
if [ "$(uname -s)" != Darwin ]; then
  # A prebuilt unit's shared library (`unit.so`, see build-unit in driver.coil)
  # is linked with its references to the compiler's own runtime left UNDEFINED,
  # and `--unit DIR` dlopen's it with RTLD_NOW. ld64 puts every global symbol of
  # a Mach-O executable in the export table; ELF puts an executable's symbols in
  # .dynsym only when it is linked --export-dynamic, so without it the dlopen
  # fails outright.
  emit "-Wl,--export-dynamic"
fi
echo
