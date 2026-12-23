#!/usr/bin/env bash
# FAST: metaprograms end to end. Fixtures live in tests/meta/.
#
#   * `coil run` on a Code -> Code program: a transform file as the program over
#     stdin, two Code parameters read from two files, a generator whose output
#     compiles, a semantic checker whose error is located in the loaded file, the
#     declaration records of method calls on generic and plain types, the
#     dependency facts of a function and of a type and a field, and the
#     diagnostics for a wrong input count or a target that does not exist;
#   * hygiene in both directions: identifiers that must connect (a quoted name,
#     by its spelling, a shared fresh identifier, an alias-qualified template
#     name, a semantic transform's own binder, the trait a `derive` names, a
#     reflected type) and ones that must not (two template captures reported in
#     one run, a module's own trait named
#     like core's, a reflected type of a module not imported),
#     plus a checker suggestion whose replacement must not capture once it is
#     flattened into source text;
#   * staged metacompilation: a staged entry whose native result resumes into a
#     second increment, none of which reaches the runtime binary;
#   * transforms and checkers: macros inside macro bodies, a transform that adds
#     a definition running beside the identity transform (and checks the model
#     status and check errors it reads before and after), the same code run at
#     compile time and at run time, a checker keyed on binding identity, a transform's
#     reports over several rounds and over a program that does not check, and
#     the drops ownership elaboration inserts (`code-drops-in`);
#   * lint --fix against a concurrent editor: a checker that edits its target
#     mid-analysis, whose edit must survive the run.
#
# Usage: scripts/tests/fast/meta.sh        (compiler from $COIL, else `coil`)
set -uo pipefail
. "$(dirname "$0")/../../compiler/clear-project-config.sh"
cd "$(dirname "$0")/../../.."
COIL=${COIL:-$(command -v coil)}
[ -x "$COIL" ] || { echo "FAIL meta: no compiler (set COIL)"; exit 2; }
WORK=$(mktemp -d "${COIL_TEST_SCRATCH:-${TMPDIR:-/tmp}}/meta.XXXXXX") || exit 2
trap 'rm -rf "$WORK"' EXIT
M=tests/meta
fail=0

ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; printf '%s\n' "$2" | head -40 | sed 's/^/     /'; fail=1; }
with_stdin() { local input=$1; shift; printf '%s\n' "$input" | "$@"; }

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

# expect_stdout NAME WANT CMD...: CMD exits 0 and prints exactly WANT on stdout.
expect_stdout() {
  local name=$1 want=$2; shift 2
  local out rc
  out=$("$@" 2>"$WORK/stderr"); rc=$?
  if [ "$rc" != 0 ]; then bad "$name" "exit $rc: $(head -5 "$WORK/stderr")"; return; fi
  [ "$out" = "$want" ] && ok "$name" || bad "$name" "stdout [$out], want [$want]"
}

# ---- coil run on a Code -> Code program --------------------------------------
expect_stdout "run: a transform file is the program" "$(printf '(module stdin)\n(primitive/iadd 41 1)')" \
  with_stdin '(inc 41)' "$COIL" run $M/safe_dialect.coil

printf '(a) (b)\n' > "$WORK/in1.coil"
printf '(c)\n' > "$WORK/in2.coil"
expect_stdout "run: two Code parameters read two files" '(first-had 2 second-had 1)' \
  "$COIL" run $M/run_code_main_two.coil "$WORK/in1.coil" "$WORK/in2.coil"
expect "run: a wrong input count is a diagnostic" 1 'expects 2 Code inputs, got 1' \
  "$COIL" run $M/run_code_main_two.coil "$WORK/in1.coil"

if "$COIL" run $M/run_code_main_gen.coil >"$WORK/generated.coil" 2>"$WORK/gen.err"; then
  expect "run: a generator's output compiles and runs" 42 '' "$COIL" run "$WORK/generated.coil"
else
  bad "run: a generator's output compiles and runs" "$(cat "$WORK/gen.err")"
fi

out=$("$COIL" run $M/run_code_main_sem.coil $M/run_code_main_float.coil 2>"$WORK/sem.err"); rc=$?
sem_err=$(cat "$WORK/sem.err")
case "$rc|$out|$sem_err" in
  "1||"*"floating-point values are banned"*"run_code_main_float.coil:"*)
    ok "run: a semantic checker fails the run, located in the loaded file" ;;
  *) bad "run: a semantic checker fails the run, located in the loaded file" "exit $rc, stdout [$out], stderr: $sem_err" ;;
esac

expect_stdout "run: a method's declaration record names its type's module, generic or not, and its impl's function; a binding list declares nothing; a field's, binder's or definition's own name is no reference to what another name of its spelling declares; a call through a trait object is its trait's method" \
  '((mt_runcmmethods mt_runcmmethods.steps) (mt_runcmmethods mt_runcmmethods.steps) (mt_runcmmethods mt_runcmmethods.steps-of) (level mt_runcmmethods.level) (level unresolved) (level unresolved) (level unresolved) (level unresolved) (level unresolved) (level mt_runcmmethods.level) (coil.arraylist inherent$coil.arraylist.ArrayList$new) (coil.alloc coil.alloc.malloc-allocator) (coil.arraylist coil.core.Push$coil.arraylist.ArrayList$push!) (mt_runcmmethods inherent$mt_runcmmethods.Cell$peek) (coil.arraylist inherent$coil.arraylist.ArrayList$free!) (mt_runcmmethods mt_runcmmethods.use-pipe) (mt_runcmmethods inherent$mt_runcmmethods.Plain$value))' \
  "$COIL" run $M/run_code_main_decls.coil $M/run_code_main_methods.coil

# Source text spells an identifier as written: a macro's template made the
# trait's `Self` hygienic, and `code-source` still gives `Self`. A bound's trait
# is the one in scope where it is written, though coil.core has one of its name.
expect_stdout "run: code-source spells a template's identifier as written; code-decl resolves a bound's trait in its module" \
  '(mt_runcmspelled.Get "(ptr Self)")' \
  "$COIL" run $M/run_code_main_spelled.coil $M/run_code_main_spelled_target.coil

# What a definition depends on is what the checker looked up while checking it:
# the functions and methods it calls (a method under its function's name), the
# types it names and where, the fields it reads; and the other way round. A
# struct whose array length names a constant depends on the constant. What runs
# without a call the definition writes is a dependency too: the methods a trait
# object's table holds, those a generic reaches through its bounds at the types
# it is called with, and a dropped value's Drop. So is each primitive it calls.
expect_stdout "run: a definition's dependencies, and a type's and a field's dependents; the impl methods a trait object, a generic's bound and a drop reach; the primitives a definition calls; a module's definitions, its impls' methods among them" \
  '((main ((trait coil.alloc.Allocator body) (struct coil.alloc.Allocator-dyn body) (function coil.alloc.malloc-allocator body) (struct coil.arraylist.ArrayList body) (macro coil.binding.let body) (trait coil.core.Push body) (function coil.core.Push$coil.arraylist.ArrayList$push! body) (function inherent$coil.arraylist.ArrayList$free! body) (function inherent$coil.arraylist.ArrayList$new body) (function inherent$mt_runcmmethods.Cell$peek body) (function inherent$mt_runcmmethods.Plain$value body) (struct mt_runcmmethods.Cell body) (struct mt_runcmmethods.Fd body) (struct mt_runcmmethods.Plain body) (function mt_runcmmethods.use-pipe body))) (Fd ((mt_runcmmethods.main struct body) (mt_runcmmethods.use-pipe struct declaration body))) (Fd.open ((mt_runcmmethods.use-pipe field body))) (Cell ((inherent$mt_runcmmethods.Cell$peek struct declaration body) (mt_runcmmethods.main struct body))) (WIDTH ((mt_runcmmethods.Row const declaration))) (dyn-steps ((macro coil.binding.let body) (primitive coil.primitive.make-dyn body) (struct mt_runcmmethods.Plain declaration body) (trait mt_runcmmethods.Steps body) (function mt_runcmmethods.Steps$mt_runcmmethods.Plain$steps body) (struct mt_runcmmethods.Steps-dyn body))) (steps-of ((trait mt_runcmmethods.Steps declaration body))) (plain-steps ((struct mt_runcmmethods.Plain declaration) (function mt_runcmmethods.Steps$mt_runcmmethods.Plain$steps body) (function mt_runcmmethods.steps-of body))) (leased ((macro coil.binding.let body) (function coil.core.Drop$mt_runcmmethods.Lease$drop body) (struct mt_runcmmethods.Lease body) (field mt_runcmmethods.Lease n body))) (raw-read ((primitive coil.primitive.load body))) (definitions (mt_runcmmethods.dyn-steps mt_runcmmethods.steps-of mt_runcmmethods.plain-steps mt_runcmmethods.leased mt_runcmmethods.raw-read mt_runcmmethods.level mt_runcmmethods.gauge-level mt_runcmmethods.global-level mt_runcmmethods.use-pipe mt_runcmmethods.main inherent$mt_runcmmethods.Cell$peek inherent$mt_runcmmethods.Plain$value mt_runcmmethods.Steps$mt_runcmmethods.Plain$steps coil.core.Drop$mt_runcmmethods.Lease$drop mt_runcmmethods.Cell mt_runcmmethods.Plain mt_runcmmethods.Steps-vtable mt_runcmmethods.Steps-dyn mt_runcmmethods.Lease mt_runcmmethods.Fd mt_runcmmethods.Row mt_runcmmethods.Gauge mt_runcmmethods.Steps mt_runcmmethods.WIDTH)))' \
  "$COIL" run $M/run_code_main_deps.coil $M/run_code_main_methods.coil

# ... and a struct a constant sizes depends on it after a transform over the checked
# program too, which checks it again.
expect "check: a struct a constant sizes depends on it after a transform" 0 \
  'dependents of N: ((mt_lengthdeps.Buf const declaration) (mt_lengthdeps.cap const body))' \
  env COIL_NAMESPACE_ROOTS="$PWD/$M" "$COIL" check $M/length_dependents.coil --use mt_lengthdeps_check
# A definition that takes a function's address (fnptr-of) says so beside what
# calls it: the pointer lives on in the program's data.
expect "check: taking a function's address is told apart from calling it" 0 \
  'dependents of cap: ((main function body) (mt_lengthdeps.keep function body address))' \
  env COIL_NAMESPACE_ROOTS="$PWD/$M" "$COIL" check $M/length_dependents.coil --use mt_lengthdeps_check

expect "run: a target that is neither a file nor a namespace" 1 'no such file' "$COIL" run hello

# Source output preserves binary strings and names derived from fresh scopes.
if with_stdin '(fresh-source-example)' "$COIL" run $M/source_roundtrip.coil >"$WORK/source-roundtrip.coil" 2>"$WORK/source-roundtrip.err"; then
  expect "run: emitted source preserves bytes and derived fresh identities" 42 '' "$COIL" run "$WORK/source-roundtrip.coil"
else
  bad "run: emitted source preserves bytes and derived fresh identities" "$(cat "$WORK/source-roundtrip.err")"
fi

# ---- hygiene -------------------------------------------------------------------
expect "hygiene: identifiers that must connect do" 42 '' "$COIL" run $M/hygiene_identity.coil

# A module's own `Eq` is its own trait, not core's: deriving it asks for a deriver
# of that trait, and none is registered.
printf '(module mt.own-eq)\n(deftrait Eq [Self] (same? [(a Self) (b Self)] (-> bool)))\n(defstruct P [(x i64)])\n(derive Eq P)\n(defn main [] (-> i64) 0)\n' \
  > "$WORK/own_eq.coil"
expect "hygiene: a module's own trait named like core's is not core's" 1 \
  "no deriver is registered for trait 'mt.own-eq.Eq'" "$COIL" check "$WORK/own_eq.coil"

# A type a metaprogram reflects on is found in the scope it was written in, not
# by its last segment: a struct of a module that is not imported is not in scope.
mkdir -p "$WORK/refl"
printf '(module reflhidden)\n(defstruct Pt [(a i64) (b i64) (c i64)])\n' > "$WORK/refl/reflhidden.coil"
printf '(module reflapp)\n(import "reflhidden" :as h)\n(import "coil.primitive" :as primitive)\n(defn nfields [(t Code)] (-> Code) `~(primitive/code-field-count t))\n(defn main [] (-> i64) (nfields Pt))\n' \
  > "$WORK/refl/reflapp.coil"
expect "hygiene: a reflected type of a module not imported is not in scope" 1 \
  "'Pt' names no struct or sum in scope in module 'reflapp'; reflhidden.Pt is not imported there" \
  "$COIL" check "$WORK/refl/reflapp.coil"

out=$("$COIL" check $M/hygiene_capture.coil 2>&1); rc=$?
case "$rc|$out" in
  *'$scope'*|*'$datum'*) bad "hygiene: captures report no internal scope key" "$out" ;;
  "1|"*"unbound variable 'state'"*"unbound variable 'total'"*"2 errors"*)
    ok "hygiene: two captures, each reported, in one run" ;;
  *) bad "hygiene: two captures, each reported, in one run" "exit $rc: $out" ;;
esac

# A suggestion's replacement is flattened into the author's file, where scope no
# longer exists: the rule's `tmp` must be renamed so it does not capture the
# author's `tmp`. The fixed program still returns 42 (2 if it captured).
cp $M/suggestion_capture_target.coil "$WORK/sug-target.coil"
sed 's/mt.suggestion-capture-rule/mt.suggestion-capture-copy/' $M/suggestion_capture_rule.coil > "$WORK/sug-rule.coil"
cp "$WORK/sug-rule.coil" "$WORK/sug-rule.before"
"$COIL" lint "$WORK/sug-target.coil" --use mt.suggestion-capture-copy --fix >"$WORK/sug.out" 2>&1
fixed=$(cat "$WORK/sug-target.coil")
case "$fixed" in
  *"(let [tmp__1 1]"*"(primitive/imul tmp tmp__1)"*)
    if cmp -s "$WORK/sug-rule.before" "$WORK/sug-rule.coil"; then
      expect "hygiene: lint --fix renames the rule's binder" 42 '' "$COIL" run "$WORK/sug-target.coil"
    else
      bad "hygiene: lint --fix renames the rule's binder" "--fix rewrote the checker module itself"
    fi ;;
  *) bad "hygiene: lint --fix renames the rule's binder" "$(cat "$WORK/sug.out")
$fixed" ;;
esac

# ---- staged metacompilation ---------------------------------------------------
# One build proves both: the expansion runs increment 1 natively, resumes
# through the dialect into increment 2 (which calls increment 1's helper) and
# yields 42, and none of the staged entries reach the runtime binary.
if "$COIL" build $M/staged_chain_test.coil -o "$WORK/chain" >"$WORK/chain.out" 2>&1; then
  symbols="$(nm "$WORK/chain" 2>&1) $(strings -a "$WORK/chain")"
  case "$symbols" in
    *chain-a-entry*|*chain-b-entry*|*chain-second*)
      bad "staged: entries run at expansion time and stay out of the binary" "a staged entry is in the binary" ;;
    *_main*) expect "staged: entries run at expansion time and stay out of the binary" 42 '' "$WORK/chain" ;;
    *) bad "staged: entries run at expansion time and stay out of the binary" "nm/strings printed no _main: $symbols" ;;
  esac
else
  bad "staged: entries run at expansion time and stay out of the binary" "$(cat "$WORK/chain.out")"
fi

# ---- transforms and checkers --------------------------------------------------
expect "transform: macros in macro bodies; one transform adds a definition beside the identity transform" \
  42 '' "$COIL" run $M/transforms_test.coil
expect "hygiene: a name with a dot in it is as hygienic as any other" \
  42 '' "$COIL" run $M/dotted_names.coil
expect "hygiene: types two expansions declare under one name are two types" \
  42 '' "$COIL" run $M/own_types.coil
expect "and each trait is its impls' after a transform, one of an expansion and one of two with a method of one name" \
  0 'after-a-transform ... ok' "$COIL" test $M/own_types.coil
expect "after a transform that runs once: a function named as a value, types per expansion" \
  42 '' "$COIL" run $M/settled.coil
# A checked or mono dump runs the program's `--use` metaprograms, as a build does: the
# `(gen-answer)` marker checks only once mt_addforms has defined `the-answer`.
printf '(module dump-use)\n(defn main [] (-> i64) (gen-answer))\n' > "$WORK/dump-use.coil"
for dump in dump-checked dump-mono; do
  out=$(COIL_NAMESPACE_ROOTS="$PWD/$M" "$COIL" $dump "$WORK/dump-use.coil" --use mt_addforms 2>&1); rc=$?
  case "$rc|$out" in
    "0|"*the-answer*) ok "$dump runs the --use metaprograms" ;;
    *) bad "$dump runs the --use metaprograms" "exit $rc: $(printf '%s\n' "$out" | grep -m3 'error')" ;;
  esac
done
expect "metaprogram: the same code at compile time and at run time" 0 'ALL IDENTICAL' \
  "$COIL" run $M/samecode_test.coil
out=$("$COIL" run $M/borrowlike_bad.coil 2>&1); rc=$?
uses=$(printf '%s\n' "$out" | grep -c "use after my-free")
if [ "$rc" != 0 ] && [ "$uses" = 3 ]; then
  ok "checker: binding identity tells a shadowed local from its namesake, and a (field x f)'s base is x's"
else
  bad "checker: binding identity tells a shadowed local from its namesake, and a (field x f)'s base is x's" "exit $rc, $uses errors (want 3): $out"
fi
# A transform reports in every round: a report each round repeats is printed
# once, and a transform's reports are printed when its program does not check.
out=$("$COIL" check $M/report_rounds_ok.coil 2>&1); rc=$?
n=$(printf '%s\n' "$out" | grep -c "flagged is reported")
if [ "$rc" != 0 ] && [ "$n" = 1 ]; then ok "transform: a report is printed once over every round"
else bad "transform: a report is printed once over every round" "exit $rc, $n reports (want 1): $out"; fi
out=$("$COIL" check $M/report_rounds_broken.coil 2>&1); rc=$?
n=$(printf '%s\n' "$out" | grep -c "flagged is reported")
case "$out" in *"argument 2 to '+'"*) seen=1 ;; *) seen=0 ;; esac
if [ "$rc" != 0 ] && [ "$n" = 1 ] && [ "$seen" = 1 ]; then ok "transform: a report is printed beside the error of a program that does not check"
else bad "transform: a report is printed beside the error of a program that does not check" "exit $rc, $n reports (want 1), check error seen $seen: $out"; fi
# Asking for a generic's drops elaborates a copy of its checked body; the
# program that then runs is the original, its trait calls included.
expect_stdout "checker: the drops elaboration inserts, by form and by name, a generic's abstract; a module's impls, a macro's among them; an impl method's defining form" \
  "mk:
eat: mt_drops_target.Res-0
toss: T-0
keep:
unpack: mt_drops_target.Packet-1
tag-of: mt_drops_target.Packet-0
overwrite: T-0
overwrite-copy:
replace-item:
fill:
refill-live: unknown
refill-moved:
unwrap:
lent: unknown
choose: T-0 T-0
hand: T-0-given
finish: F-0 mt_drops_target.Res-0
boom:
arm:
part: mt_drops_target.Two-1
partial: mt_drops_target.Two-0
take-two: mt_drops_target.Two-2
either-way: mt_drops_target.Two-2
skipped: mt_drops_target.Two-0
refill: mt_drops_target.Res-0
some: mt_drops_target.Res-0
pair-drops: mt_drops_target.Res-0
pair-keeps:
impl: mt_drops_target.Res-0 mt_drops_target.pair-Holder-0
unused:
main: mt_drops_target.Res-0 mt_drops_target.Res-0 mt_drops_target.Res-0
hoisted\$0: T-0
hoisted\$1: U-0
by-name: mt_drops_target.Two-1
nowhere: unknown
impls: Drop Feed Counts
method-forms: impl two-fns
fed 2" "$COIL" run $M/drops_target.coil

# A file edited while lint --fix analyses it is the editor's. The rule appends a
# line to its target during the analysis (tests/meta/concurrent_edit_rule.coil), and
# the one write that ends the run must leave the file as the editor left it: the
# original text and the appended line.
mkdir -p "$WORK/race"
cp $M/concurrent_edit_rule.coil "$WORK/race/"
printf '(module mt.concurrent-edit-target)\n(import "coil.primitive" :as primitive)\n\n(defn main [] (-> i64)\n  (primitive/imul 7 1))\n' \
  > "$WORK/race/concurrent_edit_target.coil"
out=$(cd "$WORK/race" && "$COIL" lint concurrent_edit_target.coil --use mt.concurrent-edit-rule --fix 2>&1); rc=$?
raced=$(cat "$WORK/race/concurrent_edit_target.coil")
case "$rc|$out|$raced" in
  *"fixed "*) bad "lint --fix leaves a file edited during its analysis to the editor" "exit $rc, it claims the file: $out" ;;
  "2|"*"left untouched: concurrent_edit_target.coil"*"|"*"(primitive/imul 7 1)"*"; edited meanwhile"*)
    ok "lint --fix leaves a file edited during its analysis to the editor" ;;
  *) bad "lint --fix leaves a file edited during its analysis to the editor" "exit $rc: $out
$raced" ;;
esac

# ---- what a transform is handed on the library state ---------------------------
# A compile builds on the toolchain's library state, which holds the standard
# library compiled. A transform reading every module is still handed the library's:
# the compile starts again from source, and sees what one without the state sees.
# One registered `:modules (phase/Modules::OwnModules)` runs on the state, handed the
# program's modules alone.
mkdir -p "$WORK/count"
count_transform() {
  printf '(module count-sink)\n(import "coil.primitive" :as primitive)\n(import "coil.phase" :as phase)\n(import "coil.meta" :as meta)\n(defn count-modules [(modules Code)] (-> Code)\n  (eprintln "transform saw {} modules" (primitive/code-count modules))\n  `(do ~@modules))\n(meta/register-transform count-modules%s)\n' "$1" \
    > "$WORK/count/count_sink.coil"
}
printf '(module counted)\n(import "count-sink" :use *)\n(defn main [] (-> i64) 0)\n' > "$WORK/count/counted.coil"
count_transform ""
on=$("$COIL" check "$WORK/count/counted.coil" 2>&1 | grep -m1 "transform saw")
off=$(COIL_LIBRARY_STATE=0 "$COIL" check "$WORK/count/counted.coil" 2>&1 | grep -m1 "transform saw")
if [ -n "$on" ] && [ "$on" = "$off" ]; then ok "a transform reading every module is handed the library's on the library state too"
else bad "a transform reading every module is handed the library's on the library state too" "with the state: $on; without: $off"; fi
count_transform " :modules (phase/Modules::OwnModules)"
own=$("$COIL" check "$WORK/count/counted.coil" 2>&1 | grep -m1 "transform saw")
own_n=${own//[^0-9]/}; off_n=${off//[^0-9]/}
if [ -n "$own_n" ] && [ -n "$off_n" ] && [ "$own_n" -lt "$off_n" ]; then
  ok "a transform of the program's own modules runs on the library state"
else bad "a transform of the program's own modules runs on the library state" "$own (without the state: $off)"; fi

# What a checker asks after a transform changed one definition of a module: a type
# given back as it was is still defined by its form. And a function's name is one
# identifier whoever's dependencies give it, a macro's marked caller's included.
expect "a type a transform left alone keeps its form" 0 "form (defstruct Ticket [(n i64)])" "$COIL" run $M/transformed_facts.coil
expect "a marked caller's dependency is the identifier its declaration has" 0 "marked same, main same" \
  "$COIL" run $M/transformed_facts.coil

# A top-level form that is no declaration and no macro's call is for a transform
# before expansion to read; one it leaves there is said.
expect "a transform before expansion reads top-level forms of its own" 7 "" "$COIL" run $M/dialect_forms_ok.coil
expect "a top-level form no transform reads is an error" 1 "top-level macro 'exit-with' is not in scope here" \
  "$COIL" run $M/dialect_forms_left.coil

# A library function the state resolved and no compile had checked is checked by
# the compile that first reaches it, as it would be without the state: here by a
# macro compiled early, for another macro that needs what it defines.
on=$("$COIL" run $M/early_macro.coil 2>&1)
off=$(COIL_LIBRARY_STATE=0 "$COIL" run $M/early_macro.coil 2>&1)
if [ "$on" = 9 ] && [ "$off" = 9 ]; then ok "a macro compiled early checks the library functions it reaches on the library state"
else bad "a macro compiled early checks the library functions it reaches on the library state" "with the state: $on; without: $off"; fi

if [ "$fail" = 0 ]; then echo "meta: PASS"; else echo "meta: FAILED"; exit 1; fi
