# Where the rewrite's copies came from (before the merge)

Since the merge nothing is copied: the backend, library, prelude and docs the
compiler reads are the files at coil's own paths (`src/stdlib`,
`src/compiler/prelude.coil`, `docs/reference`), and the backend is the
repository coil-stogir-declarative, pinned in `Coil.toml` (it was
`src/native-backend` until then). What follows is
how the rewrite carried copies of them while it was a repository of its own.

Each copy is the reference repository's (`../coil`, github.com/jimmyhmiller/coil)
at commit c4a680e9a60b8af4b7f749f0e517eeb5d38d31d1 (2026-11-29, "A program
linking a unit keeps its own by-value C entries"); the installed reference
compiler this one is compared against was built from e6d0558f, whose library,
backend and docs are the same. Nothing is changed. To take a newer one, replace the directory
from `git archive COMMIT PATH` and record the commit here.

| Here | There | What |
|---|---|---|
| `vendor/declarative/` | `src/native-backend/` | the Stogir native backend: CIR, the a64 and x64 compilers, the object writers (its own LICENSE and NOTICE inside) |
| `lib/coil/stdlib/` | `src/stdlib/` | the standard library every Coil program reads |
| `lib/coil/prelude.coil` | `src/compiler/prelude.coil` | `coil.core`, the prelude |
| `vendor/coil-docs/reference/` | `docs/reference/` | the language guide and references `coil guide` and `coil doc` print |
| `scripts/native/build-curl.sh` | `scripts/native/build-curl.sh` | builds the pinned libcurl and mbedtls archives `coil.http.client` links into `build/bin/native/curl/<target>` (project.logic: bundled_native_dirs) |

`lib/coil` is laid out as an installation's `<prefix>/lib/coil` is: a
compiler built here (`build/PROFILE/rewrite`) reads it as its library
(project.logic: library_candidates), and tests/install-toolchain.sh installs
it beside the compiler.
