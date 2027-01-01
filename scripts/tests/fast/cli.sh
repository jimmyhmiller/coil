#!/usr/bin/env bash
# The command-line contract: what a user sees when they run `coil`.
#
#   scripts/tests/fast/cli.sh <section>      one section (the FAST harness runs each as a step)
#   scripts/tests/fast/cli.sh all            every section, in order
#
# The compiler is $COIL (the harness also puts it first on PATH as `coil`).
# Temporary files go in a fresh directory under $COIL_TEST_SCRATCH, removed on exit.
# Each check prints `ok — name` or `FAIL — name` and why; the section exits 1 if any
# check failed.
#
# Two ways a shell check reports a result it never established (AGENTS.md):
#   - never `grep -q` at the end of a pipeline: capture into a variable, then match;
#   - before concluding something is absent, prove the output it is absent from exists.
set -uo pipefail
. "$(dirname "$0")/../../compiler/clear-project-config.sh"
cd "$(dirname "$0")/../../.."
ROOT=$PWD

SECTIONS="run repl usage reference new-project check fmt lint objects native cir-ownership cir-copies cross cimport cexport
debuginfo sanitizers safety-traps debug-checks debug-allocator crash test-runner fuzz"

SECTION=${1:-}
if [ -z "$SECTION" ]; then
  echo "usage: $0 <section>|all"; echo "sections:" $SECTIONS; exit 2
fi
COIL=${COIL:-$(command -v coil)}
[ -n "$COIL" ] && [ -x "$COIL" ] || { echo "cli.sh: no compiler (set COIL)"; exit 2; }
COIL=$(cd "$(dirname "$COIL")" && pwd)/$(basename "$COIL")

SCRATCH=${COIL_TEST_SCRATCH:-${TMPDIR:-/tmp}}
T=$(mktemp -d "${SCRATCH%/}/cli-$SECTION.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT

HOST_OS=$(uname -s)
HOST_ARCH=$(uname -m)
FAIL=0
PASSED=0

ok()  { echo "  ok   — $1"; PASSED=$((PASSED + 1)); }
bad() { echo "  FAIL — $1"; printf '         %s\n' "$(printf '%s' "$2" | head -c 1500)"; FAIL=1; }

# expect_rc <want> <name> <cmd...>
expect_rc() {
  local want=$1 name=$2; shift 2
  local out rc
  out=$("$@" 2>&1); rc=$?
  [ "$rc" = "$want" ] && ok "$name" || bad "$name" "want exit $want, got $rc: $out"
}
# expect_out <extended regex> <name> <cmd...>    (the command's stdout+stderr must match)
expect_out() {
  local want=$1 name=$2; shift 2
  local out
  out=$("$@" 2>&1)
  if [ -n "$out" ] && grep -qE -- "$want" <<<"$out"; then ok "$name"; else bad "$name" "want /$want/, got: $out"; fi
}
# expect_rc_out <want-rc> <regex> <name> <cmd...>
expect_rc_out() {
  local want=$1 regex=$2 name=$3; shift 3
  local out rc
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" = "$want" ] && grep -qE -- "$regex" <<<"$out"; then ok "$name"
  else bad "$name" "want exit $want and /$regex/, got exit $rc: $out"; fi
}
# expect_crash <regex> <name> <cmd...>    a program that was BUILT and then died on a signal
expect_crash() {
  local want=$1 name=$2; shift 2
  local out rc flat
  out=$("$@" 2>&1); rc=$?
  flat=$(tr '\n' ' ' <<<"$out")
  if [ "$rc" -ge 128 ] && grep -qE -- "$want" <<<"$flat"; then ok "$name"
  else bad "$name" "want a signal and /$want/, got exit $rc: $out"; fi
}
# build <source> <out> [flags...]    fails the section loudly if it does not build
build() {
  local src=$1 out=$2; shift 2
  local log
  log=$("$COIL" build "$src" -o "$out" "$@" 2>&1) && [ -x "$out" ] && return 0
  bad "builds: $(basename "$src") $*" "$log"
  return 1
}

printf '(defn main [] (-> i64) 7)\n' > "$T/seven.coil"
printf '(extern abort :cc (coil.cc.NativeCc::C) [] (-> void))\n(defn main [] (-> i64) (abort) 0)\n' > "$T/abort.coil"
printf '(defn main [] (-> i64) (bad-fn 3))\n' > "$T/broken.coil"

# ---------------------------------------------------------------------------
section_run() {
  # include-str is replaced as a file loads, whatever form holds it: a def, and a
  # top-level macro's argument, whose helper reads a constant of its own module.
  mkdir -p "$T/embed/src"
  printf '[package]\nname = "embed"\nentry = "src/main.coil"\n' > "$T/embed/Coil.toml"
  printf 'abc' > "$T/embed/src/embedded.txt"
  cat > "$T/embed/src/gen.coil" <<'EOF'
(module embed.gen)
(import "coil.primitive" :as primitive)
(const FACTOR 2)
(defn factor [] (-> i64) FACTOR)
(defn report-size [(text Code)] (-> Code)
  (println "generator saw {} bytes, factor {}" (len (primitive/code-str text)) (factor))
  `(do))
EOF
  cat > "$T/embed/src/main.coil" <<'EOF'
(module embed.main)
(import "embed.gen" :as gen)
(def text (include-str "embedded.txt"))
(gen/report-size (include-str "embedded.txt"))
(defn main [] (-> i64) (len text))
EOF
  expect_rc_out 3 'generator saw 3 bytes, factor 2' "include-str in a def and in a top-level macro's argument" \
    bash -c 'cd "$1" && "$2" run' _ "$T/embed" "$COIL"

  # A program is not a compiler: it gets the environment coil was given, without the
  # project configuration coil applied to itself.
  mkdir -p "$T/run-env/src"
  printf '[package]\nname = "runenv"\nentry = "src/main.coil"\n' > "$T/run-env/Coil.toml"
  printf '(module runenv.main)\n(import "coil.libc" :as libc)\n(defn main [] (-> i64) (if (= (cast i64 (libc/getenv c"COIL_PACKAGE_NAME")) 0) 0 3))\n' > "$T/run-env/src/main.coil"
  expect_rc 0 "run does not hand a project's configuration to its program" bash -c 'cd "$1" && "$2" run' _ "$T/run-env" "$COIL"
  expect_rc 3 "run hands its program what the user set" env COIL_PACKAGE_NAME=mine "$COIL" run "$T/run-env/src/main.coil"
  expect_rc 7 "run passes the program's exit status through" "$COIL" run "$T/seven.coil"
  printf '%s\n' '(module nothing)' '(defn main [] (-> void) (println "done"))' > "$T/nothing.coil"
  expect_rc 0 "a main that gives nothing ends with 0, native" "$COIL" run "$T/nothing.coil" --backend native
  expect_rc 0 "a main that gives nothing ends with 0, LLVM" "$COIL" run "$T/nothing.coil" --backend llvm -O2
  expect_rc_out 134 'signal 6 \(SIGABRT\)' "run reports a signal death as 128+signo and names it" \
    "$COIL" run "$T/abort.coil"

  cat > "$T/argv.coil" <<'EOF'
(module run-argv)
(import "coil.args" :as args)
(defn main [(argc i32) (argv (ptr (ptr i8)))] (-> i64)
  (args/init! argc argv)
  (for [i (range 1 (args/count))] (println "[{}]" (args/nth i)))
  (args/count))
EOF
  local out rc
  out=$("$COIL" run "$T/argv.coil" -- -o child-output --backend nonexistent --use nope -g 2>&1); rc=$?
  if [ "$rc" = 8 ] && [ "$out" = "$(printf '[-o]\n[child-output]\n[--backend]\n[nonexistent]\n[--use]\n[nope]\n[-g]')" ]; then
    ok "every argument after -- reaches the program verbatim"
  else
    bad "every argument after -- reaches the program verbatim" "exit $rc: $out"
  fi
  [ ! -e child-output ] && [ ! -e "$T/child-output" ] \
    && ok "a child's -o does not select the build output" \
    || bad "a child's -o does not select the build output" "child-output was written"

  # `-o OUT` puts the executable at OUT and runs it from there; the user's OUT stays.
  rm -f "$T/run-out"
  expect_rc 7 "run -o OUT builds OUT and runs it" "$COIL" run "$T/seven.coil" -o "$T/run-out"
  [ -x "$T/run-out" ] && ok "run -o keeps the executable it was asked for" \
                      || bad "run -o keeps the executable it was asked for" "$T/run-out is missing"
  # A Code-signed main is a metaprogram run whatever annotations it carries. The
  # source it prints keeps two fresh identifiers apart, and stdin it reads is a
  # registered source whether it is named `-` or implied.
  printf '(module run-annotated)\n(defannotation flag bool)\n(defn main ::flag true [] (-> Code) (quote (value 42)))\n' > "$T/annotated-main.coil"
  out=$("$COIL" run "$T/annotated-main.coil" 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$out" = "(value 42)" ] && ok "run: an annotated Code-signed main is a metaprogram run" \
    || bad "run: an annotated Code-signed main is a metaprogram run" "exit $rc: $out"
  cat > "$T/fresh-main.coil" <<'EOF'
(module fresh-runner)
(import "coil.primitive" :as p)
(defn main [] (-> Code)
  (let [x (p/fresh-identifier "tmp") y (p/fresh-identifier "tmp")]
    `(do (module generated)
         (defn main [] (-> i64) (let [~x 1 ~y 2] (+ ~x ~y))))))
EOF
  if "$COIL" run "$T/fresh-main.coil" > "$T/fresh-generated.coil" 2>&1; then
    expect_rc 3 "run: a Code main's printed source keeps fresh identifiers apart" "$COIL" run "$T/fresh-generated.coil"
  else
    bad "run: a Code main's printed source keeps fresh identifiers apart" "$(cat "$T/fresh-generated.coil")"
  fi
  cat > "$T/stdin-main.coil" <<'EOF'
(module stdin-reflection)
(import "coil.primitive" :as p)
(defn main [(input Code)] (-> Code)
  (let [node (p/code-nth input 0)]
    `(at ~(p/code-file node) ~(p/code-line node) ~(p/code-col node))))
EOF
  out=$(printf '\n  hello' | "$COIL" run "$T/stdin-main.coil" 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$out" = '(at "/dev/stdin" 2 3)' ] && ok "run: implied stdin is a source to code-file and code-line" \
    || bad "run: implied stdin is a source to code-file and code-line" "exit $rc: $out"

  # Tail calls a million deep at -O0, where no optimizer rescues a plain call:
  # one passes a pointer it read through its incoming pointer, one never returns
  # (the checker follows its call with a loop). A frame per call overflows the
  # stack long before either finishes.
  cat > "$T/tail.coil" <<'EOF'
(module run-tail)
(import "coil.cc" :as cc)
(extern exit :cc (cc/NativeCc::C) [i32] (-> never))
(extern malloc :cc (cc/NativeCc::C) [u64] (-> (ptr u8)))
(defstruct Node [(next (ptr Node))])
(defn walk :cc (cc/NativeCc::Tail) [(p (ptr Node)) (count i64)] (-> i64)
  (if (= (cast i64 p) 0) count (walk (.next p) (+ count 1))))
(defn descend [(n i64) (code i32)] (-> never)
  (if (= n 0) (exit code) (descend (- n 1) code)))
(defn main [] (-> i64)
  (let [(mut head) (cast (ptr Node) 0)]
    (for [_ (range 0 1000000)]
      (let [n (claim (ptr Node) (malloc 8))]
        (set! (.next n) head)
        (set! head n)))
    (descend 1000000 (if (= (walk head 0) 1000000) 42 1))))
EOF
  if build "$T/tail.coil" "$T/tail" -O0; then
    expect_rc 42 "-O0 tail calls that pass a pointer or never return run in constant stack" "$T/tail"
  fi
  expect_rc 42 "the interpreter runs those tail calls in constant stack too" "$COIL" interp "$T/tail.coil"
  if [ "$HOST_ARCH" = arm64 ] && build "$T/tail.coil" "$T/tail-arm64" --backend native; then
    expect_rc 42 "the native backend runs a never-returning self tail call as a jump" "$T/tail-arm64"
  fi
}

# ---------------------------------------------------------------------------
section_repl() {
  local out rc
  # An unknown `:` command is its own error, not the last submission's again.
  out=$(printf '(+ 1 "a")\n:foo\n' | "$COIL" repl 2>&1 >/dev/null); rc=$?
  case "$out" in
    *"argument 2 to '+'"*"error: unknown JIT session command"*)
      case "$out" in
        *"argument 2 to '+'"*"argument 2 to '+'"*) bad "repl: an unknown command reports itself, not the previous failure" "$out" ;;
        *) ok "repl: an unknown command reports itself, not the previous failure" ;;
      esac ;;
    *) bad "repl: an unknown command reports itself, not the previous failure" "exit $rc: $out" ;;
  esac

  # The REPL: a definition, a call, a redefinition with the same signature
  # (coil.repl's Var policy), and the call again. Each definition records what
  # it reads in the session's dependency base.
  out=$(printf '(defn sq [(x i64)] (-> i64) (* x x))\n(sq 7)\n(defn sq [(x i64)] (-> i64) (+ x x))\n(sq 7)\n:q\n' \
          | "$COIL" repl 2>&1); rc=$?
  if [ "$rc" = 0 ] && grep -qx "coil> 49" <<<"$out" && grep -qx "coil> 14" <<<"$out"; then
    ok "the REPL defines, calls and redefines a function"
  else
    bad "the REPL defines, calls and redefines a function" "exit $rc: $out"
  fi

  # A pattern in a session, whose failure is coil.fail's function in place of the one it calls.
  out=$(printf '%s\n' '(defn two [(n i64)] (-> i64) (let [(mut xs) [1 2] [a b] (slice::new [i64] (data xs) n)] (+ a b)))' '(two 1)' | "$COIL" repl 2>&1)
  case "$out" in *"a pattern takes 2 elements, of a sequence of 1"*) ok "the REPL reports a pattern that does not fit" ;; *) bad "the REPL reports a pattern that does not fit" "$out" ;; esac

  # `:defs` lists the session's definitions in every module it was entered in,
  # and a type that contains itself through an accepted one is reported (the
  # check builds on the session's tables, so the cycle runs through the base).
  out=$(printf '%s\n' '(defn f [] (-> i64) 1)' '(module other)' '(defn g [] (-> i64) 2)' ':defs' \
          '(defstruct Node [(next (Option Node))])' ':q' | "$COIL" repl 2>&1); rc=$?
  if [ "$rc" = 0 ] && grep -q "^\(coil> \)*replsession\.f$" <<<"$out" && grep -q "^\(coil> \)*other\.g$" <<<"$out" \
     && grep -q "contains itself by value" <<<"$out"; then
    ok "the REPL lists definitions of every module and reports a type containing itself"
  else
    bad "the REPL lists definitions of every module and reports a type containing itself" "exit $rc: $out"
  fi

  # What the process's memory is used for, and nothing kept of a `:reset`.
  out=$( (for _ in 1 2 3 4; do printf ':reset\n:memory\n'; done; echo ':q') | "$COIL" repl 2>&1); rc=$?
  kept=$(sed -n 's/^  what the session knows: \([0-9]*\)\.\([0-9]\) MB$/\1\2/p' <<<"$out")
  if [ "$rc" = 0 ] && [ "$(wc -l <<<"$kept")" -eq 4 ] && [ $(($(tail -1 <<<"$kept") - $(sed -n 2p <<<"$kept"))) -le 5 ] \
     && grep -q "definitions of its own$" <<<"$out"; then
    ok "repl: :memory says what memory is used for, and a :reset leaves none of it"
  else
    bad "repl: :memory says what memory is used for, and a :reset leaves none of it" "exit $rc: $(tail -24 <<<"$out")"
  fi

  # Every top-level definition, multi-line ones included, is compiled into the
  # session and answered `; ok`, not just the `(def…` heads.
  out=$(printf '%s\n' '(defstruct Pair [(left i64) (right i64)])' '(impl Pair' '  (new [] (-> Pair)' \
          '    (Pair :left 4 :right 0)))' '(defalias P Pair)' '(.left (P::new))' ':q' \
          | "$COIL" repl 2>&1); rc=$?
  if [ "$rc" = 0 ] && [ "$(grep -c '; ok$' <<<"$out")" = 3 ] && grep -qx "coil> 4" <<<"$out" \
     && ! grep -q "error" <<<"$out"; then
    ok "the REPL answers impl and defalias with ; ok"
  else
    bad "the REPL answers impl and defalias with ; ok" "exit $rc: $out"
  fi

  # A value whose type has neither Debug nor Display prints from its structure
  # (coil.repl's print transform), also inside `Option`, whose Debug impl needs
  # Debug of its parameter. `comment` prints nothing, and println's value stays
  # unprinted. A function taking a sum by value is published under the
  # by-reference fnptr type its implementation has.
  out=$(printf '%s\n' '(defsum S (A [(n i64)]) (B))' \
          '(defstruct P [(x i64) (s S) (p (ptr i64))])' \
          '(P :x 1 :s (A 2) :p (cast (ptr i64) 0))' \
          '(defn s-value [(s S)] (-> i64) (match s (A [n] n) (B [] 0)))' \
          '(s-value (A 5))' \
          '(Some [(A 3) (B)])' \
          '(comment (not defined here))' \
          '(println "hi")' ':q' \
          | "$COIL" repl 2>&1); rc=$?
  if [ "$rc" = 0 ] && grep -qx "coil> (P :x 1 :s (A :n 2) :p #<(ptr i64) 0x0>)" <<<"$out" \
     && grep -qx "coil> (Some :val \[(A :n 3) (B)\])" <<<"$out" \
     && grep -qx "coil> 5" <<<"$out" \
     && grep -q "coil> hi$" <<<"$out" && ! grep -q "error\|(Ok" <<<"$out"; then
    ok "the REPL prints a value whose type has no Debug from its structure"
  else
    bad "the REPL prints a value whose type has no Debug from its structure" "exit $rc: $out"
  fi

  # A session's state lets go of what no accepted definition holds when its pool
  # is compacted (sources, expansion records, facts of dead nodes), and keeps what
  # one does: after enough submissions to compact it several times, an error in
  # what a macro of the first submission expands to is still shown in that macro.
  {
    printf '%s\n' ':compile (defn bad-mac [(c Code)] (-> Code) `(+ ~c "x"))'
    for k in $(seq 0 79); do
      if [ "$k" = 0 ]; then printf '%s\n' ":compile (defn grow [(x i64)] (-> i64) (+ x $k))"
      else printf '%s\n' ":compile (retire-defn grow) (defn grow [(x i64)] (-> i64) (+ x $k))"; fi
      printf '%s\n' '(grow 1)'
    done
    printf '%s\n' '(bad-mac 1)' '(grow 1)'
  } > "$T/compacted.in"
  out=$("$COIL" repl < "$T/compacted.in" 2>&1); rc=$?
  case "$out" in
    *"has type String but expected i64"*'(defn bad-mac [(c Code)] (-> Code) `(+ ~c "x"))'*"coil> 80"*)
      ok "repl: after the state is compacted, an error is still shown where an early submission wrote it" ;;
    *) bad "repl: after the state is compacted, an error is still shown where an early submission wrote it" "exit $rc: $(tail -12 <<<"$out")" ;;
  esac

  # coil repl --app: a project's app in a session of its own. One that shows no window
  # does what one with a window does: it holds the main thread in its run loop, is
  # drawn again after each accepted form, and stops when asked.
  local app="$T/live"
  mkdir -p "$app/src"
  printf '[package]\nname = "live"\nsource-roots = ["src"]\n' > "$app/Coil.toml"
  cat > "$app/src/still.coil" <<'EOF'
(module live.still)
(export repl-launch redraw repl-stop size)
(defn size [] (-> i64) 41)
(defn repl-launch [] (-> i64) (do (println "launched") 7))
(defn redraw [] (-> i64) (do (println "drawn") 0))
(defn repl-stop [] (-> i64) 0)
EOF
  out=$(cd "$T" && "$COIL" repl --app live.still </dev/null 2>&1); rc=$?
  [ "$rc" = 1 ] && [ "$out" = "error: coil repl --app needs a Coil.toml project" ] \
    && ok "repl --app: outside a project it says so" || bad "repl --app: outside a project it says so" "exit $rc: $out"
  out=$("$COIL" repl --app 2>&1 </dev/null); rc=$?
  [ "$rc" = 1 ] && case "$out" in *"usage: coil repl --app MODULE"*) true ;; *) false ;; esac \
    && ok "repl --app: it needs a module" || bad "repl --app: it needs a module" "exit $rc: $out"
  out=$(cd "$app" && "$COIL" repl --app live.still --backend native 2>&1 </dev/null); rc=$?
  [ "$rc" = 2 ] && case "$out" in *"it takes no --backend"*) true ;; *) false ;; esac \
    && ok "repl --app: it takes no --backend" || bad "repl --app: it takes no --backend" "exit $rc: $out"
  # Before :run the forms are the terminal's, and nothing is drawn.
  out=$(cd "$app" && printf '(+ 1 (app/size))\n:reset\n(+ 1 "a")\n:quit\n' | "$COIL" repl --app live.still 2>&1); rc=$?
  case "$rc:$out" in
    *drawn*|*launched*) bad "repl --app: forms run before the app does" "exit $rc: $out" ;;
    0:*"project live.still is loaded. Type :run"*42*"reset would invalidate the loaded app"*"argument 2 to '+'"*)
      ok "repl --app: forms run before the app does" ;;
    *) bad "repl --app: forms run before the app does" "exit $rc: $out" ;;
  esac
  out=$(cd "$app" && printf ':run\n' | "$COIL" repl --app live.still 2>&1); rc=$?
  if [ "$(uname)" != Darwin ]; then
    case "$rc:$out" in
      *launched*) bad "repl --app: it says the app needs macOS" "exit $rc: $out" ;;
      1:*"app REPL requires macOS CoreFoundation"*) ok "repl --app: it says the app needs macOS" ;;
      *) bad "repl --app: it says the app needs macOS" "exit $rc: $out" ;;
    esac
    return
  fi
  case "$rc:$out" in
    7:*launched*) ok "repl --app: it ends with what the app's launch gave" ;;
    *) bad "repl --app: it ends with what the app's launch gave" "exit $rc: $out" ;;
  esac
  printf '\n[link]\nframeworks = ["CoreFoundation"]\n' >> "$app/Coil.toml"
  cat > "$app/src/looping.coil" <<'EOF'
(module live.looping)
(import "coil.cc" :as cc)
(import "coil.primitive" :as primitive)
(export repl-launch redraw repl-stop resize!)
(extern CFRunLoopRun :cc (cc/NativeCc::C) [] (-> void))
(extern CFRunLoopGetMain :cc (cc/NativeCc::C) [] (-> (ptr i8)))
(extern CFRunLoopStop :cc (cc/NativeCc::C) [(ptr i8)] (-> void))
(def size (primitive/alloc-static i64 1))
(defn resize! [(n i64)] (-> i64) (do (store! size n) n))
(defn repl-launch [] (-> i64) (do (println "launched at {}" (load size)) (CFRunLoopRun) 7))
(defn redraw [] (-> i64) (do (println "drawn at {}" (load size)) 0))
(defn repl-stop [] (-> i64) (do (println "stopping at {}" (load size)) (CFRunLoopStop (CFRunLoopGetMain)) 0))
EOF
  out=$(cd "$app" && printf '%s\n' '(app/resize! 2)' ':run' '(app/resize!' '  5)' '(defn twice [(n i64)] (-> i64) (* 2 n))' \
          '(app/resize! (twice 8))' '(+ 1 "a")' ':run' ':reset' ':quit' | "$COIL" repl --app live.looping 2>&1); rc=$?
  case "$rc:$out" in
    7:*"launched at 2"*"drawn at 5"*"drawn at 5"*"; ok"*"drawn at 16"*"argument 2 to '+'"*"app is already running"*"reset would invalidate the running app"*"stopping at 16"*)
      ok "repl --app: a running app is changed and drawn again, form by form, until it is stopped" ;;
    *) bad "repl --app: a running app is changed and drawn again, form by form, until it is stopped" "exit $rc: $out" ;;
  esac
  [ "$(grep -c "drawn at" <<<"$out")" = 3 ] && ok "repl --app: a refused form draws nothing" \
    || bad "repl --app: a refused form draws nothing" "$out"
}

# ---------------------------------------------------------------------------
section_usage() {
  # An ordinary build launches no compile-time helper process: only the final
  # linker driver, named here with COIL_CC. Fatal stand-ins come first on PATH.
  mkdir -p "$T/no-tools"
  printf '#!/bin/sh\necho "unexpected compile-time process: $(basename "$0") $*" >&2\nexit 97\n' > "$T/no-tools/forbidden"
  printf '#!/bin/sh\nexec /usr/bin/cc "$@"\n' > "$T/no-tools/final-linker"
  chmod +x "$T/no-tools/forbidden" "$T/no-tools/final-linker"
  local tool
  for tool in find llvm-config opt llvm-split llc clang clang++ rm; do ln -s forbidden "$T/no-tools/$tool"; done
  local out rc
  out=$(PATH="$T/no-tools:/usr/bin:/bin" LLVM_CONFIG="$T/no-tools/llvm-config" \
        COIL_CC="$T/no-tools/final-linker" "$COIL" build "$T/seven.coil" -o "$T/no-tools-seven" --quiet 2>&1); rc=$?
  if [ "$rc" = 0 ] && [ -x "$T/no-tools-seven" ]; then ok "an ordinary build runs no tool but the final linker"
  else bad "an ordinary build runs no tool but the final linker" "exit $rc: $out"; fi

  local cmd
  for cmd in build run check; do
    expect_rc_out 1 "no such file: '.*nope.coil'" "$cmd: a missing file is an error that names it" \
      "$COIL" "$cmd" "$T/nope.coil"
  done
  expect_rc_out 1 'no Coil.toml here' "build with no file outside a project says what to do" \
    bash -c 'cd "$1" && "$2" build --emit obj' _ "$T" "$COIL"
  expect_rc_out 1 'is a directory, not a source file' "build: a directory is not a source file" \
    "$COIL" build "$T" -o "$T/dir-out"
  expect_rc 2 "fmt --check: a missing file is an error, not 'unformatted'" "$COIL" fmt --check "$T/nope.coil"
  "$COIL" fmt --write "$T/ghost.coil" >/dev/null 2>&1
  [ ! -e "$T/ghost.coil" ] && ok "fmt --write does not create a missing file" \
                          || bad "fmt --write does not create a missing file" "it created one"

  expect_rc_out 2 'unknown option `--frobnicate`' "build: an unknown flag is rejected and named" \
    "$COIL" build "$T/seven.coil" -o "$T/b" --frobnicate
  expect_rc_out 2 'unknown option `--frobnicate`' "run: an unknown flag is rejected and named" \
    "$COIL" run "$T/seven.coil" --frobnicate
  expect_rc_out 2 'unknown option `--frobnicate`' "check: an unknown flag is rejected and named" \
    "$COIL" check "$T/seven.coil" --frobnicate
  for cmd in -o --target --backend --use --link-flag; do
    expect_rc_out 2 "option \`$cmd\` needs a value" "a trailing $cmd without its value is a usage error" \
      "$COIL" build "$T/seven.coil" "$cmd"
  done
  expect_rc_out 1 "cannot write .*/no-such-dir/seven.: the directory .*/no-such-dir. does not exist" \
    "build -o into a missing directory says so before compiling" \
    "$COIL" build "$T/seven.coil" -o "$T/no-such-dir/seven"
  expect_rc_out 1 "unsupported --target 'bogus-triple'" "an unknown --target is rejected and named" \
    "$COIL" build "$T/seven.coil" --target bogus-triple -o "$T/bogus"
  expect_rc_out 1 "Coil's WebAssembly targets are wasm32-unknown-unknown" "a wasm triple naming a system interface is rejected" \
    "$COIL" build "$T/seven.coil" --target wasm32-wasi -o "$T/wasi.wasm"
  expect_rc 0 "--target wasm32 alone builds a WebAssembly module" \
    "$COIL" build "$T/seven.coil" --target wasm32 -o "$T/bare.wasm"
  mkdir -p "$T/locked" && chmod 555 "$T/locked"
  expect_rc_out 1 "cannot write .*locked/" "a WebAssembly module that cannot be written is an error naming it" \
    "$COIL" build "$T/seven.coil" --target wasm32 -o "$T/locked/bare.wasm"
  chmod 755 "$T/locked"

  # Flags are position-independent: Unix order, and flags before the file.
  rm -f "$T/a" "$T/a.o"
  "$COIL" build -o "$T/a" "$T/seven.coil" >/dev/null 2>&1; "$T/a"; rc=$?
  [ "$rc" = 7 ] && ok "build -o OUT FILE (flags before the file)" || bad "build -o OUT FILE" "exit $rc"
  [ ! -e "$T/a.o" ] && ok "build leaves only the requested executable" \
                     || bad "build leaves only the requested executable" "$T/a.o exists"
  "$COIL" build --quiet "$T/seven.coil" --backend native -o "$T/a2" >/dev/null 2>&1; "$T/a2"; rc=$?
  [ "$rc" = 7 ] && ok "build FILE with flags on both sides" || bad "build FILE with flags on both sides" "exit $rc"
  # A flag's value is taken as it is, though it looks like another flag's.
  rm -f "$T/a3"
  "$COIL" build --quiet "$T/seven.coil" --link-flag -lm -o "$T/a3" >"$T/a3.log" 2>&1; "$T/a3"; rc=$?
  [ "$rc" = 7 ] && ok "build --link-flag -lm" || bad "build --link-flag -lm" "exit $rc: $(cat "$T/a3.log")"

}

# ---------------------------------------------------------------------------
section_reference() {
  local arg
  for arg in --version -V version; do
    expect_rc 0 "$arg prints compiler provenance" python3 -c '
import re, subprocess, sys
p = subprocess.run(sys.argv[1:], capture_output=True, text=True)
assert p.returncode == 0 and not p.stderr, p
assert re.fullmatch(r"coil [^\s()]+(?: \(commit [0-9a-f]+, \d{4}-\d{2}-\d{2}(?:, dirty)?\))?\n", p.stdout), p.stdout
' "$COIL" "$arg"
  done
  expect_rc_out 0 'usage: coil <command>' "--help prints the command overview" "$COIL" --help
  local c
  for c in build run check test fmt lint new; do
    expect_out "usage: coil $c" "$c --help documents itself" "$COIL" "$c" --help
  done
  # The interface: one line for a mistake, with what was meant; help from one
  # flag table; colour only on a terminal or when asked; status lines.
  expect_rc_out 2 'did you mean `build`' "a mistyped command suggests the command" "$COIL" bild
  expect_rc_out 2 'did you mean `--release`' "a mistyped flag suggests the flag" "$COIL" build --relase
  expect_rc_out 2 '`--release` is an option of `coil build`' "a flag of another command names its owner" "$COIL" lint --release
  expect_rc_out 0 'usage: coil build' "help COMMAND prints that command's help" "$COIL" help build
  expect_rc_out 0 '--single-module' "help COMMAND --all adds the rarer flags" "$COIL" help build --all
  expect_rc_out 0 'dump <stage> <file>' "help dev lists the compiler's internals" "$COIL" help dev
  expect_rc_out 0 'is `coil build --emit obj`' "help of an old command name gives its new spelling" "$COIL" emit-obj --help
  out=$("$COIL" --color always bild 2>&1)
  case "$out" in *$'\033['*) ok "--color always colours" ;; *) bad "--color always colours" "$out" ;; esac
  out=$("$COIL" bild 2>&1)
  case "$out" in *$'\033['*) bad "output to a pipe has no colour" "$out" ;; *) ok "output to a pipe has no colour" ;; esac
  out=$(NO_COLOR=1 "$COIL" --color always bild 2>&1)
  case "$out" in *$'\033['*) ok "--color always outranks NO_COLOR" ;; *) bad "--color always outranks NO_COLOR" "$out" ;; esac
  expect_rc_out 2 'takes auto, always or never' "--color takes a known choice" "$COIL" --color sometimes help
  printf '(defn main [] (-> i64) 0)\n' > "$T/emit.coil"
  "$COIL" build "$T/emit.coil" --emit obj -o "$T/emit.o" >/dev/null 2>&1
  [ -s "$T/emit.o" ] && ok "build --emit obj writes an object" || bad "build --emit obj writes an object" "no $T/emit.o"
  expect_rc_out 0 'target datalayout' "build --emit llvm-ir prints the IR" "$COIL" build "$T/emit.coil" --emit llvm-ir
  expect_rc_out 2 '--emit takes exe, obj, llvm-ir or header' "build --emit names its kinds" "$COIL" build "$T/emit.coil" --emit wat
  expect_rc_out 0 'Built  .*emit-x  ' "build says what it built on stderr" "$COIL" build "$T/emit.coil" -o "$T/emit-x"
  out=$("$COIL" build "$T/emit.coil" -o "$T/emit-x" 2>/dev/null)
  [ -z "$out" ] && ok "build prints nothing on stdout" || bad "build prints nothing on stdout" "$out"
  expect_rc_out 0 'defn' "dev dump read prints the read forms" "$COIL" dev dump read "$T/emit.coil"
  expect_rc_out 0 '^coil\.arraylist$' "doc with no name lists the namespaces" "$COIL" doc
  expect_rc_out 0 'coil 0\.|Coil' "guide cheatsheet prints the cheatsheet" "$COIL" guide cheatsheet
  # Lint: a summary that counts what --fix repairs and says how to ask for it.
  printf '(module fixing)\n(import "coil.primitive" :as primitive)\n(defn same [(x i64)] (-> bool) (primitive/icmp-eq x x))\n' > "$T/fixing.coil"
  expect_rc_out 0 'warning: 1 warning \(1 fixable with `coil lint .*fixing.coil --fix`\)' \
    "lint ends with how many warnings --fix repairs" "$COIL" lint "$T/fixing.coil"
  expect_rc_out 0 '^\+\+\+ b?/?.*fixing.coil' "lint --diff prints a patch" "$COIL" lint "$T/fixing.coil" --diff
  out=$("$COIL" lint "$T/fixing.coil" --rule coil.lint.variant-names 2>&1)
  case "$out" in *warning*) bad "lint --rule runs only that rule" "$out" ;; *) ok "lint --rule runs only that rule" ;; esac
  # What a static-assert names is used, in a program and in a module with no main.
  local asserted='(import "coil.primitive" :as p)\n(defstruct Pair [(a i64) (b i64)])\n(static-assert (= (p/sizeof Pair) 16) "Pair size")\n'
  printf "(module asserting)\n$asserted(defn main [] (-> i64) 0)\n" > "$T/asserting.coil"
  printf "(module asserting-lib)\n$asserted" > "$T/asserting_lib.coil"
  for out in asserting asserting_lib; do
    expect_rc "0" "lint of $out succeeds" "$COIL" lint "$T/$out.coil"
    case "$("$COIL" lint "$T/$out.coil" 2>&1)" in
      *"nothing in this module needs"*) bad "an import only a static-assert uses is used ($out)" "lint calls it unused" ;;
      *) ok "an import only a static-assert uses is used ($out)" ;;
    esac
  done
  printf '(module asserting-badly)\n(static-assert (= 1 "one") "sizes")\n' > "$T/asserting_badly.coil"
  expect_rc_out 1 "static-assert" "check reads the static-asserts of a module with no main" "$COIL" check "$T/asserting_badly.coil"
  mkdir -p "$T/rulefile/src" "$T/rulefile/lint"
  printf '[package]\nname = "rulefile"\nentry = "src/main.coil"\n\n[lint]\nrules = ["lint/no_todo.coil"]\n' > "$T/rulefile/Coil.toml"
  printf '(module rulefile.main)\n(defn main [] (-> i64) 0)\n' > "$T/rulefile/src/main.coil"
  printf '(module rulefile.lint.no-todo)\n' > "$T/rulefile/lint/no_todo.coil"
  expect_rc_out 1 'help: write "rulefile.lint.no-todo"' "a [lint] rule written as a file names the module to write" \
    bash -c 'cd "$1" && "$2" lint' _ "$T/rulefile" "$COIL"

  expect_out '^  tests[[:space:]]+deftest' "guide: no topic prints the topic index" "$COIL" guide
  expect_out '^## Tests$' "guide: a topic prints its own section" "$COIL" guide tests
  expect_out 'defstruct Point' "guide: a topic alias resolves" "$COIL" guide struct
  expect_out 'zeroed T' "guide --search returns a contextual excerpt" "$COIL" guide --search zeroed
  expect_rc_out 1 'Closest topics:' "guide: an unknown topic is an error with suggestions" "$COIL" guide testt
  local all
  all=$("$COIL" guide --all 2>&1)
  case "$all" in
    '# The Coil Language'*"## Gotchas"*) ok "guide --all prints the whole reference" ;;
    *) bad "guide --all prints the whole reference" "$(head -3 <<<"$all")" ;;
  esac

  mkdir -p "$T/docs"
  cat > "$T/docs/m.coil" <<'EOF'
;;; Points and arithmetic on them.
(module shapes)

;;; A point in 2D space.
(defstruct Point [(x i64) (y i64)])

;;; Add two numbers together.
;;; Returns their sum.
(defn add [(a i64) (b i64)] (-> i64) (+ a b))

;; an ordinary comment, not documentation
(defn helper [] (-> i64) 0)
EOF
  local doc
  doc=$("$COIL" doc "$T/docs/m.coil" --documented 2>&1); local rc=$?
  [ "$rc" = 0 ] && ok "doc exits 0 on a documented module" || bad "doc exits 0" "exit $rc: $doc"
  case "$doc" in
    *"# shapes"*"Points and arithmetic on them."*) ok "doc: a ;;; block above (module …) documents the module" ;;
    *) bad "doc: module doc" "$doc" ;;
  esac
  case "$doc" in
    *"A point in 2D space."*"Add two numbers together."*"Returns their sum."*) ok "doc: struct and multi-line fn docs" ;;
    *) bad "doc: struct and multi-line fn docs" "$doc" ;;
  esac
  case "$doc" in
    *"(defn add [(a i64) (b i64)] (-> i64))"*) ok "doc: the signature without the body" ;;
    *) bad "doc: the signature without the body" "$doc" ;;
  esac
  case "$doc" in
    *"## add"*) case "$doc" in *helper*) bad "doc: ;; is an ordinary comment" "helper is documented: $doc" ;;
                                 *) ok "doc: ;; is an ordinary comment (helper not listed)" ;; esac ;;
    *) bad "doc: ;; is an ordinary comment" "add is missing, so the absence proves nothing: $doc" ;;
  esac
  expect_out '^coil\.arraylist$' "namespaces lists the bundled library" "$COIL" namespaces
  expect_out '^# coil\.arraylist' "namespace prints a bundled namespace" "$COIL" namespace coil.arraylist
  expect_out '^## helper ' "namespace on a file lists undocumented definitions too" "$COIL" namespace "$T/docs/m.coil"
  expect_rc 1 "namespace --name rejects a missing definition" "$COIL" namespace coil.primitive --name no-such-primitive
}

# ---------------------------------------------------------------------------
section_new_project() {
  local out rc
  out=$(cd "$T" && "$COIL" new proj 2>&1); rc=$?
  [ "$rc" = 0 ] && [ -f "$T/proj/Coil.toml" ] && [ -f "$T/proj/src/main.coil" ] \
    && ok "new scaffolds Coil.toml and src/main.coil" || bad "new scaffolds a project" "exit $rc: $out"
  # A second `coil new` over an existing project must not destroy what is there.
  cp "$T/proj/src/main.coil" "$T/scaffold.coil"
  printf '(module app)\n; my own work\n(defn main [] (-> i64) 0)\n' > "$T/proj/src/main.coil"
  cp "$T/proj/src/main.coil" "$T/mine.coil"
  out=$(cd "$T" && "$COIL" new proj 2>&1); rc=$?
  [ "$rc" != 0 ] && cmp -s "$T/mine.coil" "$T/proj/src/main.coil" \
    && ok "new refuses to overwrite an existing project" \
    || bad "new refuses to overwrite an existing project" "exit $rc, src/main.coil now: $(head -3 "$T/proj/src/main.coil")"
  # A one-character name is a directory like any other.
  out=$(cd "$T" && "$COIL" new z 2>&1); rc=$?
  [ "$rc" = 0 ] && [ -f "$T/z/Coil.toml" ] && [ -f "$T/z/.gitignore" ] && [ -f "$T/z/src/main.coil" ] \
    && ok "new scaffolds a project with a one-character name" \
    || bad "new scaffolds a project with a one-character name" "exit $rc: $out"
  # A scaffold that could not be written is not reported as created.
  mkdir -p "$T/readonly" && chmod 555 "$T/readonly"
  out=$(cd "$T/readonly" && "$COIL" new p 2>&1); rc=$?
  chmod 755 "$T/readonly"
  [ "$rc" != 0 ] && case "$out" in *created*) false ;; *"error:"*) true ;; *) false ;; esac \
    && ok "new fails, without claiming success, when it cannot write the project" \
    || bad "new fails when it cannot write the project" "exit $rc: $out"
  cp "$T/scaffold.coil" "$T/proj/src/main.coil"
  expect_rc_out 0 '^doubled total: 42$' "the scaffold runs" bash -c 'cd "$1/proj" && "$2" run' _ "$T" "$COIL"
  expect_rc 0 "the scaffold is fmt-clean" bash -c 'cd "$1/proj" && "$2" fmt --check' _ "$T" "$COIL"
  expect_rc 0 "the scaffold checks" bash -c 'cd "$1/proj" && "$2" check' _ "$T" "$COIL"
  expect_rc 0 "the scaffold lints clean" bash -c 'cd "$1/proj" && "$2" lint' _ "$T" "$COIL"
  expect_rc 0 "the scaffold passes its own coil verify" bash -c 'cd "$1/proj" && "$2" verify' _ "$T" "$COIL"
  # `[build] out` is the executable's path from Coil.toml; its directory is made.
  printf '\n[build]\nout = "dist/bin/app"\n' >> "$T/proj/Coil.toml"
  expect_rc_out 0 '^doubled total: 42$' "[build] out puts the executable at its path" \
    bash -c 'cd "$1/proj" && "$2" build --quiet && ./dist/bin/app' _ "$T" "$COIL"
}

# ---------------------------------------------------------------------------
section_check() {
  local out rc
  out=$("$COIL" check "$T/broken.coil" 2>&1); rc=$?
  [ "$rc" = 1 ] && case "$out" in *"undefined function 'bad-fn'"*) true ;; *) false ;; esac \
    && ok "check: a broken program exits 1 and names the error" \
    || bad "check: a broken program exits 1 and names the error" "exit $rc: $out"
  case "$out" in *"broken.coil:1:24"*) ok "check: the error points at its line and column" ;;
    *) bad "check: the error points at its line and column" "$out" ;; esac
  rm -f "$T/seven.o" "$T/seven"
  expect_rc 0 "check: a good program exits 0" "$COIL" check "$T/seven.coil"
  # Several files are each checked alone, the check failing if any does.
  out=$("$COIL" check "$T/seven.coil" "$T/broken.coil" 2>&1); rc=$?
  [ "$rc" = 1 ] && case "$out" in *"broken.coil:1:24"*) true ;; *) false ;; esac \
    && ok "check: of several files, each is checked alone" \
    || bad "check: of several files, each is checked alone" "exit $rc: $out"
  # The library's metaprograms come compiled with the toolchain (its warm units),
  # so a trivial program builds no metaprogram library of its own: each one built
  # is compiled whole and linked, the cost the old compiler's tower generations
  # (each resolving and checking the whole metaprogram closure again) once paid
  # several times over for a program of seven. Its load observation says the
  # trace is on.
  local libraries
  out=$(COIL_TRACE=1 REWRITE_PHASES=1 "$COIL" check "$T/seven.coil" --timings 2>&1); rc=$?
  libraries=$(grep -c 'coil-trace count meta.library.released' <<<"$out")
  [ "$rc" = 0 ] && grep -q 'arena.live.frontend.load' <<<"$out" && [ "$libraries" = 0 ] \
    && ok "check: a trivial program builds no metaprogram library" \
    || bad "check: a trivial program builds no metaprogram library" "exit $rc, $libraries libraries"
  # A library returns after checking its declarations, without looking
  # for a call graph from main. Both paths must finish the check span.
  printf '(module measurements)\n(defn foo [] (-> i64) 7)\n' > "$T/library-profile.coil"
  local profile
  for profile in seven library-profile; do
    out=$(REWRITE_PHASES=1 "$COIL" check "$T/$profile.coil" --timings 2>&1); rc=$?
    [ "$rc" = 0 ] && [ "$(grep -c '^phase check:' <<<"$out")" = 1 ] \
      && grep -Eq '^phase check: [0-9]+ ms of CPU; peak [1-9][0-9]* MiB; .*malloc holds [1-9][0-9]* bytes$' <<<"$out" \
      && grep -Eq '[[:space:]]frontend\.check$' <<<"$out" \
      && ok "check: CPU, peak RSS, malloc usage and phase timings for $profile" \
      || bad "check: incomplete compiler profile for $profile" "exit $rc: $out"
  done
  [ ! -e "$T/seven.o" ] && [ ! -e "$T/seven" ] && ok "check writes no object or executable" \
    || bad "check writes no object or executable" "$(ls "$T")"
  expect_rc 0 "build -o /dev/null checks a good program" "$COIL" build "$T/seven.coil" -o /dev/null
  expect_rc_out 1 "undefined function 'bad-fn'" "build -o /dev/null reports a broken program's located error" \
    "$COIL" build "$T/broken.coil" -o /dev/null
  local unwritable=/System/nope
  [ "$HOST_OS" = Linux ] && unwritable=/proc/nope
  expect_rc 1 "build -o into a read-only location is a clear error, not a crash" \
    "$COIL" build "$T/seven.coil" -o "$unwritable"
  expect_rc_out 1 'could not write object file' "emit-obj -o into a read-only location names the problem" \
    "$COIL" emit-obj "$T/seven.coil" -o "$unwritable.o"
  # A user extern may redeclare a library C symbol with another integer width (the
  # conflicting case, another register class, is a diag golden).
  printf '(module extern-width)\n(import "coil.fs" :as fs)\n(extern mkdir :cc (coil.cc.NativeCc::C) [(ptr i8) i32] (-> i32))\n(defn main [] (-> i64) (mkdir c"/nonexistent-coil-dir/x" 448) 0)\n' > "$T/extern-width.coil"
  expect_rc 0 "an extern may redeclare a library symbol with another integer width" "$COIL" check "$T/extern-width.coil"
  # A constant's initializer is checked for ownership as a body is, and reported
  # against the constant (a constant's error stops the compile, so it is its own).
  printf '(module const-move)\n(defstruct Owner [(value i64)])\n(impl Drop Owner (drop [(self (mut Owner))] (-> void) 0))\n(defn consume [(o Owner)] (-> i64) (.value o))\n(const TWICE (comptime (let [o (Owner :value 1)] (consume o) (consume o))))\n(defn main [] (-> i64) TWICE)\n' > "$T/const-move.coil"
  expect_rc_out 1 "use of moved value 'o'" \
    "check: a constant's initializer moves an owner once" "$COIL" check "$T/const-move.coil"
  # Code run at compile time that panics or fails a check fails the compile with an
  # error at the form, instead of aborting the compiler, on every metaprogram engine:
  # in memory, a linked dylib (--meta-opt) and the interpreter.
  printf '(module ct-panic)\n(defn boom [] (-> i64) (panic "no"))\n(const T (comptime (boom)))\n(defn main [] (-> i64) T)\n' > "$T/ct-panic.coil"
  expect_rc_out 1 "code run at compile time aborted" "check: a panic at compile time is a compile error" \
    "$COIL" check "$T/ct-panic.coil"
  expect_rc_out 1 "code run at compile time aborted" "check --meta-opt=1: a panic at compile time is a compile error" \
    "$COIL" check --meta-opt=1 "$T/ct-panic.coil"
  expect_rc_out 1 "code run at compile time aborted" "check: an interpreted metaprogram's panic is a compile error" \
    env COIL_META_INTERP=1 "$COIL" check "$T/ct-panic.coil"
  printf '(module ct-oob)\n(defn pick [(i i64)] (-> i64) (let [xs [1 2 3]] (get xs i)))\n(const T (comptime (pick 9)))\n(defn main [] (-> i64) T)\n' > "$T/ct-oob.coil"
  expect_rc_out 1 "code run at compile time aborted" "check --debug-checks: a failed check at compile time is a compile error" \
    "$COIL" check --debug-checks "$T/ct-oob.coil"
  # Nothing limits how long code run at compile time may take. A SIGINT cancels it
  # instead: the compile fails with "compile-time evaluation cancelled" at the
  # comptime, plus an error where it was running when the engine locates its polls
  # (the interpreter does not). A SIGINT sent before the comptime starts takes effect
  # when it does, so the sleep only has to outlast startup.
  printf '(module ct-spin)\n(defn spin [] (-> i64) (let [(mut i) 0] (loop (set! i (+ (load i) 1))) 0))\n(const T (comptime (spin)))\n(defn main [] (-> i64) T)\n' > "$T/ct-spin.coil"
  # Not a subshell that sleeps and kills: bash may run this script's EXIT trap, which
  # removes $T, in a subshell killed as soon as it starts.
  python3 - "$COIL" "$T/ct-spin.coil" "$T" <<'EOF'
import os, pathlib, signal, subprocess, sys, time
compiler, program, out = sys.argv[1:]
running = []
for engine, env in (("compiled", {}), ("interpreted", {"COIL_META_INTERP": "1"})):
    said = open(f"{out}/ct-spin.{engine}", "wb")
    running.append((engine, subprocess.Popen([compiler, "check", program], env={**os.environ, **env},
                                             stdout=said, stderr=subprocess.STDOUT)))
time.sleep(2)
for _, process in running:
    process.send_signal(signal.SIGINT)
for engine, process in running:
    try:
        status = process.wait(timeout=60)
    except subprocess.TimeoutExpired:
        process.kill()
        status = f"none in 60 s: killed, {process.wait()}"
    pathlib.Path(f"{out}/ct-spin.{engine}.rc").write_text(str(status))
EOF
  for engine in compiled interpreted; do
    spin_rc=$(cat "$T/ct-spin.$engine.rc"); spin_out=$(cat "$T/ct-spin.$engine")
    spin_want="compile-time evaluation cancelled"
    [ "$engine" = compiled ] && spin_want="was running here when it was cancelled"
    if [ "$spin_rc" = 1 ] && grep -q -- "compile-time evaluation cancelled" <<<"$spin_out" \
       && grep -q -- "$spin_want" <<<"$spin_out"; then
      ok "check: a SIGINT cancels a comptime that never ends ($engine engine)"
    else
      bad "check: a SIGINT cancels a comptime that never ends ($engine engine)" "exit $spin_rc: $spin_out"
    fi
  done
  # A generic body that copies an element out of a slice is refused at the
  # instance whose element type owns something, at the read.
  printf '(module element-copy)\n(defstruct Owner [(value i64)])\n(impl Drop Owner (drop [(self (mut Owner))] (-> void) 0))\n(defn count-all [T] [(xs (slice T))] (-> i64) (let [(mut n) 0] (for [x xs] (set! n (+ n 1))) n))\n(defn main [] (-> i64) (let [os [(Owner :value 1)]] (count-all os)))\n' > "$T/element-copy.coil"
  expect_rc_out 1 "in 'element-copy.count-all__element-copy.Owner': this reads a element-copy.Owner by value" \
    "build: a generic copy of an owning element is refused at its instance" "$COIL" build "$T/element-copy.coil" -o "$T/element-copy"
  expect_rc_out 1 "element-copy.coil:4:64" \
    "build: the refusal points at the generic body's read" "$COIL" build "$T/element-copy.coil" -o "$T/element-copy"
  # A struct's :layout is a coil.layout.Layout value, and a type's annotations
  # are checked as a function's are; each mistake is its own compile, since the
  # first one stops it.
  local layout_case
  while IFS='|' read -r layout_case want; do
    printf '(module layout-case)\n(import "coil.layout" :as layout)\n%s\n(defn main [] (-> i64) 0)\n' "$layout_case" > "$T/layout-case.coil"
    expect_rc_out 1 "$want" "check: $layout_case" "$COIL" check "$T/layout-case.coil"
  done <<'EOF'
(defstruct S :layout packed [(a u8)])|:layout packed is now a coil.layout.Layout value
(defstruct S :layout (layout/Layout::Align 3) [(a u8)])|:layout takes a coil.layout.Layout
(defstruct S :layout (layout/Layout::Packed) [(a :bits 3)])|field 'a' is a bitfield, and only a :layout \(Bits\) struct has them
(defstruct S :layout (layout/Layout::Bits) [(a :bits 3) (b u8)])|field 'b' of a :layout \(Bits\) struct must be a bitfield
(defstruct S :backing u8 [(a u8)])|:backing applies to a :layout \(Bits\) struct
(defstruct S :layout (layout/Layout::Bits) :backing u128 [(a :bits 40) (b :bits 40)])|field 'b' spans bits 40-79, across a 64-bit word
(defstruct S [(x i64) (s S)])|struct 'layout-case.S' contains itself by value \(layout-case.S -> layout-case.S\)
(defsum S (A [(x (array S 2))]) (B))|sum 'layout-case.S' contains itself by value
(defstruct A [(b B)]) (defstruct B [(c (array C 2))]) (defsum C (One [(a A)]) (Two))|contains itself by value \(layout-case.A -> layout-case.B -> layout-case.C -> layout-case.A\)
(defstruct G [T] [(v T)]) (defstruct H [(g (G H))])|struct 'layout-case.H' contains itself by value
(defstruct B [T] [(q (ptr (B (A i64)))) (y T)]) (defsum A [T] (C [(x (B (A i64)))])) (defn size [] (-> i64) (sizeof (A i64)))|sum '\(layout-case.A T\)' contains itself by value \(\(layout-case.A T\) -> \(layout-case.B \(layout-case.A i64\)\) -> \(layout-case.A i64\)\)
(defsum D0 [T] (V0 [(a (D2 T)) (b (D0 (D2 T)))]) (V1 [(a i64)])) (defsum D2 [T] (V2 [(a T)]) (V3 [(a (D0 (D2 (D2 T))))])) (defn size [] (-> i64) (sizeof (D0 i64)))|contains itself by value
(defstruct D3 [T] [(a (D2 (ptr (D3 i64)))) (b i64)]) (defsum D2 [T] (V2 [(a D0) (b T)])) (defsum D4 [T] (V4 [(a (ptr T))]) (V5 [(a (D2 (D4 (D3 i64))))])) (defstruct D0 [(a i64) (b (D4 (D2 i64)))]) (defn size [] (-> i64) (sizeof (D3 i64)))|contains itself by value
(defstruct S :layout (layout/Layout::Packed) :size 8 [(a u8)])|:size and :align apply to a :layout \(Explicit\) struct
(defsum Mine (Packed)) (defstruct S :layout (Mine::Packed) [(a u8)])|:layout value has type layout-case.Mine but expected coil.layout.Layout
(defstruct S :does/not-exist true [(a u8)])|unknown annotation ':does/not-exist'
(defsum T :inline (Always) (A))|annotation ':inline' applies to functions, not types
(defstruct S :layout (layout/Layout::Align (+ 8 8)) [(a u8)])|:layout takes a coil.layout.Layout
(def X [1 2 3]) (def Y X) (defn use-y [] (-> i64) (get Y 1))|a def's initializer cannot read the def 'X'
(defn mk [] (-> (slice i64)) (let [k 3] [1 2 k]))|returns a slice of an array literal that this call's frame holds
(const target (comptime (helper))) (defn helper [] (-> i64) target) (defn stage [] (-> Code) `(do ~target)) (defn use-it [] (-> i64) (stage))|this compile-time value depends on itself
EOF
  # Code has no runtime layout: a runtime function asking for it is compile-time
  # code, and a runtime entry that reaches it is a located error.
  printf '(module code-size)\n(defn main [] (-> i64) (sizeof Code))\n' > "$T/code-size.coil"
  expect_rc_out 1 "names a type that exists only at compile time" "build: a runtime layout query of Code is a located error" \
    "$COIL" build "$T/code-size.coil" -o "$T/code-size"
  # With no bundled library, a registered transform needs nothing from the
  # language's prelude: the compiler's own runtime support names its primitives.
  mkdir -p "$T/no-stdlib/src"
  cp "$ROOT/src/stdlib/primitive.coil" "$ROOT/src/stdlib/cc.coil" "$ROOT/src/stdlib/phase.coil" "$T/no-stdlib/src/"
  printf '[package]\nname = "nostd"\nentry = "src/a.coil"\nsource-roots = ["src"]\n\n[language]\nstdlib = false\nprelude = "tiny.core"\n' > "$T/no-stdlib/Coil.toml"
  printf '(module tiny.core)\n(import "coil.primitive" :use * :reexport)\n(defn* answer [] (-> i64) 42)\n' > "$T/no-stdlib/src/tiny.coil"
  printf '(module nostd.a)\n(import "coil.phase" :as phase)\n(defn* keep [(program Code)] (-> Code) program)\n(register-metaprogram :transform keep :phase (phase/Phase::AfterExpand))\n(defn* main [] (-> i64) (answer))\n' > "$T/no-stdlib/src/a.coil"
  out=$(cd "$T/no-stdlib" && "$COIL" run 2>&1); rc=$?
  [ "$rc" = 42 ] && ok "a transform runs in a program with no bundled library" \
    || bad "a transform runs in a program with no bundled library" "exit $rc: $out"
  # A transform's own error is the one reported, though the program it reads does
  # not check yet (markers the transform would have rewritten are undefined).
  mkdir -p "$T/tx-error/src"
  printf '[package]\nname = "txe"\nentry = "src/main.coil"\n' > "$T/tx-error/Coil.toml"
  printf '(module txe.xf)\n(import "coil.primitive" :as primitive)\n(import "coil.meta" :as meta)\n(defn rewrite [(modules Code)] (-> Code) (primitive/error "the transform gave up") modules)\n(meta/register-transform rewrite)\n' > "$T/tx-error/src/xf.coil"
  printf '(module txe.main)\n(import "txe.xf")\n(defn main [] (-> i64) (marker-one) (marker-two))\n' > "$T/tx-error/src/main.coil"
  out=$(cd "$T/tx-error" && "$COIL" check 2>&1); rc=$?
  case "$out" in
    *"in transform 'txe.xf.rewrite': the transform gave up"*) [ "$rc" = 1 ] && ok "a transform's error is reported over the partial program's" \
                                                                || bad "a transform's error is reported over the partial program's" "exit $rc: $out" ;;
    *) bad "a transform's error is reported over the partial program's" "exit $rc: $out" ;;
  esac
  # A prelude that re-exports coil.primitive makes its primitives every module's.
  printf '(module tiny.core)\n(import "coil.primitive" :use * :reexport)\n(defn* answer [] (-> i64) 42)\n' > "$T/no-stdlib/src/tiny.coil"
  printf '(module nostd.a)\n(defn* main [] (-> i64) (let* [cell (alloc-static i64)] (store! cell 40) (iadd (load cell) 2)))\n' > "$T/no-stdlib/src/a.coil"
  out=$(cd "$T/no-stdlib" && "$COIL" run 2>&1); rc=$?
  [ "$rc" = 42 ] && ok "a prelude's re-exported primitives are ambient" \
    || bad "a prelude's re-exported primitives are ambient" "exit $rc: $out"
  # A defcc's :lower is a constructor as written; a call there is refused with
  # the defcc's own message, not as a call to an undefined function.
  printf '(module defcc-case)\n(import "coil.cc" :as cc)\n(defn pick [] (-> cc/Lowering) (cc/Lowering::Shim))\n(defcc mine :params [x0] :ret x0 :lower (pick))\n(defn main [] (-> i64) 0)\n' > "$T/defcc-call.coil"
  expect_rc_out 1 ":lower takes a coil.cc.Lowering" "check: a call in a defcc's :lower is refused as not a constructor" \
    "$COIL" check "$T/defcc-call.coil"
  # A primitive the module defines may be in its explicit export list, and its
  # importers call it.
  mkdir -p "$T/prim-export"
  printf '(module primlib)\n(export add)\n(defprimitive add :iadd)\n' > "$T/prim-export/primlib.coil"
  printf '(module primapp)\n(import "primlib" :as p)\n(defn main [] (-> i64) (p/add 40 2))\n' > "$T/prim-export/primapp.coil"
  expect_rc 42 "a module's explicit export list names a primitive it defines" "$COIL" run "$T/prim-export/primapp.coil"
  # A facade passes a primitive on through `:reexport` as it passes on a
  # function, renamed or not, and may name it in its export list.
  printf '(module primfacade)\n(export add)\n(import "primlib" :use [add] :reexport)\n' > "$T/prim-export/primfacade.coil"
  printf '(module primuser)\n(import "primfacade" :as f)\n(import "primfacade" :use [add] :rename [[add plus]])\n(defn main [] (-> i64) (plus (f/add 30 10) 2))\n' > "$T/prim-export/primuser.coil"
  expect_rc 42 "a primitive re-exported through a facade reaches its importers" "$COIL" run "$T/prim-export/primuser.coil"
  # Reflection reads a type where the argument was written: an alias-qualified
  # macro argument in one of several modules of one file.
  printf '(module model) (export Point) (defstruct Point [(x i64) (y i64)])\n(module lib) (export inspect) (defstruct Point [(wrong i64)])\n(import "coil.primitive" :as p)\n(defn inspect [(type Code)] (-> Code) (if (= (p/code-field-count type) 2) (quote 42) (quote 0)))\n(module app) (import "model" :as m) (import "lib" :use [inspect])\n(defn answer [] (-> i64) (inspect m/Point))\n' > "$T/refl-modules.coil"
  expect_rc 0 "reflection resolves a macro argument in the module of the form that wrote it" \
    "$COIL" build "$T/refl-modules.coil" --lib -o "$T/refl-modules.a"
  # A file that declares the prelude's module is this compilation's prelude:
  # nothing defines the core macros twice.
  expect_rc 0 "check: the prelude's own source checks" \
    "$COIL" check "$ROOT/src/compiler/prelude.coil"
  # A macro may generate an import of a module nothing had loaded yet.
  mkdir -p "$T/gen-import"
  printf '(module defs)\n(export answer)\n(defn answer [] (-> i64) 42)\n' > "$T/gen-import/defs.coil"
  printf '(module gen-import)\n(defn generate [] (-> Code) (quote (import "defs" :use [answer])))\n(generate)\n(defn main [] (-> i64) (answer))\n' > "$T/gen-import/main.coil"
  expect_rc 42 "a macro-generated import loads a module nothing had loaded" \
    "$COIL" run "$T/gen-import/main.coil"
  # A macro's closure is checked under the bounds of the impls it keeps: a
  # blanket impl of a trait with no methods, which only such a bound asks for, is
  # kept with them, also when the method that reaches the impl is named as a
  # core trait's (`push!`) and is reached as that trait's head. Seen with the
  # closure computed afresh, without the library state.
  cat > "$T/closure-bounds.coil" <<'COIL'
(deftrait Counted [Self])
(impl [T] Counted T)
(defstruct Tally [T] [(n i64)])
(impl [(T Counted)] (Tally T)
  (new [] (-> (Tally T)) (Tally :n 0))
  (push! [(t (mut (Tally T))) (x T)] (-> void) (set! (.n t) (+ (.n t) 1))))
(defstruct Bag [(t (Tally u8))])
(impl Bag
  (new [] (-> Bag) (Bag :t (Tally::new [u8])))
  (push! [(b (mut Bag)) (x u8)] (-> void) (Tally::push! (mut (.t b)) x))
  (of [(x u8)] (-> Bag) (let [(mut b) (Bag::new)] (Bag::push! (mut b) x) b)))
(defn bag-of [] (-> Code) `(Bag::of 1))
(defn main [] (-> i64) (+ 6 (.n (.t (bag-of)))))
COIL
  expect_rc 7 "a macro's closure keeps the blanket impl an impl's bound needs" \
    env COIL_LIBRARY_STATE=0 "$COIL" run "$T/closure-bounds.coil"
  # A register's :access is a coil.mmio.Access, decided by the variant it names,
  # not by how it is spelled: another sum's variant of the same name is not one.
  printf '(module mmio-case)\n(import "coil.mmio" :as mmio)\n(defsum Mine (ReadOnly))\n(mmio/defmmio-reg R :address 0 :type u32 :access (Mine::ReadOnly) [])\n(defn main [] (-> i64) 0)\n' > "$T/mmio-own.coil"
  expect_rc_out 1 "defmmio-reg: :access takes a coil.mmio.Access" "an :access constructor of another sum is refused" \
    "$COIL" check "$T/mmio-own.coil"
  printf '(module mmio-case)\n(import "coil.mmio" :as mmio)\n(mmio/defmmio-reg R :address 0 :type u32 :read-only [])\n(defn main [] (-> i64) 0)\n' > "$T/mmio-old.coil"
  expect_rc_out 1 "defmmio-reg: expected NAME :address ADDRESS :type TYPE :access ACCESS" "the old access keyword names the :access option" \
    "$COIL" check "$T/mmio-old.coil"
  # A registration's :phase is a coil.phase.Phase value, resolved where it is
  # written; any spelling of it works and nothing else does.
  printf '(module phase-case)\n(import "coil.phase" :as p)\n(import "coil.meta" :as meta)\n(defn pass [(m Code)] (-> Code) `(do ~@m))\n(meta/register-transform pass :phase (p/Phase::BeforeExpand))\n(defn main [] (-> i64) 7)\n' > "$T/phase-alias.coil"
  expect_rc 7 "a transform's :phase may be written through any alias of coil.phase" "$COIL" run "$T/phase-alias.coil"
  printf '(module phase-case)\n(import "coil.meta" :as meta)\n(defn pass [(m Code)] (-> Code) `(do ~@m))\n(meta/register-transform pass :phase before-expand)\n(defn main [] (-> i64) 0)\n' > "$T/phase-old.coil"
  expect_rc_out 1 "register-transform: :phase takes a coil.phase.Phase" "a :phase that is not a coil.phase.Phase is an error" \
    "$COIL" check "$T/phase-old.coil"
  printf '(module phase-case)\n(import "coil.phase" :as phase)\n(import "coil.meta" :as meta)\n(defn lint [] (-> void) 0)\n(meta/register-checker lint :phase (phase/Phase::AfterExpand))\n(defn main [] (-> i64) 0)\n' > "$T/phase-checker.coil"
  expect_rc_out 1 "register-checker: a checker's :phase is \\(BeforeExpand\\), or none" "a checker runs before expansion or on the checked program" \
    "$COIL" check "$T/phase-checker.coil"
  # A module's imports govern its own code wherever that code is: an impl method,
  # a constant's value, a static assertion's condition. None of their names says
  # which module it is, and reading one off the entry file let a module's
  # `:exclude` reach the library's impls and miss its own constants.
  printf '(module refer-impls)\n(import "coil.core" :use * :exclude [=])\n(defn main [] (-> i64) 0)\n' > "$T/refer-impls.coil"
  expect_rc 0 "check: a module's :exclude does not reach another module's impl methods" \
    "$COIL" check "$T/refer-impls.coil"
  printf '(module refer-assert)\n(import "coil.core" :use * :exclude [<])\n(static-assert (< 1 2) "excluded")\n(defn main [] (-> i64) 0)\n' > "$T/refer-assert.coil"
  expect_rc_out 1 "trait method '<' is not in scope" "check: an excluded operator is not in scope in a static assertion" \
    "$COIL" check "$T/refer-assert.coil"
  printf '(module refer-length)\n(import "coil.primitive" :as primitive)\n(import "coil.core" :use * :exclude [<])\n(const N (if (< 1 2) 3 4))\n(defstruct Buf [(xs (array i64 N))])\n(defn main [] (-> i64) (primitive/cast i64 (primitive/sizeof Buf)))\n' > "$T/refer-length.coil"
  expect_rc_out 1 "trait method '<' is not in scope" "check: an excluded operator is not in scope in an array length's constant" \
    "$COIL" check "$T/refer-length.coil"
  # A malformed :rename is the author's mistake, reported at the import; it used
  # to abort the compiler (and with it a REPL session) with no location.
  printf '(module bad-rename)\n(import "coil.io" :use [println] :rename [println out])\n(defn main [] (-> i64) 0)\n' > "$T/bad-rename.coil"
  expect_rc_out 1 "import: :rename expects \\[\\[from to\\] …\\] — each entry is a two-symbol vector" \
    "check: a malformed :rename is a located error" "$COIL" check "$T/bad-rename.coil"
  # A definition inside an expression means an earlier form lost its `)`, and the
  # error says so at the swallowed definition; `def` and `defannotation` once
  # read as calls of undefined functions.
  printf '(module swallowed)\n(defn main [] (-> i64)\n  (+ 1 2)\n  (def answer 42)\n  0)\n' > "$T/swallowed.coil"
  expect_rc_out 1 "'def answer' is a top-level definition, but it appears inside an expression" \
    "check: a definition swallowed by a missing ) is reported as one" "$COIL" check "$T/swallowed.coil"
  # A backend name is one of the backends, never a typo that builds with LLVM.
  printf '(module backend-typo)\n(defn main [] (-> i64) 0)\n' > "$T/backend-typo.coil"
  expect_rc_out 2 '--backend takes auto, native, llvm or wasm, not `arm46`' \
    "build: an unknown --backend is an error" "$COIL" build "$T/backend-typo.coil" -o "$T/backend-typo" --backend arm46
  # A nested dependency owns its namespaces and its exclusions; the consumer
  # excludes it from its own package, without making the dependency disappear.
  mkdir -p "$T/nested-owner/src/app/nested"
  cat > "$T/nested-owner/Coil.toml" <<'EOF'
[workspace]
name = "owner"
members = ["src/app"]
[dependencies]
independent = { path = "src/app/nested" }
EOF
  cat > "$T/nested-owner/src/app/Coil.toml" <<'EOF'
[package]
name = "app"
entry = "main.coil"
source-roots = ["."]
exclude = ["nested", "hidden.coil"]
EOF
  cat > "$T/nested-owner/src/app/nested/Coil.toml" <<'EOF'
[package]
name = "independent"
source-roots = ["."]
exclude = ["ignored.coil"]
EOF
  printf '(module independent.value)\n(defn answer [] (-> i64) 42)\n' > "$T/nested-owner/src/app/nested/value.coil"
  printf '(module independent.value)\n(defn answer [] (-> i64) 1)\n' > "$T/nested-owner/src/app/nested/ignored.coil"
  printf '(module owner.app.main)\n(import "independent.value" :as independent)\n(defn main [] (-> i64) (independent/answer))\n' > "$T/nested-owner/src/app/main.coil"
  printf '(module owner.app.main)\n(defn main [] (-> i64) 1)\n' > "$T/nested-owner/src/app/hidden.coil"
  (cd "$T/nested-owner" && "$COIL" check > "$T/nested-owner.log" 2>&1)
  local nested_rc=$?
  [ "$nested_rc" = 0 ] && ok "check: nested dependency owns source and exclusion rules" || bad "check: nested dependency owns source and exclusion rules" "$(cat "$T/nested-owner.log")"
  # `(make-dyn Trait p)` names a trait in scope, not any trait of that last name.
  mkdir -p "$T/dyn-scope"
  printf '(module dynshapes)\n(export Show show)\n(deftrait Show [Self] (show [(a (ptr Self))] (-> i64)))\n' > "$T/dyn-scope/dynshapes.coil"
  printf '(module dynapp)\n(import "dynshapes" :as p)\n(import "coil.primitive" :as primitive)\n(defstruct Point [(x i64)])\n(impl p/Show Point (show [(a (ptr Point))] (-> i64) 5))\n(defn main [] (-> i64) (p/show (primitive/make-dyn Show (primitive/alloc-static Point))))\n' > "$T/dyn-scope/dynapp.coil"
  expect_rc_out 1 "make-dyn: unknown trait 'Show'" "check: make-dyn's trait is one in scope, not one that shares its name" \
    "$COIL" check "$T/dyn-scope/dynapp.coil"
  # `coil expand` prints the program as source: a float, an escaped string and the
  # most negative integer read back as written. A def whose value the parser reads
  # as a literal (`true`, `#\a`) is a value, not an alias to a definition.
  printf '(module ex)\n(def x 1.5)\n(def m -9223372036854775808)\n(def s "a\\nb\\"q")\n(def y #\\a)\n(def t true)\n(import "coil.primitive" :as primitive)\n(defn main [] (-> i64) (if t (primitive/cast i64 y) 0))\n' > "$T/expand.coil"
  out=$("$COIL" expand "$T/expand.coil" 2>&1)
  local want
  for want in '(def x 1.5)' '(def m -9223372036854775808)' '(def s "a\nb\"q")' '(def y #\a)' '(def t true)'; do
    case "$out" in *"$want"*) ok "expand prints $want" ;; *) bad "expand prints $want" "$out" ;; esac
  done
  expect_rc 97 "a def of #\\a or true is a value" "$COIL" run "$T/expand.coil"
  # `(def NAME TARGET)` aliases a primitive; any other def is a value, so one
  # naming nothing, or a function, is an error at the def.
  printf '(module alias-probe)\n(defn foo [] (-> i64) 3)\n(def w nope)\n(def v foo)\n(defn main [] (-> i64) 0)\n' > "$T/alias.coil"
  expect_rc_out 1 "alias.coil:3:8" "a def naming nothing is reported at the def" "$COIL" check "$T/alias.coil"
  printf '(module alias-probe)\n(defn foo [] (-> i64) 3)\n(def v foo)\n(defn main [] (-> i64) (v))\n' > "$T/alias2.coil"
  expect_rc_out 1 "'foo' is a function, not a value: \\(fnptr-of foo\\) is its address, and \\(defalias NAME FUNCTION\\)" "a def naming a function says it is one" "$COIL" check "$T/alias2.coil"
  printf '(defn* f [()] (-> i64) 1)\n(deftrait T [Self] (m [()] (-> i64)))\n(defn main [] (-> i64) 1)\n' > "$T/empty-param.coil"
  expect_rc_out 1 'parameter must be \(name :type\): `\(\)` names nothing' "an empty () parameter is a located error, not a crash" \
    "$COIL" check "$T/empty-param.coil"
  # Each stage dump loads the program as check does, sibling modules included,
  # and fails exactly when its stage does.
  mkdir -p "$T/dumps"
  printf '(module imp.lib)\n(export f)\n(defn f [] (-> i64) 3)\n' > "$T/dumps/lib.coil"
  printf '(module imp.main)\n(import "imp.lib" :as l)\n(defn main [] (-> i64) (l/f))\n' > "$T/dumps/main.coil"
  printf '(module m)\n(import "nope.mod" :as n)\n(defn main [] (-> i64) 0)\n' > "$T/dumps-missing.coil"
  printf '(module te)\n(defn main [] (-> i64) "x")\n' > "$T/dumps-type.coil"
  printf '(defn main [] (-> i64) (\n' > "$T/dumps-read.coil"
  local stage got
  got=""
  for stage in load expand hygiene resolved checked mono; do
    "$COIL" dump-$stage "$T/dumps/main.coil" >/dev/null 2>&1; got="$got $stage:$?"
    "$COIL" dump-$stage "$T/dumps-missing.coil" >/dev/null 2>&1; got="$got $?"
    "$COIL" dump-$stage "$T/dumps-type.coil" >/dev/null 2>&1; got="$got $?"
    "$COIL" dump-$stage "$T/dumps-read.coil" >/dev/null 2>&1; got="$got $?"
  done
  [ "$got" = " load:0 1 0 1 expand:0 1 0 1 hygiene:0 1 0 1 resolved:0 1 0 1 checked:0 1 1 1 mono:0 1 1 1" ] \
    && ok "stage dumps load as check does and fail exactly when their stage fails" \
    || bad "stage dumps load as check does and fail exactly when their stage fails" "stage:good missing-import type-error read-error =$got"
  expect_rc 1 "dump-read fails on a read error" "$COIL" dump-read "$T/dumps-read.coil"
  # The forms an imported file has before its (module …) keep bare names; a
  # defalias among them calls the function it names.
  mkdir -p "$T/prefix-alias"
  printf '(defn global-helper [] (-> i64) 42)\n(defalias local global-helper)\n(defn leaked [] (-> i64) (local))\n(module dep)\n(defn unused [] (-> i64) 0)\n' > "$T/prefix-alias/other.coil"
  printf '(module app)\n(import "dep")\n(defn main [] (-> i64) (leaked))\n' > "$T/prefix-alias/main.coil"
  if build "$T/prefix-alias/main.coil" "$T/prefix-alias/app"; then
    expect_rc 42 "a defalias before an imported file's (module …) calls its target" "$T/prefix-alias/app"
  fi
  # `(derive Persist T)` refuses, at the derive and naming the field, what a deep
  # copy cannot own.
  local persist_field
  for persist_field in "(ptr i8)|an opaque pointer" "(dyn Allocator)|a dyn is code" \
                       "(fnptr (cc/NativeCc::C) [i64] i64)|a function pointer" "(Option (Rc i64))|shared ownership" \
                       "(ArrayList (ptr u8))|an opaque pointer"; do
    printf '(module refuse)\n(import "coil.alloc" :use *)\n(import "coil.cc" :as cc)\n(import "coil.rc" :use [Rc])\n(import "coil.arraylist" :use *)\n(import "coil.persist" :use *)\n(defstruct Held [(name (slice u8)) (f %s)])\n(derive Persist Held)\n(defn main [] (-> i64) 0)\n' \
      "${persist_field%%|*}" > "$T/refuse.coil"
    expect_rc_out 1 "field 'f' of Held has type .*: ${persist_field#*|}" \
      "derive Persist refuses a field of type ${persist_field%%|*}" "$COIL" check "$T/refuse.coil"
  done
  # A line directive places the text after it in the file it names, from the
  # line and column it gives, until a bare `;#line`: a diagnostic and a panic
  # report there, and the text after the bare directive is its own again.
  printf '%s\n' '(module located)' '(import "coil.panic" :use *)' \
    ';#line "grammar.rules" 40:7' '(defn rule [(n i64)] (-> i64)' '  (+ n "x"))' ';#line' \
    '(defn main [] (-> i64) (+ 1 "y"))' > "$T/located.coil"
  expect_rc_out 1 'grammar.rules:41:8' "check: a diagnostic after a line directive is in the file it names" \
    "$COIL" check "$T/located.coil"
  expect_rc_out 1 'located.coil:7:' "check: after a bare line directive the text is its own" \
    "$COIL" check "$T/located.coil"
  # The entry is read the same way when the compile does not start from the
  # library state (a stale state, --debug-checks, a core provider of its own).
  expect_rc_out 1 'grammar.rules:41:8' "check: a line directive places text without the library state" \
    env COIL_LIBRARY_STATE=0 "$COIL" check "$T/located.coil"
  printf '%s\n' '(module locpanic)' '(import "coil.panic" :use *)' \
    ';#line "grammar.rules" 40:7' '(defn rule [] (-> i64)' '  (panic "rule failed"))' ';#line' \
    '(defn main [] (-> i64) (rule))' > "$T/locpanic.coil"
  expect_crash 'at grammar.rules:41:3' "run: a panic after a line directive is in the file it names" \
    "$COIL" run "$T/locpanic.coil"
}

# ---------------------------------------------------------------------------
section_fmt() {
  printf '(defn a [] (-> i64)    1)\n' > "$T/messy1.coil"
  printf '(defn b [] (-> i64)    2)\n' > "$T/messy2.coil"
  local out n
  out=$("$COIL" fmt --check "$T/messy1.coil" "$T/messy2.coil" 2>&1)
  n=$(grep -c "not formatted" <<<"$out")
  [ "$n" = 2 ] && ok "fmt --check names every unformatted file" || bad "fmt --check names every unformatted file" "named $n of 2: $out"
  expect_rc 2 "fmt on a directory is an error" "$COIL" fmt "$T"

  out=$(printf '(defn piped [] (-> i64)    1)\n' | "$COIL" fmt - 2>&1)
  [ "$out" = "$(printf '(defn piped [] (-> i64)\n  1)')" ] && ok "fmt - formats standard input" \
    || bad "fmt - formats standard input" "$out"
  printf '(defn c [] (-> i64)    1)\n' | "$COIL" fmt --check - >/dev/null 2>&1
  [ $? = 1 ] && ok "fmt --check - reports unformatted standard input" || bad "fmt --check - on stdin" "wrong exit status"
  printf '(defn c [] (-> i64) 1)\n' | "$COIL" fmt --write - >/dev/null 2>&1
  [ $? = 2 ] && ok "fmt --write - is a usage error" || bad "fmt --write - is a usage error" "wrong exit status"
  # `coil fmt` runs coil-fmt beside the compiler; run alone it does the same.
  expect_rc 1 "coil-fmt, run on its own, reports an unformatted file" "$(dirname "$COIL")/coil-fmt" --check "$T/messy1.coil"
  mkdir -p "$T/lone-tool"
  cp "$COIL" "$T/lone-tool/coil"
  out=$(cd "$T/lone-tool" && PATH=/usr/bin:/bin ./coil fmt messy.coil 2>&1)
  case "$out" in *"no coil-fmt beside"*) ok "a compiler with no coil-fmt says where it looked" ;;
    *) bad "a compiler with no coil-fmt says where it looked" "$out" ;; esac

  # Ruby's Open3 hands a child O_NONBLOCK pipe ends. A parent slow to feed the
  # input and slow to drain the output must still get all of it: EAGAIN is not
  # end of input, and a refused write is retried. A write that fails is an exit 1.
  out=$(python3 - "$COIL" <<'EOF' 2>&1
import fcntl, os, subprocess, sys, time
coil = sys.argv[1]
src = b"(defn f [] (-> i64)\n  1)\n\n" * 6000
in_r, in_w = os.pipe(); out_r, out_w = os.pipe()
for fd in (in_r, out_w):
    fcntl.fcntl(fd, fcntl.F_SETFL, fcntl.fcntl(fd, fcntl.F_GETFL) | os.O_NONBLOCK)
p = subprocess.Popen([coil, "fmt", "-"], stdin=in_r, stdout=out_w)
os.close(in_r); os.close(out_w)
time.sleep(0.1)
view = memoryview(src)
while view:
    n = os.write(in_w, view[:16384]); view = view[n:]
    time.sleep(0.005)
os.close(in_w)
time.sleep(0.2)
out = b""
while True:
    chunk = os.read(out_r, 65536)
    if not chunk: break
    out += chunk
rc = p.wait()
print("rc", rc, "in", len(src), "out", len(out), "same" if out == src[:-1] else "differs")
EOF
)
  [ "$out" = "rc 0 in 156000 out 155999 same" ] && ok "fmt - reads and writes non-blocking pipes whole" \
    || bad "fmt - reads and writes non-blocking pipes whole" "$out"
  # balance: a form with a ( at column 0 inside it is clean when the file as a
  # whole balances; character literals end where the reader ends them; and a
  # missing ) is still found.
  printf '(defn f [(x i64)] (-> i64)\n  (+ x\n(let [c 3]\n  c)))\n' > "$T/col0.coil"
  expect_rc 0 "balance accepts a ( at column 0 inside a form" "$COIL" balance --check "$T/col0.coil"
  printf '(defn q [] (-> i64) (if (= #\\" #\\() #\\) #\\]))\n(defn r [] (-> i64) (+ \\( #\\\xc3\xa9 \\\xc3\xa9))\n' > "$T/chars.coil"
  expect_rc 0 "balance lexes \\c and #\\c character literals as the reader does" "$COIL" balance --check "$T/chars.coil"
  expect_rc 0 "...and the reader accepts that file" "$COIL" check "$T/chars.coil"
  printf '(defn g [] (-> i64)\n  (+ 1 2)\n' > "$T/open.coil"
  expect_rc_out 0 '^  \(\+ 1 2\)\)$' "balance still closes a missing )" "$COIL" balance "$T/open.coil"
  # A line that closes a form itself is inside it, however far left it starts:
  # indentation must not close the [ that this `status 2]` ends.
  printf '(defn f [] (-> i64)\n  (match x\n    (None [] (let [node 1\n                  status 2]\n      (if (= status 0) 1 2))))\n' > "$T/letvec.coil"
  expect_rc_out 0 '^                  status 2\]\)$' "balance leaves a line's own ] to the [ it closes" "$COIL" balance "$T/letvec.coil"

  printf '(defn c [] (-> i64) 1)\n' | "$COIL" fmt - >&- 2>/dev/null
  [ $? = 1 ] && ok "fmt - exits 1 when its output cannot be written" \
    || bad "fmt - exits 1 when its output cannot be written" "wrong exit status"

  out=$(printf '(defn width [] (-> bool) (or (= 1 1) (= 2 2) (= 3 3) (= 4 4) (= 5 5)))\n' | "$COIL" fmt --width 40 - 2>&1)
  case "$out" in *$'\n      (= 2 2)\n'*) ok "fmt --width sets the line width" ;; *) bad "fmt --width sets the line width" "$out" ;; esac
  expect_rc 2 "fmt --width 0 is rejected" "$COIL" fmt --width 0 "$T/seven.coil"
  out=$(printf '(defsum TheLongName ::doc/hidden false (AlphaVariant [(first i64) (second i64)]) (Gamma))\n' | "$COIL" fmt --width 40 - 2>&1)
  case "$out" in "(defsum TheLongName ::doc/hidden false"$'\n'*) ok "fmt keeps a defsum's annotation pairs on its head line" ;;
    *) bad "fmt keeps a defsum's annotation pairs on its head line" "$out" ;; esac

  cp "$T/messy1.coil" "$T/write.coil"
  "$COIL" fmt --write "$T/write.coil" >/dev/null 2>&1
  expect_rc 0 "fmt --write leaves a file that --check accepts" "$COIL" fmt --check "$T/write.coil"
  # Writing is the default; --stdout prints and leaves the file.
  cp "$T/messy1.coil" "$T/printed.coil"
  out=$("$COIL" fmt --stdout "$T/printed.coil" 2>&1)
  [ "$out" = "$(printf '(defn a [] (-> i64)\n  1)')" ] && cmp -s "$T/printed.coil" "$T/messy1.coil" \
    && ok "fmt --stdout prints the file and leaves it" || bad "fmt --stdout prints the file and leaves it" "$out"
  cp "$T/messy1.coil" "$T/default.coil"
  out=$("$COIL" fmt "$T/default.coil" 2>/dev/null)
  [ -z "$out" ] && "$COIL" fmt --check "$T/default.coil" >/dev/null 2>&1 \
    && ok "fmt rewrites a file in place by default" || bad "fmt rewrites a file in place by default" "$out: $(cat "$T/default.coil")"
  expect_rc 2 "fmt --check --stdout is a usage error" "$COIL" fmt --check --stdout "$T/messy1.coil"

  # Comments: one right after `(` moves in front of the list; one between a
  # binding and its value stays in that binding. The program still means the same.
  printf '(module fmtcomments)\n(defn main [] (-> i64)\n  (let [x 1\n        v\n        ; between name and value\n        [1 2]\n        w [; inside\n           3]]\n    (; before the head\n     if (= x 1) (+ x (get v 1) (get w 0)) 0)))\n' > "$T/comments.coil"
  "$COIL" fmt --write "$T/comments.coil" >/dev/null 2>&1
  expect_rc 6 "fmt keeps a list that starts with a comment a program" "$COIL" run "$T/comments.coil"
  local text
  text=$(cat "$T/comments.coil")
  case "$text" in *"; before the head"*"(if (= x 1)"*) ok "fmt moves a comment after ( in front of the list" ;;
    *) bad "fmt moves a comment after ( in front of the list" "$text" ;; esac
  case "$text" in *"v"*"; between name and value"*"[1 2]"*"w"*) ok "fmt keeps a comment inside its binding" ;;
    *) bad "fmt keeps a comment inside its binding" "$text" ;; esac
  expect_rc 0 "fmt of those comments is idempotent" "$COIL" fmt --check "$T/comments.coil"

  # A closing delimiter after a comment starts its own line, and a comment right
  # after an opening bracket inside a form lays out the same on a second pass.
  printf '(module fmtclose)\n(defn main [] (-> i64)\n  (do\n    7 ; the closer is not part of this comment\n  ))\n' > "$T/closer.coil"
  "$COIL" fmt --write "$T/closer.coil" >/dev/null 2>&1
  expect_rc 7 "fmt keeps a closing delimiter out of a trailing comment" "$COIL" run "$T/closer.coil"
  expect_rc 0 "...and that layout is a fixpoint" "$COIL" fmt --check "$T/closer.coil"
  printf '(module fmtlead)\n(def TABLE\n  [; first section\n   1 2])\n(defn main [] (-> i64) (get TABLE 1))\n' > "$T/lead.coil"
  "$COIL" fmt --write "$T/lead.coil" >/dev/null 2>&1
  expect_rc 0 "fmt of a comment after [ in a def is a fixpoint after one pass" "$COIL" fmt --check "$T/lead.coil"
  expect_rc 2 "...and the program still means the same" "$COIL" run "$T/lead.coil"

  # balance's filter output is its result: a clean file it cannot write fails.
  printf '(defn f [] 42)\n' > "$T/clean.coil"
  COIL_BALANCE_LOG=0 "$COIL" balance "$T/clean.coil" >&- 2>/dev/null
  [ $? = 1 ] && ok "balance exits 1 when an unchanged file cannot be written" \
    || bad "balance exits 1 when an unchanged file cannot be written" "wrong exit status"
  # Every run appends its outcome, a refusal included.
  mkdir -p "$T/balance-home"
  printf '(a [b))\n' > "$T/refused.coil"
  HOME="$T/balance-home" COIL_BALANCE_LOG=1 "$COIL" balance "$T/refused.coil" >/dev/null 2>&1
  local log
  log=$(cat "$T/balance-home/.coil/balance-log.jsonl" 2>&1)
  case "$log" in *'"outcome":"refused","cause":"mismatch"'*) ok "balance logs a refusal with its cause" ;;
    *) bad "balance logs a refusal with its cause" "$log" ;; esac

  local base
  for base in layout vertical_spacing; do
    "$COIL" fmt --stdout "tests/cli/fmt/${base}_input.coil.in" > "$T/$base.got" 2>&1
    cmp -s "tests/cli/fmt/${base}_expected.coil" "$T/$base.got" \
      && ok "fmt lays out tests/cli/fmt/${base}_input.coil.in as expected" \
      || bad "fmt lays out tests/cli/fmt/${base}_input.coil.in as expected" \
             "$(diff -u "tests/cli/fmt/${base}_expected.coil" "$T/$base.got" | head -40)"
  done
  expect_rc 0 "the expected layout is a fixpoint" "$COIL" fmt --check tests/cli/fmt/layout_expected.coil
  # An input is not named *.coil so that formatting the tree leaves it alone: as its
  # own expected output, it would make the check above prove nothing.
  expect_rc 1 "the layout input is not already formatted" "$COIL" fmt --check tests/cli/fmt/layout_input.coil.in

  # Formatting moves whitespace. A file the reader refuses is reported and left alone:
  # no closer is invented for it, and none is dropped.
  local malformed name
  for malformed in '(defn f [] (-> i64)|unclosed' '(defn f [] (-> i64) 1))|stray' '(defn f [] [1 2)|mismatched' '(def s "open|string'; do
    name=${malformed##*|}
    printf '%s\n' "${malformed%|*}" > "$T/refused-$name.coil"
    cp "$T/refused-$name.coil" "$T/refused-$name.before"
    expect_rc_out 2 "refused-$name.coil:1:" "fmt reports the $name form where the reader does" "$COIL" fmt "$T/refused-$name.coil"
    expect_rc 2 "fmt --check calls the $name form an error, not unformatted" "$COIL" fmt --check "$T/refused-$name.coil"
    expect_rc 2 "fmt --write refuses the $name form" "$COIL" fmt --write "$T/refused-$name.coil"
    cmp -s "$T/refused-$name.before" "$T/refused-$name.coil" \
      && ok "fmt --write leaves the $name form as it was" \
      || bad "fmt --write leaves the $name form as it was" "$(cat "$T/refused-$name.coil")"
    expect_rc 2 "fmt - refuses the $name form" sh -c '"$1" fmt - < "$2"' sh "$COIL" "$T/refused-$name.coil"
  done
}

# ---------------------------------------------------------------------------
section_lint() {
  # A type spelled as a keyword no longer checks; the error names `coil lint
  # --fix`, which writes the names wherever a type is and leaves keyword values.
  printf '%s' '(module kwtypes)
(import "coil.primitive" :as primitive)
(defstruct P [(x :i64) (y (ptr :u8))])
(defsum S (A [(v :i32)]) (B))
(defn twice [(n :i64)] (-> :i64) (* n 2))
(defn pick [(s S)] (-> :i64) (match s (A [v] (primitive/cast :i64 v)) (B [] 0)))
(defn main [] (-> :i64)
  (let [k :i64
        p (P :x 1 :y (primitive/cast (ptr :u8) 0))]
    (if (= k :i64) (+ (twice (.x p)) (+ (pick (A :v 1)) (primitive/cast :i64 (sizeof :i32)))) 0)))
' > "$T/keyword-types.coil"
  expect_rc_out 1 "= help: write the type as i64, or run \`coil lint --fix\`" \
    "a type spelled as a keyword is an error naming the fix" "$COIL" check "$T/keyword-types.coil"
  "$COIL" lint "$T/keyword-types.coil" --fix >/dev/null 2>&1 </dev/null
  case "$(cat "$T/keyword-types.coil")" in
    *'(defstruct P [(x i64) (y (ptr u8))])'*'(A [(v i32)])'*'[(n i64)] (-> i64)'*'primitive/cast i64 v)'*'k :i64'*'primitive/cast (ptr u8) 0)'*'(= k :i64)'*'(sizeof i32)'*)
      expect_rc 7 "lint --fix writes a type spelled as a keyword as its name, and leaves keyword values" "$COIL" run "$T/keyword-types.coil" ;;
    *) bad "lint --fix writes a type spelled as a keyword as its name, and leaves keyword values" "$(cat "$T/keyword-types.coil")" ;;
  esac
  # A C function given the plain address of one that takes a struct calls the
  # wrong entry of it; a written type, an export-c, or a parameter that is a
  # reference already leaves nothing to say.
  cat > "$T/callback-address.coil" <<'EOF'
(module callback-address)
(import "coil.cc" :as cc)
(defstruct Pair [(a i64) (b i64)])
(extern given :cc (cc/NativeCc::C) [(ptr i8)] (-> i64))
(defn first-of [(p Pair)] (-> i64) (.a p))
(defn exported [(p Pair)] (-> i64) (.a p))
(export-c [exported :as "callback_exported"])
(defn borrowed [(p (ref Pair))] (-> i64) (.a p))
(defn scalar [(p i64)] (-> i64) p)
(defn own [(p (ptr i8))] (-> i64) (if (= p (cast (ptr i8) 0)) 0 1))
(defstruct Ops [(run (ptr i8)) (kept (ptr i8))])
(defn result [] (-> (ptr i8)) (cast (ptr i8) (fnptr-of first-of))) ; warned
(defn kept-result [] (-> (ptr i8)) (cast (ptr i8) (fnptr-of first-of)))
(defn main [] (-> i64)
  (given (cast (ptr i8) (fnptr-of first-of))) ; warned
  (given (cast (ptr i8) (cast i64 (cast (ptr i8) (fnptr-of first-of))))) ; warned
  (let [f (fnptr-of first-of) g f] (given (cast (ptr i8) g))) ; warned
  (let [(mut f) (cast (ptr i8) 0)]
    (set! f (cast (ptr i8) (fnptr-of first-of))) ; warned
    (given f))
  (let [f (cast (ptr i8) (fnptr-of first-of))] (own f))
  (let [f (fnptr-of first-of)] (given (cast (ptr i8) (cast (fnptr (cc/NativeCc::C) [Pair] i64) f))))
  (let [(mut ops) (Ops :run (cast (ptr i8) (fnptr-of first-of))
                       :kept (cast (ptr i8) (fnptr-of first-of)))]
    (set! (.run ops) (cast (ptr i8) (fnptr-of first-of))) ; warned
    (own (.kept ops))
    (given (.run ops)))
  (let [(mut ops) (Ops :run (cast (ptr i8) (fnptr-of first-of)) :kept (cast (ptr i8) 0))
        (mut other) (Ops :run (cast (ptr i8) 0) :kept (cast (ptr i8) 0))]
    (own (.run ops))
    (given (.run other))
    (store! (field ops kept) (cast (ptr i8) (fnptr-of first-of))) ; warned
    (given (load (field ops kept))))
  (let [(mut f) (cast (ptr i8) (fnptr-of first-of))]
    (own f)
    (set! f (cast (ptr i8) 0))
    (given f)
    (if (= (own f) 0) (set! f (cast (ptr i8) (fnptr-of first-of))) (do (given f) 0)))
  (let [ops (Ops :run (cast (ptr i8) (fnptr-of first-of)) :kept (cast (ptr i8) 0))] ; warned
    (given (.run ops)))
  (let [c (own (cast (ptr i8) 0)) (mut f) (cast (ptr i8) 0)
        g (if (= c 0) (cast (ptr i8) (fnptr-of first-of)) (cast (ptr i8) 0))]
    (if (= c 0) (do (own g) 0) (given g))
    (when (= c 0) (set! f (cast (ptr i8) (fnptr-of first-of))) (own f) 0)
    (unless (= c 0) (given f) 0))
  (let [(mut kept) (cast (ptr i8) 0) cell (cast (ptr (ptr i8)) (mut kept))]
    (store! cell (cast (ptr i8) (fnptr-of first-of)))
    (given (cast (ptr i8) cell)))
  (given (if (= (own (kept-result)) 1) (result) (cast (ptr i8) (fnptr-of first-of)))) ; warned
  (given (cast (ptr i8) (cast (fnptr (cc/NativeCc::C) [Pair] i64) (fnptr-of first-of))))
  (given (cast (ptr i8) (fnptr-of exported)))
  (given (cast (ptr i8) (fnptr-of borrowed)))
  (given (cast (ptr i8) (fnptr-of scalar)))
  (own (cast (ptr i8) (fnptr-of first-of))))
EOF
  out=$("$COIL" lint "$T/callback-address.coil" 2>&1)
  if [ "$(grep -A1 "takes its struct by reference" <<<"$out" | grep -o "callback-address.coil:[0-9]*" | cut -d: -f2 | sort -n)" = "$(grep -n "; warned" "$T/callback-address.coil" | cut -d: -f1)" ]; then
    ok "lint warns of a plain address given to C of a function that takes a struct, and of no other"
  else
    bad "lint warns of a plain address given to C of a function that takes a struct, and of no other" "$out"
  fi
  # --fix must actually rewrite (two rounds: primitive spellings, then set!).
  python3 -c '
import sys
open(sys.argv[1], "w").write(
    "(module lint-fires-probe)\n"
    "(import \"coil.primitive\" :as primitive)\n"
    "(defn main [] (-> i64)\n"
    "  (let [(mut x) 0]\n"
    "    (primitive/store! x 2)\n"
    "    (if (primitive/icmp-ge (primitive/load x) 2) 0 1)))\n")
' "$T/probe.coil"
  cp "$T/probe.coil" "$T/probe.orig"
  # --diff analyses its rewrites in memory: it never opens the file to write, so
  # even the modification time stays (one in the past, so a write in the same
  # second still shows).
  touch -t 202001020304 "$T/probe.coil"
  local diff_out rc mtime_before mtime_after
  mtime_before=$(stat -c %Y "$T/probe.coil" 2>/dev/null || stat -f %m "$T/probe.coil")
  diff_out=$("$COIL" lint "$T/probe.coil" --diff 2>&1); rc=$?
  mtime_after=$(stat -c %Y "$T/probe.coil" 2>/dev/null || stat -f %m "$T/probe.coil")
  if ! cmp -s "$T/probe.orig" "$T/probe.coil"; then
    bad "lint --diff prints the fix and writes nothing" "--diff changed the file"
  elif [ -z "$mtime_before" ] || [ "$mtime_before" != "$mtime_after" ]; then
    bad "lint --diff prints the fix and writes nothing" "--diff wrote the file: its mtime went from '$mtime_before' to '$mtime_after'"
  else
    case "$diff_out" in
      *"+"*"(set! x 2)"*) ok "lint --diff prints the fix and writes nothing" ;;
      *) bad "lint --diff prints the fix and writes nothing" "exit $rc, no (set! x 2) in the diff: $(head -c 600 <<<"$diff_out")" ;;
    esac
  fi
  # The standard profile's checkers are kept compiled beside the compiler (beside
  # an installed library, else beside the binary), built by the first lint that
  # finds none; later lints load it instead of compiling coil.lint.default.
  local profile fix_out
  if [ -d "$(dirname "$COIL")/../lib/coil/stdlib" ]; then
    profile="$(dirname "$COIL")/../lib/coil/lint-profile"
  else
    profile="$COIL.lint-profile"
  fi
  fix_out=$("$COIL" lint "$T/probe.coil" --fix --verbose 2>&1); rc=$?
  case "$fix_out" in
    *"building the lint profile"*) bad "lint loads the lint profile an earlier lint built" "$fix_out" ;;
    *"analysis 1"*)
      if [ -f "$profile/metadata" ]; then
        ok "lint loads the lint profile an earlier lint built"
      else
        bad "lint loads the lint profile an earlier lint built" "no profile at $profile"
      fi ;;
    *) bad "lint loads the lint profile an earlier lint built" "exit $rc: $fix_out" ;;
  esac
  local fixed
  fixed=$(cat "$T/probe.coil")
  case "$fixed" in
    *"primitive/store!"*|*"primitive/icmp-"*) bad "lint --fix rewrites to the modern spellings" "exit $rc: $(head -c 600 <<<"$fixed")" ;;
    *"(set! x 2)"*"(load x)"*) ok "lint --fix rewrites to the modern spellings" ;;
    *) bad "lint --fix rewrites to the modern spellings" "exit $rc: $(head -c 600 <<<"$fixed")" ;;
  esac
  expect_rc 0 "the fixed file checks" "$COIL" check "$T/probe.coil"
  # A stack cell's initializer took its type from the cell; the local it becomes
  # keeps that type, or `[…]` would be an i64 array read through a u32 pointer.
  printf '%s' '(module lint-cell-probe)
(import "coil.primitive" :as primitive)
(defn main [] (-> i64)
  (let [h (primitive/alloc-stack (array u32 2))
        hp (primitive/cast (ptr u32) h)]
    (store! h [0x11111111 0x22222222])
    (if (= (load (primitive/index hp 1)) 0x22222222) 0 1)))
' > "$T/cell.coil"
  "$COIL" lint "$T/cell.coil" --fix >/dev/null 2>&1
  case "$(cat "$T/cell.coil")" in
    *"(mut h)"*) expect_rc 0 "lint --fix keeps a stack cell's element type in the local" "$COIL" run "$T/cell.coil" ;;
    *) bad "lint --fix keeps a stack cell's element type in the local" "not rewritten: $(cat "$T/cell.coil")" ;;
  esac
  # A comment the rewrite cannot place inside the new form goes after it on its
  # own line, ahead of the closers that follow the form on its last line.
  printf '%s' '(module lint-cell-comment)
(import "coil.primitive" :as primitive)
(defn main [] (-> i64)
  (let [out (primitive/alloc-stack i64)]
    (primitive/store! out 7)
    ; the result
    (primitive/load out)))
' > "$T/cell-comment.coil"
  "$COIL" lint "$T/cell-comment.coil" --fix >/dev/null 2>&1
  case "$(cat "$T/cell-comment.coil")" in
    *"(mut out)"*"; the result"*) expect_rc 7 "lint --fix keeps a carried comment off the closers after it" "$COIL" run "$T/cell-comment.coil" ;;
    *) bad "lint --fix keeps a carried comment off the closers after it" "not rewritten: $(cat "$T/cell-comment.coil")" ;;
  esac
  # A comment after a node on its line is about that node: it stays after the
  # node's rewrite, in its own branch, not in front of the next node kept.
  printf '%s' '(module lint-trailing)
(import "coil.primitive" :as primitive)
(defn pick [(c bool)] (-> i64)
  (let [out (primitive/alloc-stack i64)]
    (if c
        (primitive/store! out 1)  ; the true branch
        (primitive/store! out 2))  ; the false branch
    (primitive/load out)))
(defn main [] (-> i64) (+ (pick true) (* 10 (pick false))))
' > "$T/trailing.coil"
  "$COIL" lint "$T/trailing.coil" --fix >/dev/null 2>&1
  local trailing
  trailing=$(cat "$T/trailing.coil")
  case "$trailing" in
    *"(mut out)"*"1)  ; the true branch"*"2))  ; the false branch"*)
      expect_rc 21 "lint --fix keeps a trailing comment after the node it trails" "$COIL" run "$T/trailing.coil" ;;
    *) bad "lint --fix keeps a trailing comment after the node it trails" "$trailing" ;;
  esac
  # A cast of a literal its type holds is an ascription, or the literal itself (in
  # the author's spelling) for the literal's own type; a cast that truncates stays.
  printf '%s' '(module lint-literal-cast-probe)
(import "coil.primitive" :as primitive)
(defn main [] (-> i64)
  (let [a (primitive/cast u32 126)
        b (cast i64 0x7f)
        c (cast f64 1.5)
        d (primitive/cast u8 -1)]
    (println "{} {} {} {}" a b c d)
    0))
' > "$T/literal-cast.coil"
  "$COIL" lint "$T/literal-cast.coil" --fix >/dev/null 2>&1
  case "$(cat "$T/literal-cast.coil")" in
    *"a (: 126 u32)"*"b 0x7f"*"c 1.5"*"d (primitive/cast u8 -1)"*)
      expect_rc_out 0 "^126 127 1.5 255$" "lint --fix drops the cast of a literal its type holds" \
        "$COIL" run "$T/literal-cast.coil" ;;
    *) bad "lint --fix drops the cast of a literal its type holds" "$(cat "$T/literal-cast.coil")" ;;
  esac
  # Fixing is coil check's, for any metaprogram's suggestions; coil lint is that with
  # the standard rules.
  printf '(module fixing)\n(import "coil.primitive" :as primitive)\n(defn same [(x i64)] (-> bool) (primitive/icmp-eq x x))\n(defn main [] (-> i64) 0)\n' > "$T/fixing.coil"
  cp "$T/fixing.coil" "$T/fixing.orig"
  expect_rc 0 "check --fix with no checker changes nothing" "$COIL" check --fix "$T/fixing.coil"
  cmp -s "$T/fixing.coil" "$T/fixing.orig" && ok "check --fix with no checker leaves the file" \
    || bad "check --fix with no checker leaves the file" "$(cat "$T/fixing.coil")"
  local linted checked
  linted=$("$COIL" lint "$T/fixing.coil" 2>&1)
  checked=$("$COIL" check --use coil.lint.default "$T/fixing.coil" 2>&1)
  [ -n "$linted" ] && [ "$linted" = "$checked" ] && ok "coil lint is check --use coil.lint.default" \
    || bad "coil lint is check --use coil.lint.default" "lint: $linted; check: $checked"
  expect_rc 0 "check --fix applies a checker's suggestions" "$COIL" check --fix --use coil.lint.default "$T/fixing.coil"
  case "$(cat "$T/fixing.coil")" in
    *primitive/icmp-eq*) bad "check --fix rewrote the file" "$(cat "$T/fixing.coil")" ;;
    *) ok "check --fix rewrote the file" ;;
  esac

  # A fix that does not compile is rolled back byte for byte, across the project.
  mkdir -p "$T/broken-project/src"
  printf '[package]\nname = "broken-project"\nentry = "src/main.coil"\nsource-roots = ["src"]\n' > "$T/broken-project/Coil.toml"
  printf '(module broken-project)\n(import "broken-dependency")\n(import "coil.primitive" :as primitive)\n(defn main [] (-> i64) (if (primitive/icmp-eq 1 1) 42 0))\n' > "$T/broken-project/src/main.coil"
  printf '(module broken-dependency)\n(defn broken [] (-> i64) missing)\n' > "$T/broken-project/src/dependency.coil"
  cp "$T/broken-project/src/main.coil" "$T/broken-main.orig"
  (cd "$T/broken-project" && "$COIL" lint --fix >/dev/null 2>&1); rc=$?
  [ "$rc" != 0 ] && cmp -s "$T/broken-main.orig" "$T/broken-project/src/main.coil" \
    && ok "project lint --fix that cannot compile rolls back every file" \
    || bad "project lint --fix that cannot compile rolls back every file" "exit $rc"
  # A project's own before-expand transform is part of the program a project-wide
  # lint checks: here it adds `generated` to every module the program has, which
  # their code calls. What it adds is not the user's code (`code-from-user?`),
  # in a module that imports it or one that does not, and neither is what a
  # macro it calls there expands to.
  mkdir -p "$T/lint-transform/src/app" "$T/lint-transform/tools"
  printf '[package]\nname = "lint-transform"\nentry = "src/app.coil"\nsource-roots = ["src", "tools"]\n' > "$T/lint-transform/Coil.toml"
  printf '%s' '(module tools.gen)
(import "coil.primitive" :as primitive)
(import "coil.phase" :as phase)
(import "coil.meta" :as meta)
(defn mine? [(m Code)] (-> bool)
  (let [n (primitive/code-source (primitive/code-nth m 0))]
    (or (= n "app") (= n "app.other"))))
(defn adds? [(f Code)] (-> bool)
  (and (primitive/code-list? f) (> (primitive/code-count f) 1)
       (= (primitive/code-source (primitive/code-nth f 1)) "generated")))
;; a macro call no source wrote: a list built, not a template quoted
(defn fresh-when [] (-> Code)
  (let [l (primitive/code-list-new)]
    (primitive/code-list-push! l (primitive/syntax->datum (primitive/code-symbol "when")))
    (primitive/code-list-push! l `(> 2 1))
    (primitive/code-list-push! l `1)
    (primitive/code-list-done l)))
(defn with-generated [(m Code)] (-> Code)
  (if (not (mine? m))
      m
      (let [out (primitive/code-list-new)
            (mut seen) false]
        (for [i (range 0 (primitive/code-count m))]
          (when (adds? (primitive/code-nth m i)) (set! seen true))
          (primitive/code-list-push! out (primitive/code-nth m i)))
        (unless seen
          (primitive/code-list-push! out
            `(defn* ~(primitive/syntax->datum (primitive/code-symbol "generated")) [] (-> i64)
               ~(fresh-when)
               1)))
        (primitive/code-list-like m (primitive/code-list-done out)))))
(defn gen [(modules Code)] (-> Code)
  (let [out (primitive/code-list-new)]
    (for [i (range 0 (primitive/code-count modules))]
      (primitive/code-list-push! out (with-generated (primitive/code-nth modules i))))
    `(do ~@(primitive/code-list-done out))))
(meta/register-transform gen :phase (phase/Phase::BeforeExpand))
(defn judge-node [(n Code) (file String)] (-> i64)
  (when (and (primitive/code-from-user? n) (= (primitive/code-file n) file))
    (primitive/report n "the transform'"'"'s form counts as the user'"'"'s"))
  (when (primitive/code-list? n)
    (for [i (range 0 (primitive/code-count n))] (judge-node (primitive/code-nth n i) file)))
  0)
(defn judge [(modules Code)] (-> void)
  (for [i (range 0 (primitive/code-count modules))]
    (let [m (primitive/code-nth modules i)]
      (when (mine? m)
        (for [k (range 1 (primitive/code-count m))]
          (let [f (primitive/code-nth m k)]
            (when (adds? f)
              (judge-node f (primitive/code-file (primitive/code-nth m (- (primitive/code-count m) 2)))))))))))
(meta/register-checker judge)
' > "$T/lint-transform/tools/gen.coil"
  printf '(module app)\n(import "tools.gen")\n(import "app.other" :as other)\n(defn main [] (-> i64) (+ (generated) (other/twice 1)))\n' > "$T/lint-transform/src/app.coil"
  printf '(module app.other)\n(defn twice [(n i64)] (-> i64) (* n (generated)))\n' > "$T/lint-transform/src/app/other.coil"
  expect_rc 0 "a project-wide lint runs the project's before-expand transform" \
    sh -c 'cd "$1" && "$2" lint' _ "$T/lint-transform" "$COIL"
  expect_rc 0 "what a transform adds is not the user's code, in a module that does not import it" \
    sh -c 'cd "$1" && "$2" check' _ "$T/lint-transform" "$COIL"
  # The authored-source view (coil.meta's source-modules, imports, references and
  # their bindings): import-aliases plans a qualification and suggests it as one
  # group.
  printf '(module star-probe)\n(import "coil.string" :use *)\n(defn main [] (-> i64)\n  (if (blank? (: 32 u8)) 0 1))\n' > "$T/star-probe.coil"
  diff_out=$("$COIL" lint "$T/star-probe.coil" --use coil.lint.import-aliases --diff 2>&1); rc=$?
  case "$diff_out" in
    *'+(import "coil.string" :as string)'*'+  (if (string/blank? (: 32 u8)) 0 1))'*)
      ok "import-aliases qualifies a wildcard import's references" ;;
    *) bad "import-aliases qualifies a wildcard import's references" "exit $rc: $diff_out" ;;
  esac
  # `(total [x 2])` reads as type arguments or an array value until resolution
  # chooses; its head is a call either way, so the source view binds it.
  mkdir -p "$T/bracket-call/b"
  printf '[package]\nname = "b"\nentry = "b/main.coil"\nsource-roots = ["."]\n' > "$T/bracket-call/Coil.toml"
  printf '(module b.h)\n(defn total [(v (array i64 2))] (-> i64) (+ (get v 0) (get v 1)))\n' > "$T/bracket-call/b/h.coil"
  printf '(module b.main)\n(import "b.h" :use *)\n(defn main [] (-> i64) (let [x 1] (total [x 2])))\n' > "$T/bracket-call/b/main.coil"
  diff_out=$(cd "$T/bracket-call" && "$COIL" lint b/main.coil --use coil.lint.import-aliases --diff 2>&1); rc=$?
  case "$diff_out" in
    *'+(import "b.h" :as h)'*'(h/total [x 2])'*) ok "import-aliases qualifies a call whose first argument is an array naming a local" ;;
    *) bad "import-aliases qualifies a call whose first argument is an array naming a local" "exit $rc: $diff_out" ;;
  esac
  # A project's own lint can hold it to one spelling of a variant, either way,
  # with a fix (tests/cli/variant_style.coil): bare where the bare name reaches
  # the same variant, named by its sum everywhere else.
  mkdir -p "$T/variant-style/rules"
  cp "$ROOT/tests/cli/variant_style.coil" "$T/variant-style/rules/"
  printf '[package]\nname = "vs"\nentry = "main.coil"\nsource-roots = [".", "rules"]\n' > "$T/variant-style/Coil.toml"
  printf '%s' '(module main)
(defsum Light (Red) (Green))
(defsum Paint (Red) (Blue))
(defn f :inline (Always) [(x (Option i64))] (-> i64)
  (match x (Some [v] v) (Option::None [] 0)))
(defn g [(l Light)] (-> i64) (match l (Light::Red [] 1) (Green [] 2)))
(defn main [] (-> i64) (+ (f (Some 3)) (+ (g (Light::Red)) (g (Green)))))
' > "$T/variant-style/main.coil"
  expect_rc 6 "two sums of one module share a variant name" sh -c 'cd "$1" && "$2" run main.coil' _ "$T/variant-style" "$COIL"
  (cd "$T/variant-style" && "$COIL" lint main.coil --use variant-style --fix >/dev/null 2>&1)
  case "$(cat "$T/variant-style/main.coil")" in
    *'(match x (Option::Some [v] v) (Option::None [] 0))'*'(Light::Green [] 2)'*'(f (Option::Some 3))'*'(g (Light::Green))'*)
      expect_rc 6 "a lint names every variant by its sum, with a fix" sh -c 'cd "$1" && "$2" run main.coil' _ "$T/variant-style" "$COIL" ;;
    *) bad "a lint names every variant by its sum, with a fix" "$(cat "$T/variant-style/main.coil")" ;;
  esac
  (cd "$T/variant-style" && "$COIL" lint main.coil --use variant-style --lint-param variant-style.mode=bare --fix >/dev/null 2>&1)
  case "$(cat "$T/variant-style/main.coil")" in
    *'(match x (Some [v] v) (None [] 0))'*'(match l (Red [] 1) (Green [] 2))'*'(g (Light::Red))'*'(g (Green))'*)
      expect_rc 6 "a lint names variants bare where that is the same variant, with a fix" sh -c 'cd "$1" && "$2" run main.coil' _ "$T/variant-style" "$COIL" ;;
    *) bad "a lint names variants bare where that is the same variant, with a fix" "$(cat "$T/variant-style/main.coil")" ;;
  esac
  # A program that names variants by their modules no longer checks, and the
  # migration lint rewrites it, before expansion, into one that does.
  printf '%s' '(module old-variants)
(import "coil.cc" :as cc)
(import "coil.io" :as io :use [Errno])
(defn f :cc (cc/C) :inline (coil.core.Always) [] (-> i64) 6)
(defn main [] (-> i64) (f))
' > "$T/old-variants.coil"
  expect_rc_out 1 "write cc/NativeCc::C" "a variant named by its module is an error naming the fix" "$COIL" check "$T/old-variants.coil"
  "$COIL" lint "$T/old-variants.coil" --rule coil.lint.variant-names --fix >/dev/null 2>&1
  case "$(cat "$T/old-variants.coil")" in
    *':use [IoError]'*'(defn f :cc (cc/NativeCc::C) :inline (coil.core.InlinePolicy::Always)'*)
      expect_rc 6 "the variant-names lint fixes a program that no longer checks" "$COIL" run "$T/old-variants.coil" ;;
    *) bad "the variant-names lint fixes a program that no longer checks" "$(cat "$T/old-variants.coil")" ;;
  esac
  # Mending the stage that stopped checking lets the next report errors that
  # were there all along: the round is kept, and says what it revealed.
  printf '%s' '(module staged)
(import "coil.cc" :as cc)
(defcc mine :params [x0] :ret x0 :clobber [] :lower (cc/Shim))
(defn bad [] (-> i64) true)
(defn main [] (-> i64) 0)
' > "$T/staged.coil"
  staged_out=$("$COIL" lint "$T/staged.coil" --rule coil.lint.variant-names --fix 2>&1 </dev/null); rc=$?
  case "$rc:$(cat "$T/staged.coil"):$staged_out" in
    1:*':lower (cc/Lowering::Shim)'*'it now also reports'*"body has type bool"*)
      ok "a fix that lets checking go further is kept, and says what it revealed" ;;
    *) bad "a fix that lets checking go further is kept, and says what it revealed" "exit $rc: $staged_out" ;;
  esac
  # A for written before its binding was a vector no longer checks, and the
  # migration lint rewrites it, before expansion, into one that does: a bare
  # binding, a counting vector, for-in, and a vector the old for destructured.
  # It is run as the error says, over the project, which a top-level macro call
  # whose macro is written the old way does not stop; a for a module imports
  # from another (loop's, of the old shape) is that module's, and left alone.
  mkdir -p "$T/old-for"
  printf '[package]\nname = "of"\nentry = "main.coil"\nsource-roots = ["."]\n' > "$T/old-for/Coil.toml"
  printf '%s' '(module old-for)
(import "mac" :use [make])
(import "user" :as user)
(make two)
(defn f [(xs (slice i64))] (-> i64)
  (let [(mut t) 0]
    (for x xs (set! t (+ t x)))
    (for [i 0 3] (set! t (+ t i)))
    (for-in [a [10 20]] (set! t (+ t a)))
    (for [a b]
      [[1 2] [3 4]]
      (set! t (+ t (* a b))))
    t))
(defn main [] (-> i64) (+ (f [1 2]) (- (+ (two) (user/seven)) 9)))
' > "$T/old-for/main.coil"
  printf '%s' '(module mac)
(export make)
(defn make [(name Code)] (-> Code)
  (let [(mut n) 0]
    (for i (range 0 2) (set! n (+ n 1)))
    `(defn ~name [] (-> i64) 2)))
' > "$T/old-for/mac.coil"
  printf '%s' '(module loop)
(export for)
(defn for [(x Code) (xs Code) & (body Code)] (-> Code) `(do ~@body))
' > "$T/old-for/loop.coil"
  printf '%s' '(module user)
(import "loop" :use [for])
(export seven)
(defn seven [] (-> i64) (let [(mut n) 0] (for x 5 (set! n 7)) n))
' > "$T/old-for/user.coil"
  expect_rc_out 1 "coil lint --rule coil.lint.for --fix" "a for written the old way is an error naming the fix" sh -c 'cd "$1" && "$2" check main.coil' _ "$T/old-for" "$COIL"
  (cd "$T/old-for" && "$COIL" lint --rule coil.lint.for --fix >/dev/null 2>&1 </dev/null)
  case "$(cat "$T/old-for/main.coil")@$(cat "$T/old-for/mac.coil")@$(cat "$T/old-for/user.coil")" in
    *'(for [x xs] (set! t'*'(for [i (range 0 3)]'*'(for [a [10 20]]'*'(for [[a b] [[1 2] [3 4]]]'*@*'(for [i (range 0 2)] (set! n'*@*'(for x 5 (set! n 7))'*)
      expect_rc 50 "the for lint fixes a project that no longer checks" sh -c 'cd "$1" && "$2" run main.coil' _ "$T/old-for" "$COIL" ;;
    *) bad "the for lint fixes a project that no longer checks" "$(cat "$T/old-for/main.coil" "$T/old-for/mac.coil" "$T/old-for/user.coil")" ;;
  esac
  # What is right already is left alone: a for over a constant, and one whose
  # pair names a later let binds again. A bound the old for gave a type keeps it.
  mkdir -p "$T/new-for"
  printf '[package]\nname = "nf"\nentry = "main.coil"\nsource-roots = ["."]\n' > "$T/new-for/Coil.toml"
  cat > "$T/new-for/main.coil" <<'EOF'
(module new-for)
(const KINDS (: [1 5 7] (slice i64)))
(defn constant [] (-> i64)
  (let [(mut t) 0]
    (for [k KINDS]
      (when (= k 5) (continue))
      (set! t (+ t k)))
    t))
(defn main [] (-> i64)
  (let [(mut t) (constant)]
    (for [key value] [[1 2] [3 4]] (set! t (+ t (* key value))))
    (for [i (: 0 u64) 4] (set! t (+ t (cast i64 i))))
    (let [value 5] (+ t value))))
EOF
  (cd "$T/new-for" && "$COIL" lint --rule coil.lint.for --fix >/dev/null 2>&1 </dev/null)
  case "$(cat "$T/new-for/main.coil")" in
    *'(for [k KINDS]'*'(for [[key value] [[1 2] [3 4]]]'*'(for [i (range (: 0 u64) 4)]'*'(let [value 5] (+ t value))'*)
      expect_rc 33 "the for lint leaves constants and later names alone, and keeps a bound's type" \
        sh -c 'cd "$1" && "$2" run main.coil' _ "$T/new-for" "$COIL" ;;
    *) bad "the for lint leaves constants and later names alone, and keeps a bound's type" "$(cat "$T/new-for/main.coil")" ;;
  esac
  # Linting keeps the program's top-level macro calls until the checkers of the
  # program as written have run. One that makes an import gives a struct's field
  # its type, and an impl of the struct waits for it.
  mkdir -p "$T/made-import"
  printf '[package]\nname = "mi"\nentry = "main.coil"\nsource-roots = ["."]\n' > "$T/made-import/Coil.toml"
  printf '(module mi.state)\n(defstruct State [(n i64)])\n' > "$T/made-import/state.coil"
  printf '%s' '(module mi.target)
(defn machine-import [(name Code) (as Code) (alias Code)] (-> Code)
  `(import ~name :as ~alias))
' > "$T/made-import/target.coil"
  printf '%s' '(module mi.main)
(import "mi.target" :as target)
(target/machine-import "mi.state" :as st)
(defstruct Holder [(state (ptr st/State)) (k i64)])
(impl Copy Holder
  (copy-witness [(self (ref Holder))] (-> void) 0))
(defn k-of [(h (ref Holder))] (-> i64) (.k h))
(defn main [] (-> i64) 0)
' > "$T/made-import/main.coil"
  expect_rc 0 "linting a program whose imports a macro makes finds them" sh -c 'cd "$1" && "$2" lint' _ "$T/made-import" "$COIL"
  # A checker registered by the form the compiler knew by name, returning Code,
  # importing coil.lint by its old name: the metaprograms lint makes it a lint
  # registered by coil.lint's macro, taking nothing and returning void.
  mkdir -p "$T/old-meta/rules"
  printf '[package]\nname = "om"\nentry = "main.coil"\nsource-roots = [".", "rules"]\n' > "$T/old-meta/Coil.toml"
  printf '%s' '(module no-shout)
(import "coil.primitive" :as primitive)
(import "coil.lint.names" :as lint)
(defn no-shout [(modules Code)] (-> Code)
  (primitive/gensym)
  `0)
(checker no-shout)
' > "$T/old-meta/rules/no_shout.coil"
  printf '%s' '(module main)
(defn main [] (-> i64) 3)
' > "$T/old-meta/main.coil"
  expect_rc_out 1 "coil lint --rule coil.lint.metaprograms --fix" "a checker registered the old way is an error naming the fix" sh -c 'cd "$1" && "$2" check main.coil --use no-shout' _ "$T/old-meta" "$COIL"
  (cd "$T/old-meta" && "$COIL" lint rules/no_shout.coil --rule coil.lint.metaprograms --fix >/dev/null 2>&1 </dev/null)
  case "$(cat "$T/old-meta/rules/no_shout.coil")" in
    *'(import "coil.lint" :as lint)'*'(defn no-shout [] (-> void)'*'(lint/register-lint no-shout)'*)
      case "$(cat "$T/old-meta/rules/no_shout.coil")" in
        *'`0'*) bad "the metaprograms lint makes an old checker a lint" "$(cat "$T/old-meta/rules/no_shout.coil")" ;;
        *) expect_rc 0 "the metaprograms lint makes an old checker a lint" sh -c 'cd "$1" && "$2" check main.coil --use no-shout' _ "$T/old-meta" "$COIL" ;;
      esac ;;
    *) bad "the metaprograms lint makes an old checker a lint" "$(cat "$T/old-meta/rules/no_shout.coil")" ;;
  esac
  # uses-of: a quoted name finds the forms headed by its spelling, a
  # quasiquoted one every call of what it names here, however it is written.
  mkdir -p "$T/uses-of/rules"
  printf '[package]\nname = "uo"\nentry = "main.coil"\nsource-roots = [".", "rules"]\n' > "$T/uses-of/Coil.toml"
  printf '%s' '(module redundant-if)
(import "coil.meta" :as meta)
(import "coil.lint" :as lint)
(import "coil.primitive" :as primitive)
(defn redundant-if [] (-> void)
  (for [[_ condition & branches :as form] (meta/uses-of (quote if))
        :when (= branches `(true false))]
    (lint/suggest form "Use the condition directly" condition))
  (for [form (meta/uses-of `primitive/code-count)]
    (primitive/warn form "a count")))
(lint/register-lint redundant-if)
' > "$T/uses-of/rules/redundant_if.coil"
  printf '%s' '(module main)
(import "coil.primitive" :as p :rename [[code-count how-many]])
(defn positive? [(n i64)] (-> bool) (if (> n 0) true false))
(defn main [] (-> i64) (if (positive? 3) 4 5))
' > "$T/uses-of/main.coil"
  uses_out=$(cd "$T/uses-of" && "$COIL" check main.coil --use redundant-if 2>&1 </dev/null); rc=$?
  case "$rc:$uses_out" in
    0:*'Use the condition directly'*'(> n 0)'*) ok "uses-of finds the forms a quoted name heads" ;;
    *) bad "uses-of finds the forms a quoted name heads" "exit $rc: $uses_out" ;;
  esac
  # A wrong registration does not stop the checkers of the program as written,
  # which may be what fixes it, and a library (no entry) is fixed as a program is.
  mkdir -p "$T/old-library/src"
  printf '[package]\nname = "oldlib"\nsource-roots = ["src"]\n' > "$T/old-library/Coil.toml"
  printf '%s' '(module oldlib.pass)
(import "coil.phase" :as phase)
(import "coil.meta" :as meta)
(defn pass [(m Code)] (-> Code) m)
(meta/register-transform pass :modules (phase/OwnModules))
' > "$T/old-library/src/pass.coil"
  (cd "$T/old-library" && "$COIL" lint --rule coil.lint.variant-names --fix >/dev/null 2>&1 </dev/null)
  case "$(cat "$T/old-library/src/pass.coil")" in
    *'(meta/register-transform pass :modules (phase/Modules::OwnModules))'*)
      expect_rc 0 "a library whose registration names a variant by its module is fixed" sh -c 'cd "$1" && "$2" check' _ "$T/old-library" "$COIL" ;;
    *) bad "a library whose registration names a variant by its module is fixed" "$(cat "$T/old-library/src/pass.coil")" ;;
  esac
  # A variant joined to its sum by `/`, as it was before `::`, no longer
  # checks: the error says what to write and how to rewrite a whole project,
  # and the migration lint does it, through an alias, a module and in scope.
  mkdir -p "$T/slash-variants/src/sv"
  printf '[package]\nname = "sv"\nentry = "src/sv/main.coil"\nsource-roots = ["src"]\n' > "$T/slash-variants/Coil.toml"
  printf '%s' '(module sv.shapes)
(defsum Shape (Circle [(r i64)]) (Square [(s i64)]))
(export Shape)
' > "$T/slash-variants/src/sv/shapes.coil"
  printf '%s' '(module sv.main)
(import "coil.cc" :as cc)
(import "sv.shapes" :as shapes)
(defsum Light (Red) (Green))
(defn twice :cc (cc/NativeCc/C) :inline (coil.core.InlinePolicy/Always) [(x i64)] (-> i64) (* x 2))
(defn area [(x shapes/Shape)] (-> i64)
  (match x (shapes/Shape/Circle [r] (* r r)) (sv.shapes.Shape/Square [s] s)))
(defn light [(l Light)] (-> i64) (match l (Light/Red [] 1) (Green [] 2)))
(defn main [] (-> i64) (+ (area (shapes/Shape/Circle :r 2)) (+ (light (Light/Green)) (twice (match (Option/Some 0) (Some [v] v) (None [] 0))))))
' > "$T/slash-variants/src/sv/main.coil"
  expect_rc_out 1 "= help: write cc/NativeCc::C" \
    "a variant joined to its sum by '/' is an error naming the fix" sh -c 'cd "$1" && "$2" check' _ "$T/slash-variants" "$COIL"
  # The command the error names fixes them, and says only what is left.
  out=$(cd "$T/slash-variants" && "$COIL" lint --rule coil.lint.variant-names --fix 2>&1 </dev/null)
  case "$out" in *error*) bad "a --fix that mends every error does not print them" "$out" ;;
    *) ok "a --fix that mends every error does not print them" ;; esac
  case "$(cat "$T/slash-variants/src/sv/main.coil")" in
    *'(defn twice :cc (cc/NativeCc::C) :inline (coil.core.InlinePolicy::Always)'*'(shapes/Shape::Circle [r]'*'(sv.shapes.Shape::Square [s]'*'(Light::Red [] 1)'*'(area (shapes/Shape::Circle :r 2))'*'(light (Light::Green))'*'(Option::Some 0)'*)
      expect_rc 6 "the variant-names lint joins every variant of a project to its sum with '::'" sh -c 'cd "$1" && "$2" run' _ "$T/slash-variants" "$COIL" ;;
    *) bad "the variant-names lint joins every variant of a project to its sum with '::'" "$(cat "$T/slash-variants/src/sv/main.coil")" ;;
  esac
  # A name declared with `::` in it, and a function of a sum named like one of
  # its variants, would be names nothing can tell from a member's.
  printf '(defn Foo::bar [] (-> i64) 1)\n(defn main [] (-> i64) 0)\n' > "$T/colons-declared.coil"
  expect_rc_out 1 "a declared name cannot contain '::'" "a declared name with '::' in it is refused" "$COIL" check "$T/colons-declared.coil"
  printf '(defsum Light (Red) (Green))\n(impl Light (Red [] (-> i64) 1))\n(defn main [] (-> i64) 0)\n' > "$T/variant-method.coil"
  expect_rc_out 1 "Light::Red would name both" "a sum's function named like its variant is refused" "$COIL" check "$T/variant-method.coil"
  # A store through a pointer a field holds is not an assignment to the field.
  printf '%s' '(module store-through-field)
(import "coil.primitive" :as primitive)
(defstruct Box [(slot (ptr i64))])
(defn main [] (-> i64)
  (let [cell (primitive/alloc-static i64)
        b (Box :slot cell)]
    (primitive/store! (.slot b) 7)
    (primitive/load cell)))
' > "$T/store-field.coil"
  diff_out=$("$COIL" lint "$T/store-field.coil" --diff 2>&1); rc=$?
  case "$diff_out" in
    *"(set! (.slot b) 7)"*|*"did not compile"*) bad "lint does not turn a store through a field's pointer into a field assignment" "exit $rc: $diff_out" ;;
    *) [ "$rc" = 0 ] && ok "lint does not turn a store through a field's pointer into a field assignment" \
         || bad "lint does not turn a store through a field's pointer into a field assignment" "exit $rc: $diff_out" ;;
  esac
}

# ---------------------------------------------------------------------------
# A library of C symbols and a C program that calls it.
exported_library() {
  cat > "$T/lib.coil" <<'EOF'
(module objlib)
(defstruct Point [(x i64) (y i64)])
(defn scale [(n i64)] (-> i64) (* n 6))
(defn make-point [(x i64) (y i64)] (-> Point) (Point :x x :y y))
(export-c [scale :as "obj_scale"] [make-point :as "obj_make_point"])
EOF
  cat > "$T/driver.c" <<'EOF'
#include <stdint.h>
typedef struct { int64_t x, y; } Point;
int64_t obj_scale(int64_t);
Point obj_make_point(int64_t, int64_t);
int main(void) { Point p = obj_make_point(3, 4); return (int)(obj_scale(7) + p.x + p.y - 49); }
EOF
}

section_objects() {
  exported_library
  local backend rc
  for backend in llvm native; do
    if "$COIL" emit-obj "$T/lib.coil" --backend "$backend" -o "$T/lib-$backend.o" >/dev/null 2>&1 \
       && cc "$T/driver.c" "$T/lib-$backend.o" -o "$T/driver-$backend" 2>/dev/null; then
      "$T/driver-$backend"; rc=$?
      [ "$rc" = 0 ] && ok "emit-obj ($backend) links into a C program and returns through the C ABI" \
                    || bad "emit-obj ($backend) C program" "exit $rc"
    else
      bad "emit-obj ($backend) links into a C program" "emit-obj or cc failed"
    fi
  done
  # A frame larger than a page is probed as it opens, by each backend: the
  # stack pointer goes down a page at a time and each page is touched, so the
  # guard page below a thread's stack is met rather than stepped over.
  local probe dis
  case "$(uname -m)" in
    arm64|aarch64) probe='xzr, \[sp\]' ;;
    x86_64|amd64)  probe='\$0x0,\(%rsp\)' ;;
    *) probe='' ;;
  esac
  if [ -n "$probe" ]; then
    for backend in llvm native; do
      if "$COIL" emit-obj "$ROOT/tests/cli/stack_probes.coil" --backend "$backend" -O3 --no-debug \
           -o "$T/probes-$backend.o" >/dev/null 2>&1; then
        dis=$(objdump -d "$T/probes-$backend.o" 2>/dev/null)
        case "$dis" in
          *deep*) if grep -Eq "$probe" <<<"$dis"; then
                    ok "a frame larger than a page is probed as it opens ($backend)"
                  else
                    bad "a frame larger than a page is probed as it opens ($backend)" "no probe in the code of deep"
                  fi ;;
          *) bad "a frame larger than a page is probed as it opens ($backend)" "no disassembly of deep: $(printf '%s' "$dis" | head -5)" ;;
        esac
      else
        bad "a frame larger than a page is probed as it opens ($backend)" "emit-obj failed"
      fi
    done
  fi
  expect_rc_out 1 'could not write object file' "LLVM measured emission reports an unwritable output" \
    env COIL_CODEGEN_TIMINGS=1 "$COIL" emit-obj "$T/lib.coil" --backend llvm --no-debug -o "$T/no-such-parent/output.o"
  if "$COIL" build "$T/lib.coil" --lib -o "$T/libobj.a" >/dev/null 2>&1 \
     && cc "$T/driver.c" "$T/libobj.a" -o "$T/driver-lib" 2>/dev/null; then
    "$T/driver-lib"; rc=$?
    [ "$rc" = 0 ] && ok "build --lib makes an archive a C program links" || bad "build --lib archive" "exit $rc"
  else
    bad "build --lib makes an archive a C program links" "build --lib or cc failed"
  fi

  # LLVM global/attribute spellings inside user bytes are data, not references.
  cat > "$T/normalize-data.coil" <<'EOF_COIL'
(module cli.normalize.data)
(extern puts [(ptr i8)] (-> i32))
(defn main [] (-> i64)
  (puts c"@g.9|@str.9|@cstr.9|@__coil_llvm_ir_9|#9")
  0)
EOF_COIL
  local llvm_bin normalized_out
  llvm_bin=$("${LLVM_CONFIG:-llvm-config}" --bindir)
  if "$COIL" emit-ir "$T/normalize-data.coil" --meta-opt=0 -O0 > "$T/normalize-data.ll" 2> "$T/normalize-data.err" \
     && [ -s "$T/normalize-data.ll" ]; then
    normalized_out=$("$llvm_bin/lli" "$T/normalize-data.ll" 2>&1); rc=$?
    if [ "$rc" = 0 ] && [ "$normalized_out" = '@g.9|@str.9|@cstr.9|@__coil_llvm_ir_9|#9' ]; then
      ok "normalized LLVM preserves global/attribute lookalikes inside quoted user data"
    else
      bad "normalized LLVM preserves quoted user data" "exit $rc: $normalized_out"
    fi
  else
    bad "normalized LLVM preserves quoted user data" "emit-ir failed: $(cat "$T/normalize-data.err")"
  fi

  # The LLVM backend runs LLVM's own opt and llc: one that is there and is no LLVM is
  # an error that names it and says what to do, and leaves no output.
  mkdir -p "$T/no-llvm"
  printf '#!/bin/sh\necho "$(dirname "$0")"\n' > "$T/no-llvm/llvm-config"
  printf '#!/bin/sh\nexit 9\n' > "$T/no-llvm/opt"
  cp "$T/no-llvm/opt" "$T/no-llvm/llc"; chmod +x "$T/no-llvm"/*
  expect_rc_out 1 'help: install LLVM .*--backend native needs none' "an LLVM that does not run is an error that says what to do" \
    env LLVM_CONFIG="$T/no-llvm/llvm-config" "$COIL" emit-obj "$T/lib.coil" --backend llvm -o "$T/no-llvm/lib.o"
  expect_rc_out 1 'cannot run .*/no-llvm/none' "an LLVM_CONFIG that names nothing is not passed over for another LLVM" \
    env LLVM_CONFIG="$T/no-llvm/none" "$COIL" emit-obj "$T/lib.coil" --backend llvm -o "$T/no-llvm/lib.o"
  [ ! -e "$T/no-llvm/lib.o" ] && ok "and nothing is written" || bad "and nothing is written" "lib.o is there"
  # Nor does the compiler hold an LLVM of its own.
  local links
  if [ "$(uname)" = Darwin ]; then links=$(otool -L "$(command -v "$COIL")"); else links=$(ldd "$(command -v "$COIL")"); fi
  case "$links" in
    *LLVM*) bad "the compiler links no LLVM" "$links" ;;
    *libSystem*|*libc.so*) ok "the compiler links no LLVM" ;;
    *) bad "the compiler links no LLVM" "no C library among what it links: $links" ;;
  esac
  # WebAssembly is written with no tool at all. (In a directory of its own: this
  # repository's workspace has a git dependency, which is fetched with git.)
  mkdir -p "$T/toolless"; cp "$ROOT/tests/wasm/wasm32.coil" "$T/toolless/"
  local compiler; compiler=$(realpath "$(command -v "$COIL")")
  expect_rc 0 "a wasm32 program is built with no tool on PATH" \
    env -C "$T/toolless" PATH=/nonexistent LLVM_CONFIG=/nonexistent "$compiler" build wasm32.coil --backend wasm -O2 -o "$T/direct.wasm"

  # The LLVM verifier rejecting a module is a clean error, and the old output survives.
  cat > "$T/invalid.coil" <<'EOF'
(module invalid.module)
(import "coil.primitive" :as primitive)
(defn bad [] (-> i64)
  (primitive/llvm-ir i64 [] "br i1 true, label %a, label %b
a:
  %x = add i64 1, 2
  br label %merge
b:
  br label %merge
merge:
  ret i64 %x"))
EOF
  printf sentinel > "$T/invalid.o"
  expect_rc_out 1 'LLVM module verification failed after lowering' "an invalid LLVM module is a readable error" \
    "$COIL" emit-obj "$T/invalid.coil" -o "$T/invalid.o"
  [ "$(cat "$T/invalid.o")" = sentinel ] && ok "a failed emit-obj leaves the existing output untouched" \
    || bad "a failed emit-obj leaves the existing output untouched" "the destination was replaced"

  # llvm-ir text is only ever IR: a body spelled like one of the compiler's own
  # operations reaches LLVM's parser, not that operation.
  cat > "$T/spelled.coil" <<'EOF'
(module spelled.op)
(import "coil.primitive" :as primitive)
(defn f [] (-> i64) (primitive/llvm-ir i64 [] "coil.mem.fence"))
(defn main [] (-> i64) (f))
EOF
  expect_rc_out 1 'llvm-ir: could not parse IR' "an llvm-ir body naming a compiler operation is parsed as IR" \
    "$COIL" emit-obj "$T/spelled.coil" -o "$T/spelled.o"

  # A named struct reaches an llvm-ir helper as itself: spelled by name, defined
  # at the helper's top with the structs inside it, and not merged with another
  # struct of its shape (coil.iter.Range is also { i64, i64 }).
  cat > "$T/named-ir.coil" <<'EOF'
(module named.ir)
(import "coil.primitive" :as primitive)
(defstruct Empty [])
(defstruct Pt [(x i64) (y i64)])
(defstruct Box2 [(a Pt) (b (array Pt 2))])
(defn pt [] (-> Pt) (Pt :x 1 :y 30))
(defn main [] (-> i64)
  (+ (primitive/llvm-ir i64 [(zeroed Empty)] "ret i64 7")
     (primitive/llvm-ir i64 [(pt)] "%y = extractvalue $t0 $0, 1\n ret i64 %y")
     (primitive/llvm-ir i64 [(zeroed Box2) (pt)] "%y = extractvalue $t0 $0, 1, 0, 1\n ret i64 %y")))
EOF
  expect_rc 37 "an llvm-ir operand of a named struct type is that struct" \
    "$COIL" run --backend llvm "$T/named-ir.coil"

  # A vector in llvm-ir text is loaded as it is then, whatever is stored there
  # before it is used, and moves its lanes' bytes alone: sixteen, or the twelve
  # no single access holds. A volatile one the same.
  cat > "$T/vector-memory.coil" <<'EOF'
(module vector.memory)
(import "coil.primitive" :as p)
(defn swap-pairs! :inline (Never) [(a (ptr i64)) (b (ptr i64))] (-> i64)
  (p/llvm-ir i64 [a b] "%x = load <2 x i64>, ptr $0, align 8
%y = load <2 x i64>, ptr $1, align 8
store <2 x i64> %y, ptr $0, align 8
store <2 x i64> %x, ptr $1, align 8
ret i64 0"))
(defn copy-three! :inline (Never) [(to (ptr i32)) (from (ptr i32))] (-> i64)
  (p/llvm-ir i64 [to from] "%v = load <3 x i32>, ptr $1, align 4
store <3 x i32> %v, ptr $0, align 4
ret i64 0"))
(defn main [] (-> i64)
  (let [a (p/claim (ptr i64) (p/alloc-stack-bytes (: 16 u64)))
        b (p/claim (ptr i64) (p/alloc-stack-bytes (: 16 u64)))
        three (p/claim (ptr i32) (p/alloc-stack-bytes (: 16 u64)))
        copied (p/claim (ptr i32) (p/alloc-stack-bytes (: 16 u64)))]
    (for [i (range 0 2)]
      (store! (index a i) (+ 1 i))
      (store! (index b i) (+ 11 i)))
    (swap-pairs! a b)
    (for [i (range 0 4)]
      (store! (index three i) (: 7 i32))
      (store! (index copied i) (: 1 i32)))
    (copy-three! copied three)
    (println "{} {} {} {} | {} {} {} {}" (load (index a 0)) (load (index a 1)) (load (index b 0)) (load (index b 1))
             (load (index copied 0)) (load (index copied 1)) (load (index copied 2)) (load (index copied 3)))
    0))
EOF
  sed -e 's/= load </= load volatile </' -e 's/^store </store volatile </' "$T/vector-memory.coil" > "$T/vector-volatile.coil"
  for how in "" "--release" "--backend llvm" "--backend llvm --release"; do
    for kind in memory volatile; do
      # shellcheck disable=SC2086
      expect_rc_out 0 '11 12 1 2 | 7 7 7 1' "llvm-ir vector loads and stores: $kind ${how:-debug}" "$COIL" run $how "$T/vector-$kind.coil"
    done
  done

  # A literal wider than i64 keeps its value in a type wider than 128 bits: a
  # positive one is not sign-extended from bit 127, and a negative one below
  # -2^127 is not the 128-bit pattern of its magnitude.
  cat > "$T/wide-literal.coil" <<'EOF'
(module wide.literal)
(import "coil.primitive" :as p)
(def BIG (p/alloc-static i256 -340282366920938463463374607431768211455))
(defn positive [] (-> u256) 340282366920938463463374607431768211455)
(defn negative [] (-> i256) -340282366920938463463374607431768211455)
(defn main [] (-> i64)
  (let [all-ones (p/isub (p/ishl (: 1 u256) 128) (: 1 u256))
        minus (p/isub (: 0 i256) (p/isub (p/ishl (: 1 i256) 128) (: 1 i256)))]
    (+ (if (p/icmp-eq (p/ishr (positive) 128) (: 0 u256)) 1 0)
       (if (p/icmp-eq (positive) all-ones) 10 0)
       (if (p/icmp-eq (negative) minus) 100 0)
       (if (p/icmp-eq (p/load BIG) minus) 1000 0))))
EOF
  # The native backend names each symbol it imports once, however many modules declare it
  # (the library declares write, abort and others in several modules).
  printf '%s\n' '(module objlib.plain)' '(extern puts [(ptr i8)] (-> i32))' '(defn answer [] (-> i64) (puts c"answer") 42)' '(export-c [answer :as "answer"])' > "$T/plain.coil"
  local syms undefined dups
  if "$COIL" emit-obj "$T/plain.coil" --backend native -o "$T/plain.o" >/dev/null 2>&1; then
    syms=$(nm "$T/plain.o" 2>&1)
    undefined=$(awk '$1 == "U" { print $2 }' <<<"$syms")
    dups=$(sort <<<"$undefined" | uniq -d)
    if [ -n "$undefined" ] && [ -z "$dups" ]; then ok "a native object imports each undefined symbol once"
    else bad "a native object imports each undefined symbol once" "duplicates: $dups (undefined: $(wc -l <<<"$undefined"))"; fi
  else
    bad "a native object imports each undefined symbol once" "emit-obj --backend native failed"
  fi

  # A generic's static and thread-local are one in a process: a program and a library it
  # loads each define them, weakly, and the system's loader has both use one. So code
  # finds a weak symbol through the linker's table, in each of the ways the native
  # backend compiles a function (straight from CIR, in a module, alone for a debugger).
  cat > "$T/sharing.coil" <<'EOF'
(module sharing)
(import "coil.primitive" :as p)
(defn cell [T] [] (-> (ptr i64)) (p/alloc-static i64 40))
(defn own [T] [] (-> (ptr i64)) (p/alloc-thread-local i64 7))
(defn cell-here [] (-> (ptr i64)) (cell [u8]))
(defn own-here [] (-> (ptr i64)) (own [u8]))
(defn count-here [] (-> i64) (store! (cell [u8]) (+ (load (cell [u8])) 1)) (load (cell [u8])))
EOF
  printf '%s\n' '(export-c [cell-here :as "host_cell"] [own-here :as "host_own"] [count-here :as "host_count"])' \
    | cat "$T/sharing.coil" - > "$T/sharing-host.coil"
  printf '%s\n' '(export-c [cell-here :as "plug_cell"] [own-here :as "plug_own"] [count-here :as "plug_count"])' \
    | cat "$T/sharing.coil" - > "$T/sharing-plug.coil"
  cat > "$T/sharing.c" <<'EOF'
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
int64_t *host_cell(void), *host_own(void), host_count(void);
int main(int n, char **args) {
  void *plug = dlopen(args[1], RTLD_NOW);
  if (!plug) { puts(dlerror()); return 1; }
  int64_t *(*cell)(void) = (int64_t *(*)(void))dlsym(plug, "plug_cell");
  int64_t *(*own)(void) = (int64_t *(*)(void))dlsym(plug, "plug_own");
  int64_t (*count)(void) = (int64_t (*)(void))dlsym(plug, "plug_count");
  if (cell() != host_cell()) { puts("two statics"); return 1; }
  if (own() != host_own() || *own() != 7) { puts("two thread-locals"); return 1; }
  if (host_count() != 41 || count() != 42 || host_count() != 43) { puts("a count of its own"); return 1; }
  return 0;
}
EOF
  local how said
  for backend in native llvm; do
    for how in "-O0" "-O0 --no-debug" "-O2 -g" "-O2 --no-debug"; do
      # shellcheck disable=SC2086
      said=$("$COIL" emit-obj "$T/sharing-host.coil" --backend "$backend" $how -o "$T/sharing-host.o" 2>&1 \
        && "$COIL" build --quiet "$T/sharing-plug.coil" --shared --backend "$backend" $how -o "$T/sharing-plug.so" 2>&1 \
        && cc -rdynamic "$T/sharing.c" "$T/sharing-host.o" -o "$T/sharing" -ldl 2>&1 \
        && "$T/sharing" "$T/sharing-plug.so" 2>&1)
      if [ $? = 0 ]; then ok "a program and a library it loads share a generic's statics ($backend $how)"
      else bad "a program and a library it loads share a generic's statics ($backend $how)" "$said"; fi
    done
  done

  # Each function the native backend writes starts at a multiple of 16 bytes, in the
  # program the system linker makes too (its section of code says so).
  printf '%s\n' '(module aligned)' '(defn one :inline (Never) [(x i64)] (-> i64) (+ x 1))' \
    '(defn two :inline (Never) [(x i64)] (-> i64) (* (one x) 3))' '(defn three :inline (Never) [(x i64)] (-> i64) (- (two x) 1))' \
    '(defn main [] (-> i64) (three 4))' > "$T/aligned.coil"
  local placed unaligned
  if "$COIL" build --quiet "$T/aligned.coil" --backend native --release -o "$T/aligned" >/dev/null 2>&1; then
    placed=$(nm "$T/aligned" 2>&1)
    placed=$(awk '$2 ~ /^[tT]$/ && $3 ~ /aligned\.(one|two|three)$/ { print $1, $3 }' <<<"$placed")
    unaligned=$(awk '{ if (substr($1, length($1)) != "0") print $2 }' <<<"$placed")
    if [ "$(wc -l <<<"$placed")" -eq 3 ] && [ -z "$unaligned" ]; then ok "the native backend starts each function at a multiple of 16 bytes"
    else bad "the native backend starts each function at a multiple of 16 bytes" "placed: $placed"; fi
  else
    bad "the native backend starts each function at a multiple of 16 bytes" "build --backend native failed"
  fi

  # --align-functions=N starts each function at a multiple of N bytes, and
  # --align-loops=N the first instruction of each loop of optimized code (LLVM's
  # llvm.loop.align on its latches; the native backend pads before it), so timings
  # move less with unrelated code. A value that is no power of two up to a page is
  # refused.
  printf '%s\n' '(module spread)' '(defn one [(x i64)] (-> i64) (+ x 1))' '(defn two [(x i64)] (-> i64) (* x 3))' \
    '(defn three [(x i64)] (-> i64) (- x 7))' '(export-c one two three)' '(defn main [] (-> i64) 0)' > "$T/spread.coil"
  printf '%s\n' '(module looping)' '(extern rand [] (-> i32))' \
    '(defn main [] (-> i64) (let [(mut s) 0 (mut i) 0] (while (< (load i) 1000) (store! s (+ (load s) (cast i64 (rand)))) (store! i (+ (load i) 1))) (if (> (load s) 0) 0 1)))' \
    > "$T/looping.coil"
  local backend dis backs
  for backend in llvm native; do
    if "$COIL" emit-obj "$T/spread.coil" --backend "$backend" --release --align-functions=64 -o "$T/spread-$backend.o" >/dev/null 2>&1; then
      placed=$(nm "$T/spread-$backend.o" 2>&1)
      placed=$(awk '$2 == "T" && $3 ~ /^_?(one|two|three)$/ { print $1, $3 }' <<<"$placed")
      unaligned=$(awk '{ d = tolower(substr($1, length($1) - 1)); if (d != "00" && d != "40" && d != "80" && d != "c0") print $2 }' <<<"$placed")
      if [ "$(wc -l <<<"$placed")" -eq 3 ] && [ -z "$unaligned" ]; then ok "--align-functions=64 starts each function at a multiple of 64 bytes ($backend)"
      else bad "--align-functions=64 starts each function at a multiple of 64 bytes ($backend)" "placed: $placed"; fi
    else
      bad "--align-functions=64 starts each function at a multiple of 64 bytes ($backend)" "emit-obj failed"
    fi
    # A loop's first instruction is where a branch back goes: each such target is at
    # a multiple of 64 in the section of code, which starts at one (a call to a
    # symbol not yet placed targets itself). objdump writes a target's address
    # before its name, with 0x (LLVM's) or without (GNU's).
    if "$COIL" emit-obj "$T/looping.coil" --backend "$backend" --release --align-loops=64 -o "$T/looping-$backend.o" >/dev/null 2>&1; then
      dis=$(objdump -d "$T/looping-$backend.o" 2>&1)
      backs=$(awk 'match($0, /[ \t](0x)?[0-9a-f]+ <[^>]*>$/) { at = $1; sub(/:$/, "", at); to = substr($0, RSTART + 1, RLENGTH - 1); sub(/ <.*/, "", to); sub(/^0x/, "", to)
                   a = 0; t = 0; for (k = 1; k <= length(at); k++) a = a * 16 + index("0123456789abcdef", substr(at, k, 1)) - 1
                   for (k = 1; k <= length(to); k++) t = t * 16 + index("0123456789abcdef", substr(to, k, 1)) - 1
                   if (t < a) print t % 64 }' <<<"$dis")
      if [ -n "$backs" ] && [ -z "$(grep -v '^0$' <<<"$backs")" ]; then ok "--align-loops=64 starts each loop at a multiple of 64 bytes ($backend)"
      else bad "--align-loops=64 starts each loop at a multiple of 64 bytes ($backend)" "branch-back targets mod 64: $(tr '\n' ' ' <<<"$backs")"; fi
    else
      bad "--align-loops=64 starts each loop at a multiple of 64 bytes ($backend)" "emit-obj failed"
    fi
  done
  expect_out "--align-loops= takes a power of two of bytes up to 4096, or 0" "an alignment that is no power of two is refused" \
    "$COIL" build "$T/looping.coil" --align-loops=48 -o "$T/looping"

  local opt
  for opt in -O0 -O2; do
    expect_rc 87 "a literal wider than 128 bits keeps its value ($opt; 1111 mod 256)" \
      "$COIL" run --backend llvm "$opt" "$T/wide-literal.coil"
  done
  # A build that saves its state is compiled as the build without it is: its
  # metaprograms are told the same options, and the same backend compiles it.
  cat > "$T/state.coil" <<'EOF'
(module state)
(import "coil.primitive" :as primitive)
(defn color [] (-> Code) (if (= (primitive/lint-param "state.color" "none") "blue as=sky") `40 `1))
(defn main [] (-> i64) (color))
EOF
  if "$COIL" build "$T/state.coil" --lint-param "state.color=blue as=sky" --emit-state "$T/state.saved" -o "$T/state" >"$T/state.log" 2>&1; then
    expect_rc 40 "a build that saves its state tells its metaprograms --lint-param" "$T/state"
  else bad "a build that saves its state tells its metaprograms --lint-param" "$(cat "$T/state.log")"; fi
  # LLVM's own operations are LLVM's to compile, with the state or without it.
  cat > "$T/state-llvm.coil" <<'EOF'
(module state-llvm)
(import "coil.primitive" :as primitive)
(defn likely [(x i64)] (-> i64)
  (primitive/llvm-ir i64 [x] "%v = call i64 @llvm.expect.i64(i64 $0, i64 99)
ret i64 %v"))
(defn main [] (-> i64) (likely 7))
EOF
  expect_rc_out 1 "does not apply to a build for another --target" "build --emit-state refuses another target" \
    "$COIL" build "$T/state-llvm.coil" --target armv4t-none-eabi --backend llvm --emit-state "$T/state-arm.saved" -o "$T/state-arm"
  if "$COIL" build "$T/state-llvm.coil" --backend llvm --emit-state "$T/state-llvm.saved" -o "$T/state-llvm" >"$T/state.log" 2>&1; then
    expect_rc 7 "a build that saves its state is compiled by the backend it names" "$T/state-llvm"
  else bad "a build that saves its state is compiled by the backend it names" "$(cat "$T/state.log")"; fi
  # (uninit [T]) is storage: nothing is written to it as its let begins.
  cat > "$T/unwritten.coil" <<'EOF'
(module unwritten)
(import "coil.primitive" :as primitive)
(import "coil.cc" :as cc)
(extern strlen :cc (cc/NativeCc::C) [(ptr u64)] (-> u64))
(defn measured [(n i64)] (-> u64)
  (let [(mut s) (uninit [(array u64 128)])]
    (store! (index (primitive/cast (ptr u64) (mut s)) n) (: 0 u64))
    (strlen (primitive/cast (ptr u64) (mut s)))))
(export-c measured)
EOF
  if "$COIL" emit-obj "$T/unwritten.coil" --release -o "$T/unwritten.o" >/dev/null 2>&1; then
    out=$(nm -u "$T/unwritten.o" 2>&1)
    case "$out" in
      *bzero*|*memset*) bad "(uninit [T]) clears nothing" "$out" ;;
      *strlen*) ok "(uninit [T]) clears nothing" ;;
      *) bad "(uninit [T]) clears nothing" "no strlen in the object: $out" ;;
    esac
  else bad "(uninit [T]) clears nothing" "emit-obj failed"; fi
}

# ---------------------------------------------------------------------------
section_native() {
  exported_library
  local backend
  # The native backend generates code for AArch64 macOS and x86-64 Linux.
  # Checks that read AArch64 instruction shapes or Mach-O load commands follow
  # in the Darwin block.
  if [ "$HOST_OS-$HOST_ARCH" = Darwin-arm64 ] || [ "$HOST_OS-$HOST_ARCH" = Linux-x86_64 ]; then
    for backend in llvm native; do
      expect_rc 42 "native ABI, control flow, memory and atomics ($backend)" \
        "$COIL" run "$ROOT/tests/cli/native-backends.coil" --backend "$backend" -O3 --no-debug --no-safety
      expect_rc 42 "native graph-call results, loops and observations ($backend)" \
        "$COIL" run "$ROOT/tests/cli/stogir-register-results.coil" --backend "$backend" -O3 --no-debug --no-safety
      expect_rc 0 "bounded aggregate and wide-helper capture loops ($backend)" \
        "$COIL" run "$ROOT/tests/cli/stogir-capture-loop.coil" --backend "$backend" -O3 --no-debug
      if "$COIL" emit-obj "$T/lib.coil" --backend "$backend" --no-debug -o "$T/native-$backend.o" > "$T/native-$backend.log" 2>&1 \
         && cc "$T/driver.c" "$T/native-$backend.o" -o "$T/native-$backend" 2>> "$T/native-$backend.log"; then
        expect_rc 0 "native exported aggregate C ABI ($backend)" "$T/native-$backend"
      else
        bad "native exported aggregate C ABI ($backend)" "$(cat "$T/native-$backend.log")"
      fi
      expect_rc 42 "IR timing preserves native program behavior ($backend)" \
        env COIL_CODEGEN_TIMINGS=1 "$COIL" run "$ROOT/tests/cli/native-backends.coil" --backend "$backend" -O3 --no-debug --no-safety
      if env COIL_NATIVE_SERIAL=1 COIL_CODEGEN_TIMINGS=0 "$COIL" emit-obj "$T/lib.coil" --backend "$backend" --no-debug -o "$T/serial-$backend.o" > "$T/serial-$backend.log" 2>&1 \
         && env COIL_NATIVE_SERIAL=1 COIL_CODEGEN_TIMINGS=1 "$COIL" emit-obj "$T/lib.coil" --backend "$backend" --no-debug -o "$T/measured-$backend.o" > "$T/measured-$backend.out" 2> "$T/measured-$backend.err" \
         && cmp -s "$T/serial-$backend.o" "$T/measured-$backend.o"; then
        local timing_output label=$backend
        timing_output=$(cat "$T/measured-$backend.err")
        case "$timing_output" in
          *"coil-codegen"*"$label"*"ir-codegen"*) ok "IR timing produces identical serial object bytes ($backend)" ;;
          *) bad "IR timing produces identical serial object bytes ($backend)" "missing timing records: $timing_output" ;;
        esac
      else
        bad "IR timing produces identical serial object bytes ($backend)" "emit-obj failed or object bytes differ"
      fi
    done
    expect_rc 0 "post-inline Stogir emission preserves native symbol roots" \
      python3 "$ROOT/scripts/tests/stogir-live-emission.py" "$COIL"
    # What these look at is the code the backend makes of an operation by itself, and some
    # of their arithmetic wraps: --no-safety.
    expect_rc 0 "scalar def reads fold to their initializer bytes (native -O3)" \
      "$COIL" run "$ROOT/tests/backend/static-literal-reads.coil" --backend native -O3 --no-debug --no-safety --debug-checks
    expect_rc 0 "scalar def reads fold to their initializer bytes (native -O1)" \
      "$COIL" run "$ROOT/tests/backend/static-literal-reads.coil" --backend native --no-debug --no-safety --debug-checks
    expect_rc 0 "Stogir aggregate snapshots and zero-fill boundaries" \
      python3 "$ROOT/scripts/tests/stogir-runtime-bulk.py" "$COIL"
    expect_rc 0 "a cached unit is keyed on the native backend's settings" \
      python3 "$ROOT/scripts/tests/native-backend-unit-settings.py" "$COIL"
    expect_rc 0 "debugging information leaves optimized code as it is" \
      python3 "$ROOT/scripts/tests/native-backend-debug-code.py" "$COIL"
    expect_rc 0 "a debugger shows optimized code's functions, lines and variables as they are" \
      python3 "$ROOT/scripts/tests/native-backend-debug-values.py" "$COIL"
    expect_rc 0 "loops calling memcmp reload only what a store can change (Stogir O3)" \
      "$COIL" run "$ROOT/tests/backend/stogir-readonly-library-calls.coil" --backend native -O3 --no-debug --no-safety --debug-checks
    expect_rc 0 "a returned aggregate piece used on one path only is computed on every path (Stogir O3)" \
      "$COIL" run "$ROOT/tests/backend/stogir-return-piece-placement.coil" --backend native -O3 --no-debug --no-safety
    expect_rc 0 "a returned aggregate piece used by a debug check only (Stogir O1, debug checks)" \
      "$COIL" run "$ROOT/tests/backend/stogir-return-piece-placement.coil" --backend native -O1 --no-debug --no-safety --debug-checks
    expect_rc 0 "calls in tail position run in constant stack (Stogir O3)" \
      "$COIL" run "$ROOT/tests/backend/stogir-tail-calls.coil" --backend native -O3 --no-debug --no-safety
    expect_rc 0 "calls in tail position run in constant stack (Stogir O1, debug checks)" \
      "$COIL" run "$ROOT/tests/backend/stogir-tail-calls.coil" --backend native -O1 --no-debug --no-safety --debug-checks
    expect_rc 0 "128-bit arithmetic by literal powers of two (Stogir O3)" \
      "$COIL" run "$ROOT/tests/backend/stogir-wide-powers.coil" --backend native -O3 --no-debug --no-safety
    expect_rc 0 "128-bit arithmetic by literal powers of two (Stogir O1)" \
      "$COIL" run "$ROOT/tests/backend/stogir-wide-powers.coil" --backend native -O1 --no-debug --no-safety
  fi
  if [ "$HOST_OS" = Darwin ] && [ "$HOST_ARCH" = arm64 ]; then
    expect_rc 0 "every backend's program records the same platform, minos and sdk" \
      python3 "$ROOT/scripts/tests/native-link-versions.py" "$COIL"
    expect_rc 0 "volatile accesses reach Stogir machine code one for one" \
      python3 "$ROOT/scripts/tests/stogir-volatile.py" "$COIL"
    expect_rc 0 "random conditional call crossings keep their values (Stogir O3)" \
      "$COIL" run "$ROOT/tests/backend/stogir-frame-split.coil" --backend native -O3 --no-debug --no-safety
  fi
}

# ---------------------------------------------------------------------------
# The native backend's own IR, compiled with AddressSanitizer: long compiles, so a section
# for each.
section_cir_ownership() {
  expect_rc 0 "CIR aggregate ownership and debug marks under ASAN" \
    "$COIL" run "$ROOT/tests/backend/cir-aggregate-ownership.coil" --backend llvm -O1 --no-debug --debug-checks --sanitize=address
}
section_cir_copies() {
  expect_rc 0 "CIR aggregate copy forwarding under ASAN" \
    "$COIL" run "$ROOT/tests/backend/cir-copy-forwarding.coil" --backend llvm -O1 --no-debug --debug-checks --sanitize=address
}

# ---------------------------------------------------------------------------
section_cross() {
  # Every function keeps a frame record where the target's profilers walk them:
  # all of them on x86_64 (`perf record -g` on Linux), non-leaf ones on aarch64.
  printf '(module xframes)\n(defn leaf [(n i64)] (-> i64) (+ n 1))\n(defn main [] (-> i32) (cast i32 (leaf 41)))\n' > "$T/xframes.coil"
  local ftarget fwant fir
  for ftarget in x86_64-unknown-linux-gnu:all x86_64-apple-macosx11.0.0:all aarch64-unknown-linux-gnu:non-leaf; do
    fwant=${ftarget##*:}; ftarget=${ftarget%:*}
    fir=$("$COIL" emit-ir --backend llvm --target "$ftarget" "$T/xframes.coil" 2>&1)
    case "$fir" in
      *"target datalayout"*) ;;
      *) bad "$ftarget keeps frame records" "no IR: $fir"; continue ;;
    esac
    if [[ "$fir" == *"\"frame-pointer\"=\"$fwant\""* ]] && [[ "$fir" != *'"frame-pointer"="none"'* ]]; then
      ok "$ftarget keeps frame records (\"frame-pointer\"=\"$fwant\")"
    else
      bad "$ftarget keeps frame records" "want \"frame-pointer\"=\"$fwant\" on every function"
    fi
  done
  # LLVM makes COFF objects for Windows alone, and ends the process at another system's.
  expect_out "a COFF object is made for Windows alone" "a COFF object for another system than Windows is refused" \
    "$COIL" emit-obj "$T/xframes.coil" --target x86_64-unknown-linux-coff -o "$T/xcoff.o"
  # The thread pointer is read where the target's ABI says where it is: Linux's on
  # AArch64 (TPIDR_EL0) and x86-64 (the %fs base) through LLVM; a target whose
  # thread pointer the compiler does not read refuses it at the call.
  printf '(module xtp)\n(import "coil.primitive" :as primitive)\n(defn main [] (-> i64) (primitive/cast i64 (primitive/thread-pointer)))\n' > "$T/xtp.coil"
  local tir
  tir=$("$COIL" emit-ir --backend llvm --target aarch64-unknown-linux-gnu "$T/xtp.coil" 2>&1)
  if [[ "$tir" == *"target datalayout"* && "$tir" == *"@llvm.thread.pointer()"* ]]; then ok "aarch64 Linux reads its thread pointer as LLVM's llvm.thread.pointer"
  else bad "aarch64 Linux reads its thread pointer as LLVM's llvm.thread.pointer" "$(head -c 300 <<<"$tir")"; fi
  expect_out "has no thread pointer this compiler reads" "a target without a thread pointer read refuses primitive/thread-pointer" \
    "$COIL" emit-obj "$T/xtp.coil" --target x86_64-apple-macosx11.0.0 -o "$T/xtp.o"
  # A module's own definition shadows a core macro of the same name under any
  # target: a cross build expands the program's runtime definitions as written.
  printf '(module xshadow)\n(defn scope [(n i64)] (-> i64) (+ n 1))\n(defn main [] (-> i32) (cast i32 (scope 41)))\n' > "$T/xshadow.coil"
  expect_rc 0 "a module's own function shadows a core macro in a cross build" \
    "$COIL" emit-obj "$T/xshadow.coil" --target x86_64-unknown-linux-gnu -o "$T/xshadow.o"
  # An import a macro was handed and gave back (a macro choosing between two
  # imports by the target) is an import of the module under any target, also
  # through another macro, with :as and :use, and a module only the target's
  # choice loads derives a trait (the restart it causes keeps the derivers).
  # No template builds an import here: one that loads a module restarts the
  # expansion, which hid the first of these.
  mkdir -p "$T/ximport/src"
  printf '[package]\nname = "ximport"\nentry = "src/main.coil"\nsource-roots = ["src"]\n' > "$T/ximport/Coil.toml"
  cat > "$T/ximport/src/sel.coil" <<'EOF'
(module ximport.sel)
(defn native-pick [(native Code) (other Code)] (-> Code)
  (match (target-arch)
    (Aarch64 [] native)
    (X86_64 [] native)
    (_ other)))
(defn pick-again [(native Code) (other Code)] (-> Code) `(native-pick ~native ~other))
EOF
  printf '(module ximport.a)\n(defstruct M [(x i64)])\n(derive Debug M)\n(defn make [] (-> M) (M :x 40))\n' > "$T/ximport/src/a.coil"
  printf '(module ximport.b)\n(defstruct M [(x i64)])\n(derive Debug M)\n(defn make [] (-> M) (M :x 0))\n(defn one [] (-> i64) 100)\n' > "$T/ximport/src/b.coil"
  printf '(module ximport.c)\n(defn one [] (-> i64) 1)\n' > "$T/ximport/src/c.coil"
  cat > "$T/ximport/src/main.coil" <<'EOF'
(module ximport.main)
(import "ximport.sel" :as sel)
(sel/native-pick (import "ximport.a" :as m) (import "ximport.b" :as m))
(sel/pick-again (import "ximport.c" :use [one]) (import "ximport.b" :use [one]))
(defstruct Holder [(inner m/M)])
(defn keep [(h Holder)] (-> m/M) (.inner h))
(defn main [] (-> i64)
  (- (+ (.x (keep (Holder :inner (m/make)))) (one)) 41))
EOF
  expect_rc 0 "an import a macro chose between (native)" \
    "$COIL" run "$T/ximport/src/main.coil"
  expect_rc 0 "an import a macro chose between (--target wasm64)" \
    "$COIL" check "$T/ximport/src/main.coil" --target wasm64-unknown-unknown
  expect_rc 0 "an import a macro chose between (--target x86_64 Linux)" \
    "$COIL" emit-obj "$T/ximport/src/main.coil" --target x86_64-unknown-linux-gnu -o "$T/ximport.o"
  # Native backend: AArch64 Linux ELF (including TLS, debug info, -O0/-O2, --shared)
  # and Intel macOS Mach-O (including TLS, -O0/-O2).
  cat > "$T/xnat.coil" <<'EOF'
(module xnat)
(import "coil.primitive" :as primitive)
(defn slot [] (-> (ptr i64)) (primitive/alloc-thread-local i64))
(defn add [(a i64) (b i64)] (-> i64) (+ a b))
(defn main [] (-> i64)
  (let [p (slot)]
    (store! p (add 20 22))
    (- (load p) 42)))
EOF
  expect_rc 0 "native backend emits AArch64 Linux ELF object with TLS and -g (-O0)" \
    "$COIL" emit-obj "$T/xnat.coil" --backend native -O0 -g --target aarch64-unknown-linux-gnu -o "$T/xnat-a64-o0.o"
  expect_rc 0 "native backend emits AArch64 Linux ELF object with TLS (-O2 --shared)" \
    "$COIL" emit-obj "$T/xnat.coil" --backend native -O2 --shared --target aarch64-unknown-linux-gnu -o "$T/xnat-a64-so.o"
  expect_rc 0 "native backend emits Intel macOS Mach-O object with TLS (-O0)" \
    "$COIL" emit-obj "$T/xnat.coil" --backend native -O0 -g --target x86_64-apple-macosx11.0.0 -o "$T/xnat-x64-o0.o"
  expect_rc 0 "native backend emits Intel macOS Mach-O object with TLS (-O2)" \
    "$COIL" emit-obj "$T/xnat.coil" --backend native -O2 --target x86_64-apple-macosx11.0.0 -o "$T/xnat-x64-o2.o"
  # x86-64 reaches its frame by 32-bit distances: one over 2 GB is said at the
  # function, at either level, where the encoder panicked.
  cat > "$T/xframe.coil" <<'EOF'
(module xframe)
(import "coil.primitive" :as primitive)
(defn big [(n i64)] (-> i64)
  (let [(mut a) (primitive/zeroed (array i64 300000000))]
    (store! (primitive/index a n) 3)
    (load (primitive/index a n))))
(defn main [] (-> i64) (big 1))
EOF
  local xlevel xline xstatus xdiag
  xline=$(awk '/^\(defn big / {print NR}' "$T/xframe.coil")
  for xlevel in -O0 -O2; do
    xdiag=$("$COIL" emit-obj "$T/xframe.coil" --backend native "$xlevel" --target x86_64-unknown-linux-gnu -o "$T/xframe.o" 2>&1)
    xstatus=$?
    case "$xstatus:$xdiag" in
      1:*"'xframe.big' has 24000000"??" bytes of locals"*"xframe.coil:$xline:1"*)
        ok "a frame over 2 GB is reported at the function for x86_64 ($xlevel)" ;;
      *) bad "a frame over 2 GB is reported at the function for x86_64 ($xlevel)" "exit $xstatus: $xdiag" ;;
    esac
  done
  if [ "$HOST_OS" = Darwin ]; then
    local out rc kind
    # comptime code runs in the compiler, so it is compiled for this machine
    # whatever the target is
    cat > "$T/xseven.coil" <<'EOF'
(module xseven)
(defn sq [(n i64)] (-> i64) (* n n))
(def K (comptime (sq 7)))
(defn main [] (-> i64) (- K 42))
EOF
    out=$("$COIL" build "$T/xseven.coil" -o "$T/xseven" --target x86_64-apple-macosx11.0.0 2>&1); rc=$?
    kind=$(file "$T/xseven" 2>&1)
    case "$kind" in
      *x86_64*) [ "$rc" = 0 ] && ok "a cross build with comptime links an x86_64 Mach-O executable" \
                              || bad "a cross build with comptime links an x86_64 Mach-O executable" "exit $rc: $out" ;;
      *) bad "a cross build with comptime links an x86_64 Mach-O executable" "exit $rc: $out / $kind" ;;
    esac
    # The macOS version a --target names is the executable's deployment minimum.
    out=$("$COIL" build "$T/seven.coil" -o "$T/seven13" --target arm64-apple-macosx13.0.0 2>&1); rc=$?
    kind=$(vtool -show-build "$T/seven13" 2>&1)
    case "$kind" in
      *"minos 13.0"*) [ "$rc" = 0 ] && ok "--target arm64-apple-macosx13.0.0 links an executable for macOS 13.0" \
                                    || bad "--target arm64-apple-macosx13.0.0 links an executable for macOS 13.0" "exit $rc: $out" ;;
      *) bad "--target arm64-apple-macosx13.0.0 links an executable for macOS 13.0" "exit $rc: $out / $kind" ;;
    esac
    # This host's linker makes no Linux executable: said before compiling, not
    # discovered by ld on the object afterwards.
    expect_rc_out 1 "cannot link a x86_64-unknown-linux-gnu executable on this macOS host" \
      "a Linux executable is refused on a macOS host, naming what can be built" \
      "$COIL" build "$T/xseven.coil" -o "$T/xseven-linux" --target x86_64-unknown-linux-gnu
    # Apple's ar drops an ELF member with a warning and exits 0; a Linux --lib
    # archive is written by llvm-ar and holds the object.
    out=$("$COIL" build "$T/xseven.coil" --lib -o "$T/xseven.a" --target x86_64-unknown-linux-gnu 2>&1); rc=$?
    if [ "$rc" = 0 ] && LC_ALL=C grep -aq "$(printf '\177ELF')" "$T/xseven.a"; then
      ok "a cross --lib build archives its ELF object"
    else
      bad "a cross --lib build archives its ELF object" "exit $rc: $out"
    fi
    # An Apple embedded target links against its own platform's SDK, not the
    # host's macOS defaults.
    if xcrun --sdk iphonesimulator --show-sdk-path >/dev/null 2>&1; then
      out=$("$COIL" build "$T/seven.coil" -o "$T/simseven" --target arm64-apple-ios18.0-simulator --backend llvm 2>&1); rc=$?
      kind=$(vtool -show-build "$T/simseven" 2>&1)
      case "$kind" in
        *IOSSIMULATOR*) [ "$rc" = 0 ] && ok "an iOS simulator build links for the iOS simulator platform" \
                                      || bad "an iOS simulator build links for the iOS simulator platform" "exit $rc: $out" ;;
        *) bad "an iOS simulator build links for the iOS simulator platform" "exit $rc: $out / $kind" ;;
      esac
    else
      echo "  (skip: no iOS simulator SDK)"
    fi
  else
    echo "  (skip: cross-linking a Mach-O slice needs the macOS toolchain)"
  fi
  # (target-arch) and (target-os) answer for the target, so a compile-time choice
  # on them folds to the target's constant: an exhaustive match on the typed
  # coil.core.Arch and coil.core.Os.
  cat > "$T/target.coil" <<'EOF'
(module target-folding)
(import "coil.primitive" :as primitive)
(defn arch-code [] (-> Code)
  (match (target-arch)
    (Wasm32 [] `1)
    (Aarch64 [] `2)
    (X86_64 [] `3)
    (Riscv32 [] `4)
    (Arm [] `6)
    (Wasm64 [] `5)))
(defn os-code [] (-> Code)
  (match (target-os)
    (Linux [] `10)
    (Darwin [] `20)
    (Wasm [] `30)
    (BareMetal [] `40)
    (Windows [] `50)))
(defn main [] (-> i64) (+ (arch-code) (os-code)))
EOF
  # An unoptimized direct Wasm build must implement wide division itself.
  cat > "$T/wide.coil" <<'EOF'
(module wide-int)
(defn main [] (-> i64)
  (let [big (: 18446744073709551616 i128)]
    (cast i64 (/ big (: 4294967296 i128)))))
EOF
  expect_rc_out 0 'backend wasm target wasm64-unknown-unknown' "direct Wasm supports wide division" \
    "$COIL" build "$T/wide.coil" --backend wasm --print-backend --target wasm64-unknown-unknown -o "$T/wide.wasm"
  expect_rc 0 "direct Wasm divides a value above u64::MAX" \
    node -e 'const m = new WebAssembly.Module(require("fs").readFileSync(process.argv[1]));
             if (new WebAssembly.Instance(m, {}).exports.main() !== 4294967296n) process.exit(1)' "$T/wide.wasm"
  expect_rc_out 1 'requires a wasm32 or wasm64 target' "the explicit Wasm backend rejects a non-Wasm target" \
    "$COIL" build "$T/wide.coil" --backend wasm --target x86_64-unknown-linux-gnu -o "$T/wrong"
  expect_rc_out 1 'native backend cannot emit' "the explicit native backend rejects a Wasm target" \
    "$COIL" build "$T/wide.coil" --backend native --target wasm32 -o "$T/wrong"
  expect_rc_out 1 'unknown WebAssembly feature' "a feature typo is rejected before lowering" \
    "$COIL" build "$T/wide.coil" --backend wasm --wasm-features=+simd28 -o "$T/wrong"
  expect_rc_out 1 'WebAssembly shared libraries are unsupported' "a shared-library request cannot produce a standalone module" \
    "$COIL" build "$T/wide.coil" --backend wasm --shared -o "$T/wrong"
  expect_rc_out 1 'exceeds the WebAssembly address space' "a stack larger than wasm32 can address is rejected" \
    "$COIL" build "$T/wide.coil" --target wasm32 --wasm-stack-size=4096 -o "$T/wrong"
  expect_rc_out 1 'requires 64-bit pointers' "a 32-bit ABI on a 64-bit target requires another Coil layout" \
    "$COIL" build "$T/wide.coil" --target x86_64-unknown-linux-gnux32 --emit obj -o "$T/wrong"
  expect_rc_out 1 'coverage requires --backend llvm' "coverage cannot override the explicit backend" \
    "$COIL" build "$T/wide.coil" --backend wasm --coverage=all -o "$T/wrong"
  # coil.safety's fault handlers fold their signal ABI for the target, so a cross
  # build need not run anything on this machine.
  expect_rc 0 "coil.safety checks for another target" \
    "$COIL" check "$T/seven.coil" --use coil.safety --target x86_64-pc-linux-gnu
  local triple want
  while read -r triple want; do
    [ "$triple" = host ] && triple=
    expect_out "\(defn\* main \[\] \(-> i64\) \(\+ $want\)\)" "target-arch and target-os fold for ${triple:-the host}" \
      "$COIL" expand "$T/target.coil" ${triple:+--target "$triple"}
  done <<EOF
host $([ "$HOST_OS" = Darwin ] && echo "2 20" || echo "3 10")
wasm32-unknown-unknown 1 30
x86_64-pc-linux-gnu 3 10
x86_64-apple-macosx11.0.0 3 20
arm64-apple-ios18.0 2 20
arm64-apple-ios18.0-simulator 2 20
aarch64-unknown-linux-gnu 2 10
riscv32-unknown-none-elf 4 40
x86_64-pc-windows-msvc 3 50
amd64-pc-win32 3 50
x86_64-w64-mingw32 3 50
x86_64-pc-windows-linux 3 50
aarch64-w64-mingw32 2 50
aarch64-unknown-darwin 2 20
aarch64-apple-linux-gnu 2 10
riscv32-none-elf 4 40
armv4t-none-eabi 6 40
thumbv4t-none-eabi 6 40
EOF
  expect_rc_out 0 'backend llvm target x86_64-pc-windows-msvc' "auto can write a Windows C object" \
    "$COIL" build tests/wasm/abi.coil --emit obj --target x86_64-pc-windows-msvc --backend auto --print-backend -o "$T/abi.obj"
  echo '(module check-windows) (import "coil.fs" :as fs)' > "$T/check-windows.coil"
  expect_rc_out 1 'hosted Coil system library is unavailable on Windows' "Windows objects need their own platform layer" \
    "$COIL" check "$T/check-windows.coil" --target x86_64-pc-windows-msvc
  # What Linux numbers or lays out by machine follows the target's machine too: the
  # values are glibc's and the kernel's headers', for each. The library keeps its
  # pthread sizes to itself, so those are read where the program passes them.
  cat > "$T/machine-values.coil" <<'EOF'
(module machine-values)
(import "coil.primitive" :as primitive)
(import "coil.fs" :as fs)
(import "coil.sync" :as sync)
(import "coil.thread" :as thread)
(import "coil.async-runtime" :as rt)
(defn by-machine [(x64 Code) (a64 Code)] (-> Code)
  (match (target-arch)
    (X86_64 [] x64)
    (Aarch64 [] a64)
    (_ (primitive/error "machine-values: no form for this machine"))))
(static-assert (= fs/O_DIRECTORY (by-machine 65536 16384)) "O_DIRECTORY")
(static-assert (= fs/O_NOFOLLOW (by-machine 131072 32768)) "O_NOFOLLOW")
(static-assert (= (primitive/sizeof rt/EpollEventLayout) (by-machine 12 16)) "sizeof(struct epoll_event)")
(defn body [(arg (ptr i8))] (-> (ptr i8)) arg)
(defn main [] (-> i64)
  (let [(mut thread) (zeroed thread/Thread)
        (mut mutex) (zeroed sync/Mutex)]
    (sync/Mutex::init (mut mutex))
    (cast i64 (thread/Thread::spawn-configured (mut thread) (primitive/fnptr-of body) (primitive/cast (ptr i8) 0)
                                               (thread/ThreadConfig::new 1 0)))))
EOF
  local machine attr mutex stack mir what
  while read -r machine attr mutex stack; do
    mir=$("$COIL" emit-ir --backend llvm -O0 "$T/machine-values.coil" --target "$machine-unknown-linux-gnu" 2>&1)
    for what in "sizeof(pthread_attr_t)=, i64 $attr, i64 8)" "sizeof(pthread_mutex_t)=, i64 $mutex, i64 8)" "PTHREAD_STACK_MIN=ret i64 $stack"; do
      if [[ "$mir" == *"target datalayout"* && "$mir" == *"${what#*=}"* ]]; then ok "$machine Linux: ${what%%=*}"
      else bad "$machine Linux: ${what%%=*}" "no '${what#*=}' in: $(head -c 400 <<<"$mir")"; fi
    done
  done <<EOF
x86_64 56 40 16384
aarch64 64 48 131072
EOF
  # A constant is an expression of the program, so it answers for the target: the
  # size of a struct holding a pointer, where a pointer is 4 bytes.
  cat > "$T/const-target.coil" <<'EOF'
(module const-target)
(defstruct Holder [(tag i8) (at (ptr i8))])
(const HOLDER-SIZE (cast i64 (sizeof Holder)))
(defn size [] (-> i64) HOLDER-SIZE)
(defn main [] (-> i64) (size))
EOF
  expect_out 'ret i64 8' "a constant's sizeof answers for the target" \
    "$COIL" emit-ir "$T/const-target.coil" --target wasm32
  # An import a top-level macro produces is the program's in a cross build too, where
  # the macro ran in the host's twin of it.
  cat > "$T/generated-import.coil" <<'EOF'
(module generated-import)
(import "coil.primitive" :as primitive)
(defn gen [] (-> Code)
  `(do (import "coil.fs" :as gen-fs)
       (defn ~(primitive/syntax->datum `create-flag) [] (-> i64) gen-fs/O_CREAT)))
(gen)
(defn main [] (-> i64) (create-flag))
EOF
  expect_rc 0 "a cross build sees an import a top-level macro produced" \
    "$COIL" check "$T/generated-import.coil" --target wasm32
  # Code that runs inside the compiler is compiled for the machine running it.
  # A cross build expands it separately from the program: a function a macro
  # calls answers for the host, the program's own copy for the target, and a
  # top-level macro asking at run time gets the program's target.
  cat > "$T/stages.coil" <<'EOF'
(module stages)
(import "coil.primitive" :as primitive)
(defn here-os [] (-> Code) (let [t (primitive/code-str (primitive/target-os))] `~t))
(defn os-name [] (-> String) (here-os))
(defn macro-saw [] (-> Code) (let [t (primitive/code-str (os-name))] `~t))
(defn macro-view [] (-> String) (macro-saw))
(defn gen-views [] (-> Code)
  (let [direct (primitive/code-str (primitive/target-os))
        via (primitive/code-str (os-name))]
    `(do (defn ~(primitive/syntax->datum `generated-direct) [] (-> String) ~direct)
         (defn ~(primitive/syntax->datum `generated-via) [] (-> String) ~via))))
(gen-views)
(defn main [] (-> i64) 0)
EOF
  local other host_os other_os stages
  if [ "$HOST_OS" = Darwin ]; then
    other=x86_64-pc-linux-gnu; host_os=darwin; other_os=linux
  else
    other=x86_64-apple-macosx11.0.0; host_os=linux; other_os=darwin
  fi
  stages=$("$COIL" expand "$T/stages.coil" --target "$other" 2>&1)
  local fn want
  while read -r fn want; do
    case "$stages" in
      *"(defn* $fn [] (-> String) \"$want\")"*) ok "a cross build: $fn answers for $want" ;;
      *) bad "a cross build: $fn answers for $want" "$stages" ;;
    esac
  done <<EOF
os-name $other_os
macro-view $host_os
generated-direct $other_os
generated-via $host_os
EOF
  # A macro failing in a bare-metal build reports, like anywhere else: its
  # helpers run on the host, where a failure has stderr.
  printf '(module stage-panic)\n(defn bad [] (-> Code) (panic "this macro was given bad input"))\n(defn f [] (-> i64) (bad))\n' \
    > "$T/stage-panic.coil"
  expect_out "panic: this macro was given bad input" "a macro's panic in a bare-metal build is reported" \
    "$COIL" check "$T/stage-panic.coil" --target aarch64-unknown-none
  # Per-OS choices name every OS they support. Bare metal loads the modules every
  # program does (coil.safety's included), refuses one that needs an OS by name,
  # and an OS nothing names is an error at the choice rather than the host's.
  expect_rc 0 "coil.safety checks for bare metal" \
    "$COIL" check "$T/seven.coil" --use coil.safety --target riscv32-unknown-none-elf
  printf '(module uses-fs)\n(import "coil.fs" :as fs)\n(defn main [] (-> i64) 0)\n' > "$T/uses-fs.coil"
  expect_rc_out 1 'fs.coil> needs an operating system, and a bare-metal' "a bare-metal program cannot load coil.fs" \
    "$COIL" check "$T/uses-fs.coil" --target aarch64-unknown-none
  # What only compile-time code uses is the host's: a bare-metal program can use a
  # macro that writes a file through coil.fs, by way of a helper, beside a macro
  # whose template calls coil.fs that the program does not use. A program that
  # uses that template is refused, told which use brought coil.fs in.
  mkdir -p "$T/phase"
  cat > "$T/phase/write_note.coil" <<'EOF'
(module write_note)
(import "coil.primitive" :as primitive)
(import "coil.fs" :as fs)
(import "coil.meta" :use [expansion-allocator])
(import "coil.alloc" :use [Allocator Allocator-dyn])
(defn write-text [(a (dyn Allocator)) (path String) (text String)] (-> bool)
  (match (fs/write-file a path text) (Ok [_] true) (Err [_] false)))
(defn write-note [(path Code)] (-> Code)
  (if (write-text (expansion-allocator) (primitive/code-str path) "hello\n")
      `(do)
      (primitive/error "write-note: could not write the file")))
(defn exists-call [(path Code)] (-> Code)
  `(fs/exists? (expansion-allocator) ~path))
EOF
  printf '(module firmware)\n(import "write_note" :use [write-note])\n(write-note "%s")\n(defn* answer [] (-> i64) 42)\n' \
    "$T/phase/note.txt" > "$T/phase/firmware.coil"
  rm -f "$T/phase/note.txt"
  expect_rc 0 "a bare-metal program uses a macro that writes a file through coil.fs" \
    "$COIL" check "$T/phase/firmware.coil" --target riscv32-unknown-none-elf
  [ -f "$T/phase/note.txt" ] && ok "the bare-metal build's macro wrote its file" \
                              || bad "the bare-metal build's macro wrote its file" "no $T/phase/note.txt"
  printf '(module probe)\n(import "write_note" :use [exists-call])\n(defn f [] (-> bool) (exists-call "x"))\n' > "$T/phase/probe.coil"
  expect_rc_out 1 'is in the program because a template in .write_note.exists-call. uses .fs/exists\?. at run time' \
    "a macro template calling coil.fs keeps it in a bare-metal program, and says so" \
    "$COIL" check "$T/phase/probe.coil" --target riscv32-unknown-none-elf
  # A top-level macro reads a file on the build machine; it needs the O_CREAT
  # and directory constants coil.fs's own top-level macros produce.
  printf 'abc' > "$T/phase/data.txt"
  cat > "$T/phase/sized.coil" <<'EOF'
(module sized)
(import "coil.primitive" :as primitive)
(import "coil.fs" :as fs)
(import "coil.meta" :use [expansion-allocator])
(defn gen-size [(path Code)] (-> Code)
  (match (fs/read-file (expansion-allocator) (primitive/code-str path))
    (Ok [text] `(defn ~(primitive/syntax->datum `data-size) [] (-> i64) ~(primitive/cast i64 (len text))))
    (Err [_] (primitive/error "gen-size: could not read the file"))))
EOF
  printf '(module sized_main)\n(import "sized" :use [gen-size])\n(gen-size "%s")\n(defn main [] (-> i64) (data-size))\n' \
    "$T/phase/data.txt" > "$T/phase/sized_main.coil"
  expect_rc 3 "a top-level macro reads a file with coil.fs" "$COIL" run "$T/phase/sized_main.coil"
  expect_out '\(defn\* data-size \[\] \(-> i64\) 3\)' "a bare-metal program's top-level macro reads a file with coil.fs" \
    "$COIL" expand "$T/phase/sized_main.coil" --target riscv32-unknown-none-elf
  expect_rc_out 1 "coil.core.Os does not name: freebsd" "an OS coil.core.Os does not name is an error, not the host's" \
    "$COIL" check "$T/seven.coil" --target x86_64-unknown-freebsd
  # RISC-V (cc/Lowering::Shim) conventions: a Coil body behind one whose argument registers are
  # the C ones swapped assembles, and coil.arch.riscv's inlined CSR operations
  # leave the instruction in their caller rather than a call: a named small mask
  # is the instruction's operand, and an operation with no result, under a
  # convention with no :ret, leaves its argument register unchanged.
  cat > "$T/rv-shim.coil" <<'EOF'
(module rv-shim)
(import "coil.primitive" :as primitive)
(import "coil.arch.riscv" :as riscv)
(import "coil.cc" :as cc)
(defcc swapped :params [a1 a0] :ret a1 :clobber [t0 t1 t2 a0 a1 a2 a3 a4 a5 a6 a7 t3 t4 t5 t6] :lower (cc/Lowering::Shim))
(defn sub2 :cc swapped [(a u32) (b u32)] (-> u32) (- a b))
(defn quiet! [] (-> void) (riscv/clear-mstatus! 8) (riscv/clear-mstatus-mie!))
(defn main [] (-> i64) (quiet!) (primitive/cast i64 (sub2 (riscv/read-mhartid) 3)))
EOF
  expect_rc 0 "a (cc/Lowering::Shim) convention's trampoline assembles for RISC-V" \
    "$COIL" emit-obj "$T/rv-shim.coil" -o "$T/rv-shim.o" --target riscv32-unknown-none-elf --backend llvm
  local rv_ir rv_quiet
  rv_ir=$("$COIL" emit-ir "$T/rv-shim.coil" --target riscv32-unknown-none-elf 2>&1)
  rv_quiet=$(awk '/^define .*rv-shim.quiet!/,/^}/' <<<"$rv_ir")
  case "$rv_ir" in
    *"target datalayout"*)
      case "$rv_quiet" in
        *'".insn 0x30053073", "{x10},~{memory}"'*'".insn 0x30047073", "~{memory}"'*)
          case "$rv_quiet" in
            *'@"coil.arch.riscv.clear-mstatus'*|*"auipc"*) bad "an inlined CSR operation is its instruction, not a call" "$rv_quiet" ;;
            *) ok "an inlined CSR operation is its instruction, not a call" ;;
          esac ;;
        *) bad "an inlined CSR operation is its instruction, not a call" "no csrc then csrci in: $rv_quiet" ;;
      esac ;;
    *) bad "an inlined CSR operation is its instruction, not a call" "emit-ir failed: $rv_ir" ;;
  esac
  # A module reached through what another module's bodies name is the program's,
  # as in a build for the host: its mistakes are said, and its C exports made.
  mkdir -p "$T/xdeep"
  printf '[package]\nname = "xdeep"\nentry = "main.coil"\n' > "$T/xdeep/Coil.toml"
  printf '(module xdeep.main)\n(import "xdeep.ui" :as ui)\n(defn start [] (-> i64) (ui/install))\n(export-c start)\n' > "$T/xdeep/main.coil"
  printf '(module xdeep.ui)\n(import "xdeep.button" :as button)\n(export install)\n(defn install [] (-> i64) (button/create))\n' > "$T/xdeep/ui.coil"
  printf '(module xdeep.button)\n(export create)\n(defn create [] (-> i64) 1)\n(defn click [] (-> i64) 2)\n(export-c [click :as "onclick"])\n' > "$T/xdeep/button.coil"
  local xdeep
  if xdeep=$(cd "$T/xdeep" && "$COIL" build --emit obj --target x86_64-unknown-linux-gnu -o "$T/xdeep.o" 2>&1); then
    case "$(LC_ALL=C tr -c '[:alnum:]_.' '\n' < "$T/xdeep.o")" in
      *onclick*) ok "a cross build makes the C exports of a module its imports import" ;;
      *) bad "a cross build makes the C exports of a module its imports import" "no onclick in the object" ;;
    esac
  else bad "a cross build makes the C exports of a module its imports import" "$xdeep"; fi
  printf '(defn planted [] (-> u32) (: 1 u64))\n' >> "$T/xdeep/button.coil"
  expect_rc_out 1 "function 'xdeep.button.planted': body has type u64" "a cross check says the mistakes of a module its imports import" \
    bash -c 'cd "$1" && "$2" check main.coil --target x86_64-unknown-linux-gnu' _ "$T/xdeep" "$COIL"
}

# ---------------------------------------------------------------------------
section_cimport() {
  "$COIL" cimport tests/cli/cimport_expressions.h -o "$T/expressions.coil" >/dev/null 2>&1
  local bindings
  bindings=$(cat "$T/expressions.coil" 2>/dev/null)
  if [ -z "$bindings" ]; then
    bad "cimport binds a header" "no output from cimport tests/cli/cimport_expressions.h"
  else
    local want
    while IFS= read -r want; do
      case "$bindings" in *"$want"*) ok "cimport: $want" ;; *) bad "cimport: $want" "missing from the bindings" ;; esac
    done <<'EOF'
(const COIL_OR_OPTION 260)
(const COIL_CAST_OPTION 512)
(def COIL_HANDLER_IGNORE (cast (fnptr (coil.cc.NativeCc::C) [i32] void) (cast (ptr i8) 1)))
(def COIL_NO_TEXT (cast (ptr i8) 0))
macro COIL_HALF — a double expression, not an integer constant
(array u8 37)
(callback (fnptr (coil.cc.NativeCc::C) [(ptr i8)] void))
(chain (fnptr (coil.cc.NativeCc::C) [i8] (fnptr (coil.cc.NativeCc::C) [f64] i32)))
(extern coil_get_loader :cc (coil.cc.NativeCc::C) [] (-> (fnptr (coil.cc.NativeCc::C) [(ptr i8) (ptr i32)] (ptr u8))))
(defstruct coil_unnamed_member :layout (Explicit) :size 16 :align 8 [(whole i32 :at 0) (real f32 :at 0) (state i64 :at 8)])
(const COIL_MOST_NEGATIVE -9223372036854775808)
(const COIL_INT64_MIN -9223372036854775808)
(const COIL_ONCE_A_SENTINEL -9999999999)
(const COIL_WIDE_NEGATIVE -9999999999)
(extern coil_get_constant :cc (coil.cc.NativeCc::C) [] (-> i32))
(extern coil_use_area :cc (coil.cc.NativeCc::C) [(ptr coil_restricted_area)] (-> void))
EOF
    expect_rc 0 "the generated bindings check" "$COIL" check "$T/expressions.coil"
  fi

  # A system header's API includes what it includes; a selection is used directly.
  cat > "$T/sort.coil" <<'EOF'
(module system-sort)
(cimport "stdlib.h" :use [qsort abs malloc free])
(defn compare [(a (ptr i8)) (b (ptr i8))] (-> i32)
  (let [x (load (cast (ptr i64) a)) y (load (cast (ptr i64) b))]
    (cond (< x y) -1 (> x y) 1 :else 0)))
(defn main [] (-> i64)
  (let [p (cast (ptr i64) (malloc 24))]
    (store! (index p 0) 30)
    (store! (index p 1) 10)
    (store! (index p 2) 20)
    (qsort (cast (ptr i8) p) 3 8 (fnptr-of compare))
    (let [r (+ (load (index p 0)) (cast i64 (abs -2)))]
      (free (cast (ptr i8) p))
      r)))
EOF
  expect_rc 12 "a program sorts through qsort cimported from stdlib.h" "$COIL" run "$T/sort.coil"

  # SIG_IGN is a function pointer, and a handler `signal` accepts.
  cat > "$T/ignore.coil" <<'EOF'
(module system-signal)
(cimport "signal.h" :use [signal raise SIG_IGN SIGINT])
(defn main [] (-> i64)
  (signal SIGINT SIG_IGN)
  (raise SIGINT)
  7)
EOF
  expect_rc 7 "SIG_IGN from signal.h ignores a signal" "$COIL" run "$T/ignore.coil"

  # An anonymous record is named by its typedef; a union has each member at its start.
  cat > "$T/anon.h" <<'EOF'
typedef struct { int width; int height; } ReproSize;
ReproSize repro_size_value(int width, int height);
typedef union { char bytes[128]; long long wide; } ReproState;
void repro_state(ReproState *state);
typedef struct { unsigned low : 3; unsigned high : 5; } ReproBits;
void repro_bits(ReproBits *bits);
EOF
  "$COIL" cimport "$T/anon.h" -o "$T/anon.coil" >/dev/null 2>&1
  local anon
  anon=$(cat "$T/anon.coil" 2>/dev/null)
  case "$anon" in
    *"(defstruct ReproSize [(width i32) (height i32)])"*"(defstruct ReproState :layout (Explicit) :size 128 :align 8 [(bytes (array i8 128) :at 0) (wide i64 :at 0)])"*)
      ok "cimport names anonymous records by their typedef" ;;
    *) bad "cimport names anonymous records by their typedef" "$anon" ;;
  esac
  case "$anon" in
    *"(defstruct ReproBits :layout (Bits) :backing i32 ["*) ok "cimport lays a bitfield struct out as :layout (Bits)" ;;
    *) bad "cimport lays a bitfield struct out as :layout (Bits)" "$anon" ;;
  esac
  expect_rc 0 "the generated layout bindings check" "$COIL" check "$T/anon.coil"

  # Records C gives by value and is given back: packed, aligned, of bitfields, unions,
  # with unnamed members, of vectors.
  cc -O1 -Wno-psabi -c tests/cli/cimport_records.c -o "$T/records.o"
  local how
  for how in "--backend native" "--backend native --release" "--backend llvm --release"; do
    # shellcheck disable=SC2086
    expect_rc 0 "cimported records cross to C and back ($how)" "$COIL" run tests/cli/cimport_records.coil $how --link-flag "$T/records.o"
  done
  "$COIL" cimport tests/cli/cimport_records.h -o "$T/records.coil" >/dev/null 2>&1
  expect_rc 0 "the generated bindings of those records check" "$COIL" check "$T/records.coil"
  case "$(cat "$T/records.coil")" in
    *"function unbound_by_value — it takes or gives Unbound by value"*"function unbound_held — it takes or gives HoldsUnbound by value"*"(extern unbound_by_pointer "*)
      ok "cimport leaves out a function that takes a record it cannot bind, and says so" ;;
    *) bad "cimport leaves out a function that takes a record it cannot bind, and says so" "$(grep -n unbound "$T/records.coil")" ;;
  esac
  printf '(module unbound)\n(cimport "%s" :use [unbound_by_value])\n(defn main [] (-> i64) 0)\n' "$PWD/tests/cli/cimport_records.h" > "$T/unbound.coil"
  expect_rc_out 1 "unbound_by_value cannot be bound" "nor does :use bind one" "$COIL" check "$T/unbound.coil"
  sed 's/unbound_by_value/by_its_own/' "$T/unbound.coil" > "$T/its_own.coil"
  expect_rc_out 1 "unsupported calling convention '(ms_abi|preserve_most)'" "nor does it bind a function not called as C's are" "$COIL" check "$T/its_own.coil"

  # A bitfield of an enum has the sign of the enum's type, where C is told one.
  printf 'enum told : int { TOLD_A = 1 };\nenum small : unsigned char { SMALL_A = 1 };\nenum untold { UNTOLD_A = 1 };\ntypedef struct { enum told a : 3; enum untold b : 29; } Told;\ntypedef struct { enum small a : 3; } Small;\n' > "$T/told.h"
  expect_rc_out 0 '\(defstruct Told :layout \(Bits\) :backing i32 \[\(a :bits i3\) \(b :bits u29\)\]\)' \
    "cimport reads the type an enum is given" "$COIL" cimport "$T/told.h"
  expect_rc_out 0 '\(defstruct Small :layout \(Bits\) :backing i8 \[\(a :bits u3\)\]\)' \
    "cimport reads the unsigned type an enum is given" "$COIL" cimport "$T/told.h"

  # A record C passes by what its fields do not show is bound, and is not passed by value.
  printf 'typedef struct { union { double d; int : 0; }; } Ends;\nEnds ends_given(void);\nvoid ends_at(Ends *p);\n' > "$T/ends.h"
  expect_rc_out 0 "function ends_given — it takes or gives Ends by value, which Coil could not do as C does: a bitfield of no bits in it is an integer to gcc" \
    "cimport says why it leaves out a function whose record C passes by its unnamed bitfields" \
    "$COIL" cimport "$T/ends.h" --target x86_64-unknown-linux-gnu
  expect_rc_out 0 '\(extern ends_at ' "one that takes a pointer to it is bound" "$COIL" cimport "$T/ends.h" --target x86_64-unknown-linux-gnu

  # An enum is the integer C takes for it, and its bitfields are read with its sign,
  # whatever qualifies it, unnamed or declared within a record; to Microsoft's C an int's.
  cat > "$T/widths.h" <<'EOF'
enum __attribute__((packed)) tiny { TINY = 200 };
enum big { BIG = 0x100000000LL };
enum told : unsigned long long { TOLD = 1 };
enum plain { PLAIN = 3 };
enum big widths(enum tiny a, enum told b, enum plain c, enum big *d);
typedef struct { const enum plain a : 2; enum { INNER = 1 } b : 2; enum within { BELOW = -1 } c : 28; } Signs;
typedef struct { struct { int x; } at; enum { LATER } kind; } After;
EOF
  expect_rc_out 0 'extern widths .*\[u8 u64 i32 \(ptr u64\)\] \(-> u64\)' "cimport takes an enum for the integer C does" "$COIL" cimport "$T/widths.h"
  expect_rc_out 0 '\(defstruct Signs :layout \(Bits\) :backing i32 \[\(a :bits u2\) \(b :bits u2\) \(c :bits i28\)\]\)' \
    "cimport reads the sign of any enum's bitfield" "$COIL" cimport "$T/widths.h"
  expect_rc_out 0 '\(defstruct Signs :layout \(Bits\) :backing i32 \[\(a :bits i2\) \(b :bits i2\) \(c :bits i28\)\]\)' \
    "an enum's bitfield is signed to Microsoft's C" "$COIL" cimport "$T/widths.h" --target x86_64-pc-windows-msvc
  expect_rc_out 0 '\(defstruct After \[\(at After_at\) \(kind i32\)\]\)' "a field of an unnamed enum is no record before it" "$COIL" cimport "$T/widths.h"

  # Two types C keeps apart that would have one name in Coil: a name cimport makes gives
  # way, and the second of two the header gives is refused.
  cat > "$T/twice.h" <<'EOF'
struct A_b { float f; };
struct A { struct { int x; } b; };
int takes_a(struct A a);
typedef struct { double x; } S;
struct S { int a; };
double takes_typedef(S s);
int takes_tag(struct S s);
EOF
  expect_rc_out 0 '\(defstruct A \[\(b A_b_\)\]\)' "a record cimport names takes no other's name" "$COIL" cimport "$T/twice.h"
  expect_rc_out 0 'function takes_tag — cimport: the header has two types that would both be S' \
    "cimport refuses a second type of one name" "$COIL" cimport "$T/twice.h"

  # A field or a record a macro names later is the one the header declared, and a macro's
  # type may be all that names a record.
  printf 'struct Named { int inner; };\n#define inner other.inner\n#define Named Renamed\n#define NOWHERE ((struct Apart *)-1)\nstruct Apart { int a; };\n' > "$T/macros.h"
  expect_rc_out 0 '\(defstruct Named \[\(inner i32\)\]\)' "cimport lays out a record whose names are macros too" "$COIL" cimport "$T/macros.h"
  printf '(module nowhere)\n(cimport "%s" :use [NOWHERE])\n(defn main [] (-> i64) (if (= (cast i64 (cast (ptr i8) NOWHERE)) -1) (cast i64 (sizeof Apart)) 1))\n' "$T/macros.h" > "$T/nowhere.coil"
  expect_rc 4 "cimport :use binds a macro and the record it points at" "$COIL" run "$T/nowhere.coil"

  # A type of clang's own is one Coil has none for, and the rest of its header is bound.
  printf 'typedef __SVInt8_t scalable;\nint scalable_at(scalable *p);\nint beside(int a);\n' > "$T/own.h"
  expect_rc_out 0 'extern beside ' "cimport leaves out a type of clang's own" "$COIL" cimport "$T/own.h" --target aarch64-unknown-linux-gnu

  # What a call would do otherwise than C is refused wherever it is written: by a second
  # cimport of the module, through a field's pointer, of a vector, of what is never defined.
  cat > "$T/refused.h" <<'EOF'
typedef struct { long double x; } Far;
double far(Far f);
typedef struct { double (*call)(Far f); int k; } Calls;
int takes_calls(Calls c);
typedef signed char four_bytes __attribute__((vector_size(4)));
int takes_lanes(four_bytes v);
struct Never;
struct Never never(void);
struct Never *seldom(void);
EOF
  printf '(module twice)\n(cimport "%s" :use [Far])\n(cimport "%s" :use [far])\n(defn main [] (-> i64) 0)\n' "$T/refused.h" "$T/refused.h" > "$T/again.coil"
  expect_rc_out 1 "far cannot be bound: it takes or gives Far by value" "a second cimport refuses what the first would" "$COIL" check "$T/again.coil"
  expect_rc_out 0 '\(defstruct Calls \[\(call \(ptr i8\)\) \(k i32\)\]\)' "a pointer to a function no call can go through is an address" "$COIL" cimport "$T/refused.h"
  expect_rc_out 0 'function takes_lanes — cimport: a parameter that is a vector of 4 bytes' "cimport refuses a vector C passes as an integer" "$COIL" cimport "$T/refused.h"
  expect_rc_out 0 'function never — it takes or gives Never by value, which the header does not define' "cimport refuses a record by value that has no definition" "$COIL" cimport "$T/refused.h"
  printf 'typedef struct { int a; } Same;\n' > "$T/one.h"
  printf 'typedef struct { float a; } Same;\nint takes_same(Same s);\n' > "$T/other.h"
  printf '(module differ)\n(cimport "%s" :use [Same])\n(cimport "%s" :use [takes_same])\n(defn main [] (-> i64) 0)\n' "$T/one.h" "$T/other.h" > "$T/differ.coil"
  expect_rc_out 1 "takes_same cannot be bound: it takes or gives Same by value, which an earlier cimport bound as another type" \
    "a record two headers define is not taken for the other's" "$COIL" check "$T/differ.coil"

  # :use selects single enumerators and nothing else.
  printf 'enum { COIL_POLL_IN = 1, COIL_POLL_OUT = 4 };\nenum coil_color { COIL_RED, COIL_BLUE = 7 };\n' > "$T/enums.h"
  printf '(module selected-enums)\n(cimport "%s" :use [COIL_POLL_IN COIL_BLUE])\n(defn main [] (-> i64) (+ (cast i64 COIL_POLL_IN) (cast i64 COIL_BLUE)))\n' "$T/enums.h" > "$T/enums.coil"
  expect_rc 8 "cimport :use selects enumerators" "$COIL" run "$T/enums.coil"
  printf '(module unselected-enum)\n(cimport "%s" :use [COIL_POLL_IN])\n(defn main [] (-> i64) (cast i64 COIL_POLL_OUT))\n' "$T/enums.h" > "$T/unselected.coil"
  expect_rc_out 1 'COIL_POLL_OUT' "an enumerator that was not selected is not bound" "$COIL" check "$T/unselected.coil"
}

# ---------------------------------------------------------------------------
section_cexport() {
  # C code linked with compile-time code calls what the program exports, which is there
  # once the program is: until then a stub is (lower.loom: lower_absent_export).
  mkdir -p "$T/callbacks"
  cp "$ROOT"/tests/cli/callbacks/* "$T/callbacks/"
  if cc -fPIC -c "$T/callbacks/calls.c" -o "$T/callbacks/calls.o"; then
    (cd "$T/callbacks" && "$COIL" build callbacks.coil --link-flag "$T/callbacks/calls.o" -o callbacks >/dev/null 2>&1)
    expect_rc 33 "C code linked with compile-time code calls the program's exports as it runs" "$T/callbacks/callbacks"
    expect_rc_out 1 'C code called coil_said, a function this program exports, while the program is being compiled' \
      "and a call of one while the program is compiled is refused" \
      bash -c 'cd "$1" && "$2" build called.coil --link-flag "$1/calls.o" -o called' _ "$T/callbacks" "$COIL"
  else
    bad "C code linked with compile-time code calls the program's exports" "cc failed"
  fi
  mkdir -p "$T/hdr"
  cat > "$T/hdr/hdr.coil" <<'EOF'
(module hdr)
(defstruct Pair [(x i64) (y i64)])
(defn add2 [(x i64)] (-> i64) (+ x 2))
(defn sum [(p Pair)] (-> i64) (+ (.x p) (.y p)))
(export-c [add2 :as "add2"] [sum :as "pair_sum"])
EOF
  local out rc
  out=$(cd "$T/hdr" && "$COIL" cheader hdr.coil 2>&1)
  case "$out" in
    *"int64_t add2(int64_t);"*"int64_t pair_sum(Pair);"*) ok "cheader prints prototypes, a struct by value included" ;;
    *) bad "cheader prints prototypes" "$out" ;;
  esac
  cat > "$T/hdr/use.c" <<'EOF'
#include "hdr.h"
int main(void) {
    Pair p = { .x = 40, .y = 2 };
    return (add2(40) == 42 && pair_sum(p) == 42) ? 0 : 1;
}
EOF
  if (cd "$T/hdr" && "$COIL" build hdr.coil --lib -o hdr.a --emit-header hdr.h >/dev/null 2>&1) \
     && (cd "$T/hdr" && cc use.c hdr.a -o use 2>/dev/null); then
    (cd "$T/hdr" && ./use); rc=$?
    [ "$rc" = 0 ] && ok "a C program compiles against --emit-header and calls the library" \
                  || bad "a C program calls the library through the header" "exit $rc"
  else
    bad "a C program compiles against --emit-header" "build --lib --emit-header or cc failed"
  fi

  # A function export-c names is one function under each of its names: C's
  # address for it is fnptr-of's, and its statics are the ones Coil's calls
  # reach. (C itself may assume two names are two functions, so the names
  # are compared through Coil, not with each other.)
  mkdir -p "$T/same"
  cat > "$T/same/same.coil" <<'EOF'
(module same)
(import "coil.cc" :as cc)
(import "coil.primitive" :as primitive)
(defn cell [] (-> (ptr i64)) (primitive/alloc-static i64))
(defn named [] (-> (ptr i64)) (primitive/alloc-static i64 :as "same_named_storage"))
(defn answer :cc (cc/NativeCc::C) [(x i64)] (-> i64) (+ x 1))
(defn coil-cell [] (-> (ptr i64)) (cell))
(defn coil-named [] (-> (ptr i64)) (named))
(defn coil-answer [] (-> (ptr i8)) (primitive/cast (ptr i8) (primitive/fnptr-of answer)))
(defn echo :cc (cc/NativeCc::C) [(p (ptr i8))] (-> (ptr i8)) p)
(defn coil-echo [] (-> (ptr i8)) (primitive/cast (ptr i8) (primitive/fnptr-of echo)))
(defn narrow :cc (cc/NativeCc::C) [(x i32)] (-> i32) (- x 1))
(defn coil-narrow [] (-> (ptr i8)) (primitive/cast (ptr i8) (primitive/fnptr-of narrow)))
(export-c [cell :as "same_cell"] [cell :as "same_cell_too"] [named :as "same_named"]
          [answer :as "same_answer"] [answer :as "same_answer_too"]
          [echo :as "same_echo"] [coil-echo :as "same_coil_echo"]
          [narrow :as "same_narrow"] [coil-narrow :as "same_coil_narrow"]
          [coil-cell :as "same_coil_cell"] [coil-named :as "same_coil_named"] [coil-answer :as "same_coil_answer"])
EOF
  cat > "$T/same/same.c" <<'EOF'
#include <stdint.h>
int64_t *same_cell(void); int64_t *same_cell_too(void); int64_t *same_named(void);
int64_t same_answer(int64_t); int64_t same_answer_too(int64_t);
int64_t *same_coil_cell(void); int64_t *same_coil_named(void); void *same_coil_answer(void);
void *same_echo(void *); void *same_coil_echo(void);
int32_t same_narrow(int32_t); void *same_coil_narrow(void);
int main(void) {
  int bad = 0;
  if (same_cell() != same_coil_cell() || same_cell_too() != same_cell()) bad |= 1;
  if (same_named() != same_coil_named()) bad |= 2;
  if (same_coil_answer() != (void *)same_answer) bad |= 4;
  if (same_answer(41) != 42) bad |= 8;
  if (same_coil_echo() != (void *)same_echo || same_echo((void *)&bad) != (void *)&bad) bad |= 16;
  if (same_coil_narrow() != (void *)same_narrow || same_narrow(-5) != -6) bad |= 32;
  return bad;
}
EOF
  for flags in "" "--release" "--release --backend llvm"; do
    if (cd "$T/same" && "$COIL" build same.coil --lib $flags -o same.a >/dev/null 2>&1) \
       && (cd "$T/same" && cc same.c same.a -o same 2>/dev/null); then
      (cd "$T/same" && ./same); rc=$?
      [ "$rc" = 0 ] && ok "an exported function is one function with one set of statics${flags:+ ($flags)}" \
                    || bad "an exported function is one function with one set of statics${flags:+ ($flags)}" "C saw a difference: mask $rc"
    else
      bad "an exported function is one function${flags:+ ($flags)}" "build --lib or cc failed"
    fi
  done

  # export-c on the arm64 backend: scalars and a struct return directly; a struct
  # parameter by value through a C-ABI thunk.
  cat > "$T/arm.coil" <<'EOF'
(module shapes)
(defstruct Point [(x i64) (y i64)])
(defn clamp0 [(n i64)] (-> i64) (if (< n 0) 0 n))
(defn make-point [(x i64) (y i64)] (-> Point) (Point :x (clamp0 x) :y (clamp0 y)))
(defn add3 [(x i64) (y i64) (z i64)] (-> i64) (+ x y z))
(defn shapes-px [(p Point)] (-> i64) (.x p))
(export-c [make-point :as "shapes_make_point"] [add3 :as "shapes_add3"] shapes-px)
EOF
  cat > "$T/arm.c" <<'EOF'
#include <stdint.h>
typedef struct { int64_t x, y; } Point;
Point shapes_make_point(int64_t, int64_t);
int64_t shapes_add3(int64_t, int64_t, int64_t);
int64_t shapes_px(Point);
int main(void) {
  Point p = shapes_make_point(3, -4);
  Point q = { 9, 1 };
  return (int)(p.x + p.y + shapes_add3(10, 20, 30) + shapes_px(q) - 72);
}
EOF
  if [ "$HOST_OS:$HOST_ARCH" = Darwin:arm64 ]; then
    if "$COIL" emit-obj "$T/arm.coil" --backend native -o "$T/arm.o" >/dev/null 2>&1 \
       && cc "$T/arm.c" "$T/arm.o" -o "$T/arm" 2>/dev/null; then
      "$T/arm"; rc=$?
      [ "$rc" = 0 ] && ok "export-c on arm64: scalars, a struct return and a by-value struct parameter" \
                    || bad "export-c on arm64 called from C" "exit $rc"
    else
      bad "export-c on arm64 called from C" "emit-obj --backend native or cc failed"
    fi
  else
    echo "  (skip: an arm64 Mach-O object runs only on the macOS arm64 host)"
  fi

  printf '(module unspelled)\n(defn ready? [] (-> i64) 1)\n(export-c ready?)\n(defn main [] (-> i64) 0)\n' > "$T/unspelled.coil"
  expect_rc_out 1 'unspelled.coil:3:11' "a bare export-c of a name C cannot spell is refused where it is written" \
    "$COIL" check "$T/unspelled.coil"

  # An extern of the symbol a struct-by-value export defines cannot stand in for it.
  cat > "$T/collide.coil" <<'EOF'
(module export-extern-collision)
(defstruct Pair [(a i64) (b i64)])
(defn callback [(value Pair)] (-> i64) (.a value))
(export-c [callback :as "callback_c"])
(extern callback_c :cc (coil.cc.NativeCc::C) [Pair] (-> i64))
(defn main [] (-> i64) 0)
EOF
  expect_rc_out 1 "export-c defines C symbol 'callback_c'" "an extern colliding with a struct-by-value export is explained" \
    "$COIL" check "$T/collide.coil"

  # A C symbol the program's own functions define is not another declaration's:
  # neither an export-c nor an extern may name it.
  cat > "$T/export-main.coil" <<'EOF'
(module export-main)
(defn helper [] (-> i32) 7)
(export-c [helper :as "main"])
(defn main [] (-> i32) 42)
EOF
  expect_rc_out 1 "export-c: 'export-main.helper' would define C symbol 'main', which the program's function 'main' already defines" \
    "an export-c of the C symbol main beside the program's main is explained" "$COIL" check "$T/export-main.coil"
  cat > "$T/extern-main.coil" <<'EOF'
(module extern-main)
(extern forbidden :as "main" [] (-> i32))
(defn main [] (-> i32) 42)
EOF
  expect_rc_out 1 "extern 'extern-main.forbidden' declares C symbol 'main', which the program's own function 'main' defines" \
    "an extern of the C symbol of the program's main is explained" "$COIL" check "$T/extern-main.coil"
  cat > "$T/extern-defn.coil" <<'EOF'
(module extern-defn)
(extern h :as "extern-defn.helper" [] (-> i32))
(defn helper [] (-> i32) 7)
(defn main [] (-> i32) (+ (helper) (h)))
EOF
  expect_rc_out 1 "declares C symbol 'extern-defn.helper', which the program's own function 'extern-defn.helper' defines" \
    "an extern of a Coil function's own symbol is explained" "$COIL" check "$T/extern-defn.coil"
  # A header for what C can say about a program's types, compiled as C and as
  # C++: function-pointer declarators, an aligned struct, a struct reached only
  # through a pointer field, a private sum behind a pointer (an opaque tag), two
  # modules' structs of one name, and names that are C or C++ keywords.
  mkdir -p "$T/hdr2"
  printf '(module a)\n(export Thing)\n(defstruct Thing [(x i64)])\n' > "$T/hdr2/a.coil"
  printf '(module b)\n(export Thing)\n(defstruct Thing [(y i64)])\n' > "$T/hdr2/b.coil"
  cat > "$T/hdr2/main.coil" <<'EOF'
(module app)
(import "coil.cc" :as cc)
(import "coil.layout" :as l)
(import "a" :as a)
(import "b" :as b)
(defstruct Child [(x i64)])
(defsum Hidden (Empty) (Value [(n i64)]))
(defstruct Parent [(child (ptr Child)) (hidden (ptr Hidden)) (callback (fnptr (cc/NativeCc::C) [i64] i64))])
(defstruct Box :layout (l/Layout::Align 16) [(x i8)])
(defstruct class [(switch i64)])
(defn pick [(f (fnptr (cc/NativeCc::C) [i64] i64))] (-> (fnptr (cc/NativeCc::C) [i64] i64)) f)
(defn call-parent [(p Parent)] (-> i64) (let [f (.callback p)] (f 21)))
(defn hidden [(p (ptr Hidden))] (-> (ptr Hidden)) p)
(defn box-align [(p (ptr Box))] (-> i64) (alignof Box))
(defn klass [(p (ptr class))] (-> i64) (.switch p))
(defn first [(p (ptr a/Thing))] (-> i64) (.x p))
(defn second [(p (ptr b/Thing))] (-> i64) (.y p))
(export-c pick [call-parent :as "call_parent"] hidden [box-align :as "box_align"] klass first second)
EOF
  cat > "$T/hdr2/use.c" <<'EOF'
#include "main.h"
static int64_t twice(int64_t n) { return n * 2; }
int main(void) {
    Parent p = { 0, 0, twice };
    class_ k = { .switch_ = 5 };
    a_Thing at = { .x = 1 };
    b_Thing bt = { .y = 2 };
    return (pick(twice)(1) == 2 && call_parent(p) == 42 && hidden((Hidden *)0) == (Hidden *)0
            && box_align((Box *)0) == _Alignof(Box) && sizeof(Box) == 16
            && klass(&k) == 5 && first(&at) == 1 && second(&bt) == 2) ? 0 : 1;
}
EOF
  out=$(cd "$T/hdr2" && "$COIL" cheader main.coil -o main.h 2>&1); rc=$?
  if [ "$rc" = 0 ] && [ -f "$T/hdr2/main.h" ]; then
    expect_rc 0 "cheader's header compiles as C" cc -x c -fsyntax-only -Wno-pragma-once-outside-header "$T/hdr2/main.h"
    expect_rc 0 "cheader's header compiles as C++" c++ -x c++ -fsyntax-only -Wno-pragma-once-outside-header "$T/hdr2/main.h"
    if (cd "$T/hdr2" && "$COIL" emit-obj main.coil -o main.o >/dev/null 2>&1 && cc use.c main.o -o use 2>/dev/null); then
      expect_rc 0 "a C program agrees with the header on every type's layout" "$T/hdr2/use"
    else
      bad "a C program agrees with the header on every type's layout" "emit-obj or cc failed"
    fi
  else
    bad "cheader describes pointers, alignment, sums, namesakes and keywords" "exit $rc: $out"
  fi
  expect_rc_out 1 "cannot write" "cheader fails when its output cannot be written" \
    bash -c 'cd "$1/hdr2" && "$2" cheader main.coil -o missing/main.h' _ "$T" "$COIL"
  [ ! -e "$T/hdr2/missing" ] && ok "...and writes nothing" || bad "...and writes nothing" "missing/ exists"
}

# ---------------------------------------------------------------------------
# The bytes of an object's code.
code_of() {
  if [ "$HOST_OS" = Darwin ]; then otool -t "$1" | tail -n +3; else objdump -s "$1" | awk '/^Contents of section /{code = $4 ~ /^\.text[.:]/} code'; fi
}

# From -O2, debugging information describes the code there is without it: calls put in
# place are frames, with the variables each has.
debuginfo_optimized() {
  printf '%s\n' '(module dbgi)' \
    '(defn stop :inline (Never) [(v i64)] (-> i64) (println "{}" v) v)' \
    '(defn square [(n i64)] (-> i64)' \
    '  (let [r (* n n)]' \
    '    (+ r (stop r))))' \
    '(defn both [(a i64) (b i64)] (-> i64)' \
    '  (let [p (square a)' \
    '        q (square b)]' \
    '    (- (stop (+ p q)) q)))' \
    '(defn walk :inline (Never) [(k i64) (w i64)] (-> i64)' \
    '  (let [(mut total) 0]' \
    '    (for [i (range 0 k)] (set! total (+ total (both i w))))' \
    '    (+ total w)))' \
    '(defn main [] (-> i64) (println "{}" (walk 3 7)) 0)' > "$T/dbgi.coil"
  local level code
  for level in -O2 -O3; do
    "$COIL" emit-obj "$T/dbgi.coil" --backend native "$level" -g -o "$T/dbgi-g.o" >/dev/null 2>&1
    "$COIL" emit-obj "$T/dbgi.coil" --backend native "$level" --no-debug -o "$T/dbgi-n.o" >/dev/null 2>&1
    code=$(code_of "$T/dbgi-g.o")
    if [ -n "$code" ] && [ "$code" = "$(code_of "$T/dbgi-n.o")" ]; then ok "$level makes the same code with debugging information"
    else bad "$level makes the same code with debugging information" "$(ls -l "$T"/dbgi-?.o 2>&1)"; fi
  done
  "$COIL" build "$T/dbgi.coil" --backend native -O2 -g -o "$T/dbgi" >/dev/null 2>&1
  # Each frame's variables, from where it stops outward: that may be in code put in place
  # of a call in `stop` itself, so which frame is whose is not counted.
  local out debugger=$1 frame
  local asked=()
  if [ "$debugger" = gdb ]; then
    for frame in 1 2 3 4 5; do asked+=(-ex up -ex "info args" -ex "info locals"); done
    out=$(timeout -k 5 60 gdb -q -batch -ex "break dbgi.stop" -ex run -ex continue -ex bt "${asked[@]}" -ex kill "$T/dbgi" 2>&1)
    case "$out" in
      *"dbgi.square (n=7)"*"dbgi.coil:5"*"dbgi.both (a=0, b=7)"*"dbgi.coil:8"*"dbgi.walk (k=3, w=7)"*"dbgi.coil:12"*"main ()"*"n = 7"*"r = 49"*"a = 0"*"b = 7"*"k = 3"*"w = 7"*)
        ok "gdb shows calls put in place at -O2, and their variables" ;;
      *) bad "gdb shows calls put in place at -O2, and their variables" "$(tail -30 <<<"$out")" ;;
    esac
  else
    for frame in 1 2 3 4 5; do asked+=(-o up -o "frame variable"); done
    out=$(timeout -k 5 60 "$debugger" -b "$T/dbgi" -o "b dbgi.stop" -o run -o continue -o bt "${asked[@]}" -o kill 2>&1)
    case "$out" in
      *"square"*"dbgi.coil:5"*"both"*"dbgi.coil:8"*"walk"*"dbgi.coil:12"*"main"*"n = 7"*"r = 49"*"a = 0"*"b = 7"*"k = 3"*"w = 7"*)
        ok "lldb shows calls put in place at -O2, and their variables" ;;
      *) bad "lldb shows calls put in place at -O2, and their variables" "$(tail -30 <<<"$out")" ;;
    esac
    pkill -f "$T/dbgi" 2>/dev/null
  fi
}

section_debuginfo() {
  # On Linux, with gdb: a mutable local the native backend keeps in a register,
  # read in a caller's frame while a function it calls runs. The callee may have
  # saved that register; .debug_frame says where.
  if [ "$HOST_OS" = Linux ] && command -v gdb >/dev/null 2>&1; then
    printf '%s\n' '(module dbgr)' \
      '(defn leaf :inline (Never) [(x i64)] (-> i64)' \
      '  (* x 3))' \
      '(defn caller :inline (Never) [(n i64)] (-> i64)' \
      '  (let [(mut total) 0' \
      '        (mut i) 0]' \
      '    (while (< i n)' \
      '      (set! total (+ total (leaf i)))' \
      '      (set! i (+ i 1)))' \
      '    total))' \
      '(defn main [] (-> i64) (- (caller 5) 30))' > "$T/dbgr.coil"
    local gout
    "$COIL" build "$T/dbgr.coil" --backend native -o "$T/dbgr" >/dev/null 2>&1
    gout=$(timeout -k 5 60 gdb -q -batch -ex "break dbgr.leaf" -ex run -ex "ignore 1 2" -ex continue -ex continue \
           -ex up -ex "info address total" -ex "p total" -ex "p i" -ex kill "$T/dbgr" 2>&1)
    case "$gout" in
      *'"total" is a variable in $'*'= 18'*'= 4'*) ok "gdb reads a caller's local kept in a register, from .debug_frame" ;;
      *) bad "gdb reads a caller's local kept in a register, from .debug_frame" "$(tail -8 <<<"$gout")" ;;
    esac
    debuginfo_optimized gdb
  fi
  if [ "$HOST_OS" != Darwin ] || ! command -v dsymutil >/dev/null 2>&1; then
    echo "  (skip: -g with dsymutil and lldb is checked on the macOS host)"; return
  fi
  # Xcode's lldb, whose debugserver is signed to launch a process; Homebrew's
  # (CI installs it) cannot launch one on a runner and hangs.
  local lldb
  lldb=$(xcrun -f lldb 2>/dev/null || command -v lldb || true)
  [ -z "$lldb" ] && [ -x /opt/homebrew/opt/llvm/bin/lldb ] && lldb=/opt/homebrew/opt/llvm/bin/lldb
  printf '%s\n' '(module dbgl)' \
    '(defn checkpoint [(value i64)] (-> i64)' \
    '  (let [sum (+ value 1)' \
    '        twice (* sum 2)]' \
    '    (+ sum twice)))' \
    '(defn main [] (-> i64) (checkpoint 41))' > "$T/dbgl.coil"
  # Another dsymutil on PATH, such as Homebrew LLVM's, is not the one it runs.
  mkdir -p "$T/other-dsymutil"; printf '#!/bin/sh\nexit 1\n' > "$T/other-dsymutil/dsymutil"; chmod +x "$T/other-dsymutil/dsymutil"
  PATH="$T/other-dsymutil:$PATH" "$COIL" build "$T/dbgl.coil" -g -o "$T/dbgl" >/dev/null 2>&1
  [ -d "$T/dbgl.dSYM" ] && ok "build -g gathers a .dSYM" || bad "build -g gathers a .dSYM" "no $T/dbgl.dSYM"
  [ ! -e "$T/dbgl.o" ] && ok "build -g leaves no object beside the executable" \
                        || bad "build -g leaves no object beside the executable" "$T/dbgl.o exists"
  # A line directive's file and lines are the debug info's, on every backend.
  printf '%s\n' '(module dbgo)' ';#line "grammar.rules" 40:7' '(defn rule [(x i64)] (-> i64)' \
    '  (let [y (+ x 1)]' '    (* y 2)))' ';#line' '(defn main [] (-> i64) (rule 3))' > "$T/dbgo.coil"
  local obackend olook
  for obackend in native llvm; do
    rm -rf "$T/dbgo" "$T/dbgo.dSYM"
    "$COIL" build "$T/dbgo.coil" -g --backend "$obackend" -o "$T/dbgo" >/dev/null 2>&1
    olook=$(dwarfdump --lookup="0x$(nm "$T/dbgo" | awk '/ _dbgo\.rule$/ {print $1}')" "$T/dbgo.dSYM" 2>&1)
    case "$olook" in
      *"DW_AT_decl_file"*"grammar.rules"*"DW_AT_decl_line"*"(40)"*"Line info: file 'grammar.rules', line 40"*)
        ok "debug info ($obackend): a function after a line directive is in the file it names" ;;
      *) bad "debug info ($obackend): a function after a line directive is in the file it names" "$olook" ;;
    esac
  done
  if [ -z "$lldb" ]; then bad "lldb is available" "no lldb on PATH"; return; fi
  # The object is gone, so lldb must read the .dSYM.
  local bp after
  bp=$(timeout -k 5 60 "$lldb" -b "$T/dbgl" -o "breakpoint set --file dbgl.coil --line 6" 2>&1)
  if grep -qE 'Breakpoint 1: where = .*dbgl\.coil:6:' <<<"$bp"; then ok "lldb sets a breakpoint by source line from the .dSYM"
  else bad "lldb sets a breakpoint by source line from the .dSYM" "$(grep -iE 'breakpoint|pending' <<<"$bp" | head -3)"; fi
  # The rest stops a running program, which a host may not allow a debugger
  # (a CI runner without developer mode): say so rather than hang.
  local probe
  probe=$(timeout -k 5 30 "$lldb" -b "$T/dbgl" -o run -o kill 2>&1)
  if ! grep -q "Process [0-9]* launched" <<<"$probe"; then
    echo "  (skip: lldb cannot launch a process on this host: $(grep -iE 'error|launch' <<<"$probe" | head -1))"
    pkill -f "$T/dbg" 2>/dev/null
    return
  fi
  after=$(timeout -k 5 60 "$lldb" -b "$T/dbgl" -o "b dbgl.checkpoint" -o run -o "thread step-over" -o "thread step-over" \
          -o "frame variable sum value" -o kill 2>&1)
  case "$after" in
    *"sum = 42"*"value = 41"*|*"value = 41"*"sum = 42"*) ok "lldb shows a parameter and a local after its initializer" ;;
    *) bad "lldb shows a parameter and a local after its initializer" "$(tail -8 <<<"$after")" ;;
  esac
  debuginfo_optimized "$lldb"
  # Every macOS backend describes the same program the same way (the shared
  # model, src/compiler/backend/debuginfo.coil): native by default, LLVM with
  # -g. Lines, parameters, locals, a struct behind a pointer, a sum.
  printf '%s\n' '(module dbgv)' \
    '(defstruct Pt [(x i64) (y i64)])' \
    '(defsum Sh (Sq [(s i64)]) (Nil))' \
    '(defn checkpoint [(value i64) (pt Pt)] (-> i64)' \
    '  (let [sum (+ value 1)' \
    '        twice (* sum 2)' \
    '        sh (Sq 7)]' \
    '    (+ (+ sum twice) (+ (.x pt) (match sh (Sq [s] s) (Nil [] 0))))))' \
    '(defn main [] (-> i64) (checkpoint 41 (Pt :x 1 :y 2)))' > "$T/dbgv.coil"
  local variant label flags out
  for variant in "native by default|--backend native" "LLVM -g|--backend llvm -g -O0"; do
    label=${variant%%|*}; flags=${variant#*|}
    # shellcheck disable=SC2086
    "$COIL" build "$T/dbgv.coil" $flags -o "$T/dbgv" >/dev/null 2>&1
    out=$(timeout -k 5 60 "$lldb" -b "$T/dbgv" -o "breakpoint set --file dbgv.coil --line 8" -o run \
          -o "frame variable" -o "p *pt" -o kill 2>&1)
    case "$out" in
      *"dbgv.coil:8"*"value = 41"*"sum = 42"*"twice = 84"*"tag = dbgv.Sq"*"s = 7"*"x = 1"*)
        ok "debug info ($label): a line breakpoint, parameters, locals, a sum and a struct" ;;
      *) bad "debug info ($label): a line breakpoint, parameters, locals, a sum and a struct" "$(tail -12 <<<"$out")" ;;
    esac
    pkill -f "$T/dbgv" 2>/dev/null
    rm -rf "$T/dbgv" "$T/dbgv.dSYM"
  done
  # A variable declared after a fused aggregate snapshot (iterating an array
  # literal copies it through a temporary the backend removes, which renumbers
  # the stack slots behind it) is still found in its own slot.
  printf '%s\n' '(module dbgs)' \
    '(defstruct Stage [(name String) (wall i64) (cpu i64)])' \
    '(defn stage-begin :inline (Never) [(name String) (n i64)] (-> Stage)' \
    '  (Stage :name name :wall (+ n 41) :cpu (+ n 51)))' \
    '(defn checkpoint :inline (Never) [(n i64)] (-> i64)' \
    '  (let [(mut sum) 0]' \
    '    (for [v [(: 1 i64) 2 3]] (set! sum (+ sum v)))' \
    '    (let [stage (stage-begin "release" n)]' \
    '      (set! sum (+ sum (.wall stage)))' \
    '      (- (+ sum (.cpu stage)) 100))))' \
    '(defn main [] (-> i64) (checkpoint 1))' > "$T/dbgs.coil"
  "$COIL" build "$T/dbgs.coil" --backend native -o "$T/dbgs" >/dev/null 2>&1
  out=$(timeout -k 5 60 "$lldb" -b "$T/dbgs" -o "breakpoint set --file dbgs.coil --line 10" -o run \
        -o "frame variable stage.wall stage.cpu sum" -o kill 2>&1)
  case "$out" in
    *"stage.wall = 42"*"stage.cpu = 52"*"sum = 48"*) ok "debug info (native): a local declared after a fused snapshot" ;;
    *) bad "debug info (native): a local declared after a fused snapshot" "$(tail -6 <<<"$out")" ;;
  esac
  pkill -f "$T/dbgs" 2>/dev/null
  rm -rf "$T/dbgs" "$T/dbgs.dSYM"
  "$COIL" build "$T/dbgv.coil" --backend native -g0 -o "$T/dbgv" >/dev/null 2>&1
  [ ! -d "$T/dbgv.dSYM" ] && ok "-g0 turns the default debug info off" || bad "-g0 turns the default debug info off" "$T/dbgv.dSYM exists"
}

# ---------------------------------------------------------------------------
section_sanitizers() {
  cat > "$T/asan.coil" <<'EOF'
(module asan-uaf)
(import "coil.alloc" :use *)
(defn main [] (-> i64)
  (let [a (malloc-allocator)
        p (unwrap-ptr [i8] (create [i8] a))]
    (destroy [i8] a p)
    (store! p (cast i8 7))
    0))
EOF
  if build "$T/asan.coil" "$T/asan" --sanitize=address -O0; then
    expect_crash_or_fail 'AddressSanitizer: heap-use-after-free' "--sanitize=address reports a use-after-free" "$T/asan"
  fi
  # An owner taken by value arrives in ABI slots and is stored to the stack. ASan's
  # pass reorders stores of arguments; a function with other aggregate temporaries
  # must still see the value it was passed. A sanitized build also verifies the
  # module: a C-convention pointer to a function that takes a struct by value and
  # returns one with no fields is a function that returns nothing.
  cat > "$T/asan-owner-arg.coil" <<'EOF'
(module asan-owner-arg)
(import "coil.alloc" :as alloc)
(import "coil.cc" :as cc)
(defstruct Held [(at (ptr i64))])
(impl Drop Held (drop [(self (mut Held))] (-> void) 0))
(defstruct Pair [(a i64) (b i64)])
(defstruct Empty [])
(defn add-then-empty [(to (ptr i64)) (by Pair)] (-> Empty)
  (store! to (+ (load to) (.a by) (.b by)))
  (Empty))
(defn keep! [T] [(slot (ptr T)) (value T)] (-> void)
  (when false (alloc/free (alloc/malloc-allocator) (slice::new [T] slot 1)))
  (store! slot value)
  0)
(defn main [] (-> i64)
  (let [a (alloc/malloc-allocator)
        n (alloc/unwrap-ptr [i64] (alloc/create [i64] a))
        slot (alloc/unwrap-ptr [Held] (alloc/create [Held] a))
        add (: (fnptr-of add-then-empty) (fnptr (cc/NativeCc::C) [(ptr i64) Pair] Empty))]
    (store! n 38)
    (let [nothing (add n (Pair :a 1 :b 2))] 0)
    (keep! slot (Held :at n))
    (println "{}" (+ 1 (load (load (field slot at)))))
    0))
EOF
  if build "$T/asan-owner-arg.coil" "$T/asan-owner-arg" --sanitize=address -O0; then
    expect_out "42" "--sanitize=address keeps an owner passed by value" "$T/asan-owner-arg"
  fi
  # An arena tells ASan what it hands out and takes back (`asan-poison!`): a write past a
  # block, a read after a rewind to a mark, a read after a recycle. Each argument
  # count picks one.
  cat > "$T/asan-arena.coil" <<'EOF'
(module asan-arena)
(import "coil.primitive" :as primitive)
(import "coil.alloc" :use *)
(import "coil.scratch" :as scratch)
(defn one [(a (dyn Allocator))] (-> (ptr i64))
  (unwrap-ptr [i64] (create [i64] a)))
(defn main [(argc i32) (argv (ptr (ptr i8)))] (-> i64)
  (let [arena (primitive/alloc-stack scratch/ScratchArena)]
    (scratch/ScratchArena::init arena (malloc-allocator))
    (let [a (scratch/ScratchArena::allocator arena)
          kept (one a)
          mark (scratch/ScratchArena::mark arena)
          p (one a)]
      (store! kept 1)
      (store! p 41)
      (cond (= argc (: 1 i32))
              (do (store! (cast (ptr i64) (primitive/index (cast (ptr i8) p) 8)) 99) 0)
            (= argc (: 2 i32))
              (do (scratch/ScratchArena::reset-to! arena mark) (store! (one a) 7) (load p))
            :else
              (do (scratch/ScratchArena::recycle! arena) (store! (one a) 7) (load p))))))
EOF
  if build "$T/asan-arena.coil" "$T/asan-arena" --sanitize=address -O0; then
    expect_crash_or_fail 'AddressSanitizer: use-after-poison' "--sanitize=address reports a write past an arena block" "$T/asan-arena"
    expect_crash_or_fail 'AddressSanitizer: use-after-poison' "--sanitize=address reports a read after an arena rewind" "$T/asan-arena" rewind
    expect_crash_or_fail 'AddressSanitizer: heap-use-after-free' "--sanitize=address reports a read after an arena recycle" "$T/asan-arena" rewind recycle
  fi
  cat > "$T/tsan.coil" <<'EOF'
(module tsan-race)
(import "coil.primitive" :as primitive)
(import "coil.thread" :use *)
(defn worker [(arg (ptr i8))] (-> (ptr i8))
  (let [p (cast (ptr i64) arg)]
    (store! p (primitive/iadd (load p) 1)))
  (cast (ptr i8) 0))
(defn main [] (-> i64)
  (let [(mut counter) 0
        threads (primitive/alloc-stack (array Thread 2))]
    (Thread::spawn (index threads 0) (fnptr-of worker) (cast (ptr i8) (mut counter)))
    (Thread::spawn (index threads 1) (fnptr-of worker) (cast (ptr i8) (mut counter)))
    (join (index threads 0))
    (join (index threads 1))
    0))
EOF
  if build "$T/tsan.coil" "$T/tsan" --sanitize=thread -O1; then
    TSAN_OPTIONS=halt_on_error=1 expect_crash_or_fail 'ThreadSanitizer: data race' "--sanitize=thread reports a data race" "$T/tsan"
  fi
  cat > "$T/ubsan.coil" <<'EOF'
(module ubsan-overflow)
(import "coil.hashmap" :as map)
(defstruct Point [(x i64) (y i64)])
(derive Hash Point)
(defsum Token (End) (Lit [(v i64)]))
(derive Hash Token)
(defn main [(argc i32) (argv (ptr (ptr i8)))] (-> i64)
  (if (= argc 1)
      (do (println "{} {} {} {} {} {}"
                   (hash "a") (hash (String::sub "0123456789abcdef" 1 14))
                   (hash (cast (slice u8) "abc")) (map/key-hash 42)
                   (hash (Point :x 3 :y 4)) (hash (Lit 42)))
          (println "{} {}" (: -9223372036854775808 i64)
                           (: -170141183460469231731687303715884105728 i128))
          0)
      (coil.primitive/iadd 9223372036854775807 (cast i64 argc))))
EOF
  # coil.integer's operations wrap on purpose and say whether they did.
  cat > "$T/ubsan-wrap.coil" <<'EOF'
(module ubsan-wrap)
(import "coil.integer" :use [overflowing-add overflowing-sub overflowing-mul])
(defn main [] (-> i64)
  (let [top (: 9223372036854775807 i64)
        low (: -9223372036854775808 i64)
        a (overflowing-add top 1)
        s (overflowing-sub low 1)
        m (overflowing-mul top 2)
        b (overflowing-add (: 127 i8) (: 1 i8))]
    (println "{} {}, {} {}, {} {}, {} {}"
             (.value a) (.overflow a) (.value s) (.overflow s)
             (.value m) (.overflow m) (.value b) (.overflow b))
    0))
EOF
  if build "$T/ubsan-wrap.coil" "$T/ubsan-wrap" --sanitize=undefined -O1; then
    expect_rc_out 0 '^-9223372036854775808 true, 9223372036854775807 true, -2 true, -128 true$' \
      "--sanitize=undefined lets the overflowing operations wrap" "$T/ubsan-wrap"
  fi
  if build "$T/ubsan.coil" "$T/ubsan" --sanitize=undefined -O1; then
    # Only the byte-slice hash is part of a persistent format.
    expect_rc_out 0 '^(-?[0-9]+ ){2}-1792535898324117685( -?[0-9]+){3}$' \
      "--sanitize=undefined permits modular arithmetic in standard and derived hashes" "$T/ubsan"
    expect_rc_out 0 '^-9223372036854775808 -170141183460469231731687303715884105728$' \
      "--sanitize=undefined formats minimum signed integers" "$T/ubsan"
    expect_crash_or_fail 'undefined behavior: signed integer overflow' "--sanitize=undefined reports a signed overflow" "$T/ubsan" overflow
  fi
  expect_rc_out 1 'requires the LLVM backend' "a sanitizer with --backend native is rejected" \
    "$COIL" build "$T/seven.coil" -o "$T/san-arm64" --sanitize=address --backend native
}
# expect_crash_or_fail <regex> <name> <cmd...>   a nonzero exit whose output matches
expect_crash_or_fail() {
  local want=$1 name=$2; shift 2
  local out rc
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" != 0 ] && grep -qE -- "$want" <<<"$out"; then ok "$name"
  else bad "$name" "want a nonzero exit and /$want/, got exit $rc: $(head -20 <<<"$out")"; fi
}

# ---------------------------------------------------------------------------
section_safety_traps() {
  # tests/cli/safety_checks.coil trips one check per argument; with none it runs
  # the operations that must not trap. Each trap names the check and its location.
  local sc=tests/cli/safety_checks.coil
  build "$sc" "$T/safety" --use coil.safety || return
  local out
  out=$("$T/safety" 2>&1)
  local want
  for want in "in range: 42 255 3" "wrapping: -9223372036854775808 44" "unchecked: -9223372036854775808" \
              "literal bits: 18446744073709551615 255" \
              "pointers: 14" "undefined: -6148914691236517206" "niche: 6" "bits: 90"; do
    case "$out" in *"$want"*) ok "safety: no trap — $want" ;; *) bad "safety: no trap — $want" "$out" ;; esac
  done
  # Each case names the source text that traps; @ stands for the line holding it, so
  # the fixture can be reformatted or edited without touching this table.
  local case_name regex expression found
  while IFS='|' read -r case_name regex expression; do
    if [ -n "$expression" ]; then
      found=$(grep -nF -- "$expression" "$sc")
      case "$found" in
        ""|*$'\n'*)
          bad "safety: $case_name names one line of the fixture" "'$expression' matched: $found"
          continue ;;
      esac
      regex=${regex/@/${found%%:*}}
    fi
    expect_crash "$regex" "safety: $case_name traps and says where" "$T/safety" "$case_name"
  done <<'CASES'
index|index out of bounds: index 4, len 3.*safety_checks.coil:@:|(get xs (+ n 3))
add|integer overflow.*safety_checks.coil:@:|(+ big n)
sub|integer overflow.*safety_checks.coil:@:|(- (- 0 big) (+ n 1))
mul|integer overflow.*safety_checks.coil:@:|(* big (+ n 2))
neg|integer overflow.*safety_checks.coil:@:|(- (- (- 0 big) n))
div|division by zero.*safety_checks.coil:@:|(/ 7 (- n 1))
min-div|integer overflow.*safety_checks.coil:@:|(/ (- (- 0 big) 1) (- 0 n))
shift|shift amount is greater than the type size.*safety_checks.coil:@:|(<< 1 (+ n 64))
narrow|integer cast truncated bits.*safety_checks.coil:@:|(cast u8 (+ n 300))
unsigned|cast negative value to unsigned integer.*safety_checks.coil:@:|(cast u64 (- 0 n))
float|integer part of floating point value out of bounds.*safety_checks.coil:@:|(* (cast f64 big) 4.0)
slice-get|index out of bounds: index 6, len 3.*safety_checks.coil:@:|(get xs (+ n 5))
subslice|start index 3 is larger than end index 2.*safety_checks.coil:@:|(subslice xs 3 (+ n 1))
generic|integer overflow.*safety_checks.coil:@:|(+ x y)
null-next|null pointer dereference.*safety_checks.coil:@:|(.v (.next lp))
null-volatile|null pointer dereference.*safety_checks.coil:@:|(primitive/volatile-load i64 none)
bad-tag|invalid variant tag: 9, the type has 3 variants.*safety_checks.coil:@:|(match (load (cast (ptr Shape) (mut words)))
bad-bool|invalid boolean value.*safety_checks.coil:@:|(if (load (cast (ptr bool) (mut flag))) 1 0)
ptr-index|pointer arithmetic overflow.*safety_checks.coil:@:|(primitive/index bp (<< 1 60))
memcpy-null|null pointer dereference.*safety_checks.coil:@:|(memcpy (cast (ptr i8) 0)
unreachable|entered unreachable code.*safety_checks.coil:@:|(unreachable)
stack|diagnosis: stack-overflow guard fault
slice-set|index out of bounds: index 5, len 4.*safety_checks.coil:@:|(set! (mut buf) (+ n 4) 1)
slice-init|index out of bounds: index 6, len 4.*safety_checks.coil:@:|(init! (mut buf) (+ n 5) 1)
slice-at|index out of bounds: index 7, len 4.*safety_checks.coil:@:|(at (mut buf) (+ n 6))
align|misaligned pointer: address [0-9]+ is not a multiple of 8.*safety_checks.coil:@:|(load (cast (ptr i64) (+ base n)))
null-load|null pointer dereference.*safety_checks.coil:@:|(load (cast (ptr i64) (- n 1)))
null-field|null pointer dereference.*safety_checks.coil:@:|(.a (cast (ptr Pair) (- n 1)))
memcpy|memcpy source and destination overlap.*safety_checks.coil:@:|(memcpy p (primitive/index p (+ n 3)) 8)
null-mut|null pointer dereference.*safety_checks.coil:@:|(.b p)
null-in-field|null pointer dereference.*safety_checks.coil:@:|(.b (.to k))
null-set|null pointer dereference.*safety_checks.coil:@:|(set! (.b q) 5)
null-second|null pointer dereference.*safety_checks.coil:@:|b (field r b)
null-nested|null pointer dereference.*safety_checks.coil:@:|(store! (field (field k pair) b) 3)
null-behind|null pointer dereference.*safety_checks.coil:@:|(.b to-p)
null-mut-field|null pointer dereference.*safety_checks.coil:@:|(load (field p b))
null-bits-load|null pointer dereference.*safety_checks.coil:@:|(load (field (cast (ptr Tint) (- n 1)) green))
null-bits-store|null pointer dereference.*safety_checks.coil:@:|(store! (field (cast (ptr Tint) (- n 1)) blue) 7)
null-bits-qualified|null pointer dereference.*safety_checks.coil:@:|(load (primitive/field (cast (ptr Tint) (- n 1)) red))
null-bits-local|null pointer dereference.*safety_checks.coil:@:|(load (field kept blue))
null-bits-kept|null pointer dereference.*safety_checks.coil:@:|(load (field (.to holder) green))
null-bits-nested|null pointer dereference.*safety_checks.coil:@:|(load (field (field (cast (ptr Outer) (- n 1)) tint) red))
nonnull-cast|a null pointer cast to \(nonnull T\).*safety_checks.coil:@:|(load (claim (nonnull i64) (- n 1)))
CASES
  out=$("$T/safety" index 2>&1)
  case "$out" in *"stack trace:"*) ok "safety: a trap prints a stack trace" ;; *) bad "safety: a trap prints a stack trace" "$out" ;; esac
  # A program with a failure handler of its own: each failure is given to it, and the object
  # wants nothing of the C library, in a debug build and an optimized one.
  cat > "$T/host.c" <<'EOF'
#include <stdio.h>
#include <stdlib.h>
long fails(long how, long *p, long n);
_Noreturn void host_failed(const char *s, long used, long a, long b, long line, long tag) {
  printf("%.*s|%ld %ld %ld|%s\n", (int)used, s, a, b, tag, line ? "placed" : "no place");
  exit(7);
}
int main(int argc, char **argv) { long a[3] = {1, 2, 3}; return fails(atol(argv[1]), a, 3); }
EOF
  local flags how
  for flags in "--backend native" "--backend llvm" "--release --safety"; do
    if out=$("$COIL" emit-obj tests/cli/failure_handler.coil -o "$T/handled.o" $flags 2>&1 && cc "$T/host.c" "$T/handled.o" -o "$T/handled" 2>&1); then
      out=$(nm -u "$T/handled.o" | awk '{print $NF}' | sed 's/^_//' | sort -u | tr '\n' ' ')
      [ "$out" = "host_failed " ] && ok "failure handler: nothing else is undefined ($flags)" || bad "failure handler: nothing else is undefined ($flags)" "$out"
      while IFS='|' read -r how want; do
        out=$("$T/handled" "$how" 2>&1)
        [ "$?" = 7 ] && [ "$out" = "$want" ] && ok "failure handler: $want ($flags)" || bad "failure handler: $want ($flags)" "$out"
      done <<'CASES'
0|index out of bounds: index 9, len 3|9 3 42|placed
1|integer overflow|0 0 42|placed
2|no 2 of these|0 0 42|placed
3|assertion failed: (> how n)|0 0 42|placed
4|out of memory: the pool failed to allocate 64 bytes|64 0 42|no place
5|a pattern takes 2 elements, of a sequence of 1|0 0 42|no place
CASES
    else bad "failure handler: builds ($flags)" "$out"; fi
  done
  sed -e '/host-failed :as/d' -e '/^(defstruct Host/,/^(fail\/register-handler!/d' tests/cli/failure_handler.coil > "$T/trapping.coil"
  echo '(fail/register-handler! fail/Trap)' >> "$T/trapping.coil"
  local target
  for target in aarch64-apple-darwin x86_64-unknown-linux-gnu aarch64-unknown-none-elf; do
    if out=$("$COIL" emit-obj "$T/trapping.coil" -o "$T/trapping.o" --target $target --backend llvm 2>&1); then
      out=$(nm "$T/trapping.o")
      case "$out" in
        *" U "*) bad "failure handler: fail/Trap needs nothing ($target)" "$out" ;;
        *fails*) ok "failure handler: fail/Trap needs nothing ($target)" ;;
        *) bad "failure handler: fail/Trap needs nothing ($target)" "no symbols: $out" ;;
      esac
    else bad "failure handler: fail/Trap builds ($target)" "$out"; fi
  done
  # What may not register one. A prebuilt unit's failures are the program's that links it.
  { cat tests/cli/failure_handler.coil; echo '(fail/register-handler! fail/Trap)'; } > "$T/twice.coil"
  expect_rc_out 1 "coil.fail/handle! already has an implementation, registered at .*twice.coil" "failure handler: one program has one" "$COIL" emit-obj "$T/twice.coil" -o "$T/twice.o"
  mkdir -p "$T/handled-app/src" "$T/handled-dep/src"
  printf '[package]\nname = "dep"\nentry = "src/it.coil"\n' > "$T/handled-dep/Coil.toml"
  printf '[package]\nname = "app"\nentry = "src/main.coil"\n[dependencies]\ndep = { path = "../handled-dep" }\n' > "$T/handled-app/Coil.toml"
  printf '(module dep.it)\n(import "coil.fail" :as fail)\n(fail/register-handler! fail/Trap)\n(defn f [] (-> i64) 1)\n' > "$T/handled-dep/src/it.coil"
  printf '(module app.main)\n(import "dep.it" :as it)\n(defn main [] (-> i64) (it/f))\n' > "$T/handled-app/src/main.coil"
  out=$(cd "$T/handled-app" && "$COIL" build 2>&1)
  case "$out" in *"a library does not register an implementation of coil.fail/handle!"*) ok "failure handler: not a library's" ;; *) bad "failure handler: not a library's" "$out" ;; esac
  sed -i.bak 's|"../handled-dep"|"../handled-dep", prebuilt = true|' "$T/handled-app/Coil.toml"
  printf '(module dep.it)\n(defn f [] (-> i64) (panic "in the unit"))\n' > "$T/handled-dep/src/it.coil"
  cat >> "$T/handled-app/src/main.coil" <<'EOF'
(import "coil.fail" :as fail)
(import "coil.cc" :as cc)
(extern quit :as "exit" :cc (cc/NativeCc::C) [i32] (-> never))
(defstruct Own [])
(impl fail/Handler Own
  (failed [(self Own) (what fail/Failure) (where fail/Place)] (-> never)
    (match what (Panic [m] (println "own: {}" m)) (_ (println "another")))
    (quit 9)))
(fail/register-handler! Own)
EOF
  out=$(cd "$T/handled-app" && "$COIL" run 2>&1)
  case "$out" in *"own: in the unit"*) ok "failure handler: a prebuilt unit's failures are its program's" ;; *) bad "failure handler: a prebuilt unit's failures are its program's" "$out" ;; esac
  # A program's own function called `field` gives a pointer, which is checked as any other.
  cat > "$T/own-field.coil" <<'EOF'
(module own-field)
(import "coil.layout" :as layout)
(defstruct Tint :layout (layout/Layout::Bits) :backing u16 [(red :bits u5) (blue :bits u11)])
(defn field [(p (ptr Tint)) (n i64)] (-> (ptr i64)) (claim (ptr i64) (- n 1)))
(defn main [] (-> i64)
  (let [(mut t) (Tint :red 1 :blue 2)
        red 1]
    (load (field (cast (ptr Tint) (mut t)) red))))
EOF
  if build "$T/own-field.coil" "$T/own-field" --use coil.safety; then
    expect_crash "null pointer dereference.*own-field.coil:8:" "safety: a function called field gives a checked pointer" "$T/own-field"
  fi
  # Another module's function of that name is not what a bare `field` here means.
  cat > "$T/fieldnamed.coil" <<'EOF'
(module fieldnamed)
(export field two)
(defn field [(a i64)] (-> i64) (+ a 1))
(defn two [] (-> i64) (field 1))
EOF
  cat > "$T/other-field.coil" <<'EOF'
(module other-field)
(import "coil.layout" :as layout)
(import "fieldnamed" :as fieldnamed)
(defstruct Tint :layout (layout/Layout::Bits) :backing u16 [(red :bits u5) (blue :bits u11)])
(defn main [] (-> i64)
  (let [(mut t) (Tint :red 1 :blue 2)
        p (cast (ptr Tint) (mut t))]
    (store! (field p red) 30)
    (+ (cast i64 (load (field p red))) (fieldnamed/two))))
EOF
  if build "$T/other-field.coil" "$T/other-field" --use coil.safety; then
    "$T/other-field"; found=$?
    [ "$found" = 32 ] && ok "safety: bitfields beside a module with a function called field" ||
      bad "safety: bitfields beside a module with a function called field" "got exit $found"
  fi
  # A collection's index is checked where the call is written, by both.
  cat > "$T/collection.coil" <<'EOF'
(module collection)
(import "coil.alloc" :use [malloc-allocator])
(import "coil.args" :as args)
(import "coil.arraylist" :use *)
(defn main [(argc i32) (argv (ptr (ptr i8)))] (-> i64)
  (args/init! argc argv)
  (let [(mut xs) (ArrayList::new [i64] (malloc-allocator))
        ys [1 2 3]]
    (push! (mut xs) 7)
    (if (= (args/nth 1) "list") (get xs 3) (get ys (+ (len xs) 2)))))
EOF
  local module
  for module in coil.safety coil.safety.operations; do
    build "$T/collection.coil" "$T/collection" --use $module || return
    expect_crash 'index out of bounds: index 3, len 1.*collection.coil:' "--use $module: a list checks its index" "$T/collection" list
    expect_crash 'index out of bounds: index 3, len 3.*collection.coil:10:' "--use $module: an array's index is checked" "$T/collection" array
  done
  # So is what a session is given, once the module is part of it.
  local said
  said=$(printf '(import "coil.safety.operations" :as safety)\n(defn f [(x i64)] (-> i64) (+ x 9223372036854775807))\n(f 1)\n' | "$COIL" repl 2>&1)
  case "$said" in
    *"integer overflow"*"at <jit>:1:28"*) ok "safety: a session's operations are checked" ;;
    *) bad "safety: a session's operations are checked" "$said" ;;
  esac
}

# ---------------------------------------------------------------------------
section_debug_checks() {
  cat > "$T/dbg.coil" <<'EOF'
(module debug-checks)
(import "coil.args" :as args)
(import "coil.alloc" :use *)
(import "coil.arraylist" :use *)
(import "coil.slice" :use *)
(defn exercise [(mode String) (s (slice i64))] (-> i64)
    (cond (= mode "slice") (get s 7)
          (= mode "subslice") (len (subslice s 2 1))
          (= mode "list")
            (let [(mut xs) (ArrayList::new [i64] (malloc-allocator))]
              (push! (mut xs) 7)
              (get xs 3))
          :else 0))
(defn main [(argc i32) (argv (ptr (ptr i8)))] (-> i64)
  (args/init! argc argv)
  (exercise (args/nth 1) [10 20 30]))
EOF
  # The library's own guards, which the checks of a debug build would come before.
  build "$T/dbg.coil" "$T/dbg-on" --debug-checks --no-safety || return
  expect_crash 'slice index out of bounds in get' "--debug-checks catches a slice index out of bounds" "$T/dbg-on" slice
  expect_crash 'subslice out of range or lo>hi' "--debug-checks rejects a subslice with lo > hi" "$T/dbg-on" subslice
  expect_crash 'ArrayList index out of bounds in get' "--debug-checks catches an ArrayList index out of bounds" "$T/dbg-on" list
  # An indirect call into code no loaded image owns -- what a JIT hands out --
  # passes the call-target check: it is non-null and aligned, and executable.
  local jit_body=""
  if [ "$HOST_OS-$HOST_ARCH" = Darwin-arm64 ]; then
    jit_body='(extern pthread_jit_write_protect_np :cc (cc/NativeCc::C) [i32] (-> void))
(extern sys_icache_invalidate :cc (cc/NativeCc::C) [(ptr u8) u64] (-> void))
(defn make-code [] (-> (ptr u8))
  (let [code (mmap (cast (ptr u8) 0) 16384 7 6146 -1 0)
        words (cast (ptr u32) code)]
    (pthread_jit_write_protect_np 0)
    (store! words (cast u32 1384121664))
    (store! (index words 1) (cast u32 3596551104))
    (pthread_jit_write_protect_np 1)
    (sys_icache_invalidate code 8)
    code))'
  elif [ "$HOST_OS-$HOST_ARCH" = Linux-x86_64 ]; then
    jit_body='(defn make-code [] (-> (ptr u8))
  (let [code (mmap (cast (ptr u8) 0) 4096 7 34 -1 0)]
    (for [i (range 0 6)] (store! (index code i) (get [(cast u8 184) (cast u8 42) (cast u8 0) (cast u8 0) (cast u8 0) (cast u8 195)] i)))
    code))'
  fi
  if [ -n "$jit_body" ]; then
    printf '%s\n' '(module jit-target)' '(import "coil.cc" :as cc)' \
      '(extern mmap :cc (cc/NativeCc::C) [(ptr u8) u64 i32 i32 i32 i64] (-> (ptr u8)))' "$jit_body" \
      '(defn main [] (-> i64) (call-ptr (cast (fnptr (cc/NativeCc::C) [] i64) (make-code))))' > "$T/jit-target.coil"
    build "$T/jit-target.coil" "$T/jit-target" --debug-checks \
      && expect_rc 42 "--debug-checks calls into executable memory no loaded image owns" "$T/jit-target"
  fi
  # A deep copy that re-enters a pointer it is copying stops under --debug-checks.
  cat > "$T/ring.coil" <<'EOF'
(module ring)
(import "coil.alloc" :use *)
(import "coil.persist" :use *)
(defsum Ring (End) (Link [(next (ptr Ring))]))
(derive Persist Ring)
(defn main [] (-> i64)
  (let [a (malloc-allocator)
        r (box! a Ring (End))]
    (store! r (Link r))
    (match (load (deep-copy r a)) (Link [_] 0) (End [] 1))))
EOF
  build "$T/ring.coil" "$T/ring" --debug-checks \
    && expect_crash 'deep-copy: a pointer reaches itself' "--debug-checks stops a deep copy at a cycle" "$T/ring"
  # Off, the checks are not compiled in: the subslice keeps its (wrong) length.
  if build "$T/dbg.coil" "$T/dbg-off" --no-safety; then
    "$T/dbg-off" subslice >/dev/null 2>&1
    [ $? = 255 ] && ok "without --debug-checks no check is emitted (subslice length -1)" \
                 || bad "without --debug-checks no check is emitted" "want exit 255"
  fi
  # The stack-return and allocator lints warn under --debug-checks and are not
  # loaded without it. The allocator lint finds a Region whose parent allocator is
  # another Region's, by the declarations Region::new and `allocator` resolve to.
  cat > "$T/dangle.coil" <<'EOF'
(module dangle)
(import "coil.region" :as region)
(import "coil.alloc" :use [malloc-allocator])
(defn dangling [] (-> (ptr i64))
  (let [x (coil.primitive/alloc-stack i64)] (store! x 42) x))
(defn nested [] (-> i64)
  (match (region/Region::new (malloc-allocator))
    (None [] 1)
    (Some [outer]
      (match (region/Region::new (allocator outer))
        (None [] 0)
        (Some [inner] (close! inner) 0))
      (close! outer)
      0)))
(defn main [] (-> i64) (+ (load (dangling)) (nested)))
EOF
  local out rc
  out=$("$COIL" build "$T/dangle.coil" -o "$T/dangle-on" --debug-checks 2>&1); rc=$?
  case "$rc:$out" in
    0:*"returns a pointer to a stack local"*) ok "--debug-checks warns on returning a pointer to a stack local" ;;
    *) bad "--debug-checks warns on returning a pointer to a stack local" "exit $rc: $out" ;;
  esac
  case "$rc:$out" in
    0:*"Region is backed by another Region allocator"*"dangle.coil:10:34"*) ok "--debug-checks warns on a region whose parent is a region" ;;
    *) bad "--debug-checks warns on a region whose parent is a region" "exit $rc: $out" ;;
  esac
  out=$("$COIL" build "$T/dangle.coil" -o "$T/dangle-off" 2>&1); rc=$?
  if [ "$rc" = 0 ] && [ -x "$T/dangle-off" ]; then
    case "$out" in *"stack local"*) bad "the stack-return lint is off by default" "$out" ;;
      *) ok "the stack-return lint is off by default" ;; esac
  else
    bad "the stack-return lint is off by default" "the plain build failed: $out"
  fi
}

# ---------------------------------------------------------------------------
section_debug_allocator() {
  cat > "$T/dalloc.coil" <<'EOF'
(module debug-allocator-modes)
(import "coil.args" :as args)
(import "coil.alloc" :use *)
(import "coil.debug-allocator" :use *)
(defn main [(argc i32) (argv (ptr (ptr i8)))] (-> i64)
  (args/init! argc argv)
  (let [mode (args/nth 1)
        debug (DebugAllocator::new (malloc-allocator))
        a (view debug)
        p (unwrap-ptr [i64] (create [i64] a))]
    (store! p 1234)
    (cond (= mode "double-free") (do (destroy [i64] a p) (destroy [i64] a p) 0)
          (= mode "use-after-free") (do (destroy [i64] a p) (& (load p) 255))
          :else (deinit! debug))))
EOF
  build "$T/dalloc.coil" "$T/dalloc" --debug-checks || return
  expect_crash 'double free in debug-allocator' "the debug allocator stops a double free" "$T/dalloc" double-free
  expect_rc 222 "a use after free reads the 0xDE poison" "$T/dalloc" use-after-free
  expect_rc_out 1 'leaked 8 byte.*allocated at:' "deinit reports a leak, where it was allocated, and the count" \
    bash -c '"$1" leak 2>&1 | tr "\n" " "; exit "${PIPESTATUS[0]}"' _ "$T/dalloc"
}

# ---------------------------------------------------------------------------
section_crash() {
  cat > "$T/crash.coil" <<'EOF'
(module crash-report)
(import "coil.crash" :as crash)
(extern raise :cc (coil.cc.NativeCc::C) [i32] (-> i32))
(defn main [] (-> i64)
  (crash/install!)
  (crash/event! "before deliberate abort")
  (raise 6)
  0)
EOF
  build "$T/crash.coil" "$T/crash" || return
  local out rc
  out=$("$T/crash" 2>&1); rc=$?
  [ "$rc" = 134 ] && ok "the crash handler keeps the SIGABRT exit status" || bad "crash: SIGABRT exit status" "exit $rc: $out"
  case "$out" in
    *"coil crash: signal="*"before deliberate abort"*"stack trace:"*) ok "the crash report names the signal, recent events and the stack" ;;
    *) bad "the crash report names the signal, recent events and the stack" "$out" ;;
  esac
  COIL_CRASH_REPORT="$T/crash-report.txt" "$T/crash" >/dev/null 2>&1
  local report
  report=$(cat "$T/crash-report.txt" 2>/dev/null)
  case "$report" in
    *"before deliberate abort"*) ok "COIL_CRASH_REPORT writes the report to a file" ;;
    *) bad "COIL_CRASH_REPORT writes the report to a file" "${report:-no file}" ;;
  esac

  # A panic reports its message, where it was written and a stack trace, then aborts.
  cat > "$T/panic.coil" <<'EOF'
(module panic-report)
(defsum Light (Red) (Green))

(defn step [(l Light) (blocked bool)] (-> Light)
  (match l
    (Red [] (if blocked (unreachable) (Green)))
    (Green [] (if blocked (unreachable "green while {}" "blocked") (Red)))))

(defn parse-digit [(c u8)] (-> i64)
  (if (and (>= c #\0) (<= c #\9))
      (- (cast i64 c) #\0)
      (panic "not a digit: {} at {}" c 7)))

(defn main [(argc i32)] (-> i64)
  (println "{}" (parse-digit #\4))
  (cond (= argc 1) (parse-digit #\x)
        (= argc 2) (do (step (Red) true) 0)
        :else (do (step (Green) true) 0)))
EOF
  build "$T/panic.coil" "$T/panic" || return
  local args want stdout
  while IFS='|' read -r args want; do
    stdout=$("$T/panic" $args 2>/dev/null)
    out=$("$T/panic" $args 2>&1 >/dev/null); rc=$?
    if [ "$rc" = 134 ] && [ "$stdout" = 4 ] && grep -qE -- "$want" <<<"$(tr '\n' ' ' <<<"$out")" \
       && grep -q 'stack trace:' <<<"$out"; then
      ok "panic report: ${want%%  *}"
    else
      bad "panic report: $want" "exit $rc, stdout [$stdout], stderr: $out"
    fi
  done <<'EOF'
|^panic: not a digit: 120 at 7   at .*panic.coil:12:7
a|^panic: entered unreachable code   at .*panic.coil:6:25
a b|^panic: entered unreachable code: green while blocked   at .*panic.coil:7:27
EOF
}

# ---------------------------------------------------------------------------
section_test_runner() {
  cat > "$T/suite.coil" <<'EOF'
(module suite)
(deftest passes (assert-eq (* 6 7) 42))
(deftest fails (assert-eq (+ 1 1) 3))
(deftest crashes (do (coil.primitive/store! (cast (ptr i64) 0) 1) (assert true)))
(deftest tail (assert (> 5 0)))
EOF
  local out rc
  out=$("$COIL" test "$T/suite.coil" 2>&1); rc=$?
  [ "$rc" = 1 ] && ok "a suite with a failing test exits 1" || bad "a suite with a failing test exits 1" "exit $rc: $out"
  case "$out" in *"running 4 tests"*) ok "the runner discovers every deftest" ;; *) bad "the runner discovers every deftest" "$out" ;; esac
  case "$out" in *"test tail ... ok"*) ok "a crashing test does not stop the others (one process per test)" ;;
    *) bad "a crashing test does not stop the others" "$out" ;; esac
  case "$out" in *"2 passed; 2 failed"*) ok "the summary counts passes and failures" ;; *) bad "the summary counts" "$out" ;; esac
  case "$out" in *"(+ 1 1)"*"suite.coil:3"*) ok "a failed assert-eq names its expression and line" ;;
    *) bad "a failed assert-eq names its expression and line" "$out" ;; esac
  case "$out" in *"left: 2"*"right: 3"*) ok "a failed assert-eq says both values" ;;
    *) bad "a failed assert-eq says both values" "$out" ;; esac

  cat > "$T/green.coil" <<'EOF'
(module green)
(deftest alpha (assert-eq (* 3 3) 9))
(deftest beta (assert (> 7 0)))
EOF
  expect_rc_out 0 '1 passed; 0 failed' "--filter=NAME selects by name, before or after the file" \
    "$COIL" test --filter=alp "$T/green.coil"
  out=$("$COIL" test "$T/green.coil" --list 2>&1 | sed '/^ld: warning:/d')
  [ "$out" = "$(printf 'alpha\nbeta')" ] && ok "--list prints the tests and runs nothing" || bad "--list prints the tests" "$out"
  expect_rc_out 1 '0 tests matched' "a filter that matches nothing is not green" "$COIL" test "$T/green.coil" --filter nope
  expect_rc 2 "--filter without a value is a usage error" "$COIL" test "$T/green.coil" --filter
  expect_rc_out 1 'defines 2 test\(s\) and no .main.' "running a test file says it has tests, not a link error" \
    "$COIL" run "$T/green.coil"

  # A test project: tests/*_test.coil, an imported module that defines its own main.
  mkdir -p "$T/proj/src" "$T/proj/tests"
  printf '[package]\nname = "tproj"\nentry = "src/main.coil"\n' > "$T/proj/Coil.toml"
  printf '(module tproj.lib)\n(defn helper [] (-> i64) 7)\n' > "$T/proj/src/lib.coil"
  printf '(module tproj.main)\n(import "tproj.lib" :as lib)\n(defn main [] (-> i64) (println "APP MAIN") (lib/helper))\n' > "$T/proj/src/main.coil"
  printf '(module tproj.lib-test)\n(import "tproj.lib" :as lib)\n(import "tproj.main" :as app)\n(deftest helper-works (assert-eq (lib/helper) 7))\n' > "$T/proj/tests/lib_test.coil"
  # A test file that is also a program (its own main, which a test calls), and
  # a test file with no (module …) in a subdirectory: both run in the harness.
  mkdir -p "$T/proj/tests/sub"
  printf '(module tproj.mixed-test)\n(defn main [] (-> i64) (println "OWN MAIN") 3)\n(deftest calls-own-main (assert-eq (main) 3))\n' > "$T/proj/tests/mixed_test.coil"
  printf '(deftest headerless (assert-eq 1 1))\n' > "$T/proj/tests/sub/plain_test.coil"
  out=$("$COIL" test "$T/proj/tests/mixed_test.coil" 2>&1); rc=$?
  case "$rc:$out" in
    0:*"1 passed; 0 failed"*) ok "coil test of a file with its own main runs its tests" ;;
    *) bad "coil test of a file with its own main runs its tests" "exit $rc: $out" ;;
  esac
  out=$(cd "$T/proj" && "$COIL" test 2>&1); rc=$?
  if [ "$rc" = 0 ]; then
    case "$out" in
      *"APP MAIN"*) bad "coil test in a project runs the tests, not the app's main" "$out" ;;
      *"3 passed; 0 failed"*) ok "coil test in a project runs the tests, not the app's main" ;;
      *) bad "coil test in a project runs the tests" "$out" ;;
    esac
  else
    bad "coil test in a project runs the tests" "exit $rc: $out"
  fi
  # A name selects test files by path, whether or not a directory has that name.
  mkdir -p "$T/proj/lib"
  out=$(cd "$T/proj" && "$COIL" test lib 2>&1); rc=$?
  case "$rc:$out" in
    0:*"1 passed; 0 failed"*) ok "coil test NAME selects test files though a directory has the name" ;;
    *) bad "coil test NAME selects test files though a directory has the name" "exit $rc: $out" ;;
  esac
  out=$(cd "$T/proj" && "$COIL" test lib --list 2>&1); rc=$?
  [ "$rc:$out" = "0:tests/lib_test.coil" ] && ok "coil test NAME --list lists the files NAME selects" \
    || bad "coil test NAME --list lists the files NAME selects" "exit $rc: $out"
  expect_rc_out 1 "no test file path contains 'nowhere'" "coil test NAME --list says when no file matches" \
    sh -c 'cd "$1" && "$2" test nowhere --list' _ "$T/proj" "$COIL"
  # Two test files that declare one module: the second's tests were dropped.
  mkdir -p "$T/dupmod/tests"
  printf '[package]\nname = "dupmod"\n' > "$T/dupmod/Coil.toml"
  printf '(module dupmod.shared)\n(deftest first-one (assert-eq 1 1))\n' > "$T/dupmod/tests/first_test.coil"
  printf '(module dupmod.shared)\n(deftest second-one (assert-eq 2 2))\n' > "$T/dupmod/tests/second_test.coil"
  out=$(cd "$T/dupmod" && "$COIL" test 2>&1); rc=$?
  case "$rc:$out" in
    0:*) bad "coil test refuses two test files that declare one module" "exit 0: $out" ;;
    *first_test.coil*second_test.coil*"both declare (module dupmod.shared)"*)
      ok "coil test refuses two test files that declare one module" ;;
    *) bad "coil test refuses two test files that declare one module" "exit $rc: $out" ;;
  esac

  printf '(module eprint)\n(defn main [] (-> i64) (eprintln "err {}" 1) (println "out {}" 2) 0)\n' > "$T/eprint.coil"
  build "$T/eprint.coil" "$T/eprint" || return
  local o e
  o=$("$T/eprint" 2>/dev/null); e=$("$T/eprint" 2>&1 >/dev/null)
  [ "$o" = "out 2" ] && [ "$e" = "err 1" ] && ok "eprintln writes to stderr and println to stdout" \
    || bad "eprintln writes to stderr and println to stdout" "stdout=[$o] stderr=[$e]"
}

# ---------------------------------------------------------------------------
section_fuzz() {
  mkdir -p "$T/fuzz"
  cat > "$T/fuzz/planted_test.coil" <<'EOF'
(module planted)
(import "coil.prop" :use *)

; The planted bug: a "clamp" that forgets the upper bound above 1000.
(defn clamp [(x i64)] (-> i64)
  (cond (< x 0) 0 (> x 1000) x :else x))

(defprop clamp-stays-below-limit [(x i64)]
  (<= (clamp x) 1000))
EOF
  local out rc
  out=$(cd "$T/fuzz" && timeout 120 "$COIL" fuzz planted_test.coil --seed 7 -n 200 --status-every 0 2>&1); rc=$?
  [ "$rc" != 0 ] && ok "coil fuzz fails on a planted bug" || bad "coil fuzz fails on a planted bug" "exit $rc: $out"
  case "$out" in *"FAILED while fuzzing"*"x = 1001"*) ok "the counterexample is shrunk to the boundary (x = 1001)" ;;
    *) bad "the counterexample is shrunk to the boundary (x = 1001)" "$(tail -30 <<<"$out")" ;; esac
  out=$(cd "$T/fuzz" && "$COIL" test planted_test.coil 2>&1); rc=$?
  if [ "$rc" != 0 ]; then
    case "$out" in *"replaying the saved counterexample"*"x = 1001"*) ok "coil test replays the saved finding" ;;
      *) bad "coil test replays the saved finding" "$out" ;; esac
  else
    bad "coil test replays the saved finding" "coil test passed: $out"
  fi
}

run_section() {
  case "$1" in
    run) section_run ;;
    repl) section_repl ;;
    usage) section_usage ;;
    reference) section_reference ;;
    new-project) section_new_project ;;
    check) section_check ;;
    fmt) section_fmt ;;
    lint) section_lint ;;
    objects) section_objects ;;
    native) section_native ;;
    cir-ownership) section_cir_ownership ;;
    cir-copies) section_cir_copies ;;
    cross) section_cross ;;
    cimport) section_cimport ;;
    cexport) section_cexport ;;
    debuginfo) section_debuginfo ;;
    sanitizers) section_sanitizers ;;
    safety-traps) section_safety_traps ;;
    debug-checks) section_debug_checks ;;
    debug-allocator) section_debug_allocator ;;
    crash) section_crash ;;
    test-runner) section_test_runner ;;
    fuzz) section_fuzz ;;
    *) echo "cli.sh: unknown section '$1'"; echo "sections:" $SECTIONS; exit 2 ;;
  esac
}

if [ "$SECTION" = all ]; then
  for s in $SECTIONS; do echo "== $s"; run_section "$s"; done
else
  echo "== $SECTION"
  run_section "$SECTION"
fi
echo "cli $SECTION: $PASSED passed$([ "$FAIL" = 0 ] || echo ", FAILED")"
exit $FAIL
