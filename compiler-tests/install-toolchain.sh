#!/bin/bash
# Install this compiler as a toolchain at PREFIX, laid out as the reference's
# installation is: PREFIX/bin/coil (and the tools it runs beside it), and
# PREFIX/lib/coil with the standard library it is built against, the prelude,
# and the compiler SDK a program that imports coil.jit links (this package,
# with the native backend it depends on, at the path its Coil.toml names).
# Usage: compiler-tests/install-toolchain.sh PREFIX [BUILD]
# BUILD holds the compiler to install: build/release (coil build --release,
# the optimized compiler, as the reference installs its own) by default, else
# build/debug. Its tools are the package's artifacts, in build/debug.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
prefix=${1:?usage: compiler-tests/install-toolchain.sh PREFIX [BUILD]}
if [ -n "${2:-}" ]; then build=$2
elif [ -f "$here/src/compiler/build/release/rewrite" ]; then build=$here/src/compiler/build/release
else build=$here/src/compiler/build/debug; fi
tools=$here/src/compiler/build/debug
mkdir -p "$prefix/bin" "$prefix/lib/coil"
prefix=$(cd "$prefix" && pwd)
[ -f "$build/rewrite" ] || { echo "no $build/rewrite: build the compiler first" >&2; exit 1; }
for tool in coil-fmt coil-balance; do
  [ -f "$tools/$tool" ] || { echo "no $tools/$tool: build the compiler first" >&2; exit 1; }
done
# An executable goes in as the reference's dev.py install puts one: copied
# beside its place and renamed over it, never written into it. macOS kills a
# process run from a file overwritten in place after it last ran.
place() {
  local staged
  staged="$(dirname "$2")/.$(basename "$2").installing-$$"
  cp "$1" "$staged" && mv -f "$staged" "$2"
}
place "$build/rewrite" "$prefix/bin/coil"
# Its identity, as the reference's install records it: what a prebuilt unit
# was built by, which a copied or re-signed binary keeps.
{ shasum -a 256 "$prefix/bin/coil" | cut -d' ' -f1
  echo "commit $(git -C "$here" rev-parse HEAD 2>/dev/null || echo unknown)"
  echo "date $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  [ -n "$(git -C "$here" status --porcelain 2>/dev/null)" ] && echo dirty || true
} > "$prefix/bin/coil.toolchain"
for tool in coil-fmt coil-balance; do place "$tools/$tool" "$prefix/bin/$tool"; done
# The native archives the library's bindings link, beside the compiler
# (scripts/native/build-curl.sh builds them into build/bin/native).
if [ -d "$here/build/bin/native" ]; then
  rm -rf "$prefix/bin/native"
  cp -R "$here/build/bin/native" "$prefix/bin/native"
fi
# The library and the prelude.
rm -rf "$prefix/lib/coil/stdlib" "$prefix/lib/coil/compiler" "$prefix/lib/coil/coil"
cp -R "$here/src/stdlib" "$prefix/lib/coil/stdlib"
cp "$here/src/compiler/prelude.coil" "$prefix/lib/coil/prelude.coil"
# coil guide's text is embedded in the compiler (library.loom: reference_text).
rm -rf "$prefix/lib/coil/docs"
# The SDK: the compiler's package (src/compiler, not what a build of it
# left there) and, beside it, the backend (scripts/compiler/native_backend.py),
# its manifest naming it there, as dev.py install lays them out.
rm -rf "$prefix/lib/coil/native-backend"
mkdir -p "$prefix/lib/coil/compiler"
(cd "$here/src/compiler" && find . \( -path ./build -o -path ./.coil \) -prune -o -type f -print | while read -r f; do
   mkdir -p "$prefix/lib/coil/compiler/$(dirname "$f")" && cp "$f" "$prefix/lib/coil/compiler/$f"; done)
python3 "$here/scripts/compiler/native_backend.py" name-beside "$prefix/lib/coil/compiler/Coil.toml"
python3 "$here/scripts/compiler/native_backend.py" copy "$prefix/lib/coil/native-backend"
# The compiler SDK prebuilt as a unit (units.loom: shipped_unit), so a
# program that imports coil.jit links it instead of compiling the compiler:
# a release build's (LLVM) and, where the native backend writes for this
# machine, a debug build's. Both link --jit=llvm, the default; any other is
# built the first time a program built that way imports coil.jit.
backends="llvm"
case "$(uname -sm)" in "Darwin arm64"|"Linux x86_64") backends="llvm native" ;; esac
rm -rf "$prefix/lib/coil/units"
for backend in $backends; do
  out="$prefix/lib/coil/units/$backend/jit-llvm/coil.compiler.jit_api"
  mkdir -p "$(dirname "$out")"
  if (cd "$prefix/lib/coil/compiler" && env -u COIL_STDLIB -u COIL_NAMESPACE_ROOTS -u REWRITE_SOURCE \
        "$prefix/bin/coil" build-unit src/jit-api.loom -o "$out" --backend "$backend" --jit=llvm -O3 --quiet); then
    echo "warmed coil.jit unit -> $out"
  else
    echo "note: could not warm the $backend coil.jit unit; the first such coil.jit build will build it"
    rm -rf "$out"
  fi
done
# What coil lint runs, prebuilt, so the toolchain never writes into itself.
(cd "${TMPDIR:-/tmp}" && env -u COIL_STDLIB -u COIL_NAMESPACE_ROOTS "$prefix/bin/coil" build-lint-profile "$prefix/lib/coil/lint-profile") >/dev/null
echo "installed $prefix/bin/coil"
