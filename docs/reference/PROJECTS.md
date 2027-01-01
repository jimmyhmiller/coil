# Coil projects

A single file needs no setup: `coil run hello.coil`. Once a program has more
than one file, dependencies, native libraries or tests, give it a `Coil.toml`.

## Your first project

```sh
coil new hello        # hello/Coil.toml and hello/src/main.coil
cd hello
coil run              # build and run the package
```

`coil new` writes the minimal manifest:

```toml
[package]
name  = "hello"
entry = "src/main.coil"
```

`entry` is a file path, relative to `Coil.toml`, and defaults to `src/main.coil`;
every command refuses one that names no file, a module name included. `main`
returns an `i64`, which becomes the process exit code. `coil new` also writes a
`.gitignore` covering `/build` (outputs) and `/.coil` (caches).

## Commands

Every project command reads the same `Coil.toml`. `coil run`, `build` and `check`
also accept a project directory, `coil run .` or `coil run ../other`. The command
runs in DIR, but it is still the command you typed where you stand: a relative path
in any other argument is read from your directory, and `run` starts the program
there. A directory with no `Coil.toml` is an error, not a project.

```sh
coil run                    # build and run the package; args after -- go to the program
coil build                  # a debug build: -O0, DWARF, build/debug/<package-name>
coil build --release        # an optimized build: -O3, no DWARF, build/release/<package-name>
coil build --profile safe   # a [profile.safe] build, build/safe/<package-name>
coil check                  # typecheck the entry graph and every test file; no codegen
coil test                   # run the test suites (see TESTING.md)
coil fmt                    # format the project's sources in place
coil lint                   # run the project's lint rules
coil verify                 # fmt check + lint + check + link + test, in one go
coil install                # build, then install as ~/.local/bin/<package-name>
coil install --root DIR     # install as DIR/bin/<package-name>
```

`coil check` never links, so it cannot catch a missing library; `coil verify`
links, so it validates `[link]` and `[cc]`. The install root is
`--root`, then `COIL_INSTALL_ROOT`, then `~/.local`.

Naming a file inside a project changes only the entry point. `coil build src/tool.coil` uses the same dependencies, native
inputs and metaprograms as a bare `coil build`, and writes
`build/debug/tool`. Outside a project, a file is compiled on its own.

## Manifest reference

| Section | Keys | Purpose |
|---|---|---|
| `[package]` | `name`, `entry`, `source-roots`, `exclude`, `own-statics` | What the package is and where its source lives |
| `[workspace]` | `name`, `members` | A root that groups several packages (replaces `[package]`) |
| `[project]` | `path` | Point this directory at a package or workspace in another one (the only section) |
| `[dependencies]` | `NAME = { path … }` or `{ git … }` | Other Coil packages |
| `[build]` | `out`, `optimization`, `target`, `backend`, `wasm-features`, `wasm-stack-size`, `debug`, `jit` | Defaults for the package executable |
| `[profile.NAME]` | `inherits`, `optimization`, `debug`, `debug-checks`, `safety`, `single-module`, `align-functions`, `align-loops`, `jit`, `use` | A named build configuration (`--profile NAME`) |
| `[run]` | `args` | Arguments `coil run` passes to the program |
| `[artifacts.NAME]` | `kind`, `entry`, `out`, `optimization`, link keys | Extra objects and executables |
| `[link]` | `libs`, `frameworks`, `search-paths`, `objects`, `flags` | Native link inputs |
| `[cc]` | `sources`, `include-dirs`, `flags` | C sources compiled and linked in |
| `[native-dependencies]` | `NAME = { pkg-config … }` or `{ flags-command … }` | Discovered native libraries |
| `[test]`, `[test.suites.NAME]` | `roots`, `suffixes`, `default` | Test discovery (see TESTING.md) |
| `[lint]` | `rules` | Extra lint rules, by module name (`myapp.lint.no-todo`) |
| `[metaprograms]` | `use` | Metaprogram namespaces applied to every compile |
| `[readers]` | `".ext" = "module/name"` | The reader of a file suffix, by its definition |
| `[modules]` | `"namespace" = "path"` | Name a non-Coil file other than by its place |
| `[manifest.providers]` | `section = "namespace"` | Let a library own a manifest section |
| `[language]` | `stdlib`, `prelude`, `core-providers` | Choose the standard-library profile |

Coil rejects unknown sections and keys, so a typo fails the build.

### Package keys

```toml
[package]
name = "app"
entry = "src/main.coil"
source-roots = ["src", "tests"]      # default: src/ and tests/, or the package dir
exclude = ["src/generated/*", "tests/fixtures"]
```

Imports name modules, not files. Coil indexes every `.coil` file under the
source roots, and `(import "app.db.user")` finds the file that begins with
`(module app.db.user)`, wherever it sits. Put fixtures and standalone repro
programs under `exclude` so they are neither indexed nor linted. An entry is a
file, a directory, or a pattern in which `*` stands for any run of characters
(`/` included) and `?` for any one.

### Build keys

```toml
[build]
out = "build/app"          # the executable's path from Coil.toml, in every profile
optimization = 2           # the -O level of a release build; an explicit -O flag wins
target = "wasm32-unknown-unknown"
backend = "auto"           # auto, native, llvm or wasm
wasm-features = "-tail-call"
wasm-stack-size = 16       # MiB
debug = true               # DWARF in every profile, release builds included

[run]
args = ["--verbose"]
```

The compiler chooses the target before it lays out pointers or builds
dependencies. A prebuilt dependency inherits its consumer's target and
backend. The command line overrides package defaults. An explicit
`--target` different from the package's target also clears the backend and
Wasm defaults associated with the old target. Use `--print-backend` to see
the result. A command requesting LLVM IR or instrumentation selects LLVM
unless you explicitly request an incompatible backend on the command line.

`backend = "auto"` selects the native backend on supported native targets,
the direct emitter on WebAssembly and LLVM elsewhere. With no backend
setting the choice is the same, for debug and release, but LLVM is never
chosen: a target that needs it is an error until you name `backend = "llvm"`
(or `--backend llvm`), which runs LLVM's `opt` and `llc`; they have to be
installed. See
[WebAssembly](WASM.md) for stack, features and linking.

## Dependencies

```toml
[dependencies]
local_math  = { path = "../local-math" }
local_math2 = "../local-math"                   # shorthand for { path = … }
remote_math = { git = "https://example.com/math.git", tag = "v1.2.0" }
pinned      = { git = "https://example.com/math.git", sha = "0123456789abcdef0123456789abcdef01234567" }
mono_pkg    = { git = "https://example.com/mono.git", branch = "main", subdir = "packages/math" }
```

- The dependency name is a local handle. You import the modules the
  dependency declares, e.g. `(import "local_math.numeric")`.
- A git dependency takes exactly one of `sha` (a full 40- or 64-digit commit),
  `tag`, or `branch`. Coil resolves a tag or branch to a commit on every
  invocation, so it tracks the repository.
- `subdir` selects a package inside the checkout. It must be a
  repository-relative directory containing a `Coil.toml`.
- A dependency with a `Coil.toml` brings along its own source roots,
  exclusions, dependencies and native inputs. Coil composes a package once, even
  when a diamond or a cycle reaches it twice.

### Prebuilt dependencies

```toml
[dependencies]
engine = { path = "../engine", prebuilt = true }
```

Coil compiles a prebuilt dependency once into a folder of
`.coil/units/<backend>/<name>` and links it from then on, recompiling only when
its sources, the compiler or the build options change. Its sources are every
file it was made from: those of the packages it depends on, what its readers and
`include-str` read, the C headers a `cimport` read (the system's among them, so
an updated SDK is noticed), and the manifests. A file that a macro or
`(comptime …)` opens itself is not known: name it in the module with
`(depends-on "path")`. Nor is an environment variable that such code reads: when
one changes, remove `.coil/units`. The options are those that change its code,
the `-O` level and the alignments among them, which are the program's whatever a
profile of the dependency's own says, and a unit is kept for each; one whose sources changed is
removed when the next is built, once no compile uses it. A unit is moved into
place whole, so builds may run at the same time, and one that is killed leaves
no unit. A dependency's own prebuilt dependencies are compiled into its unit.
Consumers compile against a small interface instead of the dependency's
whole source. The dependency's manifest needs an `entry` naming the module to
prebuild; without one, Coil prints a note and compiles it from source. Only the
names the module makes public go into the interface: the ones its `(export …)`
lists, or with no export list every name it declares, one its metaprograms
generate included. Its traits, impls and annotation keys go in too. A concrete
impl, whether written, derived or generated by the module's metaprograms,
forwards to the unit's own compiled methods, so carrying it never pulls the
module's imports into the interface. A generic impl or derive the module writes
is copied as source, and so is a constant: it is computed again where the
interface is compiled, calling the unit's own compiled functions. A runtime
`def` stays in the unit's object and the interface declares it, so the unit and
its consumers share its one copy: a `Var` the consumer sets is the one the
unit's functions read. A `:reexport` import is carried as written, so a
consumer sees exactly the names it passes on from source; the re-exported
module is compiled by the consumer (from source, or as its own unit), like any
module the interface names. A unit has no process entry: the module's `main` is
an ordinary function, public as `engine/main` exactly as when the module is
imported from source, and the consumer's own `main` stays its entry.
A module's checkers, transforms and `provide-core` act on whoever imports it,
so the interface carries them as written, with the functions they name (which
take Code, so they are macros, copied as source). The consumer's compile runs
them as it would from source; in that program the unit's own module is its
interface, since its code is already compiled. A reader acts on no importer;
its impl's methods exist only while compiling, so, like a macro, the interface
carries them as source, and the unit's reader reads as the module's would.
`build-unit` refuses a module whose metaprograms generate a public generic
function, macro, computed constant or generic impl, and one with a `def` that
carries annotations (`:params`), rather than ship an interface that silently
lacks them.

To build and use a unit by hand:

```sh
coil build-unit engine/src/engine.coil -o build/engine-unit
coil build app.coil --unit build/engine-unit
```

A unit can be used only by the build of the compiler that made it, whether it is given
with `--unit` or is one of an installation's. Its interface and object follow that
compiler's own layouts and names, which no version promises to the next, and its
library is loaded into the compiler as it compiles. A unit another build made is an
error that names both compilers: build it again with the one you use. `build-unit`
over an old unit does so. Two compilers built from the same sources are one build, and
so is a copied installation. The first line of the unit's `unit.key` is the build that
made it, the first line of `coil.toolchain` beside a compiler the build that is; a unit
without a key is refused too.

A unit links only into a build that uses the same backend (`--backend`); a
mismatch is an error that names both. The installed toolchain ships `coil.jit`
as a prebuilt unit, which is why importing it builds quickly.

## A project in a subdirectory

When the package lives in a subdirectory, say `app/`, a `Coil.toml` beside it
that holds only a `[project]` section points there:

```toml
[project]
path = "app"
```

Every project command run in that directory (`run`, `build`, `check`, `test`,
`fmt`, `lint`, `verify`, `install`) works on the package in `app/`, exactly as
`coil run app` does. The command is still the one you typed: a relative path in
it is read from where you typed it, `run` starts the program there, and an output
is reported by its absolute path. `coil test` selectors that are not `.coil`
files still match paths inside the package.

`path` names a directory with its own `Coil.toml`, a package or a workspace. The
pointing file can have no other section, and nothing beside it is part of the
project. A pointer may not point at another pointer, be a dependency, or be a
workspace member; name the package it points at instead.

## Workspaces

A repository with several packages declares a workspace root instead of a
package:

```toml
[workspace]
name    = "tools"
members = ["packages/*", "apps/*"]
```

```text
Coil.toml                         [workspace] name = "tools"
packages/parser/Coil.toml         [package] name = "parser"          (library: no entry)
packages/parser/src/syntax.coil   (module tools.parser.syntax)
apps/cli/Coil.toml                [package] name = "cli", entry = "src/main.coil"
apps/cli/src/main.coil            (module tools.cli.main) (import "tools.parser.syntax")
```

- `members` lists member directories relative to the root. An entry with `*`
  is a pattern: it takes every matching directory that holds a `Coil.toml` and
  skips any other (a `docs/` beside the packages). An entry without `*` names
  one member, and it is an error if that directory has no `Coil.toml`.
- Each member's modules are named `<workspace>.<package>.<more>`. Package
  `parser` owns `tools.parser.syntax`, and a module named exactly
  `tools.parser` is an error, reported at its path.
- Members import each other with no dependency declarations.
- `[dependencies]` at the workspace root are every member's, with their native
  code; a member's own `[dependencies]` are added to them. A dependency a member
  names itself is the member's.
- `check`, `lint`, `fmt` and `test` at the root fan out over every member,
  each run in the member's directory; `test` runs each member's own tests and
  fails if any member's tests fail or do not compile. `build` and `run` fan out
  over the members that declare an `entry`. A member without one is a library,
  compiled through whoever imports it. Each member gets the command line as you
  typed it at the root: its paths are read from the root, and `run` passes the
  program arguments after `--` and starts each program in the root.
- A `tests/` directory at the workspace root is indexed too, without being a
  package.

## Linking native code

### Add a system library

```toml
[link]
libs = ["m", "curl"]            # -lm -lcurl
search-paths = ["/opt/local/lib"]
frameworks = ["Cocoa"]          # macOS
objects = ["vendor/fast.o"]
flags = ["-Wl,-dead_strip"]
```

For a one-off build, `coil build app.coil -lm --link-flag -Wl,-dead_strip`
does the same from the command line.

### Discover a library with pkg-config or a config tool

```toml
[native-dependencies]
libcurl = { pkg-config = "libcurl" }
sdl2    = { flags-command = "sdl2-config --libs" }
```

A `flags-command`'s whitespace-separated stdout is passed to the linker. A
failing provider stops the build that needed it.

### Compile C sources into the program

```toml
[cc]
sources = ["native/app.c"]
include-dirs = ["native"]
flags = ["-std=c11", "-Wall"]
```

Objects are cached under `.coil/build/native/` and rebuilt only when a source,
header or flag changes. Declare the C functions with `extern` or generate the
declarations with `cimport`.

### Which programs link what

A dependency's `[link]`, `[cc]` and `[native-dependencies]` apply only to
programs that import one of its modules. Two programs in one package
can therefore link different libraries. Your own package's native inputs
always apply to its own executable. If you declare `extern`s for a
dependency's C symbols without importing any of its modules, the link fails
and names the dependency; import something from it, or add the library to your
own `[link]`.

## Extra artifacts

A package can build more than its main executable:

```toml
[artifacts.runtime]
kind  = "object"                  # a relocatable object, like `coil build --emit obj`
entry = "src/runtime.coil"
out   = "build/runtime.o"

[artifacts.helper]
kind  = "executable"              # a second, separately linked program
entry = "src/helper/main.coil"
out   = "build/helper"
optimization = 2
libs = ["m"]                      # link keys, same meaning as in [link]
native-dependencies = ["zlib"]    # names from [native-dependencies]
```

A bare `coil build` or `coil run` builds every artifact, in manifest order,
before the package executable. `coil build FILE`, `coil install` and
`coil test` build none. Artifacts share the package's source roots,
dependencies, target and metaprograms, but not its link inputs. An executable
artifact links only what it lists, plus what its own imports need. A native
dependency named by an artifact belongs to that artifact alone, which keeps
apart two libraries that define the same symbols. Object artifacts are not
linked, so link keys on them are errors. Output paths are relative to the
manifest and must all differ.

## Build profiles

A profile is a named build configuration. As with Cargo, `debug` is the default
(`-O0` with DWARF and [safety checks](DEBUGGING.md#safety-checks), by the native backend where it compiles for the target) and
`release` is what `--release` selects (`-O3`, no DWARF, no safety checks); a `[profile.NAME]`
section defines another, or adds to one of those two.

```toml
[profile.safe]
inherits = "release"          # start from release or debug (the default)
safety = true                 # its operations are checked as it runs

[profile.checked]
inherits = "debug"            # DWARF symbols
debug-checks = true           # the library's invariant checks
optimization = 1
```

`single-module = true` (`--single-module` on the command line) has the LLVM
backend optimize the program as one module on one thread. By default it splits
a program of 256 or more functions into eight partitions and optimizes them in
parallel; a call from one partition into another is inlined only when the
callee is small. Building the compiler, one module takes about 3x as long and
the code it produces is about 12% faster.

```toml
[profile.dist]
inherits = "release"
single-module = true          # slowest to build, fastest code
```

`align-functions = N` (`--align-functions=N`) starts every function at a
multiple of N bytes, and `align-loops = N` (`--align-loops=N`) the first
instruction of every loop of optimized code, N a power of two up to 4096, or on
the command line 0 for the target's own, whatever the profile says. Code
then keeps its alignment when unrelated code is added or moved, so a benchmark's
timing moves less with changes that do not touch it; the price is the padding.
Both backends honour them: LLVM aligns loops where it places blocks (-O1 and
up), the native backend in the code it optimizes (-O2 and up), padding with
no-ops and starting each function at the loop alignment too. Code compiled in
C (a `[cc]` source) is aligned by its own compiler's flags
(`-falign-functions=N`).

```toml
[profile.bench]
inherits = "release"
align-functions = 64
align-loops = 64
```

```sh
coil build --profile safe   # build/safe/<package-name>
coil test --profile safe    # the tests, optimized and checked
```

- `--profile NAME` selects one for `build`, `run`, `check`, `test`, `lint` and
  `install`; `--release` is `--profile release`. With neither, `debug`.
- The output goes to `build/<NAME>/`.
- `debug` starts at `-O0`; `release`, and a profile that starts from it, at
  `[build] optimization` (`-O3` unless it says). A profile's own `optimization`
  replaces either, and a flag on the command line (`-O2`) still wins. `[build]
  debug = true` gives every profile DWARF.
- A profile inherits everything its `inherits` names, and its own keys take
  precedence. A profile with no `inherits` starts from `release`.
- Only the package's own profiles apply; a dependency's are ignored. Outside a
  project `--profile` is an error.

## Metaprograms for the whole project

```toml
[metaprograms]
use = ["myproj.gcauto", "httptap"]
```

Each namespace is imported into every compile the project runs: `build`,
`run`, `check`, `test` and `lint`. A library can ship a checker or a transform,
and a consumer turns it on with one line. The command-line form is
`--use NAME`, and a profile's `use` adds to the list for the builds that select
it. See the language guide's metaprogram section for writing one.

## Reading other file formats as modules

A reader turns a non-Coil file into Coil forms, so it can be imported like any
module. It is a type that implements `coil.readers`' `Reader`, or a value of
one. An import names it with `:using`:

```text
(import "myproj.readers.json" :as json)
(import "myproj.data.people.json" :using json/Json :as people)
```

or the package's `[readers]` names it for every file of a suffix, by its
definition, in full:

```toml
[readers]
".json" = "myproj.readers.json/Json"
```

With that, an import of `src/data/people.json`, the module
`myproj.data.people.json`, need not say:

```text
(module myproj.main)
(import "myproj.data.people.json" :as people)
```

```text
(module myproj.readers.json)
(import "coil.readers" :as readers :use [Reader Input Read])

(defstruct Json [])

(impl Reader Json
  (read [(self Json) (input Input)] (-> Read)
    (readers/read-all input (json-forms (.text input)))))   ; one form, or (do FORM...)
```

- `:using` takes the definition in full (`myproj.readers.json/Json`) or as the
  file's own imports name it: `json/Json`, or `Json` with `:use [Json]`. It needs
  no `[readers]`, and stands before one that says otherwise. With no `Coil.toml`,
  a file's name starts at the program's own directory: `data/people.json` is
  `data.people.json`.
- A module has one reader. Every import of it names the same one, or, when
  `[readers]` gives it, may name none; anything else is an error.
- A reader runs while the file that imports with it is being loaded, so it is
  defined in another module.
- A package's files are read as its own `[readers]` says, whatever a package
  that depends on it reads files of that suffix with. A suffix it does not map
  is read as the program's packages say.
- A file under a source root whose suffix the package's own `[readers]` maps
  is a module named by its place: the package's name (a workspace member's,
  below its workspace's), the directories below the root, and the file's name,
  suffix included. `src/data/people.json` of the package `myproj` is
  `myproj.data.people.json`, which no Coil file's `(module myproj.data.people)`
  can collide with. A file is read only when something imports it, but
  `coil check` checks every module of the package, so a file of that suffix
  that is no module (a grammar, a template another file reads) goes under
  `exclude`.
- A `coil-module: NAME` marker on a file's first line names it instead
  (anything before the marker is treated as the guest language's comment
  leader), and so does a `[modules]` entry, which can also name a file outside
  the source roots. A dependency's `entry` may also be named by its reader:
  when a namespace is found nowhere else, Coil reads each dependency's
  reader-served entry once and uses the one whose output declares
  `(module NAME)`.
- A reader is a type that implements `Reader`, or a `const` or `def` of one,
  and nothing registers it: `[readers]` names it as `MODULE/NAME`. A struct with
  no fields names its one value, which the compiler makes (`Json` is
  `(Json)`); a reader whose value carries something, such as its options, is
  named by a value of it: `(const strict (Toml :strict true))`. A
  `(lang/language NAME …)` defines one named NAME. A module may define several, and one may be another module's: `(const reader json/reader)`.
  Naming anything else (a function, a type with fields, nothing) is an error
  that says so.
- Reading a file, a reader is given an `Input` of the whole text: its `path`,
  its `text`, `at` 0, and its `context`, `(read-context PATH TEXT ROLE
  (read-inputs …) (reader-args …) (read-package MANIFEST) (read-build N))`,
  which also gives names the reader makes for the file (`(primitive/datum->syntax (.context
  input) "main")`). It answers `Done` with the form the file reads as and where
  its text ended, which must be the end of the file (`readers/read-all`), or
  `Failed` with the bytes it could not read and why, which is said there.
- Reader modules are read by Coil's ordinary reader. Their output may omit
  `(module …)`; the loader supplies the indexed name. The module that defines
  a reader is compiled whole when it reads, and what is wrong in it is said
  for the file it was reading.
- A reader that reads files of its own (a C reader's sources and headers)
  lists them in its output as `(depends-on "path" ...)`, absolute or relative
  to the file being read. They key a prebuilt unit like its sources do, so
  editing one rebuilds the unit; a missing file is a load error. `include-str`
  files key units the same way.
- A reader's code is compiled at `-O2` (`--meta-opt` says otherwise), whatever
  the program's own `-O`, and the library is kept in `~/.cache/coil`. It is
  loaded once a compile, so its statics last from file to file. A reader whose
  files all read some other file keeps what it made of it there, instead of
  reading it once for each: while `(meta/read-context-build (.context input))`
  is the same, it is one compile and the files are the same. Not under
  another number, and never when it is 0. What it keeps lasts until the process
  ends unless it gives it back: `(readers/when-ended! (primitive/fnptr-of f))`, asked
  for as it begins to keep, has the compiler call `f`, a function of nothing that
  gives nothing, once the compile's files are read. A file may still be read after
  that, and the reader then keeps anew and asks again.
- In a JIT session (`coil repl`, `coil.jit`) a reader stays loaded from one
  accepted submission to the next, and so do its statics. One that a refused
  submission loaded is loaded again. A static, `def` or thread-local that the
  reader and the program both have, one of a module both import, is one: what
  either stores in a static the other finds. (A thread-local is still each
  thread's own, and a reader runs on a thread of the compiler's.) Where the
  reader had it first, it becomes the program's when a submission that uses it
  is accepted, and begins again there as it is declared: what the reader had
  stored in it is lost, once. A reader keeps what it must not lose in statics
  of a module the program does not use.
- Different suffixes can use different readers, and one program may import
  several guest languages. A compilation compiles its readers once, together,
  so readers that share modules share that work, and each reader's helpers
  stay its own. The first reading compiles all of them to native code, and
  every later reading calls that code. They are compiled apart from the
  program they read into, and what compiling them took is freed once that code
  exists, unless a reader reflects on its own program (`code-field-count`,
  `definition-source` and the other semantic operations), which keeps it. A
  reader precompiled with `coil dev build-provider MODULE/NAME` may not reflect.
- A reader can hand text to the built-in configurable s-expression reader:
  ``(primitive/code-read text `(reader-config :unquote #\, :splice #\@))``.
  Forms read from the file's own text are located in the file. Forms read from
  text the reader made are located in that text, or, after a line directive
  (`;#line "FILE" LINE:COLUMN`, see the language guide), where it says, so a
  reader that renders a guest language can report the guest file's lines.
- `--use MODULE/NAME` on the command line reads the entry file itself with that
  reader; naming two is an error.
- Repeating a suffix or mapping one file to two names is an error.

`[package] own-statics = true` says that a prebuilt unit keeps this package's
variables to itself. A variable of a package that a program and its units all
use is otherwise one variable, whichever of them wrote it. That is wrong for a
package whose variables are about the copy of the code that has them, as an
arena's current region is, when two copies run in one process: the compiler in a
program that hosts a JIT session and the one in the library that session's
compile-time code calls. A generic function's variables are the unit's too, so
code on both sides that is to share one has it from a function of the unit's. It
says nothing of a generic function of this package that a program compiled
against its unit makes for itself: that one's variables are shared as usual.

### A language of your own: coil.langkit

The standard library has the kit the compiler's own languages are written
with, `coil.langkit`: PEG grammars, a parser, source locations, and a
formatter made from a grammar. A grammar is a `.syntax`
file, which `coil.langkit.syntax/ReadSyntax` reads as a module defining
`(grammar alc)`, the parser; a reader parses with it and walks the tree it
gives. This is the whole of `tests/readers/langkit_project`, a language of
`NAME = NUMBER;` lines:

```toml
[readers]
".syntax" = "coil.langkit.syntax/ReadSyntax"
".defs" = "demo.defs/Defs"
```

```text
# src/defs.syntax: names for numbers, one to a line:  width = 80;
syntax start File;
space Space;

File = Space Def* !.;
Def = @def(Name '=' Number ';');
Name "name" = @name([a-z] [a-z0-9\-]*) Space;
Number "number" = @number([0-9]+) Space;
Space = ([ \t\r\n] | "#" [^\n]*)*;
```

```text
(module demo.defs)
(import "coil.primitive" :as p)
(import "coil.meta" :as meta)
(import "coil.readers" :as readers :use [Reader Input Read])
(import "coil.langkit.peg" :as peg)
(import "demo.defs.syntax" :as defs)

(defstruct Defs [])

(impl Reader Defs
  (read [(self Defs) (input Input)] (-> Read)
    (let [alc (meta/expansion-allocator)
          text (.text input)]
      (match (peg/parse (defs/grammar alc) text alc)
        (Err [d] (Failed :lo (.lo (.span d)) :hi (.hi (.span d)) :message (.message d)))
        (Ok [tree]
            (let [(mut forms) (p/code-list-new)]
              (for [def (peg/children tree 0 alc)]
                (let [parts (peg/children tree def alc)
                      name (peg/text tree (get parts 0) text)
                      number (peg/text tree (get parts 1) text)
                      span (.span (get (.nodes tree) def))]
                  ;; At the text it is made from, where what is said of it points.
                  (p/code-list-push! (mut forms)
                                     (p/code-at `(const ~(p/datum->syntax (.context input) name)
                                                        ~(get (p/code-read number `(reader-config)) 1))
                                                (.lo span)
                                                (.hi span)))))
              (readers/read-all input `(do ~@(p/code-list-done forms)))))))))
```

`src/screen.defs` holding `width = 80;` is then the module
`demo.screen.defs`, and `screen/width` is `80`. A file that does not parse is
said where it stops, as the grammar's labels name what was expected:
`screen.defs:3:10: expected number`.

- In a grammar, `@tag(…)` captures what it matches as a node of the tree, with
  its span; `'word'` is a token the `space` rule may follow; `"text"` and
  `[a-z]` match characters; `Rule "label"` is what an error says was expected
  when the rule fails; `space Rule;` names the rule matched between tokens, and
  `word Rule;` the characters that may not follow a keyword.
- In a reader, `peg/children TREE ID ALC` lists a node's captures in order (node
  0 is the whole file), `peg/text TREE ID TEXT` is the text a node spans, and
  `(.tag (get (.nodes TREE) ID))` is its tag. `coil.langkit.reader` has helpers for
  located failures and decimal literals.
- `(primitive/code-at FORM LO HI)` is FORM at bytes LO..HI of the file, and what
  its template writes is there with it. A compiler of a larger language marks code
  as it makes it, with `reader/originate INPUT TREE ID CODE`, from a capture, and
  its last step, `reader/finish INPUT FORMS`, puts each part of the code at the
  innermost mark around it: an error, a debugger and a profile then name the text
  it came from. A form placed nowhere is where the form around it is, or else at
  the start of the file.
- What a reader generates is its own, not the author's: lint checks the code
  written in the program's files, and none that a reader made.

## Another language inside a Coil file

A reader can also read one list of a Coil file. Import its module, and each list
headed by one of its readers, as the import names it, is the reader's text, not
Coil:

```text
(module myapp.users)
(import "myapp.sql" :as sql)

(defn active [(db Db)] (-> Rows)
  (sql/query select name, email from users  -- a ) in a comment is the reader's
             where note <> ')' and id = ~(db/current-id db)))
```

The reader is given the file's text and the end of the head. It reads as much
of the text as is its own, and answers the Coil form the list reads as and
where it stopped. The list's `)` must follow, after any space and Coil
comments. Nothing in between is tokenized as Coil, so `;`, `,`, `'` and
unbalanced brackets mean what the reader says they mean.

A reader of a list is a reader as a file's is: a type that implements
`coil.readers/Reader`, or a `const` or `def` of one, that the module exports
(when it has an export list). Nothing registers it:

```text
(module myapp.sql)
(import "coil.readers" :as readers :use [Reader Input Read])

(defstruct Sql [])

(impl Reader Sql
  (read [(self Sql) (input Input)] (-> Read)
    ;; (.text input) is the whole file, (.at input) where the list's text starts.
    …
    (Read::Done :form `(run-query ~text) :end stop)))

(const query (Sql))
```

- A head is asked of as the file is read, from the import on: `sql/query` is a
  reader when `query` is one of `myapp.sql`'s. A name of it that is no reader, a
  function or a macro, is Coil as ever, and so is any head before the import.
  A module none of whose imports leads to `coil.readers` defines no reader, and
  is not loaded to be asked.
- `Read::Done :form F :end E`: the list reads as F, and its text ends at byte
  E. `Read::Failed :lo L :hi H :message M`: an error at bytes L..H of the file.
- `(readers/coil-form input at)` reads the Coil form written at byte `at`, for
  a guest syntax with holes back into Coil (`~(db/current-id db)` above). It
  answers `(Some (CoilForm :form F :end E))`, or None when only space and
  comments follow. A list in it headed by a reader is read by that reader too.
- Names a reader's template writes resolve in the reader's module, so its
  output may call helpers the importing file never imports. Names read with
  `coil-form` are the file's own.
- What the reader made is reported at the list. What it read with `coil-form`
  is reported where it is in the file, and so is a form it placed with
  `(primitive/code-at FORM LO HI)`: FORM at bytes LO..HI of the file, so that
  what goes wrong with it points at the text it stands for. `coil.language`
  places each form a tag makes at the text the tag matched, in a list or a
  whole file.
- The reader can be given a whole file too, by `:using MODULE/NAME`:
  `(readers/whole-file? input)` says which it has.
- `Read::Noted :form F :end E :note N` is `Done` and leaves N, a form, for the
  same module's readers of the lists after it in the file: `(readers/notes input)`
  gives a reader the notes before it, in order.
- `Read::Defines :form F :end E :note N :head H` is `Noted`, and makes the lists
  after it in the file headed H, unqualified, this reader's too. F must define H
  as a reader, so that other files read `(alias/H …)` with it. This is how
  `coil.language` defines a language where it is used (below).
- `(readers/coil-between input lo hi)` reads bytes LO..HI as one Coil form, as
  though nothing followed them.
- A reader cannot read a list of a file its module is loaded through: its own
  module's, or one its module imports. Such a list is an error that says so, as
  is one that its reader reads to the end of the file.
- `coil fmt` and `coil balance` cannot read such a list themselves. For a file
  that imports a module which can define readers, they run `coil dev dump read
  FILE`, which reads the file with its readers and ends with a
  `(nested@SOURCE:LO:HI)` line for each list. They keep those bytes exactly as
  written, and lay out or repair the Coil around them. Run them inside the
  project, where its modules are found. `balance` will not repair a file whose
  reader cannot read one of its lists, because those brackets are the reader's.
- `coil lint --fix` leaves such a file as its fixes wrote it, without laying
  it out.

## A language defined where it is used

`coil.language`'s reader `language` reads `(lang/language NAME GRAMMAR)` as a
language, and `(NAME TEXT)`, anywhere after it in the file, is text in it:

```coil
(module demo.main)
(import "coil.language" :as lang)

(export calc main)

(lang/language calc
  syntax start Sum;
  space Space;

  Sum     = @plus(Product '+' Sum) | Product;
  Product = @times(Atom '*' Product) | Atom;
  Atom    = $([0-9]+ | [a-z]+) Space | '(' Sum ')';
  Space   = [ \n]*;
)

(defn plus [(a i64) (b i64)] (-> i64) (+ a b))
(defn times [(a i64) (b i64)] (-> i64) (* a b))

(defn main [] (-> i64)
  (let [x 10]
    (println "{}" (calc x + 2 * (3 + 4))))  ; (plus x (times 2 (plus 3 4)))
  0)
```

The grammar is written as a `.syntax` file's is. What it captures is the Coil the
list reads as:

- `@tag(…)` is a call of `tag`, a function or macro of the file, given what is
  captured inside it, in order. A macro gets it unexpanded, so a tag can become a
  binding, a loop or a definition.
- A tag that no capture is written inside gets its text, as a string. `'word'`
  takes the space after it too, so write `@tag("word") Space` to leave that out.
- `$(…)` is the text itself read as Coil: a number, a string, or a name of the
  file, which may be a local variable.
- What the start rule captures must be one form (a whole file's, below, may be many).
- The grammar says where the text ends: `)` must follow what the start rule
  matched. A grammar for a list does not end with `!.`, as a file's does.
- A mistake in the grammar is reported where it is written, used or not, and one
  in the text, or in a name or number of it, where it is in the text.

`calc` is a definition of the module, a reader as any other, so another file
imports the module and uses it as it would any reader:

```text
(module demo.other)
(import "demo.main" :as m)

(defn f [(y i64)] (-> i64)
  (m/calc y * 2))
```

- A tag there is still the function or macro of the module that defined the
  language, which need not export it, and `$(…)` is a name of the file it is in.
- `(lang/language …)` is a top-level form, and its name is a definition: the
  module may have nothing else of that name.

A whole file can be in the language too. An import reads one with `:using`, or
`[readers]` names the language for a suffix (`".conf" = "demo.conf/conf"`):

```text
(module demo.conf)
(import "coil.language" :as lang)

(lang/language conf
  syntax start File;

  File  = Space (@setting($([a-z]+) Blank '=' Blank @text([^\n]*)) Space)*;
  Space = [ \n]*;
  Blank = ' '*;
)

(defn setting [(name Code) (value Code)] (-> Code)   ; value is (text "…")
  `(const ~name ~(get value 1)))
```

```text
(module demo.server)
(import "demo.conf" :as conf)
(import "demo.data.server.conf" :using conf/conf :as server)   ; host = localhost

(defn main [] (-> i64) (println "{}" server/host) 0)
```

- The grammar is given the file from its first byte and must read all of it,
  except space at its end.
- What the start rule captures, however many forms, are the file's top-level
  forms, so a tag there is a macro that makes definitions.

## Custom manifest sections

```toml
[manifest.providers]
c = "myproj.readers.c"

[c.raylib]
sources = ["vendor/raylib/src/raylib.c"]
include-paths = ["vendor/raylib/src"]
```

A provider claims a section and every `[section.*]` below it. Coil does not
check the keys inside a claimed section; they belong to the provider. A reader
finds its manifest with `(read-context-manifest (.context input))` from `coil.meta`: the
`Coil.toml` of the package that owns the file being read, so a dependency's
reader gets the dependency's sections whether the dependency is prebuilt or
compiled from inside its consumer. Resolve relative paths in a section against
that manifest's directory. (`COIL_MANIFEST_PATH` still names the consumer's
manifest for older providers.) An unclaimed unknown section is still an error.

## Choosing the standard library

By default every module sees the full standard library, and `coil.core` is
implicitly imported. `[language]` narrows that for embedded or sandboxed code.

### Hermetic: the language foundation without the host

```toml
[language]
stdlib = "hermetic"
```

Only the environment-free namespaces are admitted: `coil.primitive`,
`coil.control`, `coil.try`, `coil.result`, `coil.match`, `coil.iter`,
`coil.derive`, `coil.dyn`, `coil.var`, `coil.async`, `coil.atomic`,
`coil.simd`, `coil.cc`, `coil.fail` and `coil.assert.hermetic`. No code of any other
library namespace may run in the program: a call into one from code that `main`, an
export or a test reaches is an error, said at the call. Code that runs only while
compiling (a macro, a checker or transform under `[metaprograms]`, and what only they
reach) may import and use the whole library. Native dependencies and `[link]` inputs
are errors too. A failed assertion or check prints nothing: it goes to the handler the
program registers with `coil.fail/register-handler!`, and with none it traps. `stdlib = "full"`
is the default, spelled out.

### Supplying your own ambient names

A module offers names to the implicit `coil.core` with `provide-core`:

```text
(module platform.core)
(defn platform-answer [] (-> i64) 42)
(provide-core [platform-answer])
```

```toml
[language]
stdlib = "hermetic"
core-providers = ["platform.core"]

[dependencies]
platform = { path = "../platform" }
```

Only the root manifest's `core-providers` list activates a provider;
dependencies cannot add ambient names. The list is ordered, and a later entry
overrides an earlier one. Root providers outrank the profile's own, so a board
can replace `println`, or supply its own `assert-eq` fault handler under the
hermetic profile. An overridden definition stays reachable by its qualified
name.

### No bundled library at all

```toml
[language]
stdlib = false
prelude = "platform.prelude"

[dependencies]
platform = { path = "../platform" }
```

`stdlib = false` removes the bundled prelude and every bundled namespace.
`prelude` is then required: its public names become every module's implicit
import. Language syntax, the built-in types and the compiler primitives remain.
The choice covers the whole program, so a dependency cannot bring back
`coil.io` or anything else.

