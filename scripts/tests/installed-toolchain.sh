#!/usr/bin/env bash
# The installed toolchain, as a user meets it.
#
#   installed-toolchain.sh layout     the prefix layout, PATH resolution, a lonely compiler
#   installed-toolchain.sh allns      the library is whole, and every stdlib namespace compiles from an install
#   installed-toolchain.sh jit-sdk    coil.jit linked into a user program from the install
#   installed-toolchain.sh jit-units  the coil.jit units a program's own options build, minutes of compiling
#   installed-toolchain.sh repl       `coil repl`: state, redefinition, transactions, errors
#
# $COIL must be the compiler of an installed prefix (<prefix>/bin/coil beside
# <prefix>/lib/coil), with the coil.jit unit warmed by `dev.py install`; CI
# installs one and passes it. Nothing here installs again.
set -uo pipefail
. "$(dirname "$0")/../compiler/clear-project-config.sh"
cd "$(dirname "$0")/../.."
SECTION=${1:?usage: installed-toolchain.sh layout|allns|jit-sdk|jit-units|repl}
COIL=${COIL:?COIL must name an installed compiler}
PREFIX=$(cd "$(dirname "$COIL")/.." && pwd)
[ -d "$PREFIX/lib/coil/stdlib" ] || { echo "not an installed prefix: $PREFIX"; exit 2; }
T=$(mktemp -d "${COIL_TEST_SCRATCH:-${TMPDIR:-/tmp}}/installed.XXXXXX"); trap 'rm -rf "$T"' EXIT
HOST_OS=$(uname -s)
FAIL=0
ok()  { echo "ok   — $1"; }
bad() { echo "FAIL — $1"; echo "       $2" | head -40; FAIL=1; }
expect_rc() {
  local want=$1 name=$2; shift 2
  local out; out=$("$@" 2>&1); local rc=$?
  [ "$rc" = "$want" ] && ok "$name" || bad "$name" "want rc=$want got rc=$rc: $out"
}
expect_out() {
  local want=$1 name=$2; shift 2
  local out; out=$("$@" 2>&1)
  case "$out" in *"$want"*) ok "$name" ;; *) bad "$name" "want '$want' in: $out" ;; esac
}

layout() {
  [ -d "$PREFIX/lib/coil/stdlib" ] && [ -d "$PREFIX/lib/coil/compiler" ] && [ -f "$PREFIX/lib/coil/prelude.coil" ] \
    && ok "the prefix holds the stdlib, the compiler SDK and the prelude" \
    || bad "the prefix holds the stdlib, the compiler SDK and the prelude" "$(ls "$PREFIX/lib/coil")"
  printf '(module wasm)\n(defn main [] (-> i64) 79)\n' > "$T/wasm.coil"
  expect_rc 79 "the installed Wasm host runs outside the checkout" \
    bash -c 'cd "$1" && "$2" run wasm.coil --backend wasm' _ "$T" "$COIL"
  expect_rc 0 "--version names its provenance" \
    python3 -c 'import re, subprocess, sys; p = subprocess.run([sys.argv[1], "--version"], cwd="/", capture_output=True, text=True); assert p.returncode == 0 and re.fullmatch(r"coil [^\s()]+(?: \(commit [0-9a-f]+, \d{4}-\d{2}-\d{2}(?:, dirty)?\))?\n", p.stdout) and not p.stderr, p' "$COIL"
  expect_rc 0 "--print-stdlib-path names the installed library" \
    python3 -c 'import pathlib, subprocess, sys; p = subprocess.run([sys.argv[1], "--print-stdlib-path"], cwd="/", capture_output=True, text=True); assert p.returncode == 0 and pathlib.Path(p.stdout.strip()).samefile(sys.argv[2]) and not p.stderr, p' "$COIL" "$PREFIX/lib/coil/stdlib"

  # A PATH entry that is a symlink to the installed binary: argv[0] is resolved to
  # the executable, so the bundled native archives beside it are found.
  mkdir -p "$T/path-bin"
  ln -s "$COIL" "$T/path-bin/coil"
  cp tests/http/client_compile.coil "$T/http.coil"
  (cd "$T" && PATH="$T/path-bin:$PATH" coil build "$T/http.coil" -o "$T/http") >"$T/http.log" 2>&1 \
    && ok "a bare \`coil\` through a PATH symlink links the bundled HTTP archives" \
    || bad "a bare \`coil\` through a PATH symlink links the bundled HTTP archives" "$(tail -20 "$T/http.log")"

  # A compiler with no library beside it says so, and where it looked. Outside both
  # the checkout and /tmp, so it cannot find a stage library by walking up.
  local lonely; lonely=$(mktemp -d /var/tmp/coil-lonely.XXXXXX)
  cp "$COIL" "$lonely/coil"
  printf '(module lonely)\n(defn main [] (-> i64) 0)\n' > "$lonely/m.coil"
  expect_out "cannot find the coil standard library" "a compiler with no library fails and says where it looked" \
    bash -c 'cd "$1" && "$1/coil" check m.coil' _ "$lonely"
  expect_rc 0 "--version works without a library" bash -c 'cd "$1" && "$1/coil" --version' _ "$lonely"
  rm -rf "$lonely"
}

allns() {
  local missing
  if missing=$(diff -rq src/stdlib "$PREFIX/lib/coil/stdlib"); then
    ok "the install holds every file of src/stdlib"
  else
    bad "the install holds every file of src/stdlib" "$missing"
  fi
  "$COIL" namespaces > "$T/ns.txt" 2>/dev/null
  {
    echo '(module allns)'
    i=0
    while read -r ns; do
      # coil.safety.operations is used instead of coil.safety, never beside it.
      case "$ns" in ""|coil.core|coil.jit|coil.jit.reload|coil.arch.*|coil.safety.operations) continue ;; esac
      i=$((i + 1))
      echo "(import \"$ns\" :as ns$i)"
    done < "$T/ns.txt"
    echo '(defn main [] (-> i64) 0)'
  } > "$T/allns.coil"
  local count; count=$(grep -c '^(import' "$T/allns.coil")
  [ "$count" -ge 40 ] && ok "$count namespaces to import" || bad "a plausible namespace list" "got $count"
  expect_rc 0 "every advertised namespace compiles from the install, outside the checkout" \
    bash -c 'cd "$1" && env -u COIL_NAMESPACE_ROOTS "$2" check allns.coil' _ "$T" "$COIL"
  sed '/"coil\.safety"/s/coil\.safety/coil.safety.operations/' "$T/allns.coil" > "$T/alloperations.coil"
  expect_rc 0 "and with coil.safety.operations in coil.safety's place" \
    bash -c 'cd "$1" && env -u COIL_NAMESPACE_ROOTS "$2" check alloperations.coil' _ "$T" "$COIL"
  # An architecture's own module is machine code for that architecture, which a
  # build for any other refuses, so it is checked in a build for its own.
  local arch_ns triple
  while read -r arch_ns; do
    case "$arch_ns" in
      coil.arch.riscv) triple=riscv32-unknown-none-elf ;;
      coil.arch.*) bad "a target to check $arch_ns for" "name its triple in installed-toolchain.sh"; continue ;;
      *) continue ;;
    esac
    printf '(module archns)\n(import "%s" :as arch)\n(defn main [] (-> i64) 0)\n' "$arch_ns" > "$T/archns.coil"
    expect_rc 0 "$arch_ns compiles from the install for $triple" \
      bash -c 'cd "$1" && env -u COIL_NAMESPACE_ROOTS "$2" check archns.coil --target "$3"' _ "$T" "$COIL" "$triple"
  done < "$T/ns.txt"
}

jit_sdk() {
  local units="$PREFIX/lib/coil/units"
  [ -f "$units/llvm/jit-llvm/coil.compiler.jit_api/unit.o" ] \
    && ok "install warmed the coil.jit unit for the default (LLVM) backend" \
    || bad "install warmed the coil.jit unit" "no $units/llvm/jit-llvm/coil.compiler.jit_api/unit.o"
  # Where a debug build uses the native backend, install warms its unit too.
  case "$(uname -sm)" in
    "Darwin arm64"|"Linux x86_64")
      [ -f "$units/native/jit-llvm/coil.compiler.jit_api/unit.o" ] \
        && ok "install warmed the coil.jit unit a debug build (the native backend) links" \
        || bad "install warmed the debug build's coil.jit unit" "no $units/native/jit-llvm/coil.compiler.jit_api/unit.o" ;;
  esac
  local iface; iface=$(cat "$units/llvm/jit-llvm/coil.compiler.jit_api/interface.coil" 2>/dev/null)
  case "$iface" in
    *"(module coil.compiler.jit_api)"*)
      case "$iface" in
        *'(import "coil.compiler.driver"'*) bad "the coil.jit unit interface imports no compiler module" "it imports coil.compiler.driver" ;;
        *) ok "the coil.jit unit interface imports no compiler module" ;;
      esac ;;
    *) bad "the coil.jit unit interface imports no compiler module" "no interface under $units/llvm/jit-llvm" ;;
  esac
  mkdir -p "$T/sdk" "$T/no-cc"
  local link=()
  if [ "$HOST_OS" = Linux ]; then
    link=(--link-flag "-L$("${LLVM_CONFIG:-llvm-config}" --libdir)" --link-flag -lLLVM --link-flag -lm)
  fi
  cat > "$T/sdk/c-externs.coil" <<'EOF'
(module jit-c-externs)
(import "coil.jit" :use [jit-backend])
(extern access :cc (coil.cc.NativeCc::C) [(ptr i8) i32] (-> i32))
(extern strlen :cc (coil.cc.NativeCc::C) [(ptr i8)] (-> u64))
(extern write :cc (coil.cc.NativeCc::C) [i32 (ptr i8) u64] (-> i64))
(defn main [] (-> i64)
  (if (and (= (access c"/" 0) 0) (= (strlen c"four") 4)) 0 1))
EOF
  expect_rc 0 "a coil.jit program declaring libc functions with their C prototypes builds and runs" \
    bash -c 'cd "$1" && "$2" build c-externs.coil -o c-externs "${@:3}" && ./c-externs' \
    _ "$T/sdk" "$COIL" ${link[@]+"${link[@]}"}
  # A package whose JIT is the native backend reaches the SDK's native
  # backend sources through coil.jit; lint reads them with the toolchain's reader,
  # as a build does. (It compiles the backend, so it is no FAST check.)
  mkdir -p "$T/lint-native-jit/src"
  printf '[package]\nname = "lint-native-jit"\nentry = "src/main.coil"\n[build]\njit = "native"\n' > "$T/lint-native-jit/Coil.toml"
  printf '(module lint-native-jit)\n(import "coil.jit" :as jit)\n(defn main [] (-> i64) 0)\n' > "$T/lint-native-jit/src/main.coil"
  expect_rc 0 "lint reads the SDK backend sources a native-JIT package reaches" \
    bash -c 'cd "$1" && "$2" lint' _ "$T/lint-native-jit" "$COIL"
  # The compiler's own package, checked by a coil installed elsewhere, is itself the SDK
  # that coil.jit is.
  mkdir -p "$T/own-sdk"
  cp -R "$PREFIX/lib/coil/compiler" "$PREFIX/lib/coil/native-backend" "$T/own-sdk/"
  printf '(module rewrite.probe)\n(import "coil.jit" :as jit)\n(defn main [] (-> i64) (jit/jit-backend) 0)\n' > "$T/own-sdk/compiler/src/probe.coil"
  expect_rc 0 "an installed coil checks another copy of the compiler's package" \
    bash -c 'cd "$1" && "$2" check src/probe.coil' _ "$T/own-sdk/compiler" "$COIL"
  # The in-process JIT never shells out to a C compiler.
  printf '#!/bin/sh\necho "FAIL: an in-process JIT session invoked cc: $*" >&2\nexit 97\n' > "$T/no-cc/cc"
  chmod +x "$T/no-cc/cc"
  cp src/examples/jit_sdk.coil "$T/sdk/main.coil"
  if (cd "$T/sdk" && "$COIL" build main.coil -o app ${link[@]+"${link[@]}"}) >"$T/sdk.log" 2>&1; then
    expect_rc 0 "coil.jit embeds the installed compiler and keeps static definitions" \
      bash -c 'cd "$1" && PATH="$2:$3:$PATH" ./app' _ "$T/sdk" "$T/no-cc" "$PREFIX/bin"
    # A function the SDK exports: one it only calls itself may be put in place of its calls.
    local syms; syms=$(nm "$T/sdk/app" 2>/dev/null)
    case "$syms" in
      *coil.compiler.jit_api.jit-session-new*) ok "importing coil.jit links the compiler SDK" ;;
      *) bad "importing coil.jit links the compiler SDK" "no SDK symbol in the app" ;;
    esac
  else
    bad "a coil.jit application builds from the installed toolchain" "$(tail -20 "$T/sdk.log")"
  fi
  # A build that imports coil.jit loads the warmed unit, a second copy of the
  # compiler that exports its own metaprogram callbacks. An interpreted macro must
  # still call back into the compiler expanding it.
  printf '(module interp-macro)\n(import "coil.jit" :use [jit-backend])\n(defn less-21 [(x Code)] (-> Code) `(- ~x 21))\n(defn main [] (-> i64) (less-21 21))\n' \
    > "$T/sdk/interp-macro.coil"
  expect_rc 0 "an interpreted macro (COIL_META_INTERP=1) expands with the warmed unit loaded" \
    bash -c 'cd "$1" && COIL_META_INTERP=1 "$2" run interp-macro.coil --backend llvm' _ "$T/sdk" "$COIL"
  printf '(module plain)\n(defn main [] (-> i64) 0)\n' > "$T/sdk/plain.coil"
  (cd "$T/sdk" && "$COIL" emit-obj plain.coil -o plain.o) >/dev/null 2>&1
  local plain; plain=$(nm "$T/sdk/plain.o" 2>&1)
  case "$plain" in
    *"No such file"*|"") bad "an ordinary program links no compiler SDK" "emit-obj produced nothing: $plain" ;;
    *coil.compiler.jit_api.jit-session-new*) bad "an ordinary program links no compiler SDK" "unexpected SDK symbol" ;;
    *) ok "an ordinary program links no compiler SDK" ;;
  esac
  # Only a build that imports coil.jit looks at the unit: deciding that it is fresh
  # hashes the whole compiler and the binary, and using it loads its dylib, which
  # every command (`--version`, `fmt`, a plain build) used to pay at startup.
  local loaded plain_loads
  if [ "$HOST_OS" = Darwin ]; then
    loaded=$(cd "$T/sdk" && DYLD_PRINT_LIBRARIES=1 "$COIL" build interp-macro.coil -o interp-macro 2>&1)
    plain_loads=$(cd "$T/sdk" && DYLD_PRINT_LIBRARIES=1 "$COIL" build plain.coil -o plain 2>&1)
  else
    loaded=$(cd "$T/sdk" && LD_DEBUG=files "$COIL" build interp-macro.coil -o interp-macro 2>&1)
    plain_loads=$(cd "$T/sdk" && LD_DEBUG=files "$COIL" build plain.coil -o plain 2>&1)
  fi
  case "$loaded" in
    *coil.compiler.jit_api/unit.*) ok "a build that imports coil.jit loads the warmed unit" ;;
    *) bad "a build that imports coil.jit loads the warmed unit" "$(printf '%s\n' "$loaded" | tail -5)" ;;
  esac
  case "$plain_loads" in
    *coil.compiler.jit_api/unit.*) bad "a build that does not import coil.jit leaves the unit alone" "it loaded the unit" ;;
    *) ok "a build that does not import coil.jit leaves the unit alone" ;;
  esac
  # A toolchain copied elsewhere, as an application bundles one, keeps everything
  # install prebuilt: each records the library's files by their library-relative
  # names, so the copy finds them current and never rebuilds one into itself.
  # Only the toolchain: the prefix may be shared, as ~/.cargo is with cargo's own.
  local copy="$T/copied" out written
  mkdir -p "$copy/bin" "$copy/lib"
  cp -p "$PREFIX/bin/coil" "$PREFIX/bin/coil.toolchain" "$copy/bin/"
  [ -d "$PREFIX/bin/native" ] && cp -Rp "$PREFIX/bin/native" "$copy/bin/"
  cp -Rp "$PREFIX/lib/coil" "$copy/lib/"
  [ "$HOST_OS" = Darwin ] && codesign -s - --force "$copy/bin/coil" >/dev/null 2>&1
  touch "$T/copied.stamp"
  # The library files a compile reads (COIL_TRACE: source.register) are the copy's.
  local library elsewhere
  out=$(cd "$T/sdk" && COIL_TRACE=1 "$copy/bin/coil" check plain.coil 2>&1)
  library=$(printf '%s\n' "$out" | awk -F'\t' '$2 == "source.register" && $3 ~ /\/(stdlib|compiler)\//  { print $3 }')
  elsewhere=$(printf '%s\n' "$library" | awk '!/\/copied\/lib\/coil\//')
  case "$library" in
    *"/copied/lib/coil/stdlib/"*)
      [ -z "$elsewhere" ] && ok "a copied toolchain compiles with its own library" \
        || bad "a copied toolchain compiles with its own library" "it read $(printf '%s\n' "$elsewhere" | head -5)" ;;
    *) bad "a copied toolchain compiles with its own library" "it read no file of the copy's: $(printf '%s\n' "$out" | tail -5)" ;;
  esac
  # (a rebuilt profile or unit would be written into the copy: checked below)
  expect_rc 0 "a copied toolchain lints" bash -c 'cd "$1" && "$2" lint plain.coil' _ "$T/sdk" "$copy/bin/coil"
  out=$(cd "$T/sdk" && "$copy/bin/coil" build interp-macro.coil -o interp-macro-copied 2>&1)
  case "$out" in
    *"first use"*) bad "a copied toolchain links coil.jit from its prebuilt unit" "$out" ;;
    *) ok "a copied toolchain links coil.jit from its prebuilt unit" ;;
  esac
  written=$(find "$copy" -newer "$T/copied.stamp")
  [ -z "$written" ] && ok "a copied toolchain writes nothing into itself" \
    || bad "a copied toolchain writes nothing into itself" "$written"
}

jit_units() {
  local units="$PREFIX/lib/coil/units"
  mkdir -p "$T/sdk" "$T/no-cc"
  printf '#!/bin/sh\necho "FAIL: an in-process JIT session invoked cc: $*" >&2\nexit 97\n' > "$T/no-cc/cc"
  chmod +x "$T/no-cc/cc"
  cp src/examples/jit_sdk.coil "$T/sdk/main.coil"
  # --jit=native: the same program, publishing through the native backend alone,
  # links no LLVM. This check reads Mach-O dependencies, so it runs on macOS.
  if [ "$HOST_OS" = Darwin ]; then
    cat > "$T/sdk/native-refuses-llvm.coil" <<'EOF'
(module jit-native-refuses-llvm)
(import "coil.alloc" :use [malloc-allocator])
(import "coil.jit" :as jit)
(defn main [] (-> i64)
  (let [defaults (jit/jit-default-options)]
    (cond (not (jit/jit-supported?)) 1
          :else
            (match (jit/jit-session-new-with-options
                     (malloc-allocator)
                     (jit/JitOptions :toolchain (.toolchain defaults) :backend (jit/JitBackend::Llvm) :opt-level 0))
              (Ok [_] 2)
              (Err [error]
                   (match error (jit/JitOptionsError::UnsupportedBackend [_] 0) (jit/JitOptionsError::InvalidOptLevel [_] 3)))))))
EOF
    if (cd "$T/sdk" && "$COIL" build main.coil -o app-native --jit=native) >"$T/sdk-native.log" 2>&1; then
      expect_rc 0 "a --jit=native coil.jit application runs" \
        bash -c 'cd "$1" && PATH="$2:$3:$PATH" ./app-native' _ "$T/sdk" "$T/no-cc" "$PREFIX/bin"
      local native_deps; native_deps=$(otool -L "$T/sdk/app-native" 2>&1)
      case "$native_deps" in
        *libLLVM*) bad "a --jit=native coil.jit application links no LLVM" "$native_deps" ;;
        *libSystem*) ok "a --jit=native coil.jit application links no LLVM" ;;
        *) bad "a --jit=native coil.jit application links no LLVM" "otool printed no dependencies: $native_deps" ;;
      esac
      # A debug build, so the native backend's units.
      [ -f "$units/native/jit-native/coil.compiler.jit_api/unit.o" ] \
        && [ -f "$units/native/jit-llvm/coil.compiler.jit_api/unit.o" ] \
        && ok "--jit=native builds its own coil.jit unit beside the llvm one" \
        || bad "--jit=native builds its own coil.jit unit beside the llvm one" "$(ls -R "$units" 2>&1 | head -20)"
    else
      bad "a --jit=native coil.jit application builds from the installed toolchain" "$(tail -20 "$T/sdk-native.log")"
    fi
    expect_rc 0 "a --jit=native coil.jit refuses the Llvm backend as unsupported" \
      bash -c 'cd "$1" && "$2" run native-refuses-llvm.coil --jit=native' _ "$T/sdk" "$COIL"
  fi
  # A program built with an option its units are built with links a unit of its own, and
  # leaves the others' in place.
  local tuned before after
  before=$(cksum < "$units/llvm/jit-llvm/coil.compiler.jit_api/unit.o")
  tuned=$(cd "$T/sdk" && "$COIL" build main.coil -o app-tuned --backend llvm --align-loops 32 --no-unwind-tables 2>&1) \
    || bad "a coil.jit application builds with --align-loops and --no-unwind-tables" "$(tail -20 <<< "$tuned")"
  after=$(cksum < "$units/llvm/jit-llvm/coil.compiler.jit_api/unit.o")
  [ -f "$units/llvm/jit-llvm-loops-32-no-unwind-tables/coil.compiler.jit_api/unit.o" ] && [ "$before" = "$after" ] \
    && ok "a coil.jit application with options of its own links a unit built with them" \
    || bad "a coil.jit application with options of its own links a unit built with them" "$tuned $(ls "$units/llvm" 2>&1)"
}

repl_session() { printf '%s\n' "$@" ':q' | "$COIL" repl 2>&1; }

repl() {
  local out
  out=$(repl_session \
    '(defn next [] (-> i64)' \
    '  (let [p (primitive/alloc-static i64)' \
    '        n (+ (load p) 1)]' \
    '    (store! p n)' \
    '    n))' \
    '(defn twice [(x i64)] (-> i64) (* x 2))' \
    '(defn four-times [(x i64)] (-> i64) (twice (twice x)))' \
    '(next)' '(four-times 10)' \
    '(defn twice [(x i64)] (-> i64) (* x 3))' \
    '(next)' '(four-times 10)' \
    '(defn twice [(x f64)] (-> f64) (* x 4.0))' \
    '(next)' '(four-times 10)')
  case "$out" in
    *'coil> 1'*'coil> 40'*'coil> 2'*'coil> 90'*'coil> 3'*'coil> 90'*) ok "repl keeps state and updates compiled callers on redefinition" ;;
    *) bad "repl keeps state and updates compiled callers on redefinition" "$out" ;;
  esac
  case "$out" in
    *"conflicting types for parameter 'T'"*) ok "repl rejects an incompatible redefinition" ;;
    *) bad "repl rejects an incompatible redefinition" "$out" ;;
  esac
  out=$(repl_session \
    '(defn stuff3 [(x Code)] (-> Code) `(* ~x 2))' '(stuff3 21)' \
    '(defn broken [(x Code)] (-> Code) (+ x 1))' '(stuff3 21)')
  case "$out" in
    *'coil> 42'*"'code' does not implement 'Add'"*'coil> 42'*) ok "repl keeps macros and rejects an invalid one as a transaction" ;;
    *) bad "repl keeps macros and rejects an invalid one as a transaction" "$out" ;;
  esac
  out=$(repl_session \
    '(deftrait Total [Self] (total [(value Self)] (-> i64)))' \
    '(defn doubled-total [(T Total)] [(value T)] (-> i64) (* (total value) 2))' \
    '(doubled-total 3)')
  case "$out" in
    *"--> <repl>:1:1"*"1 | (doubled-total 3)"*) ok "repl locates an error in the submitted expression" ;;
    *) bad "repl locates an error in the submitted expression" "$out" ;;
  esac
  # A type with neither Debug nor Display prints from its structure, and gains no
  # impl by it: deriving Debug afterwards is not a redefinition.
  out=$(repl_session \
    '(defstruct Point [(x i64) (y i64)])' '(derive Debug Point)' '(Point :x 10 :y 20)' \
    '(defstruct Hidden [(x i64)])' '(Hidden :x 1)' '(derive Debug Hidden)' '(Hidden :x 2)')
  case "$out" in
    *error*) bad "repl prints values with Debug, and others from their structure" "$out" ;;
    *"(Point :x 10 :y 20)"*"(Hidden :x 1)"*"(Hidden :x 2)"*) ok "repl prints values with Debug, and others from their structure" ;;
    *) bad "repl prints values with Debug, and others from their structure" "$out" ;;
  esac
  out=$(repl_session '(import "coil.layout" :as layout)' \
    '(defstruct Pixel :layout (layout/Layout::Bits) [(red :bits u5) (level :bits i6) (rest :bits u5)])' \
    '(Pixel :red 31 :level -7 :rest 3)')
  case "$out" in
    *"(Pixel :red 31 :level -7 :rest 3)"*) ok "repl prints a struct of bitfields" ;;
    *) bad "repl prints a struct of bitfields" "$out" ;;
  esac
}

case "$SECTION" in
  layout) layout ;;
  allns) allns ;;
  jit-sdk) jit_sdk ;;
  jit-units) jit_units ;;
  repl) repl ;;
  *) echo "unknown section: $SECTION"; exit 2 ;;
esac
[ "$FAIL" = 0 ] && echo "installed-toolchain $SECTION: PASS" || echo "installed-toolchain $SECTION: FAIL"
exit $FAIL
