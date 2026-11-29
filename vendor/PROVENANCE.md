# Vendored from the reference compiler's repository

Each copy is the reference repository's (`../coil`, github.com/jimmyhmiller/coil)
at commit 9c66a19aff0e931fb0d35ac4398161d74a0e0eba (2026-11-29, "A compaction
also drops retired constants and name answers that name nothing"); the
installed reference compiler this one is compared against was built from
0b4fb686, whose library, backend and docs are the same. Nothing is changed. To take a newer one, replace the directory
from `git archive COMMIT PATH` and record the commit here.

| Here | There | What |
|---|---|---|
| `vendor/declarative/` | `src/declarative/` | the Stogir declarative backend: CIR, the a64 and x64 compilers, the object writers (its own LICENSE and NOTICE inside) |
| `lib/coil/stdlib/` | `src/stdlib/` | the standard library every Coil program reads |
| `lib/coil/prelude.coil` | `src/compiler/prelude.coil` | `coil.core`, the prelude |
| `vendor/coil-docs/reference/` | `docs/reference/` | the language guide and references `coil guide` and `coil doc` print |
| `scripts/native/build-curl.sh` | `scripts/native/build-curl.sh` | builds the pinned libcurl and mbedtls archives `coil.http.client` links into `build/bin/native/curl/<target>` (project.logic: bundled_native_dirs) |

`lib/coil` is laid out as an installation's `<prefix>/lib/coil` is: a
compiler built here (`build/PROFILE/rewrite`) reads it as its library
(project.logic: library_candidates), and tests/install-toolchain.sh installs
it beside the compiler.
