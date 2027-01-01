#!/usr/bin/env bash
# FAST: readers end to end. Fixtures live in tests/readers/. A reader is a value
# whose type implements coil.readers' Reader, named by its definition,
# MODULE/NAME, in [readers] and after --use.
#
#   * a Brainfuck reader turns foreign syntax into a program that runs, reads
#     stdin, exits with the program's own status, and reports a located error;
#   * a project maps file suffixes to three readers, and imports across guest
#     files named by their place, by [modules] and by a coil-module: line;
#   * two readers for one input is an error, not last-wins;
#   * a reader named by what is no reader is said so;
#   * an error raised inside a reader names the file and the reader, and a
#     reader that does not compile is located in the reader;
#   * an import's :using names what reads its file, with or without [readers];
#   * a list headed by a reader's name, as an import names it, is read by the
#     reader, and coil.language's reads a language defined in a file there and
#     in the files that import it;
#   * a cross build compiles its readers for the host;
#   * text a reader generates is located where its line directives say;
#   * readers that do not reflect on their program release its compilation, one
#     that does keeps it, and a precompiled reader may not reflect;
#   * Loom, the compiler's own language, refuses a raw operation outside
#     unsafe { }, and what would outlive its region;
#   * a precompiled reader's artifact is reused, invalidated and checked
#     (scripts/tests/provider-artifacts.py).
#
# Usage: scripts/tests/fast/readers.sh      (compiler from $COIL, else `coil`)
set -uo pipefail
# One part runs alone, named as the argument: none needs what another made.
PARTS="files languages loom"
PART=${1:-all}
case " all $PARTS " in *" $PART "*) ;; *) echo "usage: $0 [${PARTS// /|}]"; exit 2 ;; esac
part() { [ "$PART" = all ] || [ "$PART" = "$1" ]; }

cd "$(dirname "$0")/../../.."
COIL=${COIL:-$(command -v coil)}
[ -x "$COIL" ] || { echo "FAIL readers: no compiler (set COIL)"; exit 2; }
WORK=$(mktemp -d "${COIL_TEST_SCRATCH:-${TMPDIR:-/tmp}}/readers.XXXXXX") || exit 2
trap 'rm -rf "$WORK"' EXIT
R=tests/readers
fail=0

ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; printf '%s\n' "$2" | head -40 | sed 's/^/     /'; fail=1; }

# expect NAME RC NEEDLE CMD...: CMD exits RC and its combined output contains NEEDLE.
expect() {
  local name=$1 want=$2 needle=$3; shift 3
  local out rc
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" != "$want" ]; then bad "$name" "exit $rc, want $want: $out"; return; fi
  case "$out" in
    *"$needle"*) ok "$name" ;;
    *) bad "$name" "output lacks [$needle]: $out" ;;
  esac
}

if part files; then
# ---- a reader for a foreign language --------------------------------------------
out=$("$COIL" run $R/hello.bf --use rd.brainfuck/reader 2>&1); rc=$?
[ "$rc|$out" = "0|Hello World!" ] && ok "brainfuck: a foreign program runs" \
  || bad "brainfuck: a foreign program runs" "exit $rc: $out"
# echo_underflow.bf copies stdin to stdout, then steps the data pointer below
# cell 0, which the generated program reports with exit status 3.
out=$(printf 'reader metaprogram\n' | "$COIL" run $R/echo_underflow.bf --use rd.brainfuck/reader 2>&1); rc=$?
[ "$rc|$out" = "3|reader metaprogram" ] && ok "brainfuck: the program reads stdin and exits with its own status" \
  || bad "brainfuck: the program reads stdin and exits with its own status" "exit $rc (want 3): $out"
# The reader's template names coil.cc as its own module does. A program whose metaprograms
# declare what the reader's modules would is one whose reader is cached, and a cached one's
# names mean the same.
for turn in built cached; do
  out=$("$COIL" run $R/hello.bf --use coil.safety --use rd.brainfuck/reader 2>&1); rc=$?
  [ "$rc|$out" = "0|Hello World!" ] && ok "brainfuck: a template's names are its module's ($turn)" \
    || bad "brainfuck: a template's names are its module's ($turn)" "exit $rc: $out"
done
expect "brainfuck: a reader error is located in the input" 1 \
  "brainfuck reader: unmatched '[' in tests/readers/unmatched_open.bf at byte 1" \
  "$COIL" check $R/unmatched_open.bf --use rd.brainfuck/reader

# ---- readers in a project ---------------------------------------------------------
# [readers] maps .json, .guest and .kv to three readers. Two guest files are
# the modules their place names (src/data/people.json is
# json-import.data.people.json), [modules] names one, and one declares its
# module on its first line. The entry imports all of them: 48 is their sum.
# Each reader is compiled into a library of its own, and what compiled it is
# released once the library is open.
out=$(cd $R/json_project && COIL_TRACE=1 "$COIL" run 2>&1); rc=$?
[ "$rc" = 48 ] && ok "project: suffix readers and mapped guest modules import each other" \
  || bad "project: suffix readers and mapped guest modules import each other" "exit $rc, want 48: $out"
case "$out" in
  *"coil-trace count reader.unit.released 1"*) ok "project: readers that do not reflect release their compilation" ;;
  *) bad "project: readers that do not reflect release their compilation" "$(printf '%s\n' "$out" | grep 'reader\.')" ;;
esac

# A program built with --emit-state is compiled as a session's first submission,
# which reads its imports with the project's readers as a build does: the state
# build's program sums the same 48.
out=$(cd $R/json_project && "$COIL" build -o "$WORK/json-state" --emit-state "$WORK/json.state" 2>&1); rc=$?
if [ "$rc" = 0 ]; then "$WORK/json-state"; rc=$?; out="the program exits $rc"; fi
[ "$rc" = 48 ] && ok "project: a state build reads its imports with the project's readers" \
  || bad "project: a state build reads its imports with the project's readers" "exit $rc, want 48: $out"

# A reader's code runs in the compiler, so a cross build compiles it for the host:
# rd.kv uses coil.meta, which only compiler code has.
out=$(cd $R/json_project && "$COIL" check --target wasm32-unknown-unknown 2>&1); rc=$?
[ "$rc" = 0 ] && ok "project: a cross build reads with readers compiled for the host" \
  || bad "project: a cross build reads with readers compiled for the host" "exit $rc: $out"

# A reader that calls a module which needs the file it reads goes in a circle, and is
# told so, whatever the build is for.
mkdir -p "$WORK/circle/src"
printf '[package]\nname = "circle"\nentry = "src/main.rec"\n\n[readers]\n".rec" = "circle.rec/reader"\n\n[modules]\n"circle.main" = "src/main.rec"\n' > "$WORK/circle/Coil.toml"
printf '(defn main [] (-> i64) 0)\n' > "$WORK/circle/src/main.rec"
cat > "$WORK/circle/src/user.coil" <<'EOF'
(module circle.user)
(import "circle.main" :as guest)
(defn tidy [(n i64)] (-> i64) n)
EOF
cat > "$WORK/circle/src/rec.coil" <<'EOF'
(module circle.rec)
(import "coil.readers" :as readers)
(import "circle.user" :as user)
(defstruct Rec [])
(impl readers/Reader Rec
  (read [(self Rec) (input readers/Input)] (-> readers/Read)
    (do (user/tidy 1) (readers/read-all input `(do)))))
(const reader (Rec))
EOF
for target in "" "--target wasm32-unknown-unknown" "--target x86_64-unknown-linux-gnu"; do
  out=$(cd "$WORK/circle" && "$COIL" check $target 2>&1); rc=$?
  case "$rc $out" in
    "1 "*"circle.user is still being loaded"*) ok "project: a reader that needs what it reads is told so ${target:-for the host}" ;;
    *) bad "project: a reader that needs what it reads is told so ${target:-for the host}" "exit $rc: $out" ;;
  esac
done

# A file [modules] names is not also the module its place names, and a file the
# package excludes (by a pattern) is none.
cp -R $R/json_project "$WORK/placed"
for name in json-import.data.extra.json json-import.data.not_a_module.json; do
  printf '(module json-import.probe)\n(import "%s" :as x)\n' "$name" > "$WORK/placed/src/probe.coil"
  expect "project: $name is no module" 1 "namespace '$name' was not found" \
    sh -c "cd '$WORK/placed' && '$COIL' check"
done

# A reader may reflect on its own program: rd.shape counts a struct's fields,
# and 7 is 4 fields plus the file's 3. What it asks of the program the compiler
# answers from the program it holds, so the reader's own compilation is
# released as any reader's is. A precompiled reader may not reflect.
out=$(cd $R/reflect_project && COIL_TRACE=1 "$COIL" run 2>&1); rc=$?
case "$rc|$out" in
  "7|"*"coil-trace count reader.unit.released 1"*) ok "project: a reader that reflects reads its program, and its compilation is released" ;;
  *) bad "project: a reader that reflects reads its program, and its compilation is released" "exit $rc, want 7: $(printf '%s\n' "$out" | grep -v '^coil-profile')" ;;
esac
mkdir -p "$WORK/reflect-artifact"
out=$(cd $R/reflect_project && "$COIL" build-provider rd.shape/reader -o "$WORK/reflect-artifact" 2>&1); rc=$?
case "$rc|$out" in
  "1|"*"precompiled syntax reader cannot use semantic reflection (code operation code-field-count)"*"shape_reader.coil:"*)
    ok "a precompiled reader may not reflect" ;;
  *) bad "a precompiled reader may not reflect" "exit $rc: $out" ;;
esac

# A reader's statics last from file to file of a compile, which read-context-build
# tells from any other: the second file read finds what the first one left. Once the
# files are read the reader is told, and may give that back (when-ended!): the first
# time, when its code is compiled, and the next, when it is loaded from the cache.
mkdir -p "$WORK/keeps/src"
printf '[package]\nname = "keeps"\nentry = "src/main.coil"\nsource-roots = ["src"]\n\n[readers]\n".nth" = "keeps.nth/reader"\n' > "$WORK/keeps/Coil.toml"
touch "$WORK/keeps/src/a.nth" "$WORK/keeps/src/b.nth"
cat > "$WORK/keeps/src/nth.coil" <<'EOF'
(module keeps.nth)
(import "coil.primitive" :as primitive)
(import "coil.cc" :as cc)
(import "coil.meta" :as meta)
(import "coil.readers" :as readers)
(defstruct Seen [(build i64) (files i64)])
(defn seen [] (-> (ptr Seen)) (primitive/alloc-static Seen))
(defn ended! [] (-> void) (eprintln "read {} files" (.files (seen))) (do))
(defstruct Nth [])
(impl readers/Reader Nth
  (read [(self Nth) (input readers/Input)] (-> readers/Read)
    (let [build (meta/read-context-build (.context input)) s (seen)]
      (when (!= build (.build s))
        (set! (.build s) build)
        (set! (.files s) 0)
        (readers/when-ended! (primitive/fnptr-of ended!)))
      (set! (.files s) (+ (.files s) 1))
      (let [n (if (= build 0) 100 (/ (* 9 (.files s)) (- 9 (len (.text input))))) name (primitive/datum->syntax (.context input) "nth")]
        (readers/read-all input `(defn ~name [] (-> i64) ~n))))))
(const reader (Nth))
EOF
printf '(module keeps.main)\n(import "keeps.a.nth" :as a)\n(import "keeps.b.nth" :as b)\n(defn main [] (-> i64) (+ (* 10 (a/nth)) (b/nth)))\n' > "$WORK/keeps/src/main.coil"
for time in first next; do
  out=$(cd "$WORK/keeps" && "$COIL" run 2>&1); rc=$?
  [ "$rc|$out" = "12|read 2 files" ] && ok "project: a reader keeps what it made of the files of a compile, and is told of their end ($time)" \
    || bad "project: a reader keeps what it made of the files of a compile, and is told of their end ($time)" "exit $rc: $out"
done
# What a reader loaded from the cache does wrong is said where its code is: its image
# says where that was, and has none of the code itself.
printf '; 9 bytes' > "$WORK/keeps/src/b.nth"
out=$(cd "$WORK/keeps" && "$COIL" run 2>&1); rc=$?
case "$rc|$out" in
  "1|"*"division by zero at compile time"*"nth.coil:"*"(- 9 (len (.text input)))"*"^^^"*) ok "project: a division by zero in a cached reader is said where it is" ;;
  *) bad "project: a division by zero in a cached reader is said where it is" "exit $rc: $out" ;;
esac
printf '' > "$WORK/keeps/src/b.nth"
# A mistake in a reader's module that its reading never reaches is said each time: a
# reader with one is not cached, as a cached one is not checked again.
echo '(defn mistaken [] (-> i64) "text")' >> "$WORK/keeps/src/nth.coil"
for time in first next; do
  expect "project: a mistake in a reader's module is said each time ($time)" 1 \
    "function 'keeps.nth.mistaken': body has type String" sh -c "cd '$WORK/keeps' && '$COIL' run"
done

# Several readers may be given precompiled in one build: with both of these given,
# neither is compiled for it; with one, the other is.
mkdir -p "$WORK/two/src" "$WORK/two-artifacts"
printf '[package]\nname = "two"\nentry = "src/main.coil"\nsource-roots = ["src"]\n\n[readers]\n".aa" = "two.ra/reader"\n".bb" = "two.rb/reader"\n\n[modules]\n"two.da" = "src/d.aa"\n"two.db" = "src/d.bb"\n' \
  > "$WORK/two/Coil.toml"
# plain_reader MODULE: a reader, MODULE/reader, of Coil text.
plain_reader() {
  printf '(module %s)\n(import "coil.primitive" :as p)\n(import "coil.readers" :as readers :use [Reader Input Read])\n(defstruct Plain [])\n(impl Reader Plain\n  (read [(self Plain) (input Input)] (-> Read)\n    (readers/read-all input (p/code-read (.text input) `(reader-config)))))\n(const reader (Plain))\n' "$1"
}
for r in ra rb; do plain_reader "two.$r" > "$WORK/two/src/$r.coil"; done
echo '(defn a [] (-> i64) 3)' > "$WORK/two/src/d.aa"
echo '(defn b [] (-> i64) 4)' > "$WORK/two/src/d.bb"
printf '(module two.main)\n(import "two.da" :as a)\n(import "two.db" :as b)\n(defn main [] (-> i64) (+ (a/a) (b/b)))\n' > "$WORK/two/src/main.coil"
one=$(cd "$WORK/two" && "$COIL" build-provider two.ra/reader -o "$WORK/two-artifacts" 2>&1)
other=$(cd "$WORK/two" && "$COIL" build-provider two.rb/reader -o "$WORK/two-artifacts" 2>&1)
compiled() { grep -c "coil-trace count reader.unit.released" <<<"$1"; }
out=$(cd "$WORK/two" && COIL_TRACE=1 "$COIL" run --reader-artifact "$one" 2>&1); rc=$?
half="$rc $(compiled "$out")"
out=$(cd "$WORK/two" && COIL_TRACE=1 "$COIL" run --reader-artifact "$one" --reader-artifact "$other" 2>&1); rc=$?
[ "$half|$rc $(compiled "$out")" = "7 1|7 0" ] && ok "project: several precompiled readers in one build" \
  || bad "project: several precompiled readers in one build" "with one: $half, want 7 1; with both, want 7 0: $rc $out"

expect "two readers for one input is an error" 1 \
  "--use names two readers, rd.raw/reader and rd.brainfuck/reader" \
  "$COIL" check $R/raw.answer --use rd.raw/reader --use rd.brainfuck/reader

# A reader is a value whose type implements Reader: what [readers] or --use
# names must be one.
expect "a reader named by no definition is said so" 1 \
  "the reader rd.raw/nothing: rd.raw defines no nothing" \
  "$COIL" check $R/raw.answer --use rd.raw/nothing
expect "a reader named by a function is said so" 1 \
  "the reader rd.raw/read-source is a function" \
  "$COIL" check $R/raw.answer --use rd.raw/read-source
# A struct with no fields names its one value; one with fields names none.
expect "a field-less struct is the reader it names" 0 "" \
  "$COIL" check $R/raw.answer --use rd.raw/ReadSource
expect "a reader named by a type with fields is said so" 1 \
  "the reader rd.raw/Settings is a type whose values carry something" \
  "$COIL" check $R/raw.answer --use rd.raw/Settings

# A type provider: the reader makes the types of a JSON file from the file
# itself, and a value that does not fit them is said where it is.
out=$(cd $R/provider_project && "$COIL" run 2>&1); rc=$?
case "$rc|$out" in
  "1|http://localhost:8080/health"*"admin bo at level 1"*) ok "a type provider types a JSON file by its own shape" ;;
  *) bad "a type provider types a JSON file by its own shape" "exit $rc: $out" ;;
esac
cp -R $R/provider_project "$WORK/provider"
sed -i.bak 's/{"name": "bo", "level": 1}/{"name": "bo"}/' "$WORK/provider/src/config.json"
out=$(cd "$WORK/provider" && "$COIL" check 2>&1); rc=$?
case "$rc|$out" in
  "1|"*"an array's elements must all have one shape"*"config.json:5:"*) ok "a type provider says where a value does not fit the shape" ;;
  *) bad "a type provider says where a value does not fit the shape" "exit $rc: $out" ;;
esac

# A language made with coil.langkit, of the standard library: a project imports it
# with no dependency, its grammar file is a module, and what the grammar's
# reader generates is no source lint holds the author to.
out=$(cd $R/langkit_project && "$COIL" run 2>&1); rc=$?
case "$rc|$out" in
  "0|80x24: 1920 cells"*) ok "a langkit language reads its files" ;;
  *) bad "a langkit language reads its files" "exit $rc: $out" ;;
esac
cp -R $R/langkit_project "$WORK/langkit"
sed -i.bak 's/height = 24;/height = tall;/' "$WORK/langkit/src/screen.defs"
out=$(cd "$WORK/langkit" && "$COIL" check 2>&1); rc=$?
case "$rc|$out" in
  "1|"*"expected number"*"screen.defs:3:10"*) ok "a langkit grammar's mistake is said in the file it reads" ;;
  *) bad "a langkit grammar's mistake is said in the file it reads" "exit $rc: $out" ;;
esac
# What a reader's template writes, a literal too, is where the form around it is
# placed: never at its own offset in the reader's file. The constant's value
# becomes a sum of a text the template writes.
cp -R $R/langkit_project "$WORK/own_literal"
python3 - "$WORK/own_literal/src/defs.coil" <<'PY'
import sys
path = sys.argv[1]
source = open(path).read()
at = source.index('~(get (p/code-read')
end = at + 1
depth = 0
while True:
    depth += {'(': 1, ')': -1}.get(source[end], 0)
    end += 1
    if depth == 0: break
open(path, 'w').write(source[:at] + '(p/iadd "text" ' + source[at:end] + ')' + source[end:])
PY
line=$(grep -n '^width' "$WORK/own_literal/src/screen.defs" | cut -d: -f1)
out=$(cd "$WORK/own_literal" && "$COIL" check 2>&1); rc=$?
case "$rc|$out" in
  "1|"*"screen.defs:$line:1"*) ok "a reader's own literal is where the form it placed is" ;;
  *) bad "a reader's own literal is where the form it placed is" "exit $rc, want $line:1: $out" ;;
esac
out=$(cd $R/langkit_project && "$COIL" lint 2>&1); rc=$?
case "$rc|$out" in
  *warning*) bad "lint holds no author to the code a reader generated" "exit $rc: $out" ;;
  "0|"*) ok "lint holds no author to the code a reader generated" ;;
  *) bad "lint holds no author to the code a reader generated" "exit $rc: $out" ;;
esac

# A reader's read is code that runs while compiling, though only what its
# Input holds is Code: a function over Code it calls is called, not expanded
# as a macro of the call's own text, wherever the call is; and so when a
# whole-program transform has every body expanded, the library's too.
cat > "$WORK/held.coil" <<'COIL'
(module held)
(import "coil.readers" :as readers)
(import "coil.langkit.syntax" :as syntax)
(import "coil.meta" :as meta)
(defn same [(modules Code)] (-> Code) `(do ~@modules))
(meta/register-transform-once same)
(defstruct Third [])
(defn third [(c Code)] (-> Code) (get c 2))
(impl readers/Reader Third
  (read [(self Third) (input readers/Input)] (-> readers/Read)
    (let [text (third (.context input))]
      (readers/read-all input text))))
(defn main [] (-> i64) 0)
COIL
out=$("$COIL" check "$WORK/held.coil" 2>&1); rc=$?
case "$rc" in
  0) ok "a reader calls functions over the Code its Input holds" ;;
  *) bad "a reader calls functions over the Code its Input holds" "exit $rc: $out" ;;
esac

# A checker that reads the program as written runs before the program's
# top-level macro calls are expanded, but a reader runs before either: what the
# macro calls of its own modules define is there (nested_project's readers;
# here a grammar a macro makes), and the checker still reads, and fixes, the
# rest as written.
out=$(cd $R/nested_project && "$COIL" lint --rule coil.lint.variant-names 2>&1); rc=$?
case "$rc" in
  0) ok "a nested reader reads under a checker of the program as written" ;;
  *) bad "a nested reader reads under a checker of the program as written" "exit $rc: $out" ;;
esac
cp -R $R/langkit_project "$WORK/kept"
sed -i.bak 's/^".syntax".*$//' "$WORK/kept/Coil.toml"
sed -i.bak 's/"demo.defs.syntax"/"demo.grammar"/' "$WORK/kept/src/defs.coil"
cat > "$WORK/kept/src/grammar.coil" <<'COIL'
(module demo.grammar)
(import "coil.langkit.syntax" :as syntax)
(defn generate [] (-> Code)
  (syntax/define-from (include-str "defs.syntax") "defs.syntax"))
(generate)
COIL
cat >> "$WORK/kept/src/main.coil" <<'COIL'

(defn wide [] (-> (Option i64)) (Option/Some screen/width))
COIL
out=$(cd "$WORK/kept" && "$COIL" lint --rule coil.lint.variant-names --fix 2>&1 && "$COIL" run 2>&1); rc=$?
case "$rc|$out|$(tail -1 "$WORK/kept/src/main.coil")" in
  "0|"*"80x24: 1920 cells"*"(Option::Some screen/width))") ok "a reader's macros are expanded for it, and the program is fixed as written" ;;
  *) bad "a reader's macros are expanded for it, and the program is fixed as written" "exit $rc: $out" ;;
esac

# A reader registered the way it was before a reader was a value: a manifest
# that names its module, and the registration, say what to write and how to
# rewrite it; coil.lint.metaprograms rewrites it as fmt lays it out.
mkdir -p "$WORK/old/src"
printf '[package]\nname = "old"\nentry = "src/main.coil"\n\n[readers]\n".old" = "old.reader"\n' > "$WORK/old/Coil.toml"
cat > "$WORK/old/src/reader.coil" <<'EOF2'
(module old.reader)
(import "coil.primitive" :as p)
(import "coil.meta" :as meta)

(defn read-old [(context Code)] (-> Code)
  (p/code-read (p/code-str (p/code-nth context 2)) `(reader-config)))

(meta/register-reader read-old)
EOF2
echo '(defn answer [] (-> i64) 42)' > "$WORK/old/src/data.old"
printf '(module old.main)\n(import "old.data.old" :as d)\n(defn main [] (-> i64) (d/answer))\n' > "$WORK/old/src/main.coil"
out=$(cd "$WORK/old" && "$COIL" check 2>&1); rc=$?
case "$rc|$out" in
  "1|"*"Coil.toml:6:"*'not by its module: write ".old" = "old.reader/reader"'*)
    ok "a [readers] entry that names a module says what to write" ;;
  *) bad "a [readers] entry that names a module says what to write" "exit $rc: $out" ;;
esac
printf '[package]\nname = "old"\nentry = "src/main.coil"\n\n[readers]\n".old" = "old.reader/reader"\n' > "$WORK/old/Coil.toml"
out=$(cd "$WORK/old" && "$COIL" check 2>&1); rc=$?
case "$rc|$out" in
  "1|"*"(meta/register-reader f) is gone"*"coil lint "*"old/src/reader.coil --rule coil.lint.metaprograms --fix"*)
    ok "a reader registered the old way names the command that rewrites it" ;;
  *) bad "a reader registered the old way names the command that rewrites it" "exit $rc: $out" ;;
esac
(cd "$WORK/old" && "$COIL" lint src/reader.coil --rule coil.lint.metaprograms --fix >/dev/null 2>&1 </dev/null)
out=$(cd "$WORK/old" && "$COIL" fmt --check src/reader.coil 2>&1 && "$COIL" run 2>&1); rc=$?
case "$rc|$(cat "$WORK/old/src/reader.coil")" in
  "42|"*"(const reader (ReadOld))"*) ok "the metaprograms lint makes an old reader a value, laid out as fmt lays it out" ;;
  *) bad "the metaprograms lint makes an old reader a value, laid out as fmt lays it out" "exit $rc: $out $(cat "$WORK/old/src/reader.coil")" ;;
esac

# An error raised inside a reader has no span of its own: it must name the
# file, the reader and the part it could not use.
mkdir -p "$WORK/rdr/src"
printf '[package]\nname = "rdr"\nentry = "src/main.coil"\n\n[readers]\n".bad" = "rdr.reader/reader"\n\n[modules]\n"rdr.data" = "src/data.bad"\n' \
  > "$WORK/rdr/Coil.toml"
cat > "$WORK/rdr/src/reader.coil" <<'EOF'
(module rdr.reader)
(import "coil.primitive" :as p)
(import "coil.readers" :as readers :use [Reader Input Read])
(defstruct Bad [])
(impl Reader Bad
  (read [(self Bad) (input Input)] (-> Read)
    (readers/read-all input `(defn value [] (-> i64) ~(p/code-symbol `1.5)))))
(const reader (Bad))
EOF
echo "anything" > "$WORK/rdr/src/data.bad"
printf '(module rdr.main)\n(import "rdr.data" :as d)\n(defn main [] (-> i64) (d/value))\n' > "$WORK/rdr/src/main.coil"
out=$(cd "$WORK/rdr" && "$COIL" check 2>&1); rc=$?
case "$rc|$out" in
  "1|"*"data.bad' with reader 'rdr.reader/reader'"*"got a float"*)
    ok "a reader's error names the file, the reader and the bad part" ;;
  *) bad "a reader's error names the file, the reader and the bad part" "exit $rc: $out" ;;
esac

# What `code-read` cannot read is where it is in the file, when that is what it was given.
mkdir -p "$WORK/unread/src"
printf '[package]\nname = "unread"\nentry = "src/main.coil"\n\n[readers]\n".guest" = "unread.reader/reader"\n\n[modules]\n"unread.data" = "src/data.guest"\n' \
  > "$WORK/unread/Coil.toml"
plain_reader unread.reader > "$WORK/unread/src/reader.coil"
printf '\n  )\n' > "$WORK/unread/src/data.guest"
printf '(module unread.main)\n(import "unread.data" :as d)\n(defn main [] (-> i64) 0)\n' > "$WORK/unread/src/main.coil"
out=$(cd "$WORK/unread" && "$COIL" check 2>&1); rc=$?
case "$rc|$out" in
  "1|"*"with reader 'unread.reader/reader': code-read: unexpected ')'"*"src/data.guest:2:3"*)
    ok "what code-read cannot read is said where it is in the file" ;;
  *) bad "what code-read cannot read is said where it is in the file" "exit $rc: $out" ;;
esac

# A reader that does not compile is reported where the reader is wrong, for the
# file that needed it; a reader of a whole file that stops before its end is
# said where it stopped.
mkdir -p "$WORK/rdc/src"
printf '[package]\nname = "rdc"\nentry = "src/main.coil"\n\n[readers]\n".bad" = "rdc.reader/reader"\n\n[modules]\n"rdc.data" = "src/data.bad"\n' \
  > "$WORK/rdc/Coil.toml"
cat > "$WORK/rdc/src/reader.coil" <<'EOF'
(module rdc.reader)
(import "coil.primitive" :as p)
(import "coil.readers" :as readers :use [Reader Input Read])
(defn helper [(n i64)] (-> i64)
  (+ n "not a number"))
(defstruct Bad [])
(impl Reader Bad
  (read [(self Bad) (input Input)] (-> Read)
    (readers/read-all input (p/code-read (.text input) `(reader-config)))))
(const reader (Bad))
;; Reads the first byte, and stops.
(defstruct Short [])
(impl Reader Short
  (read [(self Short) (input Input)] (-> Read)
    (Done :form `(def value 1) :end 1)))
(const short (Short))
EOF
echo "(def value 1)" > "$WORK/rdc/src/data.bad"
printf '(module rdc.main)\n(import "rdc.data" :as d)\n(defn main [] (-> i64) d/value)\n' > "$WORK/rdc/src/main.coil"
line=$(grep -n '"not a number"' "$WORK/rdc/src/reader.coil" | cut -d: -f1)
out=$(cd "$WORK/rdc" && "$COIL" check 2>&1); rc=$?
case "$rc|$out" in
  "1|"*"data.bad' with reader 'rdc.reader/reader'"*"has type String but expected i64"*"src/reader.coil:$line:"*)
    ok "a reader that does not compile is located in the reader" ;;
  *) bad "a reader that does not compile is located in the reader" "exit $rc: $out" ;;
esac
sed -i.bak 's/(+ n "not a number")/n/' "$WORK/rdc/src/reader.coil"
printf '[package]\nname = "rdc"\nentry = "src/main.coil"\n\n[readers]\n".short" = "rdc.reader/short"\n\n[modules]\n"rdc.cut" = "src/data.short"\n' \
  > "$WORK/rdc/Coil.toml"
rm "$WORK/rdc/src/data.bad"
echo "(def value 1)" > "$WORK/rdc/src/data.short"
printf '(module rdc.main)\n(import "rdc.cut" :as d)\n(defn main [] (-> i64) d/value)\n' > "$WORK/rdc/src/main.coil"
out=$(cd "$WORK/rdc" && "$COIL" check 2>&1); rc=$?
case "$rc|$out" in
  "1|"*"data.short' with reader 'rdc.reader/short': it stopped at byte 1, before the end of the file"*"src/data.short:1:2"*)
    ok "a reader of a whole file that stops before its end is said where it stopped" ;;
  *) bad "a reader of a whole file that stops before its end is said where it stopped" "exit $rc: $out" ;;
esac

# ---- what a reader generates is located where it came from -----------------------
# rd.rules generates Coil in front of the guest file's text and a line directive
# placing that text back at the file's line 1, so a panic and a diagnostic in it
# name the guest file's own line and column.
lfile=$R/located_project/src/grammar.rules
lline=$(grep -n 'panic "rule failed"' "$lfile" | cut -d: -f1)
lcol=$(awk -v L="$lline" 'NR==L {print index($0, "(panic") }' "$lfile")
out=$(cd $R/located_project && "$COIL" run 2>&1); rc=$?
case "$rc|$out" in
  "134|"*"panic: rule failed"*"src/grammar.rules:$lline:$lcol"*) ok "located: a panic in generated text is at the guest file's line" ;;
  *) bad "located: a panic in generated text is at the guest file's line" "exit $rc, want 134 at $lline:$lcol: $out" ;;
esac
cp -R $R/located_project "$WORK/located"
sed -i.bak 's/(panic "rule failed")/(+ n "x")/' "$WORK/located/src/grammar.rules"
lcol=$(awk -v L="$lline" 'NR==L {print index($0, "\"x\"") }' "$WORK/located/src/grammar.rules")
out=$(cd "$WORK/located" && "$COIL" check 2>&1); rc=$?
case "$rc|$out" in
  "1|"*"has type String but expected i64"*"src/grammar.rules:$lline:$lcol"*) ok "located: a diagnostic in generated text is at the guest file's line" ;;
  *) bad "located: a diagnostic in generated text is at the guest file's line" "exit $rc, want 1 at $lline:$lcol: $out" ;;
esac

fi  # files
if part languages; then
# ---- readers of a nested form ------------------------------------------------------
# nested_project imports two readers' modules. `(sql/query …)` reads raw text with
# its own strings and comments, each holding a `)`, as a call of a function only
# the reader's module has; `(add/sum …)` adds numbers and Coil forms written after
# `~`, one of them an `(add/sum …)` of its own. 137 is 1+2+5+14+10+100+5.
out=$(cd $R/nested_project && "$COIL" run 2>&1); rc=$?
case "$rc|$out" in
  "0| select name, email from users -- a comment with a )"*"where note <> ')' and id = 3"*"137") ok "nested: readers read their lists, holes and all" ;;
  *) bad "nested: readers read their lists, holes and all" "exit $rc: $out" ;;
esac

# nested_case TEXT: check the module TEXT, written as src/main.coil of a copy of
# nested_project, and leave its output in $out and status in $rc.
nested_case() {
  rm -rf "$WORK/nested"; cp -R $R/nested_project "$WORK/nested"
  printf '%s\n' "$1" > "$WORK/nested/src/main.coil"
  out=$(cd "$WORK/nested" && "$COIL" check 2>&1); rc=$?
}
# where NEEDLE: the line:column of NEEDLE's first byte in the case's main.coil.
where() {
  awk -v N="$1" 'i = index($0, N) { print NR ":" i; exit }' "$WORK/nested/src/main.coil"
}
nested_expect() {
  local name=$1 needle=$2 at=$3
  case "$rc|$out" in
    "1|"*"$needle"*"src/main.coil:$at"*) ok "$name" ;;
    *) bad "$name" "exit $rc, want 1 with [$needle] at $at: $out" ;;
  esac
}

nested_case '(module nested.main)
(import "nested.sum" :as add)
(defn f [(y i64)] (-> i64) (add/sum 1 ~(+ y "s")))'
nested_expect "nested: an error in a hole is where the hole is" "has type String but expected i64" "$(where '"s"')"

nested_case '(module nested.main)
(import "nested.sum" :as add)
(defn f [] (-> String) (add/sum 1 2))'
nested_expect "nested: an error in what a reader made is at its list" "declared return type is String" "$(where '(add/sum 1')"

nested_case '(module nested.main)
(import "nested.sum" :as add)
(defn f [] (-> i64) (add/sum 1 2 ~x y))'
nested_expect "nested: a reader's own error is where it says" "sum: expected a number" "$(where ' y)' | awk -F: '{print $1 ":" $2 + 1}')"

nested_case '(module nested.main)
(import "nested.query" :as sql)
(defn f [] (-> String) (sql/query select (a, b'
nested_expect "nested: a list its reader reads to the end of the file is never closed" "\`(sql/query\` is never closed" "$(where '(sql/query select')"

# The module's other names are Coil, called as any function is: `byte-at`'s
# list holds a `)` in a string, which a reader would have read otherwise.
nested_case '(module nested.main)
(import "nested.sum" :as add)
(defn f [] (-> i64) (add/byte-at ")" 0))'
[ "$rc" = 0 ] && ok "nested: a name of a reader's module that is no reader is Coil" || bad "nested: a name of a reader's module that is no reader is Coil" "exit $rc: $out"

# A reader cannot read a list of a file its module is loaded through: its own,
# or one its module imports.
nested_case '(module nested.main)
(import "nested.main" :as me)
(import "coil.readers" :as readers)
(defstruct Raw [])
(impl readers/Reader Raw
  (read [(self Raw) (input readers/Input)] (-> readers/Read) (readers/Read::Done :form `1 :end (.at input))))
(const raw (Raw))
(defn f [] (-> i64) (me/raw))'
nested_expect "nested: a reader cannot read a list of its own file" "names the reader nested.main/raw, which cannot read this list" "$(where '(me/raw')"
nested_case '(module nested.main)
(import "nested.loop" :as loop)
(import "coil.readers" :as readers)
(defstruct Raw [])
(impl readers/Reader Raw
  (read [(self Raw) (input readers/Input)] (-> readers/Read) (readers/Read::Done :form `1 :end (.at input))))
(const raw (Raw))'
printf '(module nested.loop)\n(import "nested.main" :as m)\n(defn g [] (-> i64) (m/raw))\n' > "$WORK/nested/src/loop.coil"
out=$(cd "$WORK/nested" && "$COIL" check 2>&1); rc=$?
case "$rc|$out" in
  "1|"*"names the reader nested.main/raw, which cannot read this list"*"src/loop.coil:3:21"*) ok "nested: a reader cannot read a list of a module its module imports" ;;
  *) bad "nested: a reader cannot read a list of a module its module imports" "exit $rc: $out" ;;
esac

# Discovering that bind/ordinary is a function loads bind before use,
# reversing their ordinary import order. Both macro calls need the defn
# in bind, expanded only after its own imports. A failed lookup must also
# keep the error in use instead of hiding it behind a missing function.
mkdir -p "$WORK/cycle/src"
cp "$R/nested_project/Coil.toml" "$WORK/cycle/"
cat > "$WORK/cycle/src/main.coil" <<'COIL'
(module nested.main)
(import "nested.use" :as use)
(import "nested.bind" :as bind)
(defn main [] (-> i64) (+ (bind/ordinary) (use/first) (use/second)))
COIL
cat > "$WORK/cycle/src/bind.coil" <<'COIL'
(module nested.bind)
(import "nested.use" :as use)
(import "coil.readers" :as readers)
(defn emit [(name Code)] (-> Code) `(defn ~name [] (-> i64) 3))
(defn known [] (-> i64) 4)
(def number (comptime (known)))
(defn ordinary [] (-> i64) number)
COIL
cat > "$WORK/cycle/src/use.coil" <<'COIL'
(module nested.use)
(import "nested.bind" :as bind :use [emit])
(bind/emit first)
(emit second)
COIL
out=$(cd "$WORK/cycle" && "$COIL" run 2>&1); rc=$?
[ "$rc" = 10 ] && ok "nested: macro declarations in an import cycle" || bad "nested: macro declarations in an import cycle" "exit $rc: $out"
echo '(bind/missing nope)' >> "$WORK/cycle/src/use.coil"
out=$(cd "$WORK/cycle" && "$COIL" check 2>&1); rc=$?
case "$rc|$out" in
  "1|"*"top-level macro 'bind/missing' is not in scope"*"src/use.coil:5:2"*) ok "nested: preserve a failed import's diagnostic" ;;
  *) bad "nested: preserve a failed import's diagnostic" "exit $rc: $out" ;;
esac

# A whole-program transform reindexes imported modules. The imported language
# reader must still be available to read the next definition.
nested_case '(module nested.main)
(import "coil.language" :as lang)
(import "coil.meta" :as meta)
(defn same [(modules Code)] (-> Code) `(do ~@modules))
(meta/register-transform-once same)
(lang/language digits syntax start Digit; Digit = $([0-9]);)
(defn main [] (-> i64) (digits 7))'
[ "$rc" = 0 ] && ok "language: reader survives a whole-program transform" || bad "language: reader survives a whole-program transform" "$out"

# coil.language: a language defined in a file and used below it. The text of each
# may hold what Coil reads otherwise (`)`, an apostrophe, `;`), and a comment
# that looks like a definition is none. A tag is a call of a function (plus) or a
# macro (all, given its captures unexpanded), or is given its text (word), and
# `$` is Coil: here a local variable, a number, and a name next to an operator.
nested_case '(module nested.main)
(import "coil.language" :as lang)
; the old (lang/language calc was worse
(lang/language calc  # a comment with a ) and an apostrophe: it'"'"'s
  syntax start Sum;
  space Space;
  Sum = @plus(Atom "+" Space Sum) | Atom;
  Atom = $([0-9]+ | [a-z]+) Space | @word("<" @text([^>]*) ">") Space | "(" Space Sum ")" Space;
  Space = ([ \n] | ";" [^\n]*)*;)
(lang/language steps
  syntax start All;
  All = Space @all-of(Step*);
  Step = @go("go" Space $([0-9]+)) Space | @turn-left("left") Space;
  Space = [ \n]*;)
; (lang/language calc again
(defn plus [(a i64) (b i64)] (-> i64) (+ a b))
(defn text [(s String)] (-> String) s)
(defn word [(s String)] (-> i64) (len s))
(defn all-of [& (moves Code)] (-> Code)
  (let [(mut sum) `0] (for [s (iter moves)] (set! sum `(+ ~sum ~s))) sum))
(defn go [(n i64)] (-> i64) n)
(defn turn-left [(s String)] (-> i64) (len s))
(defn main [] (-> i64)
  (let [x 10]
    (println "{} {}" (calc x+(2 + 3) ; a guest comment )
                           + 1) (calc x + <it'"'"'s ))>))
    (println "{} {}" (steps go 10 left go 20) (steps)))
  0)'
out=$(cd "$WORK/nested" && "$COIL" run 2>&1); rc=$?
[ "$rc|$out" = "0|16 17
34 0" ] && ok "language: defined and used in one file" || bad "language: defined and used in one file" "exit $rc: $out"

# nested.calc's language, in another file: a tag is nested.calc's function or
# macro, whatever `plus` is here and though it is not exported, and `$` is this
# file's. A language of this file's own may stand beside it.
nested_case '(module nested.main)
(import "coil.language" :as lang)
(import "nested.calc" :as c)
(lang/language shout syntax start A; A = @plus([a-z]+);)
(defn plus [(s String)] (-> i64) (len s))
(defn main [] (-> i64)
  (let [x 10]
    (println "{} {} {} {}" (c/calc x + 2 * (3 + 4)) (c/calc x*2) (shout abcd) (c/double 4)))
  0)'
out=$(cd "$WORK/nested" && "$COIL" run 2>&1); rc=$?
[ "$rc|$out" = "0|24 20 4 8" ] && ok "language: another file imports it" || bad "language: another file imports it" "exit $rc: $out"
# A tag named call makes (call …), the built-in form, whatever the language's
# module names call: what goes wrong says so, and that a macro it reaches is
# not expanded.
nested_case '(module nested.main)
(import "nested.tags" :as t)
(defn main [] (-> i64) (t/loop while 1 2) 0)'
cat > "$WORK/nested/src/tags.coil" <<'COIL'
(module nested.tags)
(import "coil.language" :as lang)
(lang/language loop syntax start A; A = @call($("while") " " $([0-9]+) " " $([0-9]+));)
(defn call [(f Code) (x Code) (y Code)] (-> Code) `(~f ~x ~y))
COIL
out=$(cd "$WORK/nested" && "$COIL" check 2>&1); rc=$?
case "$rc|$out" in
  "1|"*"= note: \`coil.control.while\` is a macro, but \`(call …)\` calls it as a plain function"*"= help: give \`nested.tags.call\` another name"*) ok "language: a tag named call is said to make the built-in form" ;;
  *) bad "language: a tag named call is said to make the built-in form" "exit $rc: $out" ;;
esac
nested_case '(module nested.main)
(import "nested.calc" :as c)
(defn f [(str String)] (-> i64) (c/calc 1 + 2*str))'
nested_expect "language: an error in an imported one's text is reported there" "String" "$(where 'str))')"

# language_case NAME NEEDLE AT BODY: BODY, below the language `sums`, is refused
# with NEEDLE at AT, a text in it whose first byte is the place.
language_case() {
  nested_case "(module nested.main)
(import \"coil.language\" :as lang)
(lang/language sums
  syntax start Sum;
  Sum = @plus(Atom \"+\" Space Sum) | Atom;
  Atom = \$([0-9]+ | [a-z]+ | \"(\") Space;
  Space = [ \\n]*;)
(defn plus [(a i64) (b i64)] (-> i64) (+ a b))
$4"
  nested_expect "language: $1" "$2" "$(where "$3")"
}
language_case "a syntax error is where the text goes wrong" "expected one of character in class" "* 2" '(defn f [] (-> i64) (sums 1 + * 2))'
language_case "what follows the text is no part of it" "expected one of character in class, '+', ')'" "2))" '(defn f [] (-> i64) (sums 1 2))'
language_case "a name in the text is reported there" "unbound variable 'zed'" "zed" '(defn f [] (-> i64) (sums 1 + zed))'
language_case "a type error in the text is reported there" "has type String but expected i64" "str)" '(defn f [(str String)] (-> i64) (sums 1+str))'
language_case "two of one name are refused" "already has a language named sums" "sums syntax" '(lang/language sums syntax start A; A = "a";)'
language_case "a language is a definition its module may have one of" "declared more than once" "(lang/language sums" '(defn sums [] (-> i64) 1)'
language_case "a grammar's mistake is reported where it is, unused" "undefined rule" "Missing" '(lang/language other syntax start A; A = Missing;)'
language_case "its text is one form" "captures 2 forms here" "7 8" '(lang/language two syntax start A; A = $([0-9]) " " $([0-9]);)
(defn f [] (-> i64) (two 7 8))'

# coil fmt and coil balance keep what a nested reader reads as it is written,
# where the compiler says it is, and lay out or repair the Coil around it.
nested_case '(module nested.main)
(import "nested.query" :as sql)
(import "nested.sum" :as add)
(defn   users [] (-> String)
      (sql/query select (a, b) from t -- a ) here
         where x = 3))
(defn total [(x i64)] (-> i64) (let [z    (add/sum 1 ~x)] (+ z  (add/sum 2, 3))))'
want='(module nested.main)
(import "nested.query" :as sql)
(import "nested.sum" :as add)

(defn users [] (-> String)
  (sql/query select (a, b) from t -- a ) here
         where x = 3))

(defn total [(x i64)] (-> i64)
  (let [z (add/sum 1 ~x)] (+ z (add/sum 2, 3))))'
out=$(cd "$WORK/nested" && "$COIL" fmt --stdout src/main.coil 2>&1); rc=$?
[ "$rc|$out" = "0|$want" ] && ok "nested: fmt lays out what is around a reader's text, and keeps the text" \
  || bad "nested: fmt lays out what is around a reader's text, and keeps the text" "exit $rc: $out"

nested_case '(module nested.main)
(import "nested.query" :as sql)
(defn f [] (-> i64)
  (+ 1 2)
(defn users [] (-> String)
  (sql/query select ((a from t -- )
    )))'
out=$(cd "$WORK/nested" && "$COIL" balance src/main.coil 2>&1); rc=$?
case "$rc|$out" in
  "0|"*"(+ 1 2))"*"(sql/query select ((a from t -- )
    ))))") ok "nested: balance repairs the Coil around a reader's text, and not the text" ;;
  *) bad "nested: balance repairs the Coil around a reader's text, and not the text" "exit $rc: $out" ;;
esac

nested_case '(module nested.main)
(import "nested.query" :as sql)
(defn users [] (-> String)
  (sql/query select (a from t -- ))))'
out=$(cd "$WORK/nested" && "$COIL" balance src/main.coil 2>&1); rc=$?
case "$rc|$out" in
  "2|"*"cannot repair this file"*"src/main.coil:$(where '(sql/query')") ok "nested: balance does not guess at a list its reader cannot read" ;;
  *) bad "nested: balance does not guess at a list its reader cannot read" "exit $rc: $out" ;;
esac

# ---- a reader an import names -------------------------------------------------------
# using_project has no [readers]: two modules import one file :using a reader,
# named through an alias in one and by a :use in the other; and a file is read in a
# language (lang/language …) defined.
out=$(cd $R/using_project && "$COIL" run 2>&1); rc=$?
[ "$rc|$out" = "0|80 1920
local host/8081" ] && ok "using: imports name what reads a file" || bad "using: imports name what reads a file" "exit $rc: $out"

# using_case FORMS: run FORMS as the body of src/main.coil in a copy of
# using_project, with its [readers] those of $READERS.
READERS=""
using_case() {
  rm -rf "$WORK/nested"; cp -R $R/using_project "$WORK/nested"
  printf '%s' "$READERS" >> "$WORK/nested/Coil.toml"
  printf '(module chosen.main)\n%s\n' "$1" > "$WORK/nested/src/main.coil"
  out=$(cd "$WORK/nested" && "$COIL" run 2>&1); rc=$?
}
using_case '(import "chosen.data.screen.defs" :using chosen.defs/tenfold :as screen)
(defn main [] (-> i64) (println "{}" (+ screen/width 0)) 0)'
[ "$rc|$out" = "0|800" ] && ok "using: a reader in full, a value that carries something" || bad "using: a reader in full, a value that carries something" "exit $rc: $out"

# One language reads a list and a file.
using_case '(import "chosen.conf" :as conf)
(import "chosen.data.server.conf" :using conf/conf :as server)
(conf/conf mine: 2)
(defn main [] (-> i64) (println "{}" (+ mine server/port)) 0)'
[ "$rc|$out" = "0|8082" ] && ok "using: a language reads a list and a file" || bad "using: a language reads a list and a file" "exit $rc: $out"

# conf_case NAME TEXT NEEDLE AT: the file TEXT, in that language, is refused at AT.
conf_case() {
  rm -rf "$WORK/nested"; cp -R $R/using_project "$WORK/nested"
  printf "$2" > "$WORK/nested/src/data/server.conf"
  out=$(cd "$WORK/nested" && "$COIL" run 2>&1); rc=$?
  case "$rc|$out" in
    "1|"*"$3"*"data/server.conf:$4"*) ok "using: $1" ;;
    *) bad "using: $1" "exit $rc, want 1 with [$3] at $4: $out" ;;
  esac
}
conf_case "a file not in its language is refused where it stops" 'host = a\nport 80\n' "expected one of" 2:6
conf_case "what a file's text names is reported there" 'host = a\nport: zed\n' "unbound variable 'zed'" 2:7

# A form a language's tag makes is placed at the text it stands for
# (primitive/code-at): a mistake in the form itself, here a macro given more
# than it takes, is said there.
rm -rf "$WORK/nested"; cp -R $R/using_project "$WORK/nested"
cat > "$WORK/nested/src/tagged.coil" <<'COIL'
(module chosen.tagged)
(import "coil.language" :as lang)
(lang/language pairs syntax start F; F = Skip (@one($([a-z]+) " " $([0-9]+)) Skip)* !.; Skip = [\n]*;)
(defn one [(name Code)] (-> Code) `(const ~name 1))
COIL
printf '\n\nb 2\n' > "$WORK/nested/src/data/nums.pairs"
printf '(module chosen.main)\n(import "chosen.tagged" :as t)\n(import "chosen.data.nums.pairs" :using t/pairs :as nums)\n(defn main [] (-> i64) 0)\n' > "$WORK/nested/src/main.coil"
out=$(cd "$WORK/nested" && "$COIL" run 2>&1); rc=$?
case "$rc|$out" in
  "1|"*"data/nums.pairs:3:1"*) ok "using: a form a tag makes is where its text is" ;;
  *) bad "using: a form a tag makes is where its text is" "exit $rc, want 1 at 3:1: $out" ;;
esac

MAIN='(defn main [] (-> i64) 0)'
using_case '(import "chosen.data.scren.defs" :using chosen.defs/Defs :as screen)
'"$MAIN"
nested_expect "using: a name no file has by its place is said so" "src/data/people.json is chosen.data.people.json" "$(where '(import "chosen.data')"
using_case '(import "chosen.data.screen.defs" :using Defs :as screen)
'"$MAIN"
nested_expect "using: a bare name no import brings in" "no import of this file brings in Defs by name" "$(where 'Defs')"
using_case '(import "chosen.data.screen.defs" :using chosen.defs/Deffs :as screen)
'"$MAIN"
nested_expect "using: a reader its module has none of" "chosen.defs defines no Deffs" "$(where '(import "chosen.data')"
using_case '(import "chosen.data.screen.defs" :using chosen.main/Own :as screen)
'"$MAIN"
nested_expect "using: a file cannot be read by a reader of the module importing it" "chosen.main is still being loaded" "$(where 'chosen.main/Own')"
# A module has one reader, whatever order its imports are in.
using_case '(import "chosen.data.screen.defs" :using chosen.defs/tenfold :as screen)
(import "chosen.area" :as area)
'"$MAIN"
case "$rc|$out" in
  "1|"*"already read with chosen.defs/tenfold, and this import names chosen.defs/Defs"*) ok "using: two readers of one module are refused" ;;
  *) bad "using: two readers of one module are refused" "exit $rc: $out" ;;
esac
using_case '(import "chosen.area" :as area)
(import "chosen.data.screen.defs" :as screen)
'"$MAIN"
nested_expect "using: an import that leaves the reader out is told it" "add :using chosen.defs/Defs" "$(where '(import "chosen.data')"
# [readers] is what an import that names none means.
READERS='[readers]
".defs" = "chosen.defs/tenfold"
'
using_case '(import "chosen.data.screen.defs" :as screen)
(defn main [] (-> i64) (println "{}" (+ screen/width 0)) 0)'
[ "$rc|$out" = "0|800" ] && ok "using: an import that names no reader has the one of [readers]" || bad "using: an import that names no reader has the one of [readers]" "exit $rc: $out"
using_case '(import "chosen.data.screen.defs" :using chosen.defs/Defs :as screen)
(defn main [] (-> i64) (println "{}" (+ screen/width 0)) 0)'
[ "$rc|$out" = "0|80" ] && ok "using: an import's reader stands before [readers]" || bad "using: an import's reader stands before [readers]" "exit $rc: $out"

# With no Coil.toml a file is named from the directory of the program's.
mkdir -p "$WORK/lone/data"; cp $R/using_project/src/data/screen.defs "$WORK/lone/data/"
sed 's/chosen\.defs/defs/' $R/using_project/src/defs.coil > "$WORK/lone/defs.coil"
printf '(module lone)\n(import "data.screen.defs" :using defs/Defs :as screen)\n(defn main [] (-> i64) (println "{}" (+ screen/height 0)) 0)\n' > "$WORK/lone/lone.coil"
expect "using: a program with no Coil.toml" 0 "24" "$COIL" run "$WORK/lone/lone.coil"

fi  # languages
if part loom; then
# ---- what Loom refuses outside unsafe -------------------------------------------
# tests/readers/loom/refused.txt: each case a program and what its refusal says,
# all of it; or, of one that is allowed, `exit N` or `says TEXT` as it is run.
LOOM=$WORK/loom
mkdir -p "$LOOM"
cat > "$LOOM/Coil.toml" <<EOF
[package]
name = "refused"
entry = "main.coil"
source-roots = [".", "$PWD/src/compiler/dsls"]
exclude = ["$PWD/src/compiler/dsls/*.syntax"]
[readers]
".loom" = "loom.reader/reader"
".syntax" = "coil.langkit.syntax/reader"
[modules]
"refused.x" = "x.loom"
"refused.c" = "c.loom"
EOF
echo 'extern fn calloc(count: i64, size: i64) -> Ptr[i8];' > "$LOOM/c.loom"
printf '(module refused.g)\n(defstruct Here [])\n(defstruct Box [M] [(n i64) (of M)])\n(defn boxed [(n i64)] (-> (Box Here)) (Box :n n :of (Here)))\n' > "$LOOM/g.coil"
printf '(module refused.main)\n(import "refused.x" :as x)\n(defn main [] (-> i64) (x/main))\n' > "$LOOM/main.coil"
loom_run() { (cd "$LOOM" && "$@"); }
loom_case() {
  [ -n "$name" ] || return 0
  if [ "${needle#exit }" != "$needle" ]; then expect "loom: $name" "${needle#exit }" "" loom_run "$COIL" run; return; fi
  if [ "${needle#says }" != "$needle" ]; then expect "loom: $name" 0 "${needle#says }" loom_run "$COIL" run; return; fi
  local out rc want
  out=$(loom_run "$COIL" check 2>&1); rc=$?
  [ "$rc" = 1 ] || { bad "loom: $name" "exit $rc, want 1: $out"; return; }
  while [ -n "$needle" ]; do
    want=${needle%% | *}
    case "$out" in *"$want"*) ;; *) bad "loom: $name" "output lacks [$want]: $out"; return ;; esac
    [ "$want" = "$needle" ] && break
    needle=${needle#* | }
  done
  ok "loom: $name"
}
name=
while IFS= read -r line; do
  case "$line" in
    "== "*) loom_case; name=${line#== }; needle=${name##* :: }; name=${name%% :: *}; : > "$LOOM/x.loom" ;;
    *) printf '%s\n' "$line" >> "$LOOM/x.loom" ;;
  esac
done < tests/readers/loom/refused.txt
loom_case

# What threads that share a region make in it (loom.region: share!): each byte is
# checked, so it fails when the region's lock is not taken.
SHARED=$WORK/shared-region
mkdir -p "$SHARED"
sed -e 's/"main.coil"/"shared_region.coil"/' -e '/^"refused\./d' "$LOOM/Coil.toml" > "$SHARED/Coil.toml"
cp tests/readers/loom/shared_region.coil "$SHARED/"
shared_run() { (cd "$SHARED" && "$COIL" run); }
expect "loom: storage of a region threads share" 0 "shared region: 4 rounds of 9 threads" shared_run
expect "loom: the same, all that regions remember checked" 0 "shared region: 4 rounds of 9 threads" \
  env LOOM_REGION_DEBUG=1 bash -c 'cd "$1" && "$2" run' _ "$SHARED" "$COIL"
expect "loom: memory another thread's region remembers, given back" 134 "a region of another thread still remembers" \
  bash -c 'cd "$1" && "$2" build -o elsewhere && LOOM_REGION_DEBUG=1 GIVEN_BACK_ELSEWHERE=1 ./elsewhere' _ "$SHARED" "$COIL"

# ---- a precompiled reader ---------------------------------------------------------
if out=$(python3 scripts/tests/provider-artifacts.py "$COIL" 2>&1); then
  printf '%s\n' "$out" | grep '^ok'
else
  bad "provider artifacts" "$out"
fi

fi  # loom
if [ "$fail" = 0 ]; then echo "readers: PASS"; else echo "readers: FAILED"; exit 1; fi
