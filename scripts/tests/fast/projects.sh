#!/usr/bin/env bash
# FAST: projects. Drives tests/projects, the fixture of real project layouts:
#
#   app/        a package using every dependency kind and manifest section: a path
#               dependency with its own C source (and a dependency cycle behind
#               it), a git dependency pinned by SHA, a prebuilt dependency, a
#               transform, a lint rule and a reader from a tools package, [cc],
#               [link], [profile.safe], an executable and an object artifact, and
#               a default plus an opt-in test suite.
#   workspace/  members that import each other with no dependency declarations,
#               a library member, a directory the members glob skips, a
#               dependency of the workspace's (with C source) and one of a member's.
#   hermetic/   the hermetic standard-library profile with a core provider.
#   units/      modules built ahead of time with build-unit (one registers a
#               checker and a transform, and defines a reader; one re-exports
#               another's names), and their consumers.
#   transformed/ a transform that rewrites an imported module, and a checker that
#               asks what its functions look up.
#
# The fixture is copied to a scratch directory first; the tree is never written.
# The compiler is $COIL (default: `coil` on PATH). Exit status 0 only if every
# check passes.
set -uo pipefail
# One part runs alone, named as the argument: none needs what another made.
PARTS="app jit packages units workspace prebuilt"
PART=${1:-all}
case " all $PARTS " in *" $PART "*) ;; *) echo "usage: $0 [${PARTS// /|}]"; exit 2 ;; esac
part() { [ "$PART" = all ] || [ "$PART" = "$1" ]; }

. "$(dirname "$0")/../../compiler/clear-project-config.sh"

ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
COIL=${COIL:-coil}
BASE=${COIL_TEST_SCRATCH:-${TMPDIR:-/tmp}}
W=$(mktemp -d "$BASE/coil-projects.XXXXXX") || { echo "projects: cannot create a scratch directory"; exit 2; }
trap 'rm -rf "$W"' EXIT
cp -R "$ROOT/tests/projects/." "$W/"

FAIL=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; printf '%s\n' "$2" | head -40 | sed 's/^/       /'; FAIL=1; }

# run DIR CMD...: run CMD in DIR, leaving its combined output in OUT and status in RC.
run() {
  local dir=$1; shift
  OUT=$(cd "$dir" && "$@" 2>&1); RC=$?
}
# expect RC NEEDLE NAME: the last run exited RC and its output contains NEEDLE.
expect() {
  local want=$1 needle=$2 name=$3
  if [ "$RC" != "$want" ]; then bad "$name" "want exit $want, got $RC: $OUT"; return; fi
  case "$OUT" in
    *"$needle"*) ok "$name" ;;
    *) bad "$name" "output lacks '$needle': $OUT" ;;
  esac
}
replace() { # replace FILE FROM TO
  local text; text=$(cat "$1"); printf '%s\n' "${text//"$2"/$3}" > "$1"
}

case "$(uname -s)" in
  Darwin) LINK_FLAG=-Wl,-dead_strip ;;
  *) LINK_FLAG=-Wl,--gc-sections ;;
esac

# The repositories made here are their own, whatever repository a hook or `git bisect run`
# that this runs under is of, and whatever the user's git is told to do.
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# The git dependency: a repository created now, pinned by its commit.
GIT="$W/deps/gitlib"
git -C "$GIT" init -q && git -C "$GIT" add . \
  && git -C "$GIT" -c user.name=coil -c user.email=coil@example.invalid -c commit.gpgsign=false \
       commit -qm initial || { echo "projects: cannot create the git dependency"; exit 2; }
SHA=$(git -C "$GIT" rev-parse HEAD)
for manifest in app/Coil.toml deps/tools/Coil.toml; do
  replace "$W/$manifest" "@GITLIB_URL@" "$GIT"
  replace "$W/$manifest" "@GITLIB_SHA@" "$SHA"
done
replace "$W/app/Coil.toml" "@LINK_FLAG@" "$LINK_FLAG"
APP="$W/app"
# A default build, and a unit built the same way, use the native backend where
# it compiles (macOS on AArch64, Linux on x86-64), else LLVM.
case "$(uname -s)-$(uname -m)" in
  Darwin-arm64|Linux-x86_64) UNIT_BACKEND=native ;;
  *) UNIT_BACKEND=llvm ;;
esac

if part app; then
echo "== app: build, artifacts and dependencies"
run "$APP" "$COIL" build
expect 0 "Built  build/debug/pfapp" "a bare build builds the package and its artifacts (src/banner.coil, a header-less script, declares no module)"
[ -x "$APP/build/tools/tool" ] && [ -f "$APP/build/runtime.o" ] \
  && ok "the executable and object artifacts are written where the manifest says" \
  || bad "artifact outputs" "$(ls -R "$APP/build" 2>&1)"
# The program is built at -O0 and the object artifact at -O3.
levels=$(for u in "$APP/.coil/units/$UNIT_BACKEND"/engine/*/; do [ -f "$u/unit.o" ] && grep '^-O' "$u/unit.key"; done | sort | tr '\n' ' ')
[ "$levels" = "-O0 -O3 " ] \
  && ok "a prebuilt dependency is compiled once for each level into .coil/units/<backend>" \
  || bad "prebuilt dependency unit" "$(ls -R "$APP/.coil/units" 2>&1)"
checkouts=$(find "$APP/.coil/deps" -mindepth 1 -maxdepth 1 -type d -name "*-$SHA")
[ "$(printf '%s\n' "$checkouts" | grep -c .)" = 1 ] \
  && ok "the git dependency is checked out once, at its pinned SHA" \
  || bad "git dependency checkout" "$checkouts"

# git runs a hook, and what `git bisect run` tries, with variables that name the repository
# they are in (in a worktree, at least). A dependency is fetched into its own directory all
# the same, also when that repository has the dependency's commit and could go to it.
HOOKED="$W/hooked"
mine() { git -C "$HOOKED" -c user.name=coil -c user.email=coil@example.invalid -c commit.gpgsign=false "$@"; }
git clone -q "$GIT" "$W/hooked-main" && git -C "$W/hooked-main" worktree add -q -b work "$HOOKED"
mkdir -p "$HOOKED/user/src"
printf '[package]\nname = "hooked"\n\n[dependencies]\ngitlib = { git = "%s", sha = "%s" }\n' "$GIT" "$SHA" > "$HOOKED/user/Coil.toml"
printf '(module hooked.main)\n(defn main [] (-> i64) 0)\n' > "$HOOKED/user/src/main.coil"
printf '.coil/\n' > "$HOOKED/.gitignore"
printf '#!/bin/sh\ncd user && "%s" check > "%s" 2>&1; echo "check exit $?" >> "%s"\n' "$COIL" "$W/hook.log" "$W/hook.log" > "$W/hooked-main/.git/hooks/post-commit"
chmod +x "$W/hooked-main/.git/hooks/post-commit"
mine add -A && mine commit -qm one
first=$(git -C "$HOOKED" rev-parse HEAD)
OUT=$(cat "$W/hook.log"); RC=0
expect 0 "check exit 0" "a git dependency is fetched under a git hook"
[ "$(git -C "$HOOKED" symbolic-ref HEAD 2>&1)" = refs/heads/work ] && [ -z "$(git -C "$HOOKED" status --porcelain)" ] \
  && [ "$(git -C "$HOOKED/user/.coil/deps"/*-"$SHA" rev-parse HEAD 2>&1)" = "$SHA" ] \
  && ok "and the repository of the hook stays on its branch" \
  || bad "and the repository of the hook stays on its branch" "$(git -C "$HOOKED" status 2>&1)"
rm "$W/hooked-main/.git/hooks/post-commit"
# A clone such a fetch left with nothing checked out is checked out now.
DEP=$(echo "$HOOKED/user/.coil/deps"/*-"$SHA")
rm -rf "$DEP" && git clone -q --no-checkout "$GIT" "$DEP"
run "$HOOKED/user" "$COIL" check
[ "$RC" = 0 ] && [ -z "$(git -C "$DEP" status --porcelain)" ] \
  && ok "a git dependency that was cloned and not checked out is checked out" \
  || bad "a git dependency that was cloned and not checked out is checked out" "exit $RC: $OUT"
# Configuration in variables is the user's to give, as for a mirror.
sed "s|git = \"[^\"]*\"|git = \"https://example.invalid/gitlib\"|" "$HOOKED/user/Coil.toml" > "$W/mirrored.toml"
mkdir -p "$W/mirrored/src" && cp "$W/mirrored.toml" "$W/mirrored/Coil.toml" && cp "$HOOKED/user/src/main.coil" "$W/mirrored/src/"
run "$W/mirrored" env GIT_CONFIG_COUNT=1 "GIT_CONFIG_KEY_0=url.$GIT.insteadOf" GIT_CONFIG_VALUE_0=https://example.invalid/gitlib "$COIL" check
expect 0 "" "git's configuration in variables is used to fetch a git dependency"
run "$W/mirrored" env GIT_CONFIG_COUNT=1 "GIT_CONFIG_KEY_0=url.$GIT.insteadOf" GIT_CONFIG_VALUE_0=https://example.invalid/gitlib "$COIL" check
expect 0 "" "and to know it again"
for n in two three four; do echo "; $n" >> "$HOOKED/user/src/main.coil"; mine commit -qam "$n"; done
printf '#!/bin/sh\ncd "%s/user" && rm -rf .coil/deps && "%s" check && ! grep -q three src/main.coil\n' "$HOOKED" "$COIL" > "$W/bisected.sh"
git -C "$HOOKED" bisect start HEAD "$first" > /dev/null 2>&1
run "$HOOKED" git bisect run sh "$W/bisected.sh"
expect 0 "    three" "a git dependency is fetched under git bisect run, which finds the commit it looks for"
git -C "$HOOKED" bisect reset > /dev/null 2>&1
[ "$(git -C "$HOOKED" symbolic-ref HEAD 2>&1)" = refs/heads/work ] && [ "$(git -C "$HOOKED" log -1 --format=%s)" = four ] \
  && [ "$(git -C "$HOOKED" config core.bare)" != true ] \
  && ok "and its repository stays as it was" \
  || bad "and its repository stays as it was" "$(git -C "$HOOKED" status 2>&1)"

APP_WANT="clamp 10
settings 12x30
path 42
git 2
engine 2
native 42
libm 42
dialect 42"
run "$APP" ./build/debug/pfapp
[ "$RC" = 0 ] && [ "$OUT" = "$APP_WANT" ] \
  && ok "the program reaches a placement-independent module, a reader-served module, a path dependency's C code through a dependency cycle, a git dependency, a prebuilt dependency, [cc], [link] and the project transform" \
  || bad "the built program's output" "exit $RC: $OUT"
run "$APP" ./build/tools/tool
expect 0 "tool 0" "the executable artifact runs"
symbols=$(nm "$APP/build/runtime.o" 2>&1)
case "$symbols" in
  *pfapp_runtime_answer*) ok "the object artifact exports its C symbol" ;;
  *) bad "object artifact symbol" "$symbols" ;;
esac
run "$APP" "$COIL" build --release
expect 0 "Built  build/release/pfapp  (optimized)" "--release builds into build/release"
run "$APP" ./build/release/pfapp overflow
expect 0 "-9223372036854775807" "a release build wraps on overflow"
# A profile that starts from release and says nothing more builds what
# --release builds: the same backend and level, so the same instructions
# (only addresses differ, where the profile's name is laid out).
run "$APP" "$COIL" build --profile lean
expect 0 "build/lean/pfapp" "--profile lean builds into build/lean"
release_code=$(objdump -d --no-show-raw-insn "$APP/build/release/pfapp" 2>&1)
release_code=$(awk -F'\t' 'NF > 1 { split($2, w, " "); print w[1] }' <<<"$release_code")
lean_code=$(objdump -d --no-show-raw-insn "$APP/build/lean/pfapp" 2>&1)
lean_code=$(awk -F'\t' 'NF > 1 { split($2, w, " "); print w[1] }' <<<"$lean_code")
case "$release_code" in
  *ret*) if [ "$release_code" = "$lean_code" ]; then
           ok "a profile that inherits release compiles as --release does"
         else
           bad "a profile that inherits release compiles as --release does" "$(diff <(printf '%s\n' "$release_code") <(printf '%s\n' "$lean_code") | head -20)"
         fi ;;
  *) bad "a profile that inherits release compiles as --release does" "no code disassembled: $release_code" ;;
esac

echo "== app: profiles, install"
run "$APP" "$COIL" build --profile safe
expect 0 "build/safe/pfapp" "--profile safe builds into build/safe"
run "$APP" "$COIL" build --profile safe src/main.coil
expect 0 "Built  build/safe/main" "--profile safe builds a named file into build/safe too"
# The safe profile's align-functions = 64: the entry LLVM writes starts at a multiple of 64.
entry=$(nm "$APP/build/safe/pfapp" 2>&1)
entry=$(awk '$2 == "T" && $3 ~ /^_?main$/ { print tolower(substr($1, length($1) - 1)) }' <<<"$entry")
case "$entry" in
  00|40|80|c0) ok "a profile's align-functions starts each function at that multiple" ;;
  *) bad "a profile's align-functions starts each function at that multiple" "main ends in '$entry'" ;;
esac
run "$APP" ./build/safe/pfapp overflow
[ "$RC" -ge 128 ] && case "$OUT" in *"panic: integer overflow"*) true ;; *) false ;; esac \
  && ok "the safe profile's coil.safety traps the overflow" \
  || bad "the safe profile traps" "exit $RC: $OUT"
run "$APP" "$COIL" install --root "$W/installed"
expect 0 "Installed  pfapp  $W/installed/bin/pfapp" "install --root installs the package executable"
run "$W" ./installed/bin/pfapp
expect 0 "dialect 42" "the installed executable runs"

echo "== app: tests and suites"
run "$APP" "$COIL" test --suite slow
expect 1 "opt-in-must-not-run-by-default ... FAILED" "--suite runs an opt-in suite by name"
run "$APP" "$COIL" test --list --suite all
expect 0 "slow [opt-in]:" "--list marks the opt-in suite"

echo "== app: check, verify"
printf '(module pfapp.broken-test)\n\n(deftest broken-body (assert-eq (+ 1 1) "two"))\n' > "$APP/tests/broken_test.coil"
run "$APP" "$COIL" check
expect 1 "broken_test.coil" "check type-checks test bodies and locates the error"
rm -f "$APP/tests/broken_test.coil"
# verify runs fmt, lint, check, build and test: one run shows the project lint
# rule firing (a warning does not fail it) and the default suite passing.
printf '(module pfapp.zero)\n\n(defn same [(x i64)] (-> i64)\n  (+ x 0))\n' > "$APP/src/zero.coil"
run "$APP" "$COIL" verify
expect 0 "adding zero does nothing" "verify: the [lint] rule from the tools dependency fires"
expect 0 "5 passed; 0 failed" "verify: fmt, lint, check, build and the default suite (two modules may each derive their own Rec, the opt-in suite left out) pass"
rm -f "$APP/src/zero.coil"

echo "== app: manifest errors"
cp "$APP/Coil.toml" "$W/Coil.app.toml"
manifest_error() { # manifest_error NEEDLE NAME MANIFEST [ARGS...]
  local needle=$1 name=$2 manifest=$3; shift 3
  printf '%b' "$manifest" > "$APP/Coil.toml"
  run "$APP" "$COIL" check "$@"
  expect 1 "$needle" "$name"
}
PKG='[package]\nname = "pfapp"\nentry = "src/main.coil"\n'
manifest_error "Coil.toml:5: unknown section [dependecies]" "a typo'd section is a located error" \
  "$PKG\n[dependecies]\nfoo = \"../foo\"\n"
manifest_error "Coil.toml:3: unknown key 'entrypoint' in [package]" "an unknown key is a located error" \
  '[package]\nname = "pfapp"\nentrypoint = "src/main.coil"\n'
manifest_error "Coil.toml:6: dependency 'nope' path does not exist" "a missing dependency path is a located error" \
  "$PKG\n[dependencies]\nnope = { path = \"../no-such-package\" }\n"
manifest_error "dependency must specify either path, or git together with exactly one of sha, tag, or branch" \
  "a git dependency without a commit selector is an error" \
  "$PKG\n[dependencies]\nfoo = { git = \"https://example.invalid/foo.git\" }\n"
manifest_error "Coil.toml:6: [profile] single-module must be true or false" \
  "a profile's single-module is a boolean" "$PKG\n[profile.a]\nsingle-module = 1\n" --profile a
manifest_error "Coil.toml:6: [profile] align-loops must be a power of two of bytes, from 1 to 4096" \
  "a profile's align-loops is a power of two" "$PKG\n[profile.a]\nalign-loops = 48\n" --profile a
manifest_error "profile 'a' inherits from itself" "a profile inheritance cycle is an error" \
  "$PKG\n[profile.a]\ninherits = \"b\"\n\n[profile.b]\ninherits = \"a\"\n" --profile a
cp "$W/Coil.app.toml" "$APP/Coil.toml"
printf '(module pfpath-import)\n\n(import "app/src/main.coil" :use *)\n\n(defn main [] (-> i64)\n  0)\n' > "$W/path-import.coil"
run "$W" "$COIL" check path-import.coil
expect 1 "import paths are not supported" "an import naming a file path is rejected"

fi  # app
if part jit; then
echo "== the manifest names the coil.jit a package links"
MJ="$W/manifest-jit"
mkdir -p "$MJ/src"
printf '[package]\nname = "mj"\n\n[build]\njit = "native"\n\n[profile.orc]\ninherits = "debug"\njit = "llvm"\n' > "$MJ/Coil.toml"
cat > "$MJ/src/main.coil" <<'EOF'
(module mj)
(import "coil.primitive" :as primitive)
(defn linked [] (-> Code) (if (= (primitive/code-sym (primitive/jit-implementation)) "native") `"native" `"llvm"))
(defn main [] (-> i64) (println "jit {}" (linked)) 0)
EOF
run "$MJ" "$COIL" run
expect 0 "jit native" "[build] jit is the package's"
run "$MJ" "$COIL" run --profile orc
expect 0 "jit llvm" "a profile's jit is over [build]'s"
run "$MJ" "$COIL" run --jit=llvm
expect 0 "jit llvm" "--jit is over the manifest's"

echo "== a constant that compiles in a JIT session"
# Compile-time code that uses coil.jit loads a second compiler into the first one's
# process. Each has what it keeps by type to itself, though a generic's static is one in a
# process: with the other's, the second put its values in the first's memory. The two take
# turns here, both with values of the same types: the session compiles code that has
# compile-time code of its own, and the program goes on after it, to another session.
CJ="$W/comptime-jit"
mkdir -p "$CJ"
cat > "$CJ/main.coil" <<'EOF'
(module comptime-jit)
(import "coil.alloc" :use [malloc-allocator])
(import "coil.jit" :as jit)
(defn submit [(session (mut jit/JitSession)) (source String) (entry String)] (-> i64)
  (if (= (jit/jit-compile-with-entry! (mut session) source entry) 0) 1 0))
(defn compiled [(times i64)] (-> i64)
  (let [(mut session) (jit/jit-session-new (malloc-allocator)) (mut done) 0]
    (set! done (+ done (submit (mut session) "(module inner) (defstruct Pair [A B] [(a A) (b B)]) (defn same [T] [(x T)] (-> T) x) (defn pick [(o (Option i64))] (-> i64) (match o (Some [v] v) (None [] 0))) (const n (comptime (pick (Some (same 42)))))" "(if (= n 42) 0 1)")))
    (for [_ (range 0 times)]
      (set! done (+ done (submit (mut session) "" "(if (= (.b (Pair :a true :b n)) 42) 0 1)"))))
    (jit/jit-session-free! (mut session))
    done))
(defstruct Pair [A B] [(a A) (b B)])
(const before (comptime (compiled 3)))
(const after (comptime (.b (Pair :a true :b (+ before (compiled 2))))))
(defn compiled-now [] (-> Code) (let [n (compiled 1)] `(+ ~n 0)))
(defn main [] (-> i64) (println "{} {} {}" before after (compiled-now)) 0)
EOF
# Only with the LLVM JIT, whose units are installed with the compiler: --jit=native would
# build one here, the whole compiler in 5 GB.
for how in "--jit=llvm" "--jit=llvm --backend llvm"; do
  # shellcheck disable=SC2086
  run "$CJ" "$COIL" build main.coil $how -o main
  expect 0 "Built" "a constant and a macro compile in a JIT session ($how)"
  run "$CJ" ./main
  expect 0 "4 7 2" "and have what the session made ($how)"
done

fi  # jit
if part packages; then
echo "== run passes program arguments through"
# A project `run` hands the program exactly the argv after `--`: no second shell
# to split `two words` or run what `;` and `$(…)` name. The plain package runs in
# this process; the one with C sources still builds through a child command.
for variant in plain cc; do
  ARGV="$W/argv-$variant"
  mkdir -p "$ARGV/src" "$ARGV/native"
  printf '[package]\nname = "pfargv"\n' > "$ARGV/Coil.toml"
  if [ "$variant" = cc ]; then
    printf 'long pfargv_one(void) { return 1; }\n' > "$ARGV/native/one.c"
    printf '\n[cc]\nsources = ["native/one.c"]\n' >> "$ARGV/Coil.toml"
  fi
  printf '\n[run]\nargs = ["from manifest", "x;y"]\n' >> "$ARGV/Coil.toml"
  cat > "$ARGV/src/main.coil" <<'EOF'
(module pfargv.main)
(import "coil.string" :use [from-cstr])
(defn main [(argc i32) (argv (ptr (ptr i8)))] (-> i64)
  (for [i (range 1 (cast i64 argc))] (println "[{}]" (from-cstr (load (index argv i)))))
  0)
EOF
  run "$ARGV" "$COIL" run -- "a(b)" "two words" '$(echo injected)' ""
  want=$(printf '[a(b)]\n[two words]\n[$(echo injected)]\n[]')
  [ "$RC" = 0 ] && [ "$OUT" = "$want" ] \
    && ok "run ($variant) passes each program argument through unchanged" \
    || bad "run ($variant) passes each program argument through unchanged" "exit $RC: $OUT"
  run "$ARGV" "$COIL" run
  want=$(printf '[from manifest]\n[x;y]')
  [ "$RC" = 0 ] && [ "$OUT" = "$want" ] \
    && ok "run ($variant) passes the manifest's [run] args through unchanged" \
    || bad "run ($variant) passes the manifest's [run] args through unchanged" "exit $RC: $OUT"
done

echo "== native C sources and providers"
# A native object is reused only for the same compile: reordering flags (the last
# -D wins) is a different one. Source names Make spells with escapes (# and $)
# still have their inputs recorded.
N="$W/native-order"
mkdir -p "$N/src"
printf '[package]\nname = "pfnative"\nentry = "src/main.coil"\n\n[cc]\nsources = ["native#one.c", "native$two.c"]\nflags = ["-Wno-macro-redefined", "-DVALUE=1", "-DVALUE=42"]\n' > "$N/Coil.toml"
printf '(module pfnative.main)\n(extern native_answer [] (-> i64))\n(extern native_zero [] (-> i64))\n(defn main [] (-> i64) (+ (native_answer) (native_zero)))\n' > "$N/src/main.coil"
printf 'long long native_answer(void) { return VALUE; }\n' > "$N/native#one.c"
printf 'long long native_zero(void) { return 0; }\n' > "$N/native\$two.c"
run "$N" "$COIL" build -o program --quiet
run "$N" ./program
expect 42 "" "C sources whose names Make escapes (# and \$) build"
replace "$N/Coil.toml" '"-DVALUE=1", "-DVALUE=42"' '"-DVALUE=42", "-DVALUE=1"'
run "$N" "$COIL" build -o program --quiet
run "$N" ./program
expect 1 "" "reordering C flags recompiles the native object"

# A provider's whole command is captured and checked: a quoted value may hold
# commas, and a provider that fails when its flags are asked for stops the build.
P="$W/native-provider"
mkdir -p "$P/src"
printf '(module pfprov.main)\n(defn main [] (-> i64) 42)\n' > "$P/src/main.coil"
printf '[package]\nname = "pfprov"\nentry = "src/main.coil"\n\n[native-dependencies]\nrpath = { flags-command = "echo -Wl,-rpath,/opt/pfprov/lib" }\n' > "$P/Coil.toml"
run "$P" "$COIL" build -o program --quiet
run "$P" ./program
expect 42 "" "a provider command with commas in its quoted value runs whole"
printf '[package]\nname = "pfprov"\nentry = "src/main.coil"\n\n[native-dependencies]\nlate = { flags-command = "if test -e asked; then exit 9; fi; touch asked; echo -lm" }\n' > "$P/Coil.toml"
rm -f "$P/program"
run "$P" "$COIL" build -o program --quiet
expect 1 "native dependency 'late' flags-command failed" "a provider that fails when its flags are asked for stops the build"
[ ! -e "$P/program" ] && ok "...and nothing is linked" || bad "...and nothing is linked" "program was written"

# A dependency package's provider: every line a command sequence prints is a
# linker argument, not just the last command's.
D="$W/native-dep"
mkdir -p "$D/src" "$D/dep/dep" "$D/native"
printf '(module dep.api)\n(export answer)\n(extern native_answer [] (-> i64))\n(defn answer [] (-> i64) (native_answer))\n' > "$D/dep/dep/api.coil"
printf '(module app.main)\n(import "dep.api" :as dep)\n(defn main [] (-> i64) (dep/answer))\n' > "$D/src/main.coil"
printf 'long long native_answer(void) { return 42; }\n' > "$D/native/native.c"
(cd "$D/native" && cc -c native.c -o native.o && ar rcs libexample.a native.o) \
  || bad "the dependency's native archive builds" "cc or ar failed"
run "$D" env COIL_NAMESPACE_ROOTS=src:dep "$COIL" build src/main.coil -o program --quiet \
  --dep-name 1:dep --dep-package "1:$D/dep" \
  --dep-native-command "1:printf '%s\\n' native/libexample.a; printf '%s\\n' -lm"
expect 0 "" "a dependency provider's command sequence builds"
run "$D" ./program
expect 42 "" "...and links every argument it printed"

echo "== a [project] pointer"
# A Coil.toml holding only `[project] path` makes every project command beside it
# work on the package it names. The command is still the one typed beside it: its
# paths are read from there, and `run` starts the program there.
P="$W/pointer"
mkdir -p "$P/app/src" "$P/app/tests" "$P/test"
printf '[project]\npath = "app"\n' > "$P/Coil.toml"
printf '[package]\nname = "pfptr"\n' > "$P/app/Coil.toml"
printf 'sample\n' > "$P/test/sample.txt"
cat > "$P/app/src/main.coil" <<'EOF'
(module pfptr.main)
(import "coil.string" :use [from-cstr])
(extern access :cc (coil.cc.NativeCc::C) [(ptr i8) i32] (-> i32))
(defn main [(argc i32) (argv (ptr (ptr i8)))] (-> i64)
  (for [i (range 1 (cast i64 argc))]
    (println "[{}] {}"
             (from-cstr (load (index argv i)))
             (if (= (access (load (index argv i)) 0) 0) "found" "missing")))
  0)
EOF
printf '(module pfptr.main-test)\n(deftest pointer-test (assert-eq 1 1))\n' > "$P/app/tests/main_test.coil"
run "$P" "$COIL" run -- test/sample.txt
expect 0 "[test/sample.txt] found" "run beside a pointer runs its package, starting the program where it was typed"
run "$W" "$COIL" run pointer -- pointer/test/sample.txt
expect 0 "[pointer/test/sample.txt] found" "run DIR follows a pointer in DIR and starts the program where it was typed"
run "$P" "$COIL" build
[ "$RC" = 0 ] && case "$OUT" in *"Built  /"*"/pointer/app/build/debug/pfptr"*) true ;; *) false ;; esac \
  && ok "build beside a pointer builds the package and names the output absolutely" \
  || bad "build beside a pointer" "exit $RC: $OUT"
run "$P" "$COIL" build app/src/main.coil -o pfptr-here
[ "$RC" = 0 ] && [ -x "$P/pfptr-here" ] \
  && ok "a named file and -o beside a pointer are read from where the command was typed" \
  || bad "paths beside a pointer" "exit $RC: $OUT"
run "$P" "$COIL" check
expect 0 "" "check beside a pointer checks the package"
run "$P" "$COIL" test
expect 0 "pointer-test" "test beside a pointer runs the package's tests"
printf '[project]\npath = "app"\n\n[build]\nout = "x"\n' > "$P/Coil.toml"
run "$P" "$COIL" check
expect 1 "Coil.toml:4: a Coil.toml with [project] only points at another directory" "a pointer with another section is a located error"
printf '[project]\npath = "test"\n' > "$P/Coil.toml"
run "$P" "$COIL" check
expect 1 "[project] path './test' has no Coil.toml" "a pointer at a directory with no Coil.toml is an error"
mkdir -p "$W/pointer2"
printf '[project]\npath = "../pointer"\n' > "$W/pointer2/Coil.toml"
printf '[project]\npath = "app"\n' > "$P/Coil.toml"
run "$W/pointer2" "$COIL" check
expect 1 "is another [project] pointer" "a pointer at another pointer is an error"
mkdir -p "$W/ptrdep/src"
printf '[package]\nname = "pfptrdep"\n\n[dependencies]\nptr = { path = "../pointer" }\n' > "$W/ptrdep/Coil.toml"
printf '(module pfptrdep.main)\n(defn main [] (-> i64) 0)\n' > "$W/ptrdep/src/main.coil"
run "$W/ptrdep" "$COIL" check
expect 1 "is a [project] pointer, not a package" "a dependency on a pointer is an error naming the package"

fi  # packages
if part units; then
echo "== units: build-unit and a consumer"
run "$W/units" env COIL_NAMESPACE_ROOTS="$W/units" "$COIL" build-unit mathlib.coil -o "$W/mathlib-unit"
expect 0 "unit.o" "build-unit writes an interface and an object"
unit_key=$(cat "$W/mathlib-unit/unit.key" 2>&1)
[ -f "$W/mathlib-unit/interface.coil" ] && case "$unit_key" in *"backend $UNIT_BACKEND"*) true ;; *) false ;; esac \
  && ok "the unit has an interface and records its backend" \
  || bad "unit artifacts" "$(ls "$W/mathlib-unit" 2>&1) $unit_key"
run "$W/units" env COIL_NAMESPACE_ROOTS="$W/units" "$COIL" build consumer.coil --unit "$W/mathlib-unit" -o "$W/consumer"
expect 0 "consumer" "a consumer compiles against the unit's interface"
run "$W" ./consumer
expect 0 "" "the consumer links the unit; state, a def it shares, generic statics, aggregates and impls behave"
case "$UNIT_BACKEND" in native) other=llvm ;; *) other=native ;; esac
run "$W/units" env COIL_NAMESPACE_ROOTS="$W/units" "$COIL" build consumer.coil --unit "$W/mathlib-unit" --backend "$other" -o "$W/consumer-other"
expect 1 "was made by the $UNIT_BACKEND backend, and this build is by the $other one" "a unit of another backend is refused"
# A module that re-exports another's names builds as a unit, and its consumer sees
# the re-exported names, under the names the import gives them, and nothing more.
# With no export list, every name the module declares is public through the unit
# as from source: one its top-level macro generates, a C function, a generic sum's
# variants, a derive generator, constants, its `main` (an ordinary function in a
# unit, never a second process entry beside the consumer's), and functions keep
# their parameter names.
# An object of a program with no main and no export-c has what its own modules define; what
# the unit does is only declared there, and is in the unit's object.
printf '(module pfunit.part)\n(import "pfunit.mathlib" :as mathlib)\n(defn part [] (-> i64) (mathlib/add 40 2))\n' > "$W/units/part.coil"
for level in "-O0" "-O2" "-O2 --no-debug"; do
  # shellcheck disable=SC2086
  run "$W/units" env COIL_NAMESPACE_ROOTS="$W/units" "$COIL" emit-obj part.coil --unit "$W/mathlib-unit" $level -o "$W/part.o"
  OUT="$OUT $(nm "$W/part.o" 2>&1 | grep -c ' [TtW] .*pfunit' | tr -d ' ') defined"
  expect 0 " 1 defined" "an object of a module that uses a unit has the module's functions alone ($level)"
done
run "$W/units" env COIL_NAMESPACE_ROOTS="$W/units" "$COIL" build-unit facade.coil -o "$W/facade-unit"
expect 0 "unit.o" "build-unit builds a module that re-exports another"
run "$W/units" env COIL_NAMESPACE_ROOTS="$W/units" "$COIL" build facade_consumer.coil --unit "$W/facade-unit" -o "$W/facade-consumer"
expect 0 "facade-consumer" "a consumer of a re-exporting unit reaches the re-exported names and every name the module declares"
run "$W" ./facade-consumer
expect 0 "" "the re-exported names behave as they do from source"
# Multi-module build-unit (--unit-modules + --unit-package): exports both the
# root module and its transitive user imports into one unit object.
run "$W/units" env COIL_NAMESPACE_ROOTS="$W/units" "$COIL" build-unit facade.coil --unit-modules pfunit.facade --unit-package -o "$W/multi-unit"
expect 0 "modules.txt" "build-unit --unit-modules --unit-package writes a multi-module unit"
[ -f "$W/multi-unit/interfaces/pfunit.facade.coil" ] && [ -f "$W/multi-unit/interfaces/pfunit.mathlib.coil" ] \
  && ok "multi-module unit writes interfaces for transitive package modules" \
  || bad "multi-module interfaces" "$(ls "$W/multi-unit/interfaces" 2>&1)"
run "$W/units" env COIL_NAMESPACE_ROOTS="$W/units" "$COIL" build facade_consumer.coil --unit "$W/multi-unit" -o "$W/multi-consumer"
expect 0 "multi-consumer" "a consumer compiles against a multi-module prebuilt unit"
run "$W" ./multi-consumer
expect 0 "" "the consumer links and runs against the multi-module prebuilt unit"
printf '(module pfunit.facade-leak)\n(import "pfunit.facade" :use *)\n(defn excluded [] (-> i64) (bump!))\n(defn renamed [] (-> i64) (combine (Point :x 1 :y 2)))\n(defn main [] (-> i64) 0)\n' > "$W/units/facade_leak.coil"
run "$W/units" env COIL_NAMESPACE_ROOTS="$W/units" "$COIL" check facade_leak.coil --unit "$W/facade-unit"
case "$RC:$OUT" in
  1:*"undefined function 'bump!'"*"undefined function 'combine'"*) ok "a re-exporting unit passes on nothing its re-export excludes or renames away" ;;
  *) bad "a re-exporting unit passes on nothing its re-export excludes or renames away" "exit $RC: $OUT" ;;
esac

# A module that registers a checker and a transform, and defines a reader, builds
# as a unit; the consumer's compile runs the checker and the transform from the
# interface, as it would from the module's source.
run "$W/units" env COIL_NAMESPACE_ROOTS="$W/units" "$COIL" build-unit dialect.coil -o "$W/dialect-unit"
expect 0 "unit.o" "build-unit builds a module that registers metaprograms and defines a reader"
run "$W/units" env COIL_NAMESPACE_ROOTS="$W/units" "$COIL" build dialect_consumer.coil --unit "$W/dialect-unit" -o "$W/dialect-consumer"
case "$RC:$OUT" in
  0:*"the dialect's transform ran"*"the dialect's checker ran"*|0:*"the dialect's checker ran"*"the dialect's transform ran"*)
    ok "a unit's checker and transform run in its consumer's compile" ;;
  *) bad "a unit's checker and transform run in its consumer's compile" "exit $RC: $OUT" ;;
esac
run "$W" ./dialect-consumer
expect 0 "" "the consumer of a unit that registers metaprograms links it"
# Its reader, an impl whose methods exist only while compiling, the interface
# carries as source: it reads a file as it does from the module's source.
run "$W/units" env COIL_NAMESPACE_ROOTS="$W/units" "$COIL" run program.dialect --unit "$W/dialect-unit" --use pfunit.dialect/reader
expect 7 "" "a unit's reader reads a file"

# A unit is of the build of the compiler that made it: its first key line. One another
# build made (here this one's, with another build's name in its key) is refused before
# anything of it is loaded, naming both; so is one that does not say.
OTHER_ID=$(printf '0%.0s' $(seq 64))
other_build() { # other_build KEY: KEY as another build of the compiler writes it
  { echo "build-id:coil-rewrite $OTHER_ID"; tail -n +2 "$1"; } > "$1.new" && mv "$1.new" "$1"
}
MINE=$(sed -n '1s/.* //p' "$W/mathlib-unit/unit.key" | cut -c1-12)
cp -R "$W/mathlib-unit" "$W/foreign-unit" && other_build "$W/foreign-unit/unit.key"
for command in "build -o $W/foreign" check run "build-unit -o $W/over-foreign"; do
  # shellcheck disable=SC2086
  set -- $command
  verb=$1; shift
  run "$W/units" env COIL_NAMESPACE_ROOTS="$W/units" "$COIL" "$verb" consumer.coil "$@" --unit "$W/foreign-unit"
  expect 1 "was made by coil 000000000000, not by this compiler, coil $MINE" "$verb refuses a unit another build of the compiler made, and names both"
done
[ -e "$W/foreign" ] && bad "a refused unit makes no program" "$W/foreign is there" || ok "a refused unit makes no program"
rm "$W/foreign-unit/unit.key"
run "$W/units" env COIL_NAMESPACE_ROOTS="$W/units" "$COIL" check consumer.coil --unit "$W/foreign-unit"
expect 1 "does not say which compiler made it" "a unit with no key is refused"
run "$W/units" env COIL_NAMESPACE_ROOTS="$W/units" "$COIL" build-unit mathlib.coil -o "$W/foreign-unit"
run "$W/units" env COIL_NAMESPACE_ROOTS="$W/units" "$COIL" run consumer.coil --unit "$W/foreign-unit"
expect 0 "" "a refused unit built again by this compiler is used"

echo "== a session with another build of the compiler"
# A program's session has its library from the coil it finds as it runs, which may be
# another build than the one that built the program. Code it compiles that imports coil.jit
# would have that build's compiler share this one's records: it is refused, naming both.
# Other code is compiled as before. The other build is this one under another name: its
# binary, and links to its library, with the units' keys saying the other built them.
REAL=$(python3 -c 'import os, shutil, sys; print(os.path.realpath(shutil.which(sys.argv[1])))' "$COIL")
LIB="$(dirname "$(dirname "$REAL")")/lib/coil"
if [ -d "$LIB/units/$UNIT_BACKEND/jit-llvm" ]; then
  FOREIGN="$W/foreign-coil"
  mkdir -p "$FOREIGN/bin" "$FOREIGN/lib/coil/units/$UNIT_BACKEND/jit-llvm"
  cp "$REAL" "$FOREIGN/bin/coil"
  echo "$OTHER_ID" > "$FOREIGN/bin/coil.toolchain"
  for part in "$LIB"/*; do [ "$(basename "$part")" = units ] || ln -s "$part" "$FOREIGN/lib/coil/"; done
  for unit in "$LIB/units/$UNIT_BACKEND/jit-llvm"/*; do
    into="$FOREIGN/lib/coil/units/$UNIT_BACKEND/jit-llvm/$(basename "$unit")"
    mkdir "$into" && ln -s "$unit"/* "$into/" && rm "$into/unit.key" && cp "$unit/unit.key" "$into/" && other_build "$into/unit.key"
  done
  mkdir -p "$W/hosted"
  cat > "$W/hosted/main.coil" <<'EOF'
(module hosted)
(import "coil.alloc" :use [malloc-allocator])
(import "coil.jit" :as jit)
(defn submit [(source String) (entry String)] (-> i64)
  (let [(mut session) (jit/jit-session-new (malloc-allocator))
        status (jit/jit-compile-with-entry! (mut session) source entry)]
    (jit/jit-session-free! (mut session))
    status))
(defn main [] (-> i64)
  (println "plain {}" (submit "(module inner) (defn six [] (-> i64) 6) (const n (comptime (six)))" "(- n 6)"))
  (println "nested {}" (submit "(module inner) (import \"coil.jit\" :as jit) (defn has [] (-> i64) (if (jit/jit-supported?) 1 2)) (const n (comptime (has)))" "(- n 1)"))
  0)
EOF
  run "$W/hosted" "$COIL" build main.coil --jit=llvm -o main
  expect 0 "Built" "a program that hosts a JIT session builds"
  run "$W/hosted" env PATH="$(dirname "$REAL"):$PATH" ./main
  expect 0 "nested 0" "what it compiles may import coil.jit, with the coil that built it"
  run "$W/hosted" env PATH="$FOREIGN/bin:$PATH" ./main
  expect 0 "from coil 000000000000 at " "with another coil that is refused, naming the coil it found"
  expect 0 "the program was built with coil $MINE" "and the one that built the program"
  expect 0 "nested 1" "and the submission fails"
  expect 0 "plain 0" "code that does not import coil.jit compiles with either"
  run "$W/hosted" "$FOREIGN/bin/coil" build main.coil --unit "$LIB/units/$UNIT_BACKEND/jit-llvm/coil.compiler.jit_api" -o other
  expect 1 "was made by coil $MINE, not by this compiler, coil 000000000000" "a coil.jit unit of another build is refused"
else
  echo "  (skip: a session with another build of the compiler: $REAL has no installed coil.jit units)"
fi

fi  # units
if part packages; then
echo "== a flat package"
# No src/ or tests/: the package directory is the source root, so project-wide
# commands reach a module beside the entry, not only the entry itself.
FLAT="$W/flat"
mkdir -p "$FLAT"
printf '[package]\nname = "flat"\nentry = "main.coil"\n' > "$FLAT/Coil.toml"
printf '(module flat.main)\n(import "flat.util" :use [twice])\n(defn main [] (-> i64) (println "{}" (twice 21)) 0)\n' > "$FLAT/main.coil"
printf '(module flat.util)\n(import "coil.primitive" :as primitive)\n(defn twice [(x i64)] (-> i64) (if (primitive/icmp-eq x x) (* x 2) 0))\n' > "$FLAT/util.coil"
run "$FLAT" "$COIL" lint --fix
case "$(cat "$FLAT/util.coil")" in
  *primitive/icmp-eq*) bad "lint --fix in a flat package fixes a module beside the entry" "$OUT $(cat "$FLAT/util.coil")" ;;
  *) ok "lint --fix in a flat package fixes a module beside the entry" ;;
esac
case "$OUT" in
  *"fixed main.coil"*) bad "lint --fix names only the files it changed" "$OUT" ;;
  *"fixed util.coil"*) ok "lint --fix names only the files it changed" ;;
  *) bad "lint --fix names only the files it changed" "$OUT" ;;
esac
run "$FLAT" "$COIL" run
expect 0 "42" "the fixed flat package runs"

echo "== lint --fix on several files"
# Every file named is linted, not just the last.
MULTI="$W/multi"
mkdir -p "$MULTI"
for m in one two; do
  printf '(module multi.%s)\n(import "coil.primitive" :as primitive)\n(defn main [] (-> i64) (if (primitive/icmp-eq 0 0) 0 1))\n' "$m" > "$MULTI/$m.coil"
done
run "$MULTI" "$COIL" lint --fix one.coil two.coil
case "$RC $(cat "$MULTI/one.coil" "$MULTI/two.coil")" in
  "0 "*primitive/icmp-eq*) bad "lint --fix fixes every file it is given" "exit $RC: $OUT $(cat "$MULTI/one.coil")" ;;
  "0 "*) ok "lint --fix fixes every file it is given" ;;
  *) bad "lint --fix fixes every file it is given" "exit $RC: $OUT" ;;
esac

fi  # packages
if part workspace; then
echo "== workspace"
WS="$W/workspace"
run "$WS" "$COIL" check
expect 0 "workspace check: 2/2 members ok" "check fans out over the members, skipping a directory with no Coil.toml"
run "$WS" "$COIL" build
expect 0 "workspace build: 1/1 members ok" "build fans out over the members with an entry"
run "$WS" ./members/cli/build/debug/cli
expect 0 "cli 7 area 21 version 2" "a member's program calls into a library member, the workspace's dependency and its C code, and its own dependency"
run "$WS/members/cli" "$COIL" run src/main.coil
expect 0 "cli 7 area 21 version 2" "a member's file, run from its directory, compiles inside the workspace with both dependencies"
run "$WS" "$COIL" run
expect 0 "cli 7 area 21 version 2" "run fans out over the members with an entry"
run "$WS" "$COIL" test
expect 0 "workspace test: 2/2 members ok" "test runs every member's tests"
run "$WS" "$COIL" test --suite text
expect 0 "workspace test: 1/1 members ok" "test --suite runs in the members that declare the suite"
case "$OUT" in *"members/cli (declares none of the selected test suites)"*) ok "test --suite says which members it skipped" ;;
  *) bad "test --suite says which members it skipped" "$OUT" ;; esac
run "$WS" "$COIL" test --suite nope
expect 2 "unknown test suite 'nope': no member of this workspace declares it" "a suite no member declares is an error"
cp "$WS/Coil.toml" "$W/Coil.workspace.toml"
printf '[test.suites.text]\nroots = ["members/util/tests"]\n' >> "$WS/Coil.toml"
run "$WS" "$COIL" test
expect 1 "[test.suites.text] is in a workspace manifest" "a workspace manifest's own test suite is an error, not ignored"
run "$WS" "$COIL" check
expect 0 "members ok" "a workspace manifest's test suite stops only coil test"
cp "$W/Coil.workspace.toml" "$WS/Coil.toml"
cp "$WS/Coil.toml" "$W/Coil.workspace.toml"
printf '[workspace]\nname = "projfix"\nmembers = ["members/cli", "members/notes"]\n' > "$WS/Coil.toml"
run "$WS" "$COIL" check
expect 1 "'members/notes' has no Coil.toml" "an explicit member without a Coil.toml is a located error"
cp "$W/Coil.workspace.toml" "$WS/Coil.toml"
# A manifest above a package has a say in it only as a workspace that names it.
# BAD is a mistake in what is not a manifest's [workspace] section.
ABOVE="$W/above"
BAD='[readers]\n".x" = "some.module"\n'
mkdir -p "$ABOVE/inner"
printf '(module inner.main)\n(defn main [] (-> i64) (println "inner runs") 0)\n' > "$ABOVE/inner/main.coil"
printf '[package]\nname = "inner"\nentry = "main.coil"\n' > "$ABOVE/inner/Coil.toml"
printf "[package]\nname = \"above\"\n\n$BAD" > "$ABOVE/Coil.toml"
run "$ABOVE/inner" "$COIL" run
expect 0 "inner runs" "a mistake in an unrelated package's manifest above is not the package's"
printf "[workspace]\nname = \"other\"\nmembers = []\n\n$BAD" > "$ABOVE/Coil.toml"
run "$ABOVE/inner" "$COIL" run
expect 0 "inner runs" "nor is one in a workspace that does not name it"
printf "[workspace]\nname = \"whole\"\nmembers = [\n  \"inner\",\n]\n\n$BAD" > "$ABOVE/Coil.toml"
run "$ABOVE/inner" "$COIL" check
expect 1 "above/Coil.toml:8: a reader is named by its definition" "a mistake in a member's workspace is an error that names the workspace's manifest"
printf '[workspace]\nname = "whole"\nmember = ["inner"]\n' > "$ABOVE/Coil.toml"
run "$ABOVE/inner" "$COIL" check
expect 1 "above/Coil.toml:3: " "a mistake in a [workspace] section above is an error that names its manifest"
rm "$ABOVE/Coil.toml"
mkdir -p "$ABOVE/inner/dep"
printf '[package]\nnam = "dep"\n' > "$ABOVE/inner/dep/Coil.toml"
printf '[package]\nname = "inner"\nentry = "main.coil"\n\n[dependencies]\ndep = { path = "dep" }\n' > "$ABOVE/inner/Coil.toml"
run "$ABOVE/inner" "$COIL" check
expect 1 "error: dep/Coil.toml:2: unknown key 'nam'" "a mistake in a dependency's manifest names that manifest"
# A member is given the command line as written: the migration the error names,
# run at the workspace's root, fixes each member; and a build's flags reach them.
WSFIX="$W/workspace-fix"
mkdir -p "$WSFIX/light/src"
printf '[workspace]\nname = "wsfix"\nmembers = ["light"]\n' > "$WSFIX/Coil.toml"
printf '[package]\nname = "light"\nentry = "src/main.coil"\n' > "$WSFIX/light/Coil.toml"
printf '%s' '(module wsfix.light.main)
(defsum Light (Red) (Green))
(defn light [(l Light)] (-> i64) (match l (Light/Red [] 1) (Light/Green [] 7)))
(defn main [] (-> i64) (light (Light/Green)))
' > "$WSFIX/light/src/main.coil"
run "$WSFIX" "$COIL" check
expect 1 "coil lint --rule coil.lint.variant-names --fix" "a workspace member's old variant spelling names the migration"
run "$WSFIX" "$COIL" lint --rule coil.lint.variant-names --fix
expect 0 "workspace check: 1/1 members ok" "the migration run at a workspace's root fixes its members"
case "$(cat "$WSFIX/light/src/main.coil")" in
  *'(Light::Red [] 1) (Light::Green [] 7)'*'(light (Light::Green))'*) ok "the migration at a workspace's root rewrites each member's variants" ;;
  *) bad "the migration at a workspace's root rewrites each member's variants" "$(cat "$WSFIX/light/src/main.coil")" ;;
esac
run "$WSFIX" "$COIL" build --release
expect 0 "workspace build: 1/1 members ok" "build --release fans out over the members"
[ -x "$WSFIX/light/build/release/light" ] && ok "a member is built with the flags given at the workspace's root" \
  || bad "a member is built with the flags given at the workspace's root" "$(ls -R "$WSFIX/light/build" 2>&1)"

# A unit of a member holds the code of the workspace's prebuilt dependency, so whoever
# links it needs no other; and that dependency may itself be a member.
HOLDS="$W/holds"
mkdir -p "$HOLDS/base/src" "$HOLDS/lib/src" "$HOLDS/app/src" "$W/holds-user"
printf '[workspace]\nname = "holds"\nmembers = ["base", "lib", "app"]\n\n[dependencies]\nbase = { path = "base", prebuilt = true }\n' > "$HOLDS/Coil.toml"
printf '[package]\nname = "base"\nentry = "src/api.coil"\n' > "$HOLDS/base/Coil.toml"
printf '(module holds.base.api)\n(export six)\n(defn six [] (-> i64) 6)\n' > "$HOLDS/base/src/api.coil"
printf '[package]\nname = "lib"\nentry = "src/api.coil"\n' > "$HOLDS/lib/Coil.toml"
printf '(module holds.lib.api)\n(import "holds.base.api" :as base)\n(export answer)\n(defn answer [] (-> i64) (* 7 (base/six)))\n' > "$HOLDS/lib/src/api.coil"
printf '[package]\nname = "app"\nentry = "src/main.coil"\n' > "$HOLDS/app/Coil.toml"
printf '(module holds.app.main)\n(import "holds.lib.api" :as lib)\n(defn main [] (-> i64) (lib/answer))\n' > "$HOLDS/app/src/main.coil"
run "$HOLDS/app" "$COIL" run
expect 42 "" "a workspace's prebuilt dependency may be one of its members"
run "$HOLDS/lib" "$COIL" build-unit src/api.coil -o "$W/holds-user/unit"
expect 0 "unit.o" "build-unit builds a member of a workspace with a prebuilt dependency"
printf '(module user)\n(import "holds.lib.api" :as lib)\n(defn main [] (-> i64) (lib/answer))\n' > "$W/holds-user/user.coil"
run "$W/holds-user" "$COIL" run user.coil --unit unit
expect 42 "" "a member's unit holds the code of the workspace's prebuilt dependency"

echo "== hermetic"
run "$W" "$COIL" run hermetic
expect 42 "" "run DIR runs a hermetic package whose ambient name comes from a core provider"
# The core provider prebuilt: its unit's interface carries the `provide-core`.
cp -R "$W/hermetic" "$W/hermetic-unit"
cp -R "$W/deps/platform" "$W/deps/platform-unit"
printf '[package]\nname = "platform"\nentry = "src/core.coil"\n' > "$W/deps/platform-unit/Coil.toml"
replace "$W/hermetic-unit/Coil.toml" 'platform = { path = "../deps/platform" }' 'platform = { path = "../deps/platform-unit", prebuilt = true }'
run "$W/hermetic-unit" "$COIL" run
case "$RC:$OUT" in
  *"could not be prebuilt"*) bad "a prebuilt core provider supplies its ambient name" "exit $RC: $OUT" ;;
  42:*) ok "a prebuilt core provider supplies its ambient name" ;;
  *) bad "a prebuilt core provider supplies its ambient name" "exit $RC: $OUT" ;;
esac
[ -f "$W/hermetic-unit/.coil/units/$UNIT_BACKEND"/platform/*/interface.coil ] \
  && ok "the core provider was linked as a unit" \
  || bad "the core provider was linked as a unit" "$(ls -R "$W/hermetic-unit/.coil" 2>&1 | head -20)"

fi  # workspace
if part prebuilt; then
echo "== a prebuilt dependency that changed"
# Its unit is built again when anything it was made from changed: a file a
# reader read, one a reader says it read, one of include-str, a source of what
# the dependency itself depends on, a C header, a manifest, or the -O level.
P="$W/prebuilt-changes"
mkdir -p "$P/app/src" "$P/made/src" "$P/under/src"
printf '[package]\nname = "under"\nsource-roots = ["src"]\n' > "$P/under/Coil.toml"
printf '(module under)\n(export unders)\n(defn unders [] (-> i64) 1)\n' > "$P/under/src/under.coil"
cat > "$P/made/Coil.toml" <<'EOF'
[package]
name = "made"
entry = "src/made.coil"
source-roots = ["src"]

[readers]
".sum" = "made.sums/reader"

[dependencies]
under = { path = "../under" }
EOF
# A .sum file is a number; what is read of it adds that of more.txt beside it.
cat > "$P/made/src/sums.coil" <<'EOF'
(module made.sums)
(import "coil.readers" :as readers :use [Input Read])
(import "coil.meta" :as meta)
(import "coil.fs" :as fs)
(import "coil.primitive" :as primitive)
(import "coil.string" :as str)
(defn number [(t String)] (-> i64) (match (parse-int (trim t)) (Some [n] n) (None [] -1000)))
(defstruct Sum [])
(impl readers/Reader Sum
  (read [(self Sum) (input Input)] (-> Read)
    (let [a (meta/expansion-allocator) path (.path input)
          beside (str/format a "{}more.txt" (sub path 0 (- (len path) (len "a.sum"))))
          more (match (fs/read-file a beside) (Ok [b] (cast String b)) (Err [_] ""))
          name (primitive/datum->syntax (.context input) "total")
          n (+ (number (.text input)) (number more))]
      (readers/read-all input `(do (depends-on "more.txt") (defn ~name [] (-> i64) ~n))))))
(const reader (Sum))
EOF
printf '10\n' > "$P/made/src/a.sum"
printf '100\n' > "$P/made/src/more.txt"
printf 'abc' > "$P/made/src/note.txt"
cat > "$P/made/src/made.coil" <<'EOF'
(module made)
(import "made.a.sum" :as a)
(import "under" :as under)
(export answer)
(defn answer [] (-> i64) (+ (a/total) (under/unders) (* 1000 (len (include-str "note.txt")))))
EOF
printf '[package]\nname = "app"\nentry = "src/main.coil"\n\n[dependencies]\nmade = { path = "../made", prebuilt = true }\n' > "$P/app/Coil.toml"
printf '(module app.main)\n(import "made" :as made)\n(defn main [] (-> i64) (println "answer {}" (made/answer)) 0)\n' > "$P/app/src/main.coil"
UNITS="$P/app/.coil/units/$UNIT_BACKEND/made" # one folder for each unit kept
answers() { # answers WANT NAME: the app, run now, says WANT
  run "$P/app" "$COIL" run
  expect 0 "answer $1" "$2"
}
answers 3111 "a prebuilt dependency with a reader and a dependency of its own"
# A profile of the dependency's own decides nothing: a unit is aligned as the program is.
printf '\n[profile.debug]\nalign-functions = 64\nalign-loops = 64\n' >> "$P/made/Coil.toml"
answers 3111 "a prebuilt dependency whose own profile aligns code"
touch -t 202001010000 "$UNITS"/*/unit.o
answers 3111 "the same again"
[ -z "$(find "$UNITS"/*/unit.o -newer "$P/app/Coil.toml")" ] && ok "a unit whose files did not change is kept, however old it is" \
  || bad "a unit whose files did not change is kept, however old it is" "$(ls -lR "$UNITS")"
printf '20\n' > "$P/made/src/a.sum"
answers 3121 "a file its reader reads changed"
printf '200\n' > "$P/made/src/more.txt"
answers 3221 "a file its reader says it read changed (depends-on)"
printf 'abcd' > "$P/made/src/note.txt"
answers 4221 "a file it includes changed (include-str)"
printf '(module under)\n(export unders)\n(defn unders [] (-> i64) 2)\n' > "$P/under/src/under.coil"
answers 4222 "a source of its own dependency changed"
cp -R "$P/under" "$P/under-too"
printf '(module under)\n(export unders)\n(defn unders [] (-> i64) 3)\n' > "$P/under-too/src/under.coil"
replace "$P/made/Coil.toml" '"../under"' '"../under-too"'
answers 4223 "its manifest names another dependency"
run "$P/app" "$COIL" build -O2
expect 0 "Built" "the app at another -O level"
levels() { cat "$UNITS"/*/unit.key | grep '^-O' | sort | tr '\n' ' '; }
[ "$(levels)" = "-O0 -O2 " ] && ok "a unit is kept for each level, and none of what changed" || bad "a unit is kept for each level, and none of what changed" "$(levels)"
run "$P/app" "$COIL" build --align-functions=32 --align-loops=32
expect 0 "Built" "the app with its code aligned"
case "$(cat "$UNITS"/*/unit.key)" in
  *'align functions 32 loops 32'*) ok "its unit is aligned the same way" ;;
  *) bad "its unit is aligned the same way" "$(cat "$UNITS"/*/unit.key)" ;;
esac
# A unit says how its frames are built as the program it is linked into does.
tables() { # tables WITH|WITHOUT: the folders of the -O0 units built so, their code not aligned
  local key
  for key in "$UNITS"/*/unit.key; do
    grep -q '^-O0' "$key" && ! grep -q '^align' "$key" || continue
    if grep -q '^no unwind tables' "$key"; then [ "$1" = without ]; else [ "$1" = with ]; fi && dirname "$key"
  done
}
WITH=$(tables with)
[ -d "$WITH" ] && [ -z "$(tables without)" ] && ok "one unit, with unwind tables" || bad "one unit, with unwind tables" "$(cat "$UNITS"/*/unit.key)"
run "$P/app" "$COIL" build --no-unwind-tables
expect 0 "Built" "the app without unwind tables"
WITHOUT=$(tables without)
[ -d "$WITHOUT" ] && [ "$(tables with)" = "$WITH" ] && ok "its unit is built again without them, and the other kept" \
  || bad "its unit is built again without them, and the other kept" "$(cat "$UNITS"/*/unit.key)"
answers 4223 "the app with them again"
if [ "$(uname -s)" = Linux ]; then
  # Read whole before it is searched: a grep that stops early would end readelf.
  with=$(readelf -SW "$WITH/unit.o"); without=$(readelf -SW "$WITHOUT/unit.o")
  case "$with" in *" .eh_frame "*) ok "a unit has its .eh_frame" ;; *) bad "a unit has its .eh_frame" "$with" ;; esac
  case "$without" in
    *" .eh_frame "*) bad "a unit built without unwind tables has no .eh_frame" "$without" ;;
    *" .text"*) ok "a unit built without unwind tables has no .eh_frame" ;;
    *) bad "a unit built without unwind tables has code" "$without" ;;
  esac
fi
# What compile-time code opens itself is known only when it is declared.
printf 'abc' > "$P/made/src/data.txt"
cat > "$P/made/src/made.coil" <<EOF
(module made)
(import "coil.fs" :as fs)
(import "coil.alloc" :use [malloc-allocator])
(depends-on "data.txt")
(export answer)
(defn size [] (-> i64) (match (fs/read-file (malloc-allocator) "$P/made/src/data.txt") (Ok [b] (len b)) (Err [_] -1)))
(defn answer [] (-> i64) (comptime (size)))
EOF
answers 3 "a file that compile-time code reads"
printf 'abcdefgh' > "$P/made/src/data.txt"
answers 8 "that file changed, and depends-on names it"
mv "$P/made/src/data.txt" "$P/data.txt"
run "$P/made" "$COIL" check
expect 1 "depends-on: cannot read" "a file a reader says it read that is not there is an error"
# The headers clang read for a cimport, one that another includes among them,
# in a folder whose name make's rules spell with escapes.
mkdir -p "$P/made/src/c \$#"
printf '#include "in ner.h"\ntypedef struct S { long a; } S;\n' > "$P/made/src/c \$#/outer.h"
printf '#define KAY 5\n' > "$P/made/src/c \$#/in ner.h"
cat > "$P/made/src/made.coil" <<'EOF'
(module made)
(cimport "src/c $#/outer.h" :use [KAY S])
(import "coil.primitive" :as primitive)
(export answer)
(defn answer [] (-> i64) (+ (primitive/cast i64 KAY) (* 10 (primitive/sizeof S))))
EOF
answers 85 "a dependency that binds a C header"
printf '#define KAY 6\n' > "$P/made/src/c \$#/in ner.h"
answers 86 "a header its header includes changed"
printf '#include "in ner.h"\ntypedef struct S { long a; long b; } S;\n' > "$P/made/src/c \$#/outer.h"
answers 166 "a struct of its header grew"
cat > "$P/made/src/made.coil" <<'EOF'
(module made)
(cimport "src/c $#/outer.h" :probe [(TWICE "KAY * 2")] :probe-only)
(import "coil.primitive" :as primitive)
(export answer)
(defn answer [] (-> i64) (primitive/cast i64 TWICE))
EOF
answers 12 "a dependency that only probes a C header"
printf '#define KAY 7\n' > "$P/made/src/c \$#/in ner.h"
answers 14 "a value it probes changed"
# A prebuilt dependency of a prebuilt dependency.
replace "$P/made/Coil.toml" 'under-too" }' 'under", prebuilt = true }'
UNDER='(module under)\n(export unders K)\n(const K %s)\n(defn unders [] (-> i64) %s)\n'
printf "$UNDER" 10 2 > "$P/under/src/under.coil"
printf '(module made)\n(import "under" :as under)\n(export answer)\n(defn answer [] (-> i64) (+ under/K (under/unders)))\n' > "$P/made/src/made.coil"
answers 12 "a prebuilt dependency calls a function of its own prebuilt dependency"
printf "$UNDER" 10 3 > "$P/under/src/under.coil"
answers 13 "a function's body changed there"
printf "$UNDER" 20 3 > "$P/under/src/under.coil"
answers 23 "a constant changed there"
# What the program and its unit both depend on is there once: its variables,
# a def's and a function's own, are one each, however each depends on it.
cp -R "$P/under" "$P/shared"
printf '[package]\nname = "shared"\nentry = "src/shared.coil"\nsource-roots = ["src"]\n' > "$P/shared/Coil.toml"
rm "$P/shared/src/under.coil"
cat > "$P/shared/src/shared.coil" <<'EOF'
(module shared)
(import "coil.var" :use [var-static])
(import "coil.primitive" :as primitive)
(export count bump tick)
(def count (var-static i64 0))
(defn bump [] (-> i64) (do (set count (+ 1 (get count))) (get count)))
(defn tick [] (-> i64) (let [n (primitive/alloc-static i64 0)] (store! n (+ 1 (load n))) (load n)))
EOF
mkdir -p "$P/uses/src" "$P/both/src"
printf '[package]\nname = "uses"\nentry = "src/uses.coil"\nsource-roots = ["src"]\n\n[dependencies]\nshared = { path = "../shared", prebuilt = true }\n' > "$P/uses/Coil.toml"
printf '(module uses)\n(import "shared" :as shared)\n(export twice)\n(defn twice [] (-> i64) (do (shared/bump) (shared/tick) (shared/tick) (shared/bump)))\n' > "$P/uses/src/uses.coil"
cat > "$P/both/src/main.coil" <<'EOF'
(module both.main)
(import "uses" :as uses)
(import "shared" :as shared)
(defn main [] (-> i64) (println "shared {} {} {} {}" (uses/twice) (shared/bump) (shared/tick) (get shared/count)) 0)
EOF
for backend in native llvm; do
  [ "$backend" = native ] && [ "$UNIT_BACKEND" != native ] && continue
  for how in "" ", prebuilt = true"; do
    printf '[package]\nname = "both"\nentry = "src/main.coil"\n\n[dependencies]\nuses = { path = "../uses", prebuilt = true }\nshared = { path = "../shared"%s }\n' "$how" > "$P/both/Coil.toml"
    for level in 0 2; do
      run "$P/both" "$COIL" run --backend "$backend" "-O$level"
      expect 0 "shared 2 3 3 3" "a variable the program and its unit share is one ($backend, -O$level$how)"
    done
  done
done
# Unless their package says that a unit keeps its own.
sed 's/^entry/own-statics = true\nentry/' "$P/shared/Coil.toml" > "$W/own.toml"
cp "$P/shared/Coil.toml" "$W/one.toml"
cp "$W/own.toml" "$P/shared/Coil.toml"
printf '[package]\nname = "both"\nentry = "src/main.coil"\n\n[dependencies]\nuses = { path = "../uses", prebuilt = true }\nshared = { path = "../shared" }\n' > "$P/both/Coil.toml"
for backend in native llvm; do
  [ "$backend" = native ] && [ "$UNIT_BACKEND" != native ] && continue
  for level in 0 2; do
    run "$P/both" "$COIL" run --backend "$backend" "-O$level"
    expect 0 "shared 2 1 1 1" "a unit has variables of its own where their package says so ($backend, -O$level)"
  done
done
# Wherever that package has its modules; and what it depends on says so for itself, also
# from inside its directory.
mkdir -p "$P/outside"
mv "$P/shared/src/shared.coil" "$P/outside/shared.coil"
for where in 's|"src"|"../outside"|' 's|$|\n\n[modules]\n"shared" = "../outside/shared.coil"|'; do
  sed -e 's|src/shared|../outside/shared|' -e "$([ "$where" = 's|"src"|"../outside"|' ] && echo "$where" || echo "\$ $where")" "$W/own.toml" > "$P/shared/Coil.toml"
  run "$P/both" "$COIL" run
  expect 0 "shared 2 1 1 1" "a unit has variables of its own of a module outside its package's directory"
done
mv "$P/outside/shared.coil" "$P/shared/src/shared.coil"
cp "$W/one.toml" "$P/shared/Coil.toml"
mv "$P/shared" "$P/uses/shared"
sed -e 's/^entry/own-statics = true\nentry/' -e 's|\.\./shared|shared|' "$P/uses/Coil.toml" > "$W/uses.toml"
cp "$P/uses/Coil.toml" "$W/uses-one.toml"
cp "$W/uses.toml" "$P/uses/Coil.toml"
sed -i.bak 's|\.\./shared|../uses/shared|' "$P/both/Coil.toml"
run "$P/both" "$COIL" run
expect 0 "shared 2 3 3 3" "a package inside the directory of one whose units keep their variables shares its own"
mv "$P/both/Coil.toml.bak" "$P/both/Coil.toml"
cp "$W/uses-one.toml" "$P/uses/Coil.toml"
mv "$P/uses/shared" "$P/shared"
sed 's/= true/= yes/' "$W/own.toml" > "$P/shared/Coil.toml"
run "$P/both" "$COIL" check
expect 1 "[package] own-statics must be true or false" "own-statics is a truth"
cp "$W/one.toml" "$P/shared/Coil.toml"
# And a member of a workspace says so for itself, to the units made before it did too.
mkdir -p "$P/ws/cells/src" "$P/ws-uses/src" "$P/ws-both/src"
printf '[workspace]\nname = "ws"\nmembers = ["cells"]\n' > "$P/ws/Coil.toml"
printf '[package]\nname = "cells"\n' > "$P/ws/cells/Coil.toml"
sed 's/^(module shared)/(module ws.cells.shared)/' "$P/shared/src/shared.coil" > "$P/ws/cells/src/shared.coil"
printf '[package]\nname = "uses"\nentry = "src/uses.coil"\nsource-roots = ["src"]\n\n[dependencies]\nws = { path = "../ws" }\n' > "$P/ws-uses/Coil.toml"
sed 's/"shared"/"ws.cells.shared"/' "$P/uses/src/uses.coil" > "$P/ws-uses/src/uses.coil"
printf '[package]\nname = "both"\nentry = "src/main.coil"\n\n[dependencies]\nuses = { path = "../ws-uses", prebuilt = true }\nws = { path = "../ws" }\n' > "$P/ws-both/Coil.toml"
sed 's/"shared" :as/"ws.cells.shared" :as/' "$P/both/src/main.coil" > "$P/ws-both/src/main.coil"
run "$P/ws-both" "$COIL" run
expect 0 "shared 2 3 3 3" "a variable of a workspace's member is shared"
printf 'own-statics = true\n' >> "$P/ws/cells/Coil.toml"
run "$P/ws-both" "$COIL" run
expect 0 "shared 2 1 1 1" "until the member says that a unit keeps its own"
# So it is three deep, and for two units that share a third the program does not name.
mkdir -p "$P/above/src" "$P/beside/src" "$P/deep/src"
printf '[package]\nname = "above"\nentry = "src/above.coil"\nsource-roots = ["src"]\n\n[dependencies]\nuses = { path = "../uses", prebuilt = true }\n' > "$P/above/Coil.toml"
printf '(module above)\n(import "uses" :as uses)\n(export again)\n(defn again [] (-> i64) (uses/twice))\n' > "$P/above/src/above.coil"
printf '[package]\nname = "beside"\nentry = "src/beside.coil"\nsource-roots = ["src"]\n\n[dependencies]\nshared = { path = "../shared", prebuilt = true }\n' > "$P/beside/Coil.toml"
printf '(module beside)\n(import "shared" :as shared)\n(export once)\n(defn once [] (-> i64) (+ (* 100 (shared/tick)) (shared/bump)))\n' > "$P/beside/src/beside.coil"
printf '[package]\nname = "deep"\nentry = "src/main.coil"\n\n[dependencies]\nabove = { path = "../above", prebuilt = true }\nbeside = { path = "../beside", prebuilt = true }\n' > "$P/deep/Coil.toml"
printf '(module deep.main)\n(import "above" :as above)\n(import "beside" :as beside)\n(defn main [] (-> i64) (println "deep {} {} {}" (above/again) (beside/once) (above/again)) 0)\n' > "$P/deep/src/main.coil"
for backend in native llvm; do
  [ "$backend" = native ] && [ "$UNIT_BACKEND" != native ] && continue
  run "$P/deep" "$COIL" run --backend "$backend"
  expect 0 "deep 2 303 5" "units three deep, and two that share a third ($backend)"
done
# A new file is no part of the unit, unless it declares a module that is.
kept=$(ls "$UNITS")
printf '(module made.other)\n(defn other [] (-> i64) 1)\n' > "$P/made/src/other.coil"
answers 23 "a new file of the dependency that nothing imports"
[ "$(ls "$UNITS")" = "$kept" ] && ok "its unit is kept" || bad "its unit is kept" "$kept, now $(ls "$UNITS")"
printf '(module under)\n(export unders K)\n(const K 1)\n(defn unders [] (-> i64) 1)\n' > "$P/made/src/other.coil"
run "$P/app" "$COIL" run
expect 1 "namespace 'under' is declared by multiple source files" "a new file declares a module the dependency has"
printf '(module made.other)\n' > "$P/made/src/other.coil"
answers 23 "that file declares another"
# A build killed while it writes the unit leaves none, and no build uses part
# of one: cc, which links the unit's library last of all, kills the build.
mkdir "$P/killing"
printf '#!/bin/sh\nkill -9 0\n' > "$P/killing/cc"
chmod +x "$P/killing/cc"
says() { printf '(module made)\n(export answer)\n(defn answer [] (-> i64) %s)\n' "$1" > "$P/made/src/made.coil"; }
replace "$P/app/src/main.coil" '(made/answer)' '(+ (made/answer) (comptime (made/answer)))'
killed() { # killed WHERE COMMAND...: run there in a process group of its own, which cc kills
  local dir=$1; shift
  run "$dir" env PATH="$P/killing:$PATH" python3 -c 'import subprocess, sys
print(subprocess.run(sys.argv[1:], start_new_session=True).returncode)' "$@"
  expect 0 "-9" "a build killed as it links the unit's library"
}
says 1; answers 2 "a unit that compile-time code calls too"
says 2; killed "$P/app" "$COIL" run
answers 4 "the build after a killed one"
says 3; killed "$P/app" "$COIL" run
says 2; answers 4 "the source put back after a killed build"
says 4; answers 8 "a build that finishes"
[ -z "$(find "$UNITS" -name '.*')" ] && ok "what a killed build left is removed" || bad "what a killed build left is removed" "$(ls -aR "$UNITS")"
says 1; run "$P/made" "$COIL" build-unit src/made.coil -o "$P/by-hand"
expect 0 "Built" "build-unit into a new folder"
says 2; killed "$P/made" "$COIL" build-unit src/made.coil -o "$P/by-hand"
run "$P/made" "$COIL" build-unit src/made.coil -o "$P/by-hand"
expect 0 "Built" "build-unit again after a killed one"
printf '(module user)\n(import "made" :as made)\n(defn main [] (-> i64) (println "answer {}" (+ (made/answer) (comptime (made/answer)))) 0)\n' > "$P/user.coil"
run "$P" "$COIL" run user.coil --unit "$P/by-hand"
expect 0 "answer 4" "the unit is the later source's, its library too"
[ "$(ls -A "$P/by-hand" | grep -c '^\.')" = 0 ] && ok "build-unit leaves only the unit" || bad "build-unit leaves only the unit" "$(ls -A "$P/by-hand")"
# Builds at once, each at a level of its own, the unit in none of them yet.
for round in 1 2 3; do
  says "$round"; pids=""; wrong=""
  for level in 0 1 2; do
    ( cd "$P/app" && "$COIL" build "-O$level" -o "$P/at-$level" > "$P/at-$level.log" 2>&1 && [ "$("$P/at-$level")" = "answer $((2 * round))" ] ) & pids="$pids $!"
  done
  for pid in $pids; do wait "$pid" || wrong="$wrong $pid"; done
  [ -z "$wrong" ] && ok "three builds at once, round $round" || bad "three builds at once, round $round" "$(cat "$P"/at-?.log)"
done
cp "$W/hermetic/src/main.coil" "$W/hermetic-main.coil"
cat > "$W/hermetic/src/main.coil" <<'EOF'
(module pfhermetic.main)
(import "coil.alloc" :as alloc)

(defn main [] (-> i64)
  (alloc/malloc-allocator)
  0)
EOF
run "$W/hermetic" "$COIL" check
expect 1 "'pfhermetic.main.main' calls 'coil.alloc.malloc-allocator', and namespace 'coil.alloc' is unavailable under stdlib profile 'hermetic'" "the hermetic profile refuses code of a host namespace that can run"
# What runs only while compiling may use the whole library: a macro's lists,
# a String (whose library code is written against the full profile's ambient
# names, panic among them), and an import whose code nothing at run time
# reaches.
cat > "$W/hermetic/src/main.coil" <<'EOF'
(module pfhermetic.main)
(import "coil.alloc" :as alloc)
(import "coil.arraylist" :use [ArrayList])
(import "coil.string" :as str)
(import "coil.io" :as io)

(defn forty-two [] (-> Code)
  (let [(mut parts) (ArrayList::new [i64] (alloc/malloc-allocator))
        digits (sub (str/format (alloc/malloc-allocator) "{}{}" 40 2) 0 1)]
    (push! (mut parts) 40)
    (push! (mut parts) (+ (len digits) 1))
    `~(+ (get parts 0) (get parts 1))))

(defn main [] (-> i64)
  (assert-eq (forty-two) (platform-answer))
  (forty-two))
EOF
run "$W" "$COIL" run hermetic
expect 42 "" "compile-time code of a hermetic package may use the whole library"
cp "$W/hermetic-main.coil" "$W/hermetic/src/main.coil"
run "$W/hermetic" "$COIL" build --target wasm32-unknown-unknown -o "$W/hermetic.wasm"
magic=$(head -c 4 "$W/hermetic.wasm" 2>/dev/null | od -An -tx1 | tr -d ' \n')
[ "$RC" = 0 ] && [ "$magic" = 0061736d ] \
  && ok "a project build honors --target wasm32" \
  || bad "project --target wasm32" "exit $RC, magic '$magic': $OUT"
# A failed hermetic assertion stops at a trap instruction: brk (SIGTRAP) on arm64,
# ud2 (SIGILL) on x86_64. It once stored through null, which the optimizer treated
# as unreachable and deleted together with the check, so the program ran on. The
# operand is a volatile load so the optimizer cannot see the assertion fail.
cat > "$W/hermetic/src/main.coil" <<'EOF'
(module pfhermetic.main)
(import "coil.primitive" :as primitive)

(defn opaque-zero [] (-> i64)
  (primitive/llvm-ir i64 [(primitive/alloc-static i64)] "%v = load volatile i64, ptr $0
ret i64 %v"))

(defn main [] (-> i64)
  (assert-eq (opaque-zero) (platform-answer))
  0)
EOF
run "$W" "$COIL" run hermetic
case "$RC:$OUT" in
  133:*SIGTRAP*|132:*SIGILL*) ok "a failed hermetic assertion traps" ;;
  *) bad "a failed hermetic assertion traps" "exit $RC: $OUT" ;;
esac
cp "$W/hermetic-main.coil" "$W/hermetic/src/main.coil"

fi  # prebuilt
if part packages; then
echo "== no stdlib"
# `stdlib = false` with a platform package supplying its own copies of the
# binding macros and the modules they need. The macros start the metaprogram
# engine, whose shim joins this universe: it must import nothing the universe
# lacks, or every import table of the program was silently emptied.
NS="$W/nostdlib"
mkdir -p "$NS/app/src" "$NS/platform/src/coil/binding" "$NS/platform/src/platform"
cp "$ROOT/src/stdlib/binding.coil" "$ROOT/src/stdlib/cc.coil" "$ROOT/src/stdlib/primitive.coil" "$NS/platform/src/coil/"
cp "$ROOT/src/stdlib/binding_runtime.coil" "$NS/platform/src/coil/binding/runtime.coil"
printf '[package]\nname = "platform"\n' > "$NS/platform/Coil.toml"
cat > "$NS/platform/src/platform/prelude.coil" <<'EOF'
(module platform.prelude)
(import "coil.primitive" :as primitive)
(import "coil.binding" :use [let fn defn] :reexport)
(defsum Keyword (KeywordValue [(name String)]))
(defsum InlinePolicy (Always) (Hint) (Never))
(def store! primitive/store!)
EOF
printf '[package]\nname = "app"\n\n[language]\nstdlib = false\nprelude = "platform.prelude"\n\n[dependencies]\nplatform = { path = "../platform" }\n' > "$NS/app/Coil.toml"
cat > "$NS/app/src/main.coil" <<'EOF'
(module main)
(import "coil.cc" :as cc)
(extern abort :cc (cc/NativeCc::C) [] (-> never))
(defn main [] (-> i32) (let [x (: 7 i32)] x))
EOF
run "$NS/app" "$COIL" build -o "$W/nostdlib-app"
if [ "$RC" = 0 ]; then "$W/nostdlib-app"; RC=$?; OUT="ran"; fi
expect 7 "" "a stdlib = false prelude with its own coil.binding builds a program that names (cc/NativeCc::C)"

echo "== readers: each package's own"
PR="$W/own-readers"
mkdir -p "$PR/app/src" "$PR/lib/src"
cp "$ROOT/tests/projects/deps/tools/src/kv.coil" "$PR/lib/src/kv.coil"
replace "$PR/lib/src/kv.coil" "(module pftools.kv)" "(module lib.kv)"
cp "$PR/lib/src/kv.coil" "$PR/app/src/kv.coil"
replace "$PR/app/src/kv.coil" "(module lib.kv)" "(module app.kv)"
replace "$PR/app/src/kv.coil" "(* value 10)" "(* value 100)"
printf '[package]\nname = "lib"\n[readers]\n".kv" = "lib.kv/reader"\n[modules]\n"lib.settings" = "src/settings.kv"\n' > "$PR/lib/Coil.toml"
printf '[package]\nname = "app"\nentry = "src/main.coil"\n[dependencies]\nlib = { path = "../lib" }\n[readers]\n".kv" = "app.kv/reader"\n[modules]\n"app.settings" = "src/settings.kv"\n' > "$PR/app/Coil.toml"
printf 'width=12\n' > "$PR/lib/src/settings.kv"
printf 'width=12\n' > "$PR/app/src/settings.kv"
printf '(module app)\n(import "lib.settings" :as theirs)\n(import "app.settings" :as ours)\n(defn main [] (-> i64) (println "{} {}" theirs/width ours/width) 0)\n' > "$PR/app/src/main.coil"
run "$PR/app" "$COIL" run
expect 0 "12 102" "a dependency's files are read with its own reader of their suffix, the program's with the program's"

# Reading a file loads the module it is: the reader's own functions are checked
# first, and with them the impls there are, one of which names that module. Only a
# build for another system loads it so late, and one of these two is that.
echo "== readers: a module its own reading brings in"
RT="$W/read-once"
mkdir -p "$RT/src"
printf '[package]\nname = "once"\nentry = "src/main.coil"\n[readers]\n".rec" = "once.rec/reader"\n[modules]\n"once.thing" = "src/thing.rec"\n' > "$RT/Coil.toml"
printf 'Thing\n' > "$RT/src/thing.rec"
cat > "$RT/src/rec.coil" <<'EOF'
(module once.rec)
(import "coil.readers" :as readers :use [Input Read])
(import "coil.primitive" :as primitive)
(defstruct Rec [])
(defn named [(t String)] (-> String) (let [name (trim t)] (if (= (len name) 0) "Nameless" name)))
(impl readers/Reader Rec
  (read [(self Rec) (input Input)] (-> Read)
    (let [name (primitive/datum->syntax (.context input) (named (.text input)))]
      (readers/read-all input `(do (defstruct ~name [(x i64)]) (impl ~name (new [] (-> ~name) (~name :x 7))))))))
(const reader (Rec))
EOF
cat > "$RT/src/user.coil" <<'EOF'
(module once.user)
(import "once.thing" :as t)
(deftrait Weigh [Self] (weigh [(self (ref Self))] (-> i64)))
(impl Weigh t/Thing (weigh [(self (ref t/Thing))] (-> i64) (+ 7 (.x (load self)))))
(defn seven [] (-> i64) (let [thing (zeroed t/Thing)] (weigh thing)))
EOF
printf '(module once.main)\n(import "once.user" :as user)\n(import "once.thing" :as thing)\n(defn main [] (-> i64) (user/seven))\n' > "$RT/src/main.coil"
for target in x86_64-unknown-linux-gnu aarch64-apple-darwin; do
  run "$RT" "$COIL" build --backend native --emit obj --target "$target" -o once.o
  expect 0 "" "a module its own reading brings in is read once, for $target"
done

# Files a tool is run on are roots of one program, whichever is named first.
echo "== a tool run on files that import each other"
printf '(module tool)\n(defn main [(program Code)] (-> Code) program)\n' > "$RT/tool.coil"
printf '(module once.low)\n(defstruct Low [(x i64)])\n(impl Low (new [] (-> Low) (Low :x 7)))\n' > "$RT/src/low.coil"
printf '(module once.high)\n(import "once.low" :as low)\n(defn seven [] (-> i64) (.x (low/Low::new)))\n' > "$RT/src/high.coil"
for files in "high low" "low high"; do
  set -- $files
  run "$RT" "$COIL" run tool.coil "src/$1.coil" "src/$2.coil"
  expect 0 "once.high" "a tool is given the program of $1.coil, then $2.coil"
done
mkdir -p "$RT/other"
printf '(defn one [] (-> i64) 1)\n' > "$RT/src/same.coil"
printf '(defn two [] (-> i64) 2)\n' > "$RT/other/same.coil"
run "$RT" "$COIL" run tool.coil src/same.coil other/same.coil
expect 1 "are both the module 'same'" "two files of one name, which name no module, are refused"

# A module of the program's that the toolchain's own packages have one of too, met
# after an import of theirs loaded them.
echo "== a module named as one of the toolchain's"
TN="$W/toolchain-name"
mkdir -p "$TN/src"
printf '[package]\nname = "object"\nentry = "src/main.coil"\n' > "$TN/Coil.toml"
printf '(module object.reader)\n(defn seven [] (-> i64) 7)\n' > "$TN/src/reader.coil"
printf '(module object.mid)\n(import "object.reader" :as r)\n(defn eight [] (-> i64) (+ (r/seven) 1))\n' > "$TN/src/mid.coil"
printf '(module object.main)\n(import "native-backend.cir.ops" :as ops)\n(import "object.mid" :as mid)\n(defn main [] (-> i64) (println "{}" (mid/eight)) 0)\n' > "$TN/src/main.coil"
run "$TN" "$COIL" run
expect 0 "8" "a program's module is its own though the toolchain has one of its name"

# What a checker is told a function looks up is of the program a transform left,
# whether or not the build keeps its state.
echo "== transformed: the dependencies of a module a transform gave back"
TR="$W/transformed"
run "$TR" "$COIL" build src/main.coil -o main
expect 0 "(function sample.lib.b body)" "a checker is told what a transformed function calls"
told=$(printf '%s\n' "$OUT" | grep "sample.lib.b body")
run "$TR" "$COIL" build src/main.coil -o main-state --emit-state main.state
if [ "$RC" = 0 ] && [ -n "$told" ] && [ "$(printf '%s\n' "$OUT" | grep "sample.lib.b body")" = "$told" ]; then
  ok "a build that keeps its state tells it the same"
else bad "a build that keeps its state tells it the same" "without the state: $told; with it, exit $RC: $OUT"; fi
run "$TR" ./main-state
expect 0 "runtime 42" "the program is the one the checker was told of"
expect 0 "doubled 8" "a function added once the module was given back is expanded"
expect 0 "tripled 15" "and one added by a function whose signature the transform mended"

fi  # packages
[ "$FAIL" = 0 ] && echo "projects: PASS" || echo "projects: FAIL"
exit "$FAIL"
