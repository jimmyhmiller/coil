#!/usr/bin/env bash
# Give each bootstrap its own installed layout. A stage in PREFIX/bin
# finds its library and prelude even when a test runs outside the checkout.
# Its caller owns the prefix and removes the whole directory on exit.
set -euo pipefail
prefix=${1:?expected a private bootstrap prefix}
cd "$(dirname "$0")/../.."
mkdir -p "$prefix/bin" "$prefix/lib/coil"
ln -s "$PWD/src/stdlib" "$prefix/lib/coil/stdlib"
ln -s "$PWD/src/compiler/prelude.coil" "$prefix/lib/coil/prelude.coil"
ln -s "$PWD/src/compiler" "$prefix/lib/coil/compiler"
mkdir -p "$prefix/lib/coil/wasm/src/tooling"
ln -s "$PWD/src/tooling/wasm-host" "$prefix/lib/coil/wasm/src/tooling/wasm-host"
ln -s "$PWD/web" "$prefix/lib/coil/wasm/web"

# The hosted HTTP client looks beside the executable for its native archives.
scripts/native/build-curl.sh >&2
ln -s "$PWD/build/bin/native" "$prefix/bin/native"
