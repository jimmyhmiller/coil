#!/bin/bash
# Install this compiler as a toolchain at PREFIX, laid out as the reference's
# installation is: PREFIX/bin/coil (and the tools it runs beside it), and
# PREFIX/lib/coil with the standard library it is built against, the prelude,
# and the compiler SDK a program that imports coil.jit links (this package,
# with the declarative backend it depends on, at the path its Coil.toml names).
# Usage: tests/install-toolchain.sh PREFIX [BUILD]   (BUILD: build/debug by default)
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
prefix=${1:?usage: tests/install-toolchain.sh PREFIX [BUILD]}
build=${2:-$here/build/debug}
coil_root=$(cd "$here/../coil" && pwd)
mkdir -p "$prefix/bin" "$prefix/lib/coil"
prefix=$(cd "$prefix" && pwd)
for tool in rewrite coil-fmt coil-balance; do
  [ -f "$build/$tool" ] || { echo "no $build/$tool: build the compiler first" >&2; exit 1; }
done
cp "$build/rewrite" "$prefix/bin/coil"
cp "$build/coil-fmt" "$build/coil-balance" "$prefix/bin/"
# The native archives the library's bindings link, beside the compiler.
if [ -d "$coil_root/build/bin/native" ]; then
  rm -rf "$prefix/bin/native"
  cp -R "$coil_root/build/bin/native" "$prefix/bin/native"
fi
rm -rf "$prefix/lib/coil/stdlib" "$prefix/lib/coil/compiler" "$prefix/lib/coil/coil"
cp -R "$coil_root/src/stdlib" "$prefix/lib/coil/stdlib"
cp "$coil_root/src/compiler/prelude.coil" "$prefix/lib/coil/prelude.coil"
# The SDK: this package's sources, and the backend at ../coil/src/declarative
# from it, as its Coil.toml names it.
mkdir -p "$prefix/lib/coil/compiler"
cp -R "$here/Coil.toml" "$here/src" "$here/dsls" "$prefix/lib/coil/compiler/"
mkdir -p "$prefix/lib/coil/coil/src"
cp -R "$coil_root/src/declarative" "$prefix/lib/coil/coil/src/declarative"
# What coil lint runs, prebuilt, so the toolchain never writes into itself.
(cd "${TMPDIR:-/tmp}" && env -u COIL_STDLIB -u COIL_NAMESPACE_ROOTS "$prefix/bin/coil" build-lint-profile "$prefix/lib/coil/lint-profile") >/dev/null
echo "installed $prefix/bin/coil"
