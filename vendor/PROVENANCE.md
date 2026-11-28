# Vendored from the reference compiler's repository

Each copy is the reference repository's (`../coil`, github.com/jimmyhmiller/coil)
at commit a0b224677b7fa798d85dd9e933ae8e689d9e2bc2 (2026-11-28, "A transform's
report is printed once, and also when its program does not check"), the
commit the installed reference compiler this one is compared against was
built from. Nothing is changed. To take a newer one, replace the directory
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
