#!/bin/sh
# Compare the integrated check command with the bootstrap compiler on actual files.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
(cd "$root" && coil build -o "$tmp/rewrite")
cd "$tmp"

compare() {
    expected=$1
    program=$2
    printf '%s\n' "$program" > input.coil
    for compiler in coil ./rewrite; do
        if "$compiler" check input.coil >diagnostic 2>&1; then actual=0; else actual=1; fi
        if [ "$actual" != "$expected" ]; then
            cat diagnostic >&2
            echo "$compiler check returned $actual for $program" >&2
            exit 1
        fi
        if [ "$expected" = 1 ]; then
            grep -F "error:" diagnostic >/dev/null
            if [ "$compiler" != coil ] || [ "${3:-}" != reference-unlocated ]; then
                grep -F "input.coil:" diagnostic >/dev/null
            fi
        fi
    done
}

compare 0 '(defn main [] (-> i64) (answer)) (defn answer [] (-> i64) 42)'
compare 0 '(module app) (import "coil.core" :as c) (defn* main [] (-> i64) 42)'
compare 0 '(defn f [T] [(x (slice T))] (-> (slice T)) x)'
compare 0 '(defstruct Quantity [(const Unit Keyword)] [(value i64)])
(defn id [(x (Quantity :meters))] (-> (Quantity :meters)) x)'
compare 0 '(defstruct Slots [(const Count i64) (const Enabled bool)] [])
(defn id [(x (Slots 3 true))] (-> (Slots 3 true)) x)'
compare 1 '(defstruct Quantity [(const Unit Keyword)] [(value i64)])
(defn id [(x (Quantity :meters))] (-> (Quantity :seconds)) x)'
compare 1 '(defstruct Quantity [(const Unit Keyword)] [(value i64)])
(defn id [(x (Quantity i64))] (-> i64) 42)'
compare 0 '(defn text [] (-> (slice u8)) "hello")'
compare 1 '(defn text [] (-> (slice i8)) "hello")'
compare 0 '(defstruct Pair [T] [(first T) (second T)])
(defn make [T] [(x T) (y T)] (-> (Pair T)) (Pair :second y :first x))
(defn first [(pair (ref (Pair i64)))] (-> i64) (.first pair))'
compare 1 '(defstruct Pair [T] [(first T) (second T)])
(defn invalid [] (-> i64) (let [pair (Pair :first 1 :second (: 2 i8))] 42))'
compare 1 '(defstruct Pair [T] [(first T) (second T)])
(defn invalid [] (-> i64) (let [pair (Pair :second (: 2 i8) :first 1)] 42))'
compare 0 '(defstruct Pair [T] [(first T) (second T)])
(defn make [] (-> (Pair i8)) (Pair :first 1 :second (: 2 i8)))'
compare 1 '(defstruct Pair [(first i64) (second i64)])
(defn invalid [] (-> Pair) (Pair :first 1 :first 2))'
compare 1 '(defstruct Pair [(first i64) (second i64)])
(defn invalid [(pair Pair)] (-> i64) (.missing pair))'
compare 0 '(defn id [T] [(x (slice T))] (-> (slice T)) x)
(defn use [(x (slice i64))] (-> (slice i64)) (id x))'
compare 0 '(defstruct Box [T] [(value T)])
(defn id [T] [(x (ref (Box T)))] (-> (ref (Box T))) x)
(defn use [(x (ref (Box i64)))] (-> (ref (Box i64))) (id x))'
compare 0 '(defstruct Box [T] [(first T) (second T)])
(defn consume [T] [(x (Box T))] (-> i64) 42)
(defn main [] (-> i64) (consume [i8] (Box :first 1 :second (: 2 i8))))'
compare 1 '(defn choose [T] [(x (slice T)) (y (slice T))] (-> (slice T)) x)
(defn use [(x (slice i64)) (y (slice bool))] (-> (slice i64)) (choose x y))'
compare 1 '(defn f [T] [(x (slice Missing))] (-> i64) 42)'
compare 0 '(defstruct Box [T] [(value T)]) (defn f [T] [(x (ref (Box T)))] (-> (ref (Box T))) x)'
compare 1 '(defstruct Box [T] [(value T)]) (defn f [(x (ref (Box i64 i64)))] (-> i64) 42)'
compare 1 '(defstruct Box [T] [(value T)]) (defn f [(x (ref Box))] (-> i64) 42)'
compare 0 '(module app) (import "coil.cc" :as cc) (defn f [T] [(x (fnptr (cc/NativeCc::C) [T] T))] (-> (fnptr (cc/NativeCc::C) [T] T)) x)'
compare 0 '(module app) (import "coil.primitive" :as p) (import "coil.cc" :as cc)
(defn invoke [T] [(f (fnptr (cc/NativeCc::C) [T] T)) (value T)] (-> T) (p/call-ptr f value))
(defn thunk [(f (fnptr (cc/NativeCc::C) [] i64))] (-> i64) (p/call-ptr f))'
compare 0 '(module app) (import "coil.primitive" :as p) (import "coil.cc" :as cc)
(defn invoke [A... R] [(f (fnptr (cc/NativeCc::C) [i64 A...] R)) (args A...) ...]
  (-> R) (p/call-ptr f 42 args...))'
compare 1 '(module app) (import "coil.primitive" :as p) (import "coil.cc" :as cc)
(defn invoke [A... R] [(f (fnptr (cc/NativeCc::C) [A...] R)) (args A...) ...]
  (-> R) (p/call-ptr f missing...))'
compare 1 '(module app) (import "coil.primitive" :as p) (import "coil.cc" :as cc)
(defn invoke [(f (fnptr (cc/NativeCc::C) [i64] i64))] (-> i64) (p/call-ptr f))'
compare 1 '(module app) (import "coil.primitive" :as p) (import "coil.cc" :as cc)
(defn invoke [(f (fnptr (cc/NativeCc::C) [i64] i64))] (-> i64) (p/call-ptr f true))'
compare 1 '(module app) (import "coil.primitive" :as p)
(defn invoke [(f i64)] (-> i64) (p/call-ptr f))'
printf '%s\n' '(module app) (defsum Choice (One [(value i64)]) (Other))' \
    '(defn f [(x Choice)] (-> i64) (match x (One [] 2) (_ 0)))' > input.coil
for compiler in coil ./rewrite; do
    if "$compiler" check input.coil > diagnostic 2>&1; then exit 1; fi
    grep -F 'input.coil:2:31' diagnostic >/dev/null
done
compare 1 '(module app) (defsum Choice (One [(value i64)]) (Other))
(defn f [(x Choice)] (-> i64) (match x (_ 0) (One [n] n)))'
compare 0 '(deftrait Pack [Self Args...] (apply [(self Self) (args Args...) ...] (-> i64)))'
compare 1 '(deftrait Pack [Self Args...] (apply [(self Self) (args Args...)] (-> i64)))'
compare 1 '(deftrait Pack [Self Args...] (apply [(self Self) ...] (-> i64)))'
compare 0 '(deftrait Gather [Self Args...] (gather [(x Self) (rest Args...) ...] (-> i64)))
(impl [Args...] Gather (fnptr (coil.cc.NativeCc::C) [Args...] i64)
  (gather [(x (fnptr (coil.cc.NativeCc::C) [Args...] i64)) (rest Args...) ...] (-> i64) 42))'
compare 1 '(deftrait Gather [Self Args...] (gather [(x Self) (rest Args...) ...] (-> i64)))
(impl [Args...] Gather (fnptr (coil.cc.NativeCc::C) [Args...] i64)
  (gather [(x (fnptr (coil.cc.NativeCc::C) [Args...] i64)) (rest Args...)] (-> i64) 42))'
compare 0 '(deftrait Witness [Self] (witness [(x (ref Self))] (-> void)))
(impl Witness i64 (witness [(x (ref i64))] (-> void)))'
compare 1 '(deftrait Witness [Self] (witness [(x (ref Self))] (-> void)))
(impl Witness i64 (witness [(x (ref bool))] (-> void)))'
compare 0 '(deftrait Stream [Self Item]
  (read-item [(x Self)] (-> Item))
  (write-item [(x Self) (item Item)] (-> i64)))
(impl Stream i64
  (read-item [(x i64)] (-> bool) true)
  (write-item [(x i64) (item bool)] (-> i64) x))'
compare 1 '(deftrait Stream [Self Item]
  (read-item [(x Self)] (-> Item))
  (write-item [(x Self) (item Item)] (-> i64)))
(impl Stream i64
  (read-item [(x i64)] (-> bool) true)
  (write-item [(x i64) (item i64)] (-> i64) x))'
compare 0 '(defn f [] (-> bool) true)'
compare 0 '(defn f [] (-> f32) 0.1)'
compare 1 '(defn f [] (-> i64) 0.1)'
compare 1 '(defn f [] (-> f64) 1)'
compare 1 '(defn f [] (-> f64) (% 2.0 1.5))'
compare 0 '(defn f [] (-> i8) -128)'
compare 0 '(defn f [] (-> u8) 255)'
compare 1 '(defn f [] (-> i8) 128)'
compare 1 '(defn f [] (-> u8) -1)'
compare 1 '(defn f [] (-> u8) \λ)'
compare 1 '(defn main [] (-> bool) (answer)) (defn answer [] (-> i64) 42)'
compare 1 '(defn main [] (-> i64) (missing))'
compare 1 '(defn main [] (-> i64) (f)) (defn f [(x i64)] (-> i64) 42)'
compare 1 '(defn f [] (-> i64) 1) (defn f [] (-> i64) 2)'
compare 0 '(defn main [] (-> i64) (id (id 42))) (defn id [(x i64)] (-> i64) x)'
compare 1 '(defn main [] (-> i64) (id true)) (defn id [(x i64)] (-> i64) x)'
compare 1 '(defn main [] (-> i64) (id 1 2)) (defn id [(x i64)] (-> i64) x)'
compare 1 '(defn id [(x i64)] (-> i64) y)'
compare 1 '(defn f [(x i64) (x i64)] (-> i64) x)'

printf '%s\n' '(defn main [] (-> i64) (if 1.0 42 0))' > input.coil
for compiler in coil ./rewrite; do
    if "$compiler" check input.coil >diagnostic 2>&1; then
        echo "$compiler accepted a floating-point condition" >&2
        exit 1
    fi
    grep -F 'if condition must be a bool or integer, got f64' diagnostic >/dev/null
    grep -F 'input.coil:1:24' diagnostic >/dev/null
done

# Compile, link and run identical sources independently.
run_both() {
    expected=$1
    printf '%s\n' "$2" > input.coil
    coil build input.coil -o reference >/dev/null
    ./rewrite emit-obj input.coil -o actual.o
    cc actual.o -o actual
    ./rewrite build input.coil -o built
    status=0
    ./rewrite run input.coil || status=$?
    [ "$status" -eq "$expected" ]
    for exe in reference actual built; do
        status=0
        "./$exe" || status=$?
        [ "$status" -eq "$expected" ] || {
            echo "$exe returned $status, expected $expected" >&2
            exit 1
        }
    done
}

run_both 42 '(module app)
(import "coil.primitive" :as p)
(defn sum-source [(left Code) (right Code)] (-> Code)
  (let [a (p/fresh-identifier "part") b (p/fresh-identifier "part")]
    `(let [~a ~left ~b ~right] (+ ~a ~b))))
(defn helper [(a i64) (b i64)] (-> i64) (sum-source a b))
(defn staged [(unused Code)] (-> Code) `~(helper 20 22))
(defn main [] (-> i64) (staged 0))'
run_both 42 '(module app) (import "coil.primitive" :as p) (defn main [] (-> i64) (p/iadd (p/imul 5 8) (p/isub 8 6)))'
run_both 42 '(module app)
(const delimiter #\;)
(defn answer [(x Code)] (-> Code)
  (if (and (= #\newline 10) (= #\λ 955)) `42 `1))
(defn main [] (-> i64)
  (if (= delimiter #\u003b) (answer 0) 2))'
run_both 42 '(module app)
(defn generate [(name Code)] (-> Code)
  `(do (defn* ~name [] (-> i64) 42)))
(generate generated)
(defn main [] (-> i64) (generated))'
printf '%s\n' '(module app) (import "coil.core" :as c)
(import "coil.primitive" :as p)
(def seed 40)
(defn* add-two [(x i64)] (-> i64) (c/+ x 2))
(defn* bundled? [(t Code)] (-> Code)
  (if (p/code-from-user? (p/code-variant-field-type t 1 0)) `false `true))
(defn* main [] (-> i64) (if (bundled? c/Option) (add-two seed) 0))' > input.coil
coil build input.coil -o reference >/dev/null
./rewrite build input.coil -o built
for exe in reference built; do
    status=0
    "./$exe" || status=$?
    [ "$status" -eq 42 ]
done
run_both 42 '(module app) (import "coil.primitive" :as p)
(defn rem [(x i64) (y i64)] (-> i64) (p/irem x y))
(defn main [] (-> i64) (+ 45 (rem -15 4)))'
run_both 42 '(module app) (import "coil.primitive" :as p)
(defn main [] (-> i64) (cast i64 (p/cast f64 42)))'
compare 0 '(module app) (import "coil.primitive" :as p)
(defn address [T] [(x (ptr T))] (-> u64) (p/cast u64 x))
(defn pointer [(x u64)] (-> (ptr i64)) (cast (ptr i64) x))'
compare 1 '(module app) (import "coil.primitive" :as p)
(defn invalid [(x (ptr i64))] (-> f64) (p/cast f64 x))'
run_both 42 '(module app) (import "coil.primitive" :as p)
(def plus p/iadd) (def plus-alias plus)
(const base 40) (def normal base)
(defn main [] (-> i64) (plus-alias normal 2))'
run_both 42 '(module app) (import "coil.primitive" :as p)
(defn target-answer [(ignored Code)] (-> Code)
  (if (p/code-eq (p/target-arch) `aarch64)
      (if (p/code-eq (p/target-os) `darwin) `42 `1)
      (if (p/code-eq (p/target-arch) `x86_64)
          (if (p/code-eq (p/target-os) `linux) `42 `2)
          `3)))
(defn main [] (-> i64) (target-answer 0))'
run_both 42 '(module app) (import "coil.primitive" :as p)
(defn bump [(n i64)] (-> i64) (+ n 1))
(defn usable? [(n i64)] (-> bool) (= (bump n) 21))
(defn answer [(x Code)] (-> Code)
  (if (usable? (p/code-int x)) (p/code-lift (bump (p/code-int x))) `1))
(defn main [] (-> i64) (+ (answer 20) (bump 20)))'
run_both 42 '(module app) (import "coil.primitive" :as p)
(defn answer [(x Code)] (-> Code)
  (match (p/module-definitions x)
    (p/ProgramAnswer::NoProgram []
      (match (p/definition-kind x)
        (p/KindAnswer::KindNoProgram []
          (match (p/code-definition-form x)
            (p/ProgramAnswer::NoProgram [] `42)
            (_ `3)))
        (_ `1)))
    (_ `2)))
(defn main [] (-> i64) (answer app))'
run_both 42 '(module app) (import "coil.primitive" :as p)
(defn plan [(x Code)] (-> Code)
  (match (p/code-qualify-import x `alias `strict)
    (p/ImportPlan::PlanRefused [reason]
      (if (p/code-eq reason `"authored source model is unavailable")
          (match (p/code-suggest-edits `() "empty")
            (p/Suggestion::Suggested [] `42)
            (_ `1))
          `2))
    (_ `3)))
(defn main [] (-> i64) (plan app))'
run_both 42 '(module app) (import "coil.primitive" :as p)
(defn answer [(x Code)] (-> Code)
  (match (p/code-module-imports x)
    (p/SourceView::SourceUnavailable []
      (match (p/code-source-binding x)
        (p/SourceBinding::BindingUnknown [] `42)
        (_ `1)))
    (_ `2)))
(defn main [] (-> i64) (answer app))'
run_both 42 '(module app) (import "coil.primitive" :as p)(defn sum-range [(x Code)] (-> Code)
  (let [(mut end) 10 (mut total) 0]
    (for [i (range 3 (load end))]
      (set! total (+ (load total) i))
      (set! end 0))
    (p/code-lift (load total))))
(defn main [] (-> i64) (sum-range 0))'
run_both 42 '(module app)
(import "coil.primitive" :as p)
(defstruct Box [T] [(item T)])
(defsum Maybe [T] (Empty) (Full [(value T)]))
(defn inspect [(b Code) (s Code)] (-> Code)
  (if (and (= (p/code-field-count b) 1)
           (p/code-eq (p/code-field-name b 0) `item)
           (p/code-eq (p/code-field-type b 0) `i64)
           (= (p/code-field-kind b 0) 0)
           (= (p/code-variant-count s) 2)
           (p/code-eq (p/code-variant-name s 1) `Full)
           (p/code-eq (p/code-variant-qname s 1) `app.Full)
           (= (p/code-variant-fields s 1) 1)
           (p/code-eq (p/code-variant-field-name s 1 0) `value)
           (p/code-eq (p/code-variant-field-type s 1 0) `bool))
      `42 `1))
(defn main [] (-> i64) (inspect (Box i64) (Maybe bool)))'
run_both 42 '(module app)
(import "coil.primitive" :as p)
(defstruct Box [])
(defsum Choice (One))
(deftrait Probe [Self])
(defderive Probe (struct [T] `42) (sum [T] `1))
(defn pick [(b Code) (s Code)] (-> Code)
  (if (and (p/code-eq (p/code-deriver `Probe b) `app.__derive_struct_Probe)
           (p/code-eq (p/code-deriver `Probe s) `app.__derive_sum_Probe))
      `42 `1))
(defn main [] (-> i64) (pick Box Choice))'
run_both 42 '(module app)
(import "coil.primitive" :as p)
(defn locate [(x Code)] (-> Code)
  (if (and (p/code-eq (p/code-symbol (p/code-file x)) `input.coil)
           (p/code-from-user? x)
           (p/code-eq (p/code-symbol (p/code-src x)) `value)
           (= (p/code-line x) 9)
           (= (p/code-col x) 35)) `42 `1))
(defn main [] (-> i64) (locate    value))'
run_both 42 '(module app) (import "coil.primitive" :as p)
(defn sanitized? [] (-> bool) (p/code-eq (p/sanitizer) `address))
(defn answer [(x Code)] (-> Code) (if (sanitized?) `1 `42))
(defn main [] (-> i64) (answer 0))'
run_both 42 '(module app) (import "coil.primitive" :as p)
(defsum Host (Supported) (Other))
(defn target [] (-> Host)
  (cond (p/code-eq (p/target-arch) `aarch64) (Supported)
        (p/code-eq (p/target-arch) `x86_64) (Supported)
        :else (Other)))
(defn supported? [] (-> bool)
  (match (target) (Supported [] true) (Other [] false)))
(defn answer [(ignored Code)] (-> Code)
  (if (supported?) `42 `1))
(defn main [] (-> i64) (answer 0))'
run_both 42 '(module app) (import "coil.primitive" :use [fcmp-le fadd]) (defn main [] (-> i64) (if (fcmp-le (fadd 1.5 2.0) 3.5) 42 7))'
run_both 42 '(module app) (module custom) (export combine) (defprimitive combine :ixor) (module app) (import "custom" :as c) (defn main [] (-> i64) (c/combine 40 2))'
compare 1 '(module app) (import "coil.primitive" :as p) (defn main [] (-> i64) (p/iadd 1 2 3))'
compare 1 '(module app) (import "coil.primitive" :as p) (defn main [] (-> bool) (p/icmp-eq true false))'
compare 0 '(module app) (import "coil.primitive" :as p)
(defn len-ir [T] [(value (slice T))] (-> i64)
  (p/llvm-ir i64 [value] "%n = extractvalue $t0 $0, 1\nret $ret %n"))'
compare 1 '(module app) (import "coil.primitive" :as p)
(defn f [] (-> i64) (p/llvm-ir i64 (42) "ret $ret 42"))'
compare 1 '(module app) (import "coil.primitive" :as p)
(defn f [] (-> i64) (p/llvm-ir i64 [] 42))'
compare 1 '(module app) (import "coil.primitive" :as p)
(defn no-value [] (-> void))
(defn f [] (-> i64) (p/llvm-ir i64 [(no-value)] "ret $ret 42"))'
compare 1 '(module app) (import "coil.primitive" :as p)
(defn f [] (-> void) (p/llvm-ir void [] "ret void"))'
compare 1 '(module app) (import "coil.primitive" :as p)
(defn f [] (-> never) (p/llvm-ir never [] "unreachable"))'
compare 0 '(module app) (import "coil.primitive" :as p)
(defn step [T] [(base (ptr T)) (offset i64)] (-> (ptr T)) (p/index base offset))'
compare 0 '(module app) (import "coil.primitive" :as p)
(defn first [(base (mut (array i64 4)))] (-> (mut i64)) (p/index base 0))'
compare 0 '(module app) (import "coil.primitive" :as p)
(defn step [(base (mut (ptr i64)))] (-> (ptr i64)) (p/index base 1))'
compare 1 '(module app) (import "coil.primitive" :as p)
(defn step [(base (ptr i64)) (offset i32)] (-> (ptr i64)) (p/index base offset))'
compare 1 '(module app) (import "coil.primitive" :as p)
(defn step [(base (slice i64))] (-> (ptr i64)) (p/index base 0))'
compare 1 '(module app) (defprimitive add iadd)'
run_both 42 '(defstruct Syntax [(code Code)]) (defsum Source (At [(syntax Syntax)])) (defn main [] (-> i64) 42)'
run_both 42 '(module app) (module lib) (export second) (defn second [A B] [(a A) (b B)] (-> B) b) (module app) (import "lib" :as l) (defn main [] (-> i64) (+ (cast i64 (l/second [bool i8] true 40)) (l/second false 2)))'
run_both 42 '(defn main [] (-> i64) (pass 42 5)) (defn pass [T] [(x T) (n i64)] (-> T) (if n (pass [T] x (- n 1)) x))'
run_both 42 '(defn first [T] [(x T) (y T)] (-> T) x) (defn small [] (-> u8) (first 42 (: 2 u8))) (defn main [] (-> i64) (cast i64 (small)))'
run_both 42 '(defn bytes [T] [] (-> i64) (+ (sizeof T) (alignof T))) (defn via [T] [] (-> i64) (bytes [T])) (defn main [] (-> i64) (+ (via [i32]) (via [f64]) (via [u8]) (via [i64])))'
compare 1 '(defn id [T] [(x T)] (-> T) true)'
compare 1 '(defn id [T] [(x T)] (-> T) x) (defn f [] (-> bool) (id [u8] true))'
compare 1 '(defn id [T] [(x T)] (-> T) x) (defn f [] (-> i64) (id [i64 u8] 1))'
run_both 42 '(defn twice :cc (coil.cc.NativeCc::C) :inline (Always) [(x i64)] (-> i64) (+ x x)) (defn main [] (-> i64) (let [(mut x) 20] (twice (do (set! x (+ x 1)) x))))'
run_both 42 '(module app) (module lib) (defn helper [] (-> i64) 42) (defn f :inline (Hint) [] (-> i64) (helper)) (module app) (import "lib" :as l) (defn helper [] (-> i64) 0) (defn main [] (-> i64) (l/f))'
run_both 42 '(defn f :inline (Always) [(n i64)] (-> i64) (if n (+ 1 (f (- n 1))) 0)) (defn main [] (-> i64) (f 42))'
run_both 42 '(defn inlined :inline (coil.core.InlinePolicy::Always) [T] [(x T)] (-> T) x) (defn separate :inline (Never) [T] [(x T)] (-> T) x) (defn main [] (-> i64) (+ (inlined 40) (separate 2)))'
symbols=$(nm actual.o)
case "$symbols" in *separate*) ;; *) exit 1 ;; esac
case "$symbols" in *inlined*) exit 1 ;; esac
run_both 42 '(defn inline-marker :inline (Always) [(x i64)] (-> i64) x) (defn main [] (-> i64) (inline-marker 42))'
for product in reference actual.o; do
    symbols=$(nm "$product")
    case "$symbols" in *inline-marker*) exit 1 ;; esac
done
compare 1 '(defsum X (Always)) (defn f :inline (Always) [] (-> i64) 1)'
compare 1 '(defn f :inline (Hint) :inline (Always) [] (-> i64) 1)'
compare 1 '(defn f :inline (Always) :cc (coil.cc.NativeCc::C) [] (-> i64) 1)'
run_both 42 '(module app) (module tags) (export Root Leaf id) (deftrait Root [Self]) (deftrait Middle [Self] :requires [Root]) (deftrait Leaf [Self] :requires [Middle]) (defn id [(T Root)] [(x T)] (-> T) x) (impl Leaf i64) (impl Middle i64) (impl Root i64) (module app) (import "tags" :as t) (defn forward [(U t/Leaf)] [(x U)] (-> U) (t/id x)) (defn main [] (-> i64) (forward 42))'
run_both 42 '(module app) (module tags) (export Score score) (deftrait Score [X] (score [(x X)] (-> i64))) (module app) (import "tags" :use [Score score]) (defn main [] (-> i64) 42)'
compare 0 '(deftrait Same [Self] (same [(x Self) (y Self)] (-> bool)))
(defn borrowed [(T Same)] [(x (ref T)) (y (ref T))] (-> bool) (same x y))'
compare 1 '(deftrait Same [Self] (same [(x Self) (y Self)] (-> bool)))
(defn borrowed [(T Same) U] [(x (ref T)) (y (ref U))] (-> bool) (same x y))'
compare 1 '(deftrait Known [Self]) (defn id [(T Known Missing)] [(x T)] (-> T) x)' reference-unlocated
compare 1 '(deftrait Flag [Self]) (defn id [(T Flag)] [(x T)] (-> T) x) (defn main [] (-> i64) (id 42))'
compare 0 '(module app)
(module left) (export Box) (defstruct Box [(value i64)])
(module right) (export Box) (defstruct Box [(value i64)])
(module app) (import "left" :as l) (import "right" :as r)
(deftrait Score [Self] (score [(x Self)] (-> i64)))
(impl Score l/Box (score [(x l/Box)] (-> i64) 40))
(impl Score r/Box (score [(x r/Box)] (-> i64) 2))
(defn total [(left l/Box) (right r/Box)] (-> i64)
  (+ (Score::score left) (Score::score right)))'
run_both 42 '(deftrait Base [Self]) (deftrait Child [Self] :requires [Base]) (impl Child (slice u8)) (impl Base (slice u8)) (impl Base (slice i64)) (defn main [] (-> i64) 42)'
run_both 42 '(deftrait Mark [Self] (score [(x Self)] (-> i64)))
(impl [T] Mark (slice T) (score [(x (slice T))] (-> i64) 42))
(defn answer [(A Mark)] [] (-> i64) 42)
(defn main [] (-> i64) (answer [(slice u8)]))'
compare 1 '(deftrait Mark [Self] (score [(x Self)] (-> i64)))
(impl [T] Mark (slice T) (score [(x (slice T))] (-> bool) true))'
run_both 42 '(deftrait Item [Self]) (impl Item u8) (deftrait Base [Self]) (impl [(T Item)] Base (slice T)) (deftrait Child [Self] :requires [Base]) (impl Child (slice u8)) (defn main [] (-> i64) 42)'
run_both 42 '(deftrait Base [Self]) (impl [T] Base T) (deftrait Child [Self] :requires [Base]) (impl Child i64) (defn main [] (-> i64) 42)'
run_both 42 '(deftrait Item [Self]) (impl Item u8) (deftrait Base [Self]) (impl [(T Item)] Base (slice T)) (deftrait Child [Self] :requires [Base]) (impl [(T Item)] Child (slice T)) (defn answer [(T Child)] [] (-> i64) 42) (defn main [] (-> i64) (answer [(slice u8)]))'
run_both 42 '(module app) (module library) (export T Pair Base) (defstruct T [(value u8)]) (defstruct Pair [A B] [(a A) (b B)]) (deftrait Base [Self]) (impl [U] Base (Pair T U)) (module app) (import "library" :as lib) (deftrait Child [Self] :requires [lib/Base]) (impl [T] Child (lib/Pair lib/T T)) (defn answer [(X Child)] [] (-> i64) 42) (defn main [] (-> i64) (answer [(lib/Pair lib/T u8)]))'
compare 1 '(module app) (module library) (export T Pair Base) (defstruct T [(value u8)]) (defstruct Pair [A B] [(a A) (b B)]) (deftrait Base [Self]) (impl [U] Base (Pair T U)) (module app) (import "library" :as lib) (deftrait Child [Self] :requires [lib/Base]) (impl [T] Child (lib/Pair T T))' reference-unlocated
compare 1 '(deftrait Base [Self]) (deftrait Child [Self] :requires [Base]) (impl Base (slice i64)) (impl Child (slice u8))' reference-unlocated
compare 1 '(deftrait Mark [Self]) (impl Mark (slice u8)) (impl Mark (slice u8))' reference-unlocated
run_both 42 '(deftrait Flag [Self]) (impl Flag (slice u8)) (defn answer [(T Flag)] [] (-> i64) 42) (defn main [] (-> i64) (answer [(slice u8)]))'
compare 1 '(deftrait Flag [Self]) (impl Flag (slice u8)) (defn answer [(T Flag)] [] (-> i64) 42) (defn main [] (-> i64) (answer [(slice i64)]))'
run_both 42 '(defstruct Pair [A B] [(a A) (b B)]) (deftrait Mark [Self]) (impl [T] Mark (Pair T T)) (defn answer [(T Mark)] [] (-> i64) 42) (defn main [] (-> i64) (answer [(Pair u8 u8)]))'
run_both 42 '(module app) (import "coil.cc" :as cc) (deftrait Mark [Self]) (impl [T] Mark (fnptr (cc/NativeCc::C) [T] T)) (defn answer [(T Mark)] [] (-> i64) 42) (defn main [] (-> i64) (answer [(fnptr (cc/NativeCc::C) [u8] u8)]))'
compare 1 '(module app) (import "coil.cc" :as cc) (deftrait Mark [Self]) (impl [T] Mark (fnptr (cc/NativeCc::C) [T] T)) (defn answer [(T Mark)] [] (-> i64) 42) (defn main [] (-> i64) (answer [(fnptr (cc/NativeCc::Fast) [u8] u8)]))'
run_both 42 '(module app) (import "coil.cc" :as cc) (deftrait Mark [Self]) (impl [Args... R] Mark (fnptr (cc/NativeCc::C) [Args...] R)) (defn answer [(T Mark)] [] (-> i64) 21) (defn main [] (-> i64) (+ (answer [(fnptr (cc/NativeCc::C) [] i64)]) (answer [(fnptr (cc/NativeCc::C) [u8 i64] i64)])))'
compare 1 '(module app) (import "coil.cc" :as cc) (deftrait Mark [Self]) (impl [Args... R] Mark (fnptr (cc/NativeCc::C) [u8 Args...] R)) (defn answer [(T Mark)] [] (-> i64) 42) (defn main [] (-> i64) (answer [(fnptr (cc/NativeCc::C) [] i64)]))'
run_both 42 '(module app) (import "coil.cc" :as cc) (deftrait Mark [Self]) (impl [Args...] Mark (fnptr (cc/NativeCc::C) [u8 Args... i64] i64)) (defn answer [(T Mark)] [] (-> i64) 21) (defn main [] (-> i64) (+ (answer [(fnptr (cc/NativeCc::C) [u8 i64] i64)]) (answer [(fnptr (cc/NativeCc::C) [u8 u16 i64] i64)])))'
compare 1 '(module app) (import "coil.cc" :as cc) (deftrait Mark [Self]) (impl [Args...] Mark (fnptr (cc/NativeCc::C) [u8 Args... i64] i64)) (defn answer [(T Mark)] [] (-> i64) 42) (defn main [] (-> i64) (answer [(fnptr (cc/NativeCc::C) [u8 u16 u8] i64)]))'
run_both 42 '(module app) (import "coil.cc" :as cc) (defstruct Pair [A B] [(a A) (b B)]) (deftrait Mark [Self]) (impl [Args...] Mark (Pair (fnptr (cc/NativeCc::C) [Args...] i64) (fnptr (cc/NativeCc::C) [Args...] u8))) (defn answer [(T Mark)] [] (-> i64) 42) (defn main [] (-> i64) (answer [(Pair (fnptr (cc/NativeCc::C) [u8 i64] i64) (fnptr (cc/NativeCc::C) [u8 i64] u8))]))'
compare 1 '(module app) (import "coil.cc" :as cc) (defstruct Pair [A B] [(a A) (b B)]) (deftrait Mark [Self]) (impl [Args...] Mark (Pair (fnptr (cc/NativeCc::C) [Args...] i64) (fnptr (cc/NativeCc::C) [Args...] u8))) (defn answer [(T Mark)] [] (-> i64) 42) (defn main [] (-> i64) (answer [(Pair (fnptr (cc/NativeCc::C) [u8 i64] i64) (fnptr (cc/NativeCc::C) [i64 u8] u8))]))'
compare 1 '(defstruct Pair [A B] [(a A) (b B)]) (deftrait Mark [Self]) (impl [T] Mark (Pair T T)) (defn answer [(T Mark)] [] (-> i64) 42) (defn main [] (-> i64) (answer [(Pair u8 i64)]))'
run_both 42 '(deftrait Item [Self]) (impl Item u8) (deftrait Mark [Self]) (impl [(T Item)] Mark (slice T)) (defn answer [(T Mark)] [] (-> i64) 42) (defn main [] (-> i64) (answer [(slice u8)]))'
compare 1 '(deftrait Item [Self]) (impl Item u8) (deftrait Mark [Self]) (impl [(T Item)] Mark (slice T)) (defn answer [(T Mark)] [] (-> i64) 42) (defn main [] (-> i64) (answer [(slice i64)]))'
run_both 42 '(deftrait Item [Self]) (impl Item i64) (deftrait Mark [Self]) (impl [(T Item)] Mark T) (defn answer [(T Mark)] [(n T)] (-> T) n) (defn main [] (-> i64) (answer 42))'
compare 1 '(deftrait Item [Self]) (impl Item u8) (deftrait Mark [Self]) (impl [(T Item)] Mark T) (defn answer [(T Mark)] [(n T)] (-> T) n) (defn main [] (-> i64) (answer 42))'
compare 1 '(module app) (module tags) (export id) (deftrait Flag [Self]) (defn id [(T Flag)] [(x T)] (-> T) x) (module app) (import "tags" :as t) (deftrait Flag [Self]) (impl Flag i64) (defn main [] (-> i64) (t/id 42))'
run_both 42 '(module app) (module metrics) (export Score score) (deftrait Score [Self] (score [(scale i64) (x Self)] (-> i64))) (module app) (import "metrics" :as m) (defn generic [(T m/Score)] [(v T)] (-> i64) (m/score 2 v)) (defn main [] (-> i64) (+ (generic (: 10 i8)) (generic (: 11 u16)))) (impl m/Score i8 (score [(n i64) (v i8)] (-> i64) (* n (cast i64 v)))) (impl m/Score u16 (score :inline (Always) [(n i64) (v u16)] (-> i64) (* n (cast i64 v))))'
run_both 42 '(module app) (module tags) (export A B f) (deftrait A [X] (f [(x X)] (-> X))) (deftrait B [Y] (f [(y Y)] (-> Y))) (module app) (import "tags" :as t :use [A B f]) (impl A i64 (f [(x i64)] (-> i64) (+ x 1))) (impl B i64 (f [(x i64)] (-> i64) 7)) (defn main [] (-> i64) (+ (t/A::f 34) (B::f 0)))'
compare 1 '(deftrait A [S] (f [(x S)] (-> i64))) (deftrait B [S] (f [(x S)] (-> i64))) (impl A i64 (f [(x i64)] (-> i64) x)) (defn main [] (-> i64) (f 42))'
compare 1 '(deftrait A [S] (f [(x S)] (-> i64))) (defn main [] (-> i64) (f 42))'
run_both 42 '(impl i64 (one :inline (Always) [] (-> i64) 1) (twice [(x i64)] (-> i64) (+ x x))) (defn main [] (-> i64) (let [(mut x) 19] (+ (twice (do (set! x (+ x 1)) x)) (i64::one) (i64::one))))'
run_both 42 '(module app) (module library) (export Box) (deftrait Flag [Self]) (impl Flag i64) (defstruct Box [T] [(value T)]) (impl [(V Flag)] (Box V) (id :inline (Hint) [(v V)] (-> V) v)) (module app) (import "library" :as l) (defn main [] (-> i64) (+ (l/Box::id [i64] 40) (l/Box::id 2)))'
run_both 42 '(deftrait A [Self] (f [(x Self)] (-> i64))) (impl A i64 (f [(x i64)] (-> i64) 2)) (impl i64 (f [(x i64)] (-> i64) 40)) (defn main [] (-> i64) (+ (f 0) (A::f 0)))'
run_both 42 '(module app) (module lib) (defn helper [] (-> i64) 42) (impl usize (read-value [] (-> i64) (helper))) (module app) (import "lib" :as l) (defn helper [] (-> i64) 0) (defn main [] (-> i64) (u64::read-value))'
compare 1 '(impl i64 (answer [] (-> i64) 42)) (defn main [] (-> i64) (answer))'
compare 1 '(impl i64 (double [(x i64)] (-> i64) (+ x x))) (defn main [] (-> i64) (double (: 21 u8)))'
run_both 42 '(defn main [] (-> i64) (identity (identity 42))) (defn identity [(x i64)] (-> i64) x)'
run_both 42 '(defn main [] (-> i64) (+ \space \newline))'
run_both 42 '(defn main [] (-> i64) (if (= (scale 3.5) 7.5) 42 1)) (defn scale [(x f32)] (-> f32) (+ (* 2.0 x) 0.5))'
run_both 42 '(defn main [] (-> i64) (cast i64 (cast f64 (half (: 85 u32))))) (defn half [(x u32)] (-> f32) (/ (cast f32 x) 2.0))'
run_both 42 '(defn main [] (-> i64) (if (= (round (: -12 i8)) -12) 42 1)) (defn round [(x i8)] (-> i8) (cast i8 (cast f64 x)))'
run_both 42 '(defn main [] (-> i64) (let [x (/ 0.0 0.0)] (if (and (!= x x) (not (= x x)) (not (<= x x))) 42 1)))'
run_both 42 '(defn main [] (-> isize) (cast isize (add (: 40 u64) (: 2 usize)))) (defn add [(a usize) (b u64)] (-> usize) (+ a b))'
compare 1 '(defn f [(x isize)] (-> usize) x)'
run_both 42 '(defn* main [] (-> i64) (let* [x 20 y (+ x 2)] (sum x y))) (defn* sum :cc (coil.cc.NativeCc::C) [(x i64) (y i64)] (-> i64) (+ x y))'
compare 1 '(defn* f [] (-> i64) (let* [x y y 1] x))'
run_both 42 '(defn main [] (-> i64) (call sum 20 22)) (defn sum [(a i64) (b i64)] (-> i64) (call + a b))'
run_both 42 '(deftrait Invoke [Self] (call [(x Self)] (-> i64)))
(impl Invoke i64 (call [(x i64)] (-> i64) x))
(defn main [] (-> i64) (Invoke::call 42))'
compare 1 '(defn call [] (-> i64) 1)'
compare 1 '(defn main [] (-> i64) (call if true 42 0))'
compare 1 '(defn main [] (-> i64) (call (main)))'
run_both 42 '(module app) (module values) (export answer) (const answer later) (const later 42) (module app) (import "values" :as v) (defn main [] (-> i64) (cast i64 (small v/answer))) (defn small [(x u8)] (-> u8) x)'
run_both 42 '(const enabled true) (const scale 0.5) (defn main [] (-> i64) (if enabled (cast i64 (* 84.0 scale)) 0))'
compare 1 '(const a b) (const b a) (defn main [] (-> i64) 0)'
run_both 42 '(const k (: 42 u8)) (const copy k) (defn main [] (-> i64) (cast i64 copy))'
compare 1 '(const k (: 42 u8)) (defn f [] (-> u64) k)'
compare 1 '(const k (: 300 u8)) (defn main [] (-> i64) 0)'
run_both 42 '(const answer (if 0 9 (: 42 u8))) (defn main [] (-> i64) (cast i64 answer))'
compare 1 '(const answer (if true 42 (runtime))) (defn runtime [] (-> i64) 2)'
compare 1 '(const answer (if false 300 (: 42 u8)))'
compare 1 '(const a 300) (defn f [] (-> u8) a)'
run_both 42 '(module app) (module values) (export enabled amount) (def enabled true) (def amount (: 42.5 f32)) (module app) (import "values" :as v) (defn main [] (-> i64) (if v/enabled (cast i64 v/amount) 0))'
run_both 42 '(const k 42) (def stored (: k i8)) (defn main [] (-> i64) (cast i64 stored))'
compare 1 '(def a 1) (defn f [] (-> u8) a)'
compare 1 '(def a 42) (const alias a) (def b alias)'
compare 1 '(def a (if true 42 b)) (def b 1)'
# Read the emitted data symbol directly through the platform C ABI.
printf '%s\n' '(def amount (: -42 i16))' > '7.static.coil'
cat > static-reader.c <<'C'
#include <stdint.h>
#define STRINGIFY_INNER(x) #x
#define STRINGIFY(x) STRINGIFY_INNER(x)
extern const int16_t amount __asm__(STRINGIFY(__USER_LABEL_PREFIX__) "coil_def._7_static.amount");
int main(void) { return amount != -42; }
C
for compiler in coil ./rewrite; do
    "$compiler" emit-obj 7.static.coil -o static.o
    cc static-reader.c static.o -o static-reader
    ./static-reader
done
run_both 42 '(const n 2) (const bytes (sizeof (array (slice i16) n))) (def total bytes) (defn main [] (-> i64) (+ total (alignof (array (ptr i32) 0)) (sizeof u16)))'
run_both 8 '(defn main [] (-> i64) (sizeof (fnptr (coil.cc.NativeCc::C) [(slice i32)] never)))'
compare 1 '(defn f [] (-> i64) (alignof (fnptr (coil.cc.NativeCc::C) [void] void)))'
compare 1 '(const size (sizeof i64)) (defn f [] (-> u8) size)'
compare 1 '(defn f [] (-> i64) (alignof (ptr missing)))'
compare 1 '(const size (sizeof u16)) (defn f [] (-> i64) (sizeof (array u8 size)))'
compare 1 '(defn f [] (-> i64) (sizeof (array i32 -1)))'
run_both 42 '(module app) (module types) (export Packet) (defstruct Packet [(flag u8) (links (array Link 2)) (tail u16)]) (defstruct Link [(next (ptr Link))]) (module app) (import "types" :as t) (const offset (offsetof t/Packet links)) (defn main [] (-> i64) (+ (sizeof t/Packet) offset 2))'
run_both 42 '(defstruct Rec [(byte u8)]) (const Rec 41) (defn main [] (-> i64) (+ Rec (sizeof Rec)))'
compare 1 '(defstruct A [(bs (array B 0))]) (defstruct B [(a A)])'
compare 1 '(defstruct A [(field (ptr Missing))])'
compare 1 '(defstruct i17 [])'
run_both 8 '(module app) (import "coil.layout" :as l) (defstruct S :layout (l/Packed) [(x u8) (y i32) (z u8)]) (defn main [] (-> i64) (+ (sizeof S) (alignof S) (offsetof S y)))'
run_both 68 '(module app) (import "coil.layout" :as l) (defstruct S :layout (l/Align 32) [(x u8) (y i32) (z u8)]) (defn main [] (-> i64) (+ (sizeof S) (alignof S) (offsetof S y)))'
run_both 20 '(module app) (import "coil.layout" :as l) (defstruct S :layout (l/Align 2) [(x u8) (y i32) (z u8)]) (defn main [] (-> i64) (+ (sizeof S) (alignof S) (offsetof S y)))'
run_both 20 '(module app) (import "coil.layout" :as l) (defstruct S :layout (l/C) [(x u8) (y i32) (z u8)]) (defn main [] (-> i64) (+ (sizeof S) (alignof S) (offsetof S y)))'
compare 1 '(module app) (import "coil.layout" :as l) (defstruct S :layout (l/Align 3) [(x u8) (y i32) (z u8)]) (defn main [] (-> i64) (+ (sizeof S) (alignof S) (offsetof S y)))'
compare 1 '(module app) (import "coil.layout" :as l) (defstruct S :layout (l/Align 0) [(x u8) (y i32) (z u8)]) (defn main [] (-> i64) (+ (sizeof S) (alignof S) (offsetof S y)))'
compare 1 '(module app) (import "coil.layout" :as l) (defstruct S :layout (l/Packed 1) [(x u8) (y i32) (z u8)]) (defn main [] (-> i64) (+ (sizeof S) (alignof S) (offsetof S y)))'
run_both 8 '(module app) (import "coil.layout" :as l) (defstruct S :layout (coil.layout.Layout::Packed) [(x u8) (y i32) (z u8)]) (defn main [] (-> i64) (+ (sizeof S) (alignof S) (offsetof S y)))'
run_both 8 '(module app) (module linked) (export Node Choice) (defstruct Node [T] [(next (ptr (Node T))) (value T)]) (defsum Choice [A B] (Left [(value A)]) (Right [(value B)])) (module app) (import "linked" :as l) (defn main [] (-> i64) (sizeof (ptr (l/Node (l/Choice i64 bool)))))'
compare 1 '(defstruct Box [T] [(value Missing)])'
compare 1 '(defsum Option [T] (Missing) (Present [(value Unknown)]))'
compare 1 '(defstruct Box [T] [(value T) (value T)])'
compare 1 '(defstruct Box [T] [(value T)]) (defstruct Uses [(p (ptr (Box i8 i32)))])'
compare 1 '(defstruct Box [T] [(value T)]) (defstruct Uses [(p (ptr Box))])'
run_both 12 '(defstruct A [(x u24) (p (ptr i129))]) (defn main [] (-> i64) (+ (offsetof A p) (sizeof u24)))'
compare 1 '(defstruct A [(x i32) (x i16)])'
compare 1 '(defstruct A [(x u16)]) (defn f [] (-> i64) (offsetof A y))'
run_both 48 '(module app) (module msg) (export Event Empty) (defstruct Pair [(x u8) (y u8)]) (defsum Event (Empty) (Batch [(pairs (array Pair 2))]) (Single [(wide i128)])) (module app) (import "msg" :as m) (defn main [] (-> i64) (+ (sizeof m/Event) (alignof m/Event)))'
run_both 40 '(defsum S (Wide [(prefix u8) (value i128)])) (defn main [] (-> i64) (sizeof S))'
compare 1 '(defsum S (A [(value T)])) (defstruct T [(s S)])'
printf '%s\n' '(defsum S (Same)) (defsum T (Same))' > input.coil
for compiler in coil ./rewrite; do
    if "$compiler" check input.coil >diagnostic 2>&1; then exit 1; fi
    grep -F 'variant' diagnostic >/dev/null
done
grep -F 'input.coil:' diagnostic >/dev/null
compare 1 '(defsum S (Bad [(value Missing)]))'
compare 0 '(defsum Maybe [T] (Empty) (Value [(item T)]))
(defn or-default [T] [(x (Maybe T)) (fallback T)] (-> T)
  (match x (Empty [] fallback) (Value [v] v)))'
compare 0 '(defsum Maybe [T] (Empty) (Value [(item T)]))
(defn present? [T] [(x (ref (Maybe T)))] (-> bool)
  (match x (Value [_] true) (_ false)))'
compare 1 '(defsum Maybe [T] (Empty) (Value [(item T)]))
(defn present? [(x (Maybe i64))] (-> bool)
  (match x (Value [_] true)))'
compare 1 '(defsum Maybe [T] (Empty) (Value [(item T)]))
(defn present? [(x (Maybe i64))] (-> bool)
  (match x (Value [] true) (_ false)))'
compare 0 '(defsum Maybe [T] (Empty) (Value [(item T)]))
(defn empty [T] [] (-> (Maybe T)) (Empty))
(defn wrap [T] [(item T)] (-> (Maybe T)) (Value item))
(defn explicit [] (-> (Maybe i64)) (Empty [i64]))
(defn inferred [] (-> i64) (let [x (Value 42)] (match x (Empty [] 0) (Value [v] v))))'
compare 1 '(defsum Maybe [T] (Empty) (Value [(item T)]))
(defn invalid [] (-> (Maybe i64)) (Value true))'
compare 0 '(defsum Maybe [T] (Nothing) (Something [(value T)]))
(defn empty [T] [] (-> (Maybe T)) (Nothing))
(defn use-empty [] (-> (Maybe i8)) (empty))'
compare 1 '(defsum PairValue [T] (Both [(first T) (second T)]))
(defn invalid [] (-> i64) (let [pair (Both 1 (: 2 i8))] 42))'
compare 0 '(defsum PairValue [T] (Both [(first T) (second T)]))
(defn make [] (-> (PairValue i8)) (Both 1 (: 2 i8)))'
compare 1 '(defsum Color (Red) (Rgb [(r i64) (g i64) (b i64)]))
(defn invalid [] (-> Color) (Rgb 1 2))'
run_both 72 '(defn main [] (-> i64) (third 9 45 72)) (defn third [(x i64) (y i64) (z i64)] (-> i64) z)'
run_both 19 '(defn main [] (-> i64) (discard false -7) 19) (defn discard [(x bool) (y i8)] (-> i8) y)'

# Validate the returned values across an independently compiled C caller.
cat > input.coil <<'COIL'
(defn single [] (-> f32) 0.1)
(defn doubleValue [] (-> f64) -1.25)
(defn narrow [] (-> i8) -128)
(defn high [] (-> u8) 255)
(defn widenSigned [(x i8)] (-> i64) (cast i64 x))
(defn widenUnsigned [(x u8)] (-> i64) (cast i64 x))
(defn truth [] (-> bool) true)
(defn lie [] (-> bool) false)
COIL
./rewrite emit-obj input.coil -o scalars.o
cat > caller.c <<'C'
#include <stdbool.h>
#include <stdint.h>
extern float single(void);
extern double doubleValue(void);
extern int8_t narrow(void);
extern uint8_t high(void);
extern int64_t widenSigned(int8_t);
extern int64_t widenUnsigned(uint8_t);
extern bool truth(void);
extern bool lie(void);
int main(void) { return single() != 0.1f || doubleValue() != -1.25 || narrow() != -128 || high() != 255 || !truth() || lie() || widenSigned(-1) != -1 || widenUnsigned(255) != 255; }
C
cc caller.c scalars.o -o caller
./caller

echo '(defn main [] (-> i64) (missing))' > input.coil
if ./rewrite emit-obj input.coil -o rejected.o >diagnostic 2>&1; then exit 1; fi
grep -F "call to undefined function" diagnostic >/dev/null
test ! -e rejected.o

# A checked library can be emitted as an object. Linking the same file as
# an executable fails without main, and preserves the previous destination.
echo '(defn helper [] (-> i64) 5)' > library.coil
./rewrite emit-obj library.coil -o library.o
printf 'previous output\n' > destination
cp destination previous
if ./rewrite build library.coil -o destination >diagnostic 2>&1; then exit 1; fi
grep -F "cc exited unsuccessfully" diagnostic >/dev/null
cmp previous destination

run_both 29 '(defn main [] (-> i64) (pick false)) (defn pick [(flag bool)] (-> i64) (if flag 17 29))'
run_both 17 '(defn main [] (-> i64) (pick -4)) (defn pick [(n i8)] (-> i64) (if n 17 29))'
run_both 29 '(defn main [] (-> i64) (pick 0)) (defn pick [(n u64)] (-> i64) (if n 17 29))'
run_both 31 '(defn main [] (-> i64) (pick true false)) (defn pick [(a bool) (b bool)] (-> i64) (if a (if b (loop-again) (do (identity 3) (identity 31))) (loop-again))) (defn identity [(x i64)] (-> i64) x) (defn loop-again [] (-> i64) (loop-again))'
run_both 8 '(defn main [] (-> i64) (f false 4)) (defn f [(flag bool) (x u8)] (-> i64) (if flag 1 x) (if flag x 1) 8)'
run_both 0 '(defn main [] (-> i64) (if true false 2) 0)'
compare 1 '(defn main [] (-> i64) (if true false 2))'
compare 1 '(defn main [] (-> i64) (if false (missing) 2))'
compare 1 '(defn main [] (-> i64) (do true))'
run_both 23 '(defn main [] (-> i64) (noop) (ignore false) 23) (defn noop [] (-> void)) (defn ignore [(x bool)] (-> void) (if x (noop) (do 2 (do))))'
compare 1 '(defn f [(x void)] (-> void) x)'
compare 1 '(defn f [] (-> i64))'
compare 1 '(defn f [] (-> i64) (do))'

run_both 42 '(defn main [] (-> i64) (let [x (identity 42) y x x 7] (let [y x] y) y)) (defn identity [(n i64)] (-> i64) n)'
run_both 42 '(defn main [] (-> i64) (let [x (if true 42 (: 0 i8))] (cast i64 x)))'
run_both 12 '(defn main [] (-> i64) (f 12)) (defn f [(x i64)] (-> i64) (let [previous x x true] (if x previous 0)))'
run_both 9 '(defn main [] (-> i64) (let [x 9] (if false (let [x false] x) true) (let [_ 3] x)))'
compare 1 '(defn main [] (-> i64) (let [x y y 3] x))'
compare 1 '(defn main [] (-> i64) (let [x 3] x) x)'
compare 1 '(defn main [] (-> i64) (let [x 3 y] x))'
compare 1 '(defn main [] (-> i64) (let [_ 1] _))'
compare 1 '(defn main [] (-> i64) (let [x (do)] 3))'
compare 1 '(defn main [] (-> i64) (let [f 3] (f))) (defn f [] (-> i64) 42)'
run_both 19 '(defn main [] (-> i64) (let [(mut x) 3 before x] (if true (set! x (f before)) (set! x 11)) (load x))) (defn f [(v i64)] (-> i64) 19)'
run_both 3 '(defn main [] (-> i64) (let [(mut x) 3 before x] (store! x 8) before))'
run_both 7 '(defn main [] (-> i64) (let [(mut x) false] (set! x true) (if x 7 4)))'
run_both 0 '(defn main [] (-> i64) (let [(mut x) 6] (set! x 4)))'
compare 1 '(defn main [] (-> i64) (let [x 1] (set! x 3)))'
printf '%s\n' '(defn f [] (-> i64) (load 42))' > input.coil
for compiler in coil ./rewrite; do
    if "$compiler" check input.coil > diagnostic 2>&1; then exit 1; fi
    grep -F 'load expects a pointer or reference, got i64' diagnostic >/dev/null
    grep -F 'input.coil:1:21' diagnostic >/dev/null
done
compare 1 '(defn main [] (-> i64) (let [x 1] (load x)))'
run_both 42 '(defn main [] (-> i64) (let [(mut x) 39] (let [x (+ x 1) _ (+ x 1)] x) (set! x (+ (load x) 3)) (load x)))'
compare 1 '(defn main [] (-> i64) (let [(mut x) 1] (let [x 2] (load x))))'
compare 0 '(defn extract [T] [(x (mut T))] (-> T) (load x))
(defn answer [] (-> i64) (let [(mut x) 42] (extract (mut x))))'
compare 0 '(defn read [(x (ref i64))] (-> i64) (load x))
(defn answer [] (-> i64) (let [(mut x) 42] (load (mut x))))'
compare 1 '(defn answer [] (-> i64) (let [x 42] (load (mut x))))'
compare 1 '(defn answer [(x (ref i64))] (-> i64) (load (mut x)))'
compare 1 '(defn main [] (-> i64) (let [(mut x) 1] (set! x true)))'
run_both 200 '(defn main [] (-> i64) (let [small (: 200 u8)] (cast i64 small)))'
run_both 1 '(defn main [] (-> i64) (cast i64 (cast u8 257)))'
run_both 255 '(defn main [] (-> i64) (cast i64 (cast i8 (: 255 u8))))'
compare 1 '(defn main [] (-> i64) (: 256 u8) 1)'
compare 1 '(defn main [] (-> i64) (: 42 bool) 1)'
compare 1 '(defn main [] (-> i64) (cast i64 true))'
compare 1 '(defn f [] (-> bool) (cast bool 1))'

run_both 120 '(defn main [] (-> i64) (fact 5)) (defn fact [(n i64)] (-> i64) (if (<= n 1) 1 (* n (fact (- n 1)))))'
run_both 9 '(defn main [] (-> i64) (- 20 6 5))'
run_both 9 '(defn main [] (-> i64) (let [(mut x) 2] (+ (do (set! x 3) x) (do (set! x (* x 2)) x))))'
run_both 11 '(defn main [] (-> i64) (if (comparisons-agree) 11 22)) (defn comparisons-agree [] (-> bool) (= (< (: -1 i8) 2) (> (: 255 u8) 2)))'
run_both 42 '(defn main [] (-> i64) (if (!= true false) (+ 9 10 11 12) 0))'
run_both 14 '(defn main [] (-> i64) (^ (& 15 12) (| 2 0)))'
run_both 253 '(defn main [] (-> i64) (cast i64 (- (: 3 i8))))'
run_both 0 '(defn main [] (-> i64) (cast i64 (+ (: 255 u8) 1)))'
compare 0 '(defn f [] (-> i8) (+ 1 (: 3 i8)))'
compare 1 '(defn f [] (-> i8) (+ 1 3))'
compare 1 '(defn f [] (-> i64) (+ true false))'
compare 1 '(defn f [] (-> i64) (< 1 2 3) 0)'
compare 1 '(defn f [] (-> u8) (- (: 3 u8)))'
run_both 7 '(defn main [] (-> i64) (cast i64 (+ (if true 3 4) (: 4 u8))))'
run_both 6 '(defn main [] (-> i64) (cast i64 (+ (let [x 4] (do x 2)) (: 4 i8))))'

run_both 24 '(defn main [] (-> i64) (let [(mut i) 0 (mut sum) 0] (while (< i 10) (set! i (+ i 1)) (when (= i 4) (continue)) (when (= i 8) (break)) (set! sum (+ sum i))) sum))'
run_both 0 '(defn main [] (-> i64) (while 0 (main)))'
run_both 37 '(defn main [] (-> i64) (loop (break 37)))'
run_both 9 '(defn main [] (-> i64) (f false)) (defn f [(flag bool)] (-> i64) (loop (if flag (break 4) (break 9))))'
run_both 13 '(defn main [] (-> i64) (let [(mut n) 2] (loop (let [inner (loop (break 13))] (unless n (break inner)) (set! n (- n 1))))))'
compare 1 '(defn main [] (-> i64) (break 2))'
compare 1 '(defn main [] (-> i64) (continue))'
compare 1 '(defn main [] (-> i64) (while false (break true)))'
compare 1 '(defn main [] (-> i64) (loop (break 4) (missing)))'
run_both 41 '(defn main [] (-> i64) (loop :outer (loop (break :outer 41))))'
run_both 7 '(defn main [] (-> i64) (let [(mut i) 0] (loop :outer (set! i (+ i 1)) (loop (when (< i 7) (continue :outer)) (break :outer i)))))'
run_both 4 '(defn main [] (-> i64) (loop (break (break 4))))'
compare 1 '(defn main [] (-> i64) (loop :one (break :two 3)))'
run_both 23 '(defn main [] (-> i64) (loop (+ 1 (break 23))))'
run_both 19 '(defn main [] (-> i64) (loop (identity (break 19)))) (defn identity [(x i64)] (-> i64) x)'
run_both 5 '(defn main [] (-> i64) (while 5)) (defn while [(n i64)] (-> i64) n)'
compare 1 '(defn main [] (-> i64) (loop (+ (break 7) 1)))'
run_both 17 '(defn main [] (-> i64) (and (or 17)))'
run_both 19 '(defn main [] (-> i64) (if (and (and) (not (or)) (not 0)) 19 0))'
run_both 2 '(defn main [] (-> i64) (let [(mut x) 0] (and (do (set! x 1) true) (do (set! x 2) false) (do (set! x 3) true)) x))'
run_both 1 '(defn main [] (-> i64) (let [(mut x) 0] (or (do (set! x 1) true) (do (set! x 2) false)) x))'
compare 1 '(defn main [] (-> i64) (and 1 2))'
compare 1 '(defn main [] (-> i64) (or true (missing)) 1)'
run_both 42 '(defn main [] (-> i64) (block :done (+ (block :done (return-from :done 40)) 2)))'
run_both 0 '(defn main [] (-> i64) (loop (break)))'
run_both 42 '(defn main [] (-> i64) (block :found (loop (return-from :found 42))))'
run_both 17 '(defn main [] (-> i64) (let [(mut n) 0] (loop (set! n (+ n 1)) (block :skip (when (< n 3) (continue)) (break 17)))))'
run_both 11 '(defn main [] (-> i64) (let [(mut n) 0] (scope :again (set! n (+ n 1)) (when (< n 2) (continue :again)) (+ 9 n))))'
run_both 7 '(defn main [] (-> i64) (f true)) (defn f [(b bool)] (-> i64) (block :x (when b (return-from :x 7)) 19))'
compare 1 '(defn main [] (-> i64) (block :x (break 1)))'
compare 1 '(defn main [] (-> i64) (scope 1 2))'
run_both 21 '(defn main [] (-> i64) (let [(mut n) 0] (do (defer (set! n (+ (* n 10) 1))) (defer (set! n (+ (* n 10) 2))) 0) n))'
run_both 19 '(defn main [] (-> i64) (let [(mut n) 19] (block :done (defer (set! n 5)) (return-from :done n))))'
run_both 42 '(defn main [] (-> i64) (let [(mut n) 0] (loop (defer (set! n 42)) (break)) n))'
run_both 3 '(defn main [] (-> i64) (let [(mut n) 0 (mut i) 0] (while (< i 3) (defer (set! n (+ n 1))) (set! i (+ i 1)) (continue)) n))'
run_both 7 '(defn main [] (-> i64) (let [(mut n) 7] (block :exit (return-from :exit 0) (defer (set! n 42)) 0) n))'
run_both 8 '(defn main [] (-> i64) (let [(mut n) 0] (do (defer (set! n (loop (break 8)))) 0) n))'
compare 1 '(defn main [] (-> i64) (loop (defer (break 3)) 0))'
compare 1 '(defn main [] (-> i64) (defer 0))'
compare 1 '(defn main [] (-> i64) (if true (defer 0) 2))'
run_both 65 '(defn main [] (-> i64) (let [(mut n) 0] (block :out (defer (set! n (+ (* 10 n) 1))) (loop (defer (set! n (+ (* 10 n) 2))) (return-from :out (do (set! n 3) 0)))) n))'
run_both 0 '(defn main [] (-> i64) (cond))'
run_both 42 '(defn main [] (-> i64) (cond false 3 false 7 42))'
run_both 7 '(defn main [] (-> i64) (cond false 3 :else 7 true (missing)))'
run_both 2 '(defn main [] (-> i64) (let [(mut n) 0] (cond (do (set! n 1) false) 0 (do (set! n 2) true) n (do (set! n 3) true) 0 0)))'
compare 1 '(defn f [] (-> i64) (cond true false 1))'
run_both 128 '(defn main [] (-> i64) (cast i64 (shift 1 7))) (defn shift [(x u8) (n u8)] (-> u8) (<< x n))'
run_both 7 '(defn main [] (-> i64) (if (= (shift -128 4) (: -8 i8)) 7 0)) (defn shift [(x i8) (n i8)] (-> i8) (>> x n))'
run_both 15 '(defn main [] (-> i64) (cast i64 (shift 240 4))) (defn shift [(x u8) (n u8)] (-> u8) (>> x n))'
compare 1 '(defn f [(x u16) (n u8)] (-> u16) (<< x n))'
run_both 10 '(defn main [] (-> i64) (/ 100 5 2))'
run_both 13 '(defn main [] (-> i64) (f -17 5)) (defn f [(x i8) (y i8)] (-> i64) (if (and (= (/ x y) (: -3 i8)) (= (% x y) (: -2 i8))) 13 0))'
run_both 127 '(defn main [] (-> i64) (f 251 2)) (defn f [(x u8) (y u8)] (-> i64) (+ (cast i64 (/ x y)) (* 2 (cast i64 (% x y)))))'
compare 1 '(defn main [] (-> i64) (% 100 7 3))'
compare 1 '(defn f [(x i64) (y u64)] (-> i64) (/ x y))'

mkdir -p package/src
(
    cd package
    printf '[package]\nname = "demo"\nentry = "custom.coil"\n' > Coil.toml
    cat > custom.coil <<'COIL'
(defn define-helper [(name Code)] (-> Code) `(defn ~name [] (-> i64) 11))
(define-helper unused-helper)
(defn main [] (-> i64) 31)
COIL
    for compiler in coil ../rewrite; do
        "$compiler" check
        status=0
        "$compiler" run || status=$?
        [ "$status" -eq 31 ]
        rm -f package-app
        "$compiler" build -o package-app
        status=0
        ./package-app || status=$?
        [ "$status" -eq 31 ]
    done
    ../rewrite emit-obj custom.coil -o package.o
    nm package.o | grep -F unused-helper >/dev/null
    cc package.o -o package-from-object
    status=0
    ./package-from-object || status=$?
    [ "$status" -eq 31 ]
    printf '[package]\nname = "demo"\n' > Coil.toml
    echo '(defn main [] (-> i64) 17)' > src/main.coil
    for compiler in coil ../rewrite; do
        "$compiler" check
        status=0
        "$compiler" run || status=$?
        [ "$status" -eq 17 ]
        rm -f package-app
        "$compiler" build -o package-app
        status=0
        ./package-app || status=$?
        [ "$status" -eq 17 ]
    done
    for entry in missing.coil src; do
        printf '[package]\nname = "demo"\nentry = "%s"\n' "$entry" > Coil.toml
        for compiler in coil ../rewrite; do
            if "$compiler" build -o rejected > diagnostic 2>&1; then exit 1; fi
            grep -F "Coil.toml: [package] entry '$entry' is not a file" diagnostic >/dev/null
            [ ! -e rejected ]
        done
    done
)
run_both 42 '(module demo.math) (defn main [] (-> i64) (+ (answer) (demo.math.answer) (demo.math/answer))) (defn answer [] (-> i64) 14)'
compare 1 '(module demo.math) (defn main [] (-> i64) (other/answer)) (defn answer [] (-> i64) 1)'
compare 1 '(module demo.math) (defn main [] (-> i64) (demo.math/main))'
compare 1 '(module demo.math) (defn answer [] (-> i64) 1) (defn demo.math.answer [] (-> i64) 2)'
compare 1 '(module "demo.math") (defn main [] (-> i64) 1)'
run_both 42 '(module app) (defn main [] (-> i64) (+ (answer) (other.read-answer))) (defn answer [] (-> i64) 12) (module other) (defn read-answer [] (-> i64) (other/answer)) (defn answer [] (-> i64) 30)'
run_both 33 '(module app) (defn main [] (-> i64) (prelude.answer)) (module prelude) (defn answer [] (-> i64) (next)) (module app) (defn next [] (-> i64) 1) (module prelude) (defn next [] (-> i64) 33)'
compare 1 '(module a) (defn main [] (-> i64) (helper)) (module b) (defn helper [] (-> i64) 7)'
compare 1 '(module a) (defn main [] (-> i64) (b/helper)) (module b) (defn helper [] (-> i64) 7)'
run_both 13 '(module a) (defn main [] (-> i64) (b.main)) (module b) (defn main [] (-> i64) 13)'
run_both 9 '(defn f [] (-> i64) 9) (module b) (defn main [] (-> i64) (f))'
run_both 27 '(module app) (module lib.math) (defn f [] (-> i64) 9) (module app) (import "lib.math" :as m :use [f]) (defn main [] (-> i64) (+ (m/f) (lib.math/f) (f)))'
run_both 12 '(module entry) (module numbers) (module entry) (import "numbers" :use [value]) (defn main [] (-> i64) (value)) (module numbers) (defn value [] (-> i64) 12)'
run_both 8 '(module entry) (module numbers) (defn value [] (-> i64) 2) (module entry) (import "numbers" :use [value]) (defn value [] (-> i64) 8) (defn main [] (-> i64) (value))'
compare 1 '(module entry) (module lib) (defn f [] (-> i64) 1) (module entry) (import "lib" :as m) (defn main [] (-> i64) (f))'
compare 1 '(module entry) (module lib) (module entry) (import "lib" :as "text")'
compare 1 '(module app) (module z) (defn f [] (-> i64) 7) (module app) (import "z" :as m) (defn probe [] (-> i64) (m/z/f))'
compare 1 '(module app) (defn main [] (-> i64) 7) (module z) (import "app" :as m) (defn probe [] (-> i64) (m/main))'
run_both 18 '(module app) (module a) (export visible) (defn hidden [] (-> i64) 9) (defn visible [] (-> i64) (a/hidden)) (module app) (import "a" :as m :use *) (defn main [] (-> i64) (+ (m/visible) (visible)))'
run_both 9 '(module app) (module a) (export) (defn hidden [] (-> i64) 9) (module app) (defn main [] (-> i64) (a.hidden))'
compare 1 '(module app) (module a) (export) (defn hidden [] (-> i64) 9) (module app) (import "a" :as m) (defn main [] (-> i64) (m/hidden))'
compare 1 '(module app) (module a) (module app) (import "a" :use [f]) (module a) (export) (defn f [] (-> i64) 1)'
compare 1 '(module app) (export undefined)'
compare 1 '(module app) (export [main]) (defn main [] (-> i64) 2)'
compare 1 '(module app) (module a) (defn f [] (-> i64) 4) (module b) (defn f [] (-> i64) 5) (module app) (import "a" :use *) (import "b" :use *) (defn main [] (-> i64) (f))'
run_both 5 '(module app) (module a) (defn f [] (-> i64) 4) (module b) (defn f [] (-> i64) 5) (module app) (import "a" :use * :exclude [f]) (import "b" :use *) (defn main [] (-> i64) (f))'
run_both 4 '(module app) (module a) (defn f [] (-> i64) 4) (module app) (import "a" :use *) (import "a" :use *) (defn main [] (-> i64) (f))'

mkdir mapped
(
    cd mapped
    cat > Coil.toml <<'TOML'
[package]
name = "mapped"
entry = "app.coil"
[modules]
"mapped.left" = "left.coil"
"mapped.right" = "right.coil"
"mapped.shared" = "shared.coil"
TOML
    echo '(module mapped.app) (import "mapped.left" :as l) (import "mapped.right" :as r) (defn main [] (-> i64) (+ (l/f) (r/f)))' > app.coil
    echo '(module mapped.left) (import "mapped.shared" :use [value]) (defn f [] (-> i64) (value))' > left.coil
    echo '(module mapped.right) (import "mapped.shared" :as s) (defn f [] (-> i64) (s/value))' > right.coil
    echo '(module mapped.shared) (export value) (defn value [] (-> i64) 19)' > shared.coil
    for compiler in coil ../rewrite; do
        "$compiler" check
        status=0
        "$compiler" run || status=$?
        [ "$status" -eq 38 ]
    done
    for broken in '(defn value [] (-> i64) (missing))' '('; do
        printf '(module mapped.shared)\n%s\n' "$broken" > shared.coil
        for compiler in coil ../rewrite; do
            if "$compiler" check >diagnostic 2>&1; then exit 1; fi
            grep -F 'shared.coil:2:' diagnostic >/dev/null
        done
    done
)

mkdir -p discovered/lib
(
    cd discovered
    cat > Coil.toml <<'TOML'
[package]
name = "discovered"
entry = "entry.coil"
source-roots = ["lib"]
[modules]
"discovered.extra" = "./lib/extra.coil"
TOML
    echo '(module discovered.app) (import "discovered.worker" :use [work]) (defn offset [] (-> i64) 9) (defn main [] (-> i64) (work))' > entry.coil
    echo '(module discovered.worker) (import "discovered.extra" :as e) (defn work [] (-> i64) (e/value))' > lib/arbitrary.coil
    echo '(module discovered.extra) (import "discovered.app" :as app) (defn value [] (-> i64) (+ 20 (app/offset)))' > lib/extra.coil
    for compiler in coil ../rewrite; do
        "$compiler" check
        status=0
        "$compiler" run || status=$?
        [ "$status" -eq 29 ]
    done
)

mkdir -p standalone/source/nested standalone/caller
echo '(module sample.app) (import "sample.worker" :as w) (defn main [] (-> i64) (w/value))' > standalone/source/entry.coil
echo '(module sample.worker) (defn value [] (-> i64) 28)' > standalone/source/nested/implementation.coil
echo '(module sample.duplicate)' > standalone/source/a.coil
echo '(module sample.duplicate)' > standalone/source/b.coil
echo '(module sample.worker) (defn value [] (-> i64) 63)' > standalone/caller/decoy.coil
(
    cd standalone/caller
    for compiler in coil ../../rewrite; do
        "$compiler" check ../source/entry.coil
        status=0
        "$compiler" run ../source/entry.coil || status=$?
        [ "$status" -eq 28 ]
    done
)

for target in nested/implementation implementation.coil; do
    printf '(import "%s")\n' "$target" > standalone/source/path-import.coil
    for compiler in coil ./rewrite; do
        if "$compiler" check standalone/source/path-import.coil >diagnostic 2>&1; then exit 1; fi
        grep -F "import paths are not supported" diagnostic >/dev/null
        grep -F "path-import.coil:1:1" diagnostic >/dev/null
    done
done

echo '(module sample.app) (import "sample.duplicate")' > standalone/source/conflict.coil
for compiler in coil ./rewrite; do
    if "$compiler" check standalone/source/conflict.coil >diagnostic 2>&1; then exit 1; fi
    grep -F "namespace 'sample.duplicate' is declared by multiple source files" diagnostic >/dev/null
    grep -F '/a.coil' diagnostic >/dev/null
    grep -F '/b.coil' diagnostic >/dev/null
done

mkdir -p dependencies/app/src dependencies/math/impl dependencies/constants/src dependencies/bare
(
    cd dependencies
    cat > app/Coil.toml <<'TOML'
[package]
name = "app"
entry = "src/main.coil"
[dependencies]
math = { path = "../math" }
constants = { path = "../constants" }
TOML
    cat > math/Coil.toml <<'TOML'
[package]
name = "math"
source-roots = ["impl"]
[dependencies]
constants = { path = "../constants" }
[modules]
"math.operations" = "impl/operations.coil"
TOML
    cat > constants/Coil.toml <<'TOML'
[package]
name = "constants"
exclude = ["src/ignored.coil"]
[dependencies]
bare = { path = "../bare" }
TOML
    echo '(module app.main) (import "math.operations" :as m) (defn main [] (-> i64) (m/answer))' > app/src/main.coil
    echo '(module math.operations) (import "constants.values" :use [value]) (defn answer [] (-> i64) (+ 2 (value)))' > math/impl/operations.coil
    echo '(module constants.values) (import "bare.base" :as b) (defn value [] (-> i64) (b/value))' > constants/src/values.coil
    echo '(module constants.values) (defn value [] (-> i64) 9)' > constants/src/ignored.coil
    echo '(module bare.base) (defn value [] (-> i64) 40)' > bare/anything.coil
    cd app
    for compiler in coil ../../rewrite; do
        "$compiler" check
        status=0
        "$compiler" run || status=$?
        [ "$status" -eq 42 ]
    done
    mkdir -p ../outside
    printf '[package]\nname = "math"\nsource-roots = ["../outside"]\n' > ../math/Coil.toml
    for compiler in coil ../../rewrite; do
        if "$compiler" check >diagnostic 2>&1; then exit 1; fi
        grep -F 'source root outside the package' diagnostic >/dev/null
    done

)

run_both 42 '(extern halt :as "exit" [i32] (-> never))
(defn first [T] [(x T) (y T)] (-> T) x)
(defn main [] (-> i64) (cast i64 (first (halt 42) (: 2 i8))))'
compare 0 '(extern halt :as "exit" [i32] (-> never))
(defn id [T] [(x T)] (-> T) x)
(defn main [] (-> i64) (let [_ (id (halt 42))] 42))'
run_both 42 '(extern halt :as "exit" [i32] (-> never))
(defn main [] (-> i64) (+ (do (defer (halt 42)) 17) 1))'
run_both 42 '(extern halt :as "exit" [i32] (-> never))
(defn stop [(status i32)] (-> never) (halt status))
(defn main [] (-> i64) (if true (stop 42) 7))'
compare 1 '(defn stop [] (-> never) 42)'
run_both 27 '(module app) (extern abs [i32] (-> i32)) (defn main [] (-> i64) (cast i64 (abs -27)))'
run_both 37 '(module app) (module lib) (extern labs [i64] (-> i64)) (extern labs [i64] (-> i64)) (module app) (import "lib" :as c) (defn main [] (-> i64) (c/labs -37))'
compare 1 '(extern labs [i64] (-> i64)) (defn main [] (-> i64) (labs false))'
compare 1 '(extern labs [i64] (-> i64)) (defn main [] (-> i64) (labs))'

echo '(module app) (extern record_value [i64 i64 i64 i64 i64 i64 i64 i64 u8 u8] (-> void)) (extern read_value [] (-> i64)) (defn main [] (-> i64) (record_value 1 2 3 4 5 6 7 8 13 17) (read_value))' > external.coil
cat > external.c <<'C'
#include <stdint.h>
static int64_t saved;
void record_value(int64_t a, int64_t b, int64_t c, int64_t d,
                  int64_t e, int64_t f, int64_t g, int64_t h,
                  uint8_t i, uint8_t j) {
    saved = a + b + c + d + e + f + g + h + i + j;
}
int64_t read_value(void) { return saved; }
C
for compiler in coil ./rewrite; do
    "$compiler" emit-obj external.coil -o external.o
    cc external.c external.o -o external-app
    status=0
    ./external-app || status=$?
    [ "$status" -eq 66 ]
done

run_both 43 '(module app) (extern magnitude :as "labs" [i64] (-> i64)) (defn main [] (-> i64) (magnitude -43))'
run_both 43 '(module app) (extern magnitude :cc (coil.cc.NativeCc::C) :as "labs" [i64] (-> i64)) (extern magnitude :as "labs" :cc (coil.cc.NativeCc::C) [i64] (-> i64)) (defn main [] (-> i64) (magnitude -43))'
run_both 24 '(module app) (import "coil.cc" :as abi) (import "coil.layout" :as layout) (defn main [] (-> i64) (+ (sizeof abi/NativeCc) (sizeof layout/Layout)))'
run_both 8 '(module app) (import "coil.cc" :as abi) (defn main [] (-> i64) (sizeof (fnptr (abi/NativeCc::Fast) [i8] void)))'
run_both 27 '(module app) (import "coil.cc" :as abi) (extern abs :cc (abi/NativeCc::C) [i32] (-> i32)) (defn main [] (-> i64) (cast i64 (abs -27)))'
run_both 27 '(module app) (import "coil.cc" :use [NativeCc]) (extern abs :cc (C) [i32] (-> i32)) (defn main [] (-> i64) (cast i64 (abs -27)))'
compare 1 '(module app) (defsum Convention (C)) (extern abs :cc (C) [i32] (-> i32))'
run_both 27 '(extern abs :cc (coil.cc.NativeCc::C) [i32] (-> i32)) (defn main [] (-> i64) (cast i64 (abs -27)))'
run_both 31 '(defn main [] (-> i64) (increment 30)) (defn increment :cc (coil.cc.NativeCc::C) [(n i64)] (-> i64) (+ n 1))'
compare 1 '(defn f :cc (coil.cc.NativeCc::C) [] (-> i64))'
compare 1 '(extern magnitude :cc (cc/unknown) [i64] (-> i64))'
compare 1 '(extern magnitude :as "" [i64] (-> i64))'

for declarations in '(extern labs [i64] (-> i64)) (extern labs [i32] (-> i32))' \
    '(extern magnitude :as "labs" [i64] (-> i64)) (extern magnitude :as "other" [i64] (-> i64))'; do
    echo "$declarations" > input.coil
    for compiler in coil ./rewrite; do
        if "$compiler" check input.coil >diagnostic 2>&1; then exit 1; fi
        grep -F "conflicting signatures" diagnostic >/dev/null
    done
done

mkdir -p mixed/src 'mixed/native files' 'mixed/include files' 'mixed/library files'
(
    cd mixed
    cat > Coil.toml <<'TOML'
[package]
name = "mixed"
entry = "src/main.coil"
[cc]
sources = ["native files/calculate.c"]
include-dirs = ["include files"]
flags = ["-DDELTA=3"]
[link]
objects = ["native files/start.o"]
search-paths = ["library files"]
libs = ["increment"]
TOML
    echo '(module mixed.main) (extern calculate [i64] (-> i64)) (defn main [] (-> i64) (calculate 10))' > src/main.coil
    echo 'long start(long); long increment(long);' > 'include files/math_parts.h'
    printf '#include "math_parts.h"\nlong calculate(long x) { return increment(start(x)) + DELTA; }\n' > 'native files/calculate.c'
    echo 'long start(long x) { return x * 3; }' > start.c
    echo 'long increment(long x) { return x + 4; }' > increment.c
    cc -c start.c -o 'native files/start.o'
    cc -c increment.c -o increment.o
    ar rcs 'library files/libincrement.a' increment.o
    for compiler in coil ../rewrite; do
        "$compiler" build -o executable
        status=0
        ./executable || status=$?
        [ "$status" -eq 37 ]
        status=0
        "$compiler" run || status=$?
        [ "$status" -eq 37 ]
    done
    cp executable previous-build
    cp 'native files/calculate.c' working.c
    printf '#error invalid native source\n' > 'native files/calculate.c'
    if ../rewrite build -o executable >diagnostic 2>&1; then exit 1; fi
    grep -F 'invalid native source' diagnostic >/dev/null
    cmp previous-build executable
    cp working.c 'native files/calculate.c'
    echo 'flags = ["-Wl,--unknown-coil-test-option"]' >> Coil.toml
    if ../rewrite build -o executable >diagnostic 2>&1; then exit 1; fi
    grep -F -- '--unknown-coil-test-option' diagnostic >/dev/null
    cmp previous-build executable
)

mkdir -p foreign-deps/app/src foreign-deps/api/src foreign-deps/base/native foreign-deps/unused/src
(
    cd foreign-deps
    cat > app/Coil.toml <<'TOML'
[package]
name = "app"
entry = "src/main.coil"
[dependencies]
api = { path = "../api" }
unused = { path = "../unused" }
TOML
    cat > api/Coil.toml <<'TOML'
[package]
name = "api"
[dependencies]
base = { path = "../base" }
[cc]
sources = ["bridge.c"]
TOML
    cat > base/Coil.toml <<'TOML'
[package]
name = "base"
[cc]
sources = ["native/value.c"]
include-dirs = ["native"]
flags = ["-DOFFSET=5"]
TOML
    cat > unused/Coil.toml <<'TOML'
[package]
name = "unused"
[link]
libs = ["missing_unused_library"]
TOML
    echo '(module app.main) (import "api.bridge" :as api) (defn main [] (-> i64) (api/read))' > app/src/main.coil
    echo '(module api.bridge) (extern read :as "foreign_bridge" [] (-> i64))' > api/src/bridge.coil
    echo 'long foreign_value(void); long foreign_bridge(void) { return foreign_value() + 1; }' > api/bridge.c
    echo '#define BASE 30' > base/native/value.h
    printf '#include <value.h>\nlong foreign_value(void) { return BASE + OFFSET; }\n' > base/native/value.c
    echo '(module unused.lib) (defn value [] (-> i64) 1)' > unused/src/lib.coil
    cd app
    for compiler in coil ../../rewrite; do
        status=0
        "$compiler" run || status=$?
        [ "$status" -eq 36 ]
    done
    echo '(module app.main) (import "unused.lib" :as missing) (defn main [] (-> i64) (missing/value))' > src/main.coil
    for compiler in coil ../../rewrite; do
        if "$compiler" build -o rejected >diagnostic 2>&1; then exit 1; fi
        grep -F 'missing_unused_library' diagnostic >/dev/null
        [ ! -e rejected ]
    done
)

run_both 17 '(defn main [] (-> i64) (|> (|>> 17)))'
run_both 12 '(defn double [(x i64)] (-> i64) (+ x x)) (defn main [] (-> i64) (|> 9 (- 3) double))'
run_both 14 '(defn double [(x i64)] (-> i64) (+ x x)) (defn main [] (-> i64) (|>> 3 (- 10) double))'
run_both 42 '(defn main [] (-> i64) (|> true (if 42 9)))'
run_both 11 '(defn answer [] (-> i64) 11) (defn main [] (-> i64) (|>> answer ()))'
run_both 21 '(defn main [] (-> i64) (let [(mut x) 0] (|>> (do (set! x (+ (* x 10) 1)) x) (+ (do (set! x (+ (* x 10) 2)) x))) x))'
compare 1 '(defn main [] (-> i64) (|> 1 ()))'
compare 1 '(defn main [] (-> i64) (|> 2 undefined-stage))'
compare 1 '(defn main [] (-> i64) (let [(mut n) 0] (& false (do (set! n 1) true)) n))'

mkdir -p ws/members/app ws/members/lib
(
    cd ws
    printf '%s\n' '[workspace]' 'name = "work"' 'members = ["members/*"]' > Coil.toml
    printf '%s\n' '[package]' 'name = "app"' 'entry = "main.coil"' '[cc]' 'sources = ["locate.c"]' > members/app/Coil.toml
    printf '%s\n' '[package]' 'name = "lib"' > members/lib/Coil.toml
    echo '(module work.app.main) (import "work.lib.values" :as v) (extern locate [] (-> i64)) (defn main [] (-> i64) (- (locate) (v/value)))' > members/app/main.coil
    echo '(module work.lib.values) (defn value [] (-> i64) 42)' > members/lib/values.coil
    printf '%s\n' '#include <unistd.h>' 'long locate(void) { return access("member-marker", F_OK) == 0 ? 42 : 99; }' > members/app/locate.c
    touch member-marker
    for compiler in coil ../rewrite; do
        "$compiler" check 2>diagnostic
        grep -F '2/2 members ok' diagnostic >/dev/null
        "$compiler" run 2>diagnostic
        grep -F '1/1 members ok' diagnostic >/dev/null
        "$compiler" build 2>diagnostic
        ./members/app/build/debug/app
        "$compiler" build -o picked 2>diagnostic
        ./picked
        rm -f picked members/app/build/debug/app
    done
    echo '(module work.lib.bad) (defn broken [] (-> i64) missing)' > members/lib/bad.coil
    for compiler in coil ../rewrite; do
        if "$compiler" check >diagnostic 2>&1; then exit 1; fi
        grep -F '1/2 members ok' diagnostic >/dev/null
        grep -F 'bad.coil' diagnostic >/dev/null
    done
)

mkdir -p default-output/src
(
    cd default-output
    echo '(defn main [] (-> i64) 0)' > 'src/multi.part.coil'
    for compiler in coil ../rewrite; do
        "$compiler" build 'src/multi.part.coil'
        ./build/debug/multi.part
        rm build/debug/multi.part
    done
    printf '%s\n' '[package]' 'name = "named-app"' 'entry = "src/multi.part.coil"' > Coil.toml
    for compiler in coil ../rewrite; do
        "$compiler" build
        ./build/debug/named-app
        "$compiler" build src/multi.part.coil
        ./build/debug/multi.part
        rm build/debug/named-app build/debug/multi.part
    done
)

run_both 42 '(defn main [] (-> i64) (twice 21))
(defn twice [(x Code)] (-> Code) (sum x x))
(defn sum [(x Code) (y Code)] (-> Code) `(+ ~x ~y))'
run_both 42 '(defn add [(x Code) & (xs Code)] (-> Code) `(+ ~x ~@xs))
(defn main [] (-> i64) (add 19 23))'
run_both 42 '(module app)
(import "coil.primitive" :as p)
(defn generated [(x Code)] (-> Code)
  (let [(mut items) (p/code-list-new) total 20 ready true name "ready"]
    (p/code-list-push! items `~total)
    (p/code-list-push! items x)
    (let [expression `(+ ~@items)]
      (p/code-list-push! items `99)
      (if (p/code-eq `(~ready ~name) `(true "ready")) expression `1))))
(defn main [] (-> i64) (generated 22))'
run_both 42 '(module app)
(import "coil.primitive" :as p)
(defn explode [(x Code)] (-> bool) (= (p/code-int x) 0))
(defn generated [(x Code)] (-> Code)
  (if (and (or true (explode x))
           (not (and false (explode x)))
           (or false (p/code-sym? x)))
      `42 `1))
(defn main [] (-> i64) (generated token))'
run_both 42 '(module app)
(defn declarations [(name Code)] (-> Code)
  `(do (do (defn ~name [] (-> i64) 42)) (do (do))))
(declarations answer)
(defn main [] (-> i64) (answer))'
run_both 42 '(module app)
(import "coil.primitive" :as p)
(defstruct Box [T] [(value T)])
(defstruct Nested [T] [(box (Box T))])
(defn unwrap [(nested (Nested i64))] (-> Code) `~(.value (.box nested)))
(defn generated [(x Code)] (-> Code)
  (let [box (Box [i64] :value (p/code-int x))
        nested (Nested [i64] :box box)]
    (unwrap nested)))
(defn main [] (-> i64) (generated 42))'
compare 1 '(module app)
(defstruct Box [T] [(value T)])
(defn unwrap [(box (Box i64))] (-> i64) (.value box))
(defn generated [(unused Code)] (-> Code) `~(unwrap (Box [bool] :value true)))
(defn main [] (-> i64) (generated 0))'
run_both 42 '(module app)
(defn generated [(unused Code)] (-> Code)
  (block :done
    (let [value (block :done (return-from :done 21) 0)]
      (for [i (range 0 3)]
        (block :inner
          (when (= i 2) (return-from :done `~(* value i)))))
      `1)))
(defn main [] (-> i64) (generated 0))'
compare 1 '(module app)
(defn generated [(unused Code)] (-> Code) (return-from :missing `42))
(defn main [] (-> i64) (generated 0))'
run_both 42 '(module app)
(defn forbidden [(n i64)] (-> bool) (= (/ 1 n) 2))
(defn staged [(unused Code)] (-> Code)
  (if (and (or false (and (not false) true))
           (not (and true (or false false) (forbidden 0)))
           (or (and true true) (forbidden 0)))
      `42
      `1))
(defn main [] (-> i64) (staged 0))'
cat > input.coil <<'COIL'
(module app)
(defsum Step (More [(value i64)]) (Done))
(defn descend [(n i64)] (-> i64)
  (if (= n 0) 42
    (let [next (More (- n 1))]
      (match next (More [value] (descend value)) (_ 0)))))
(defn staged [(unused Code)] (-> Code) `~(descend 320))
(defn main [] (-> i64) (staged 0))
COIL
for compiler in coil ./rewrite; do
    status=0
    "$compiler" run input.coil || status=$?
    [ "$status" -eq 42 ]
done
run_both 42 '(module app)
(defn count-down [(n i64)] (-> i64)
  (if (= n 0) 0 (+ 1 (count-down (- n 1)))))
(defn generated [(unused Code)] (-> Code) `~(- (count-down 160) 118))
(defn main [] (-> i64) (generated 0))'
run_both 42 '(module app)
(module values)
(export answer enabled)
(const answer (if enabled later 0))
(const later 40)
(const enabled true)
(module app)
(import "values" :as values)
(const later 99)
(defn generated [(unused Code)] (-> Code)
  (let [later 2] (if values/enabled `~(+ values/answer later) `1)))
(defn main [] (-> i64) (generated 0))'
run_both 42 '(module app)
(defn test-u64 [(x i64)] (-> bool)
  (let [high (<< (: 1 u64) (cast u64 x))
        mask (| high 3)]
    (and (> mask (: 3 u64))
         (= (>> mask 63) (: 1 u64))
         (= (cast i64 (& mask (: 3 u64))) 3)
         (> (/ high 2) (: 0 u64))
         (= (: -1 u64) (: 0xffffffffffffffff u64)))))
(defn result [(unused Code)] (-> Code) (if (test-u64 63) `42 `1))
(defn main [] (-> i64) (result 0))'
run_both 42 '(module app)
(defn narrow-ok? [] (-> bool)
  (let [small (+ (: 127 i8) 1)
        high (<< (: 1 u32) 31)
        signed (cast i32 high)]
    (and (= (cast i64 small) -128)
         (= (>> high 31) 1)
         (= (cast i64 (>> signed 31)) -1)
         (= (cast i64 (+ (: 4294967295 u32) 1)) 0))))
(defn result [(unused Code)] (-> Code) (if (narrow-ok?) `42 `1))
(defn main [] (-> i64) (result 0))'
run_both 42 '(defn with-temp [(x Code)] (-> Code) `(let [t 2] (+ t ~x)))
(defn main [] (-> i64) (let [t 40] (with-temp t)))'
compare 1 '(defn id [(x Code)] (-> Code) x) (defn main [] (-> i64) (id))'
run_both 42 '(defn later [(e Code)] (-> Code) `(defer ~e))
(defn main [] (-> i64) (let [(mut x) 0] (do (later (set! x 42)) 1) (load x)))'
run_both 42 '(defn update [(x Code) (amount Code)] (-> Code) `(set! ~x (+ (load ~x) ~amount)))
(defn main [] (-> i64)
  (let [amount 2 (mut x) 40]
    (block :done (update x amount) (return-from :done (load x)) (set! x 0) 0)))'
run_both 42 '(defn inc-code [(x Code)] (-> Code) `(+ ~x 1))
(defn twice [(x Code)] (-> Code)
  (let [part (inc-code x) rhs (let [x part] (inc-code x))] `(+ ~rhs ~part)))
(defn main [] (-> i64) (+ (twice 19) 1))'

run_both 42 '(module app)
(import "coil.primitive" :as p)
(defn middle-text [(text (slice u8))] (-> Code)
  (let [bytes (p/str-bytes text)
        inner (p/code-concat `() (p/code-slice bytes 1 (- (len text) 1)))]
    (p/code-nth (p/code-read (p/bytes->str inner) `(reader-config)) 1)))
(defn middle [(value Code)] (-> Code) (middle-text (p/code-str "x" value "y")))
(defn main [] (-> i64) (middle 42))'
run_both 42 '(module app)
(import "coil.primitive" :as p)
(defn answer [(value Code)] (-> Code)
  (p/code-nth (p/code-read (p/code-str (+ (* (len "é42") 10) (len `[x y]) (len `"text"))) `(reader-config)) 1))
(defn main [] (-> i64) (answer 0))'
compare 1 '(module app) (import "coil.primitive" :as p)
(defn bad [(value Code)] (-> Code) (p/bytes->str `[52 word]))
(defn main [] (-> i64) (bad 0))'

run_both 42 '(module app)
(import "coil.primitive" :as p)
(defn answer [(value Code)] (-> Code)
  (let [offset (- (len "é*") 1)
        byte (get "é*" offset)
        values (p/code-read (p/code-str byte) `(reader-config))]
    (get values 1)))
(defn main [] (-> i64) (answer 0))'

run_both 42 '(module app)
(import "coil.primitive" :as p)
(defn answer [(value Code)] (-> Code)
  (if (and (= (p/code-str "a" value) "a2")
           (< "a2" "a3")
           (!= true false)
           (= `(x y) `(x y)))
      `42 `7))
(defn main [] (-> i64) (answer 2))'
compare 1 '(defn bad [(value Code)] (-> Code) (if (< `a `b) `42 `7))
(defn main [] (-> i64) (bad 0))'

run_both 42 '(defn choose [(flag bool) (value Code)] (-> Code) (if flag value `7))
(defn answer [(value Code)] (-> Code) (choose true value))
(defn main [] (-> i64) (answer 42))'

run_both 42 '(module app)
(import "coil.primitive" :as p)
(defstruct Cursor [(code Code) (index i64)])
(defn make-cursor [(value Code)] (-> Cursor) (Cursor :index 1 :code `(ignore ~value)))
(defn pick [(cursor Cursor)] (-> Code) (p/code-nth (.code cursor) (.index cursor)))
(defn answer [(value Code)] (-> Code) (pick (make-cursor value)))
(defn main [] (-> i64) (answer 42))'
compare 1 '(defstruct A [(value Code)]) (defstruct B [(value Code)])
(defn pick [(a A)] (-> Code) (.value a))
(defn answer [(value Code)] (-> Code) (pick (B :value value)))
(defn main [] (-> i64) (answer 42))'
run_both 42 '(defstruct Cursor [(value Code)])
(deftrait Extract [Self] (extract [(cursor (mut Self))] (-> Code)))
(impl Extract Cursor (extract [(cursor (mut Cursor))] (-> Code) (.value (load cursor))))
(defn answer [(value Code)] (-> Code)
  (let [(mut cursor) (Cursor :value value)] (extract (mut cursor))))
(defn main [] (-> i64) (answer 42))'

run_both 42 '(module app)
(import "coil.primitive" :as p)
(defstruct Cursor [(index i64)])
(defstruct Box [(cursor Cursor)])
(defn answer [(value Code)] (-> Code)
  (let [(mut state) (Box :cursor (Cursor :index 0))
        before (load state)]
    (set! (.index (.cursor state)) 1)
    (if (= (.index (.cursor before)) 0)
      (p/code-nth `(ignore ~value) (.index (.cursor state)))
      `7)))
(defn main [] (-> i64) (answer 42))'

run_both 42 '(defstruct Cursor [(index i64)])
(defn bump [(state (mut Cursor)) (value Code)] (-> Code)
  (set! (.index state) (+ (.index (load state)) 1))
  value)
(defn forward [(state (mut Cursor)) (value Code)] (-> Code)
  (bump (mut state) value))
(defn answer [(value Code)] (-> Code)
  (let [(mut state) (Cursor :index 0)]
    (forward (mut state) value)
    (if (= (.index state) 1) value `7)))
(defn main [] (-> i64) (answer 42))'

run_both 42 '(defstruct Cursor [(index i64)])
(defstruct Box [(cursor Cursor)])
(defn bump [(index (mut i64)) (value Code)] (-> Code)
  (set! index (+ (load index) 1))
  value)
(defn forward [(state (mut Cursor)) (value Code)] (-> Code)
  (bump (mut (.index state)) value))
(defn answer [(value Code)] (-> Code)
  (let [(mut state) (Box :cursor (Cursor :index 0))]
    (forward (mut (.cursor state)) value)
    (if (= (.index (.cursor state)) 1) value `7)))
(defn main [] (-> i64) (answer 42))'

run_both 42 '(defsum Selection (Empty) (Picked [(item Code)]))
(defn make-choice [(flag bool) (x Code)] (-> Selection)
  (if flag (Picked x) (Empty)))
(defn answer [(x Code)] (-> Code)
  (match (make-choice true x)
    (Empty [] `7)
    (Picked [item] item)))
(defn main [] (-> i64) (answer 42))'

run_both 42 '(defsum Selection [T] (Empty) (Picked [(item T)]))
(defn make-choice [(flag bool) (x Code)] (-> (Selection Code))
  (if flag (Picked [Code] x) (Empty [Code])))
(defn answer [(x Code)] (-> Code)
  (match (make-choice true x)
    (Empty [] `7)
    (Picked [item] item)))
(defn main [] (-> i64) (answer 42))'
compare 1 '(defsum Selection [T] (Empty) (Picked [(item T)]))
(defn pick [(x (Selection Code))] (-> Code) (match x (Empty [] `7) (Picked [item] item)))
(defn answer [(x Code)] (-> Code) (pick (Empty [i64])))
(defn main [] (-> i64) (answer 42))'

run_both 42 '(defsum Selection [T] (Empty) (Picked [(item T)]))
(defn make-choice [(flag bool) (x Code)] (-> (Selection Code))
  (if flag (Picked x) (Empty)))
(defn choose [(x (Selection Code)) (fallback Code)] (-> Code)
  (match x (Empty [] fallback) (Picked [item] item)))
(defn answer [(x Code)] (-> Code)
  (choose (make-choice false x) (choose (make-choice true x) `7)))
(defn main [] (-> i64) (answer 42))'

run_both 42 '(module app)
(import "coil.primitive" :as p)
(defn answer [(x Code)] (-> Code)
  (let [(mut i) 0 (mut sum) 0]
    (loop
      (p/store! i (+ (p/load i) 1))
      (when (< (p/load i) 2) (continue))
      (p/store! sum (+ (p/load sum) 21))
      (when (>= (p/load i) 3) (break)))
    (if (= (p/load sum) 42) x `7)))
(defn main [] (-> i64) (answer 42))'

run_both 42 '(module app)
(import "coil.primitive" :as p)
(defn answer [(x Code)] (-> Code)
  (let [(mut enabled) true]
    (if (and (p/load enabled)
             (= (p/code-sym `key) (p/code-keyword-name `:key))
             (= (p/udiv -1 2) 9223372036854775807)
             (= (p/urem -1 10) 5))
        x `7)))
(defn main [] (-> i64) (answer 42))'

run_both 42 '(module app)
(import "coil.primitive" :as p)
(defn named? [(x Code)] (-> bool)
  (if (p/code-sym? x)
      (let [found (p/code-eq x `answer)]
        (do (and found (not false))))
      false))
(defn answer [(x Code)] (-> Code)
  (if (named? x) `42 `7))
(defn main [] (-> i64) (answer answer))'

run_both 42 '(module app)
(import "coil.primitive" :as p)
(defn scope [] (-> Code) (p/code-call-scope))
(defn site [] (-> Code) (p/code-call-site))
(defn show [] (-> Code)
  (if (and (= (p/code-source (scope)) "((generic T T) (local x) (let a a 1) (local b) (let a a 3))")
           (= (p/code-sym (p/code-nth (site) 0)) "show"))
    `42 `7))
(defn sample [T] [(x T)] (-> i64) (let [a 1 (mut b) 2] (let [a 3] (show))))
(defn main [] (-> i64) (sample 42))'

run_both 42 '(module app)
(import "coil.primitive" :as p)
(defstruct Pair [(first i64) (second i64)])
(defn answer [(x Code)] (-> Code)
  (let [number (p/code-lift (+ (p/code-int x) 2))
        truth (p/code-lift true)
        text (p/code-lift (p/code-str "key" x))
        pair (p/code-lift (Pair :second 2 :first 1))]
    (if (and (p/code-eq truth `true) (p/code-eq text `"key40")
             (p/code-eq x (p/code-lift x))
             (= (p/code-source pair) "(app.Pair :first 1 :second 2)"))
        number `7)))
(defn main [] (-> i64) (answer 40))'

run_both 42 '(module app)
(import "coil.primitive" :as p)
(defn answer [(x Code)] (-> Code)
  (let [first (p/code-hoist `key `(defn _ [(unused Code)] (-> Code) (p/code-lift (+ 20 22))))
        second (p/code-hoist `key `(defn _ [(unused Code)] (-> Code) `7))]
    `(~second 0)))
(defn main [] (-> i64) (answer 0))'

run_both 42 '(module app)
(import "coil.primitive" :as p)
(deftrait Same [Self] (same [(x Self) (y Self)] (-> bool)))
(impl Same Code (same [(x Code) (y Code)] (-> bool) (p/code-eq x y)))
(defn main [] (-> i64) 42)'

mkdir custom-prelude
(
    cd custom-prelude
    cat > Coil.toml <<'TOML'
[package]
name = "tiny"
entry = "main.coil"
[language]
stdlib = false
prelude = "tiny.core"
[modules]
"tiny.core" = "core.coil"
"coil.primitive" = "primitive.coil"
"coil.cc" = "cc.coil"
TOML
    echo '(module coil.primitive)' > primitive.coil
    echo '(module coil.cc)' > cc.coil
    echo '(module tiny.core) (defn* answer [] (-> i64) 42)' > core.coil
    for body in '(answer)' '(c/answer)'; do
        case "$body" in
            '(answer)') imports='' ;;
            *) imports='(import "tiny.core" :as c)' ;;
        esac
        echo "(module tiny.main) $imports (defn* main [] (-> i64) $body)" > main.coil
        for compiler in coil ../rewrite; do
            status=0
            "$compiler" run || status=$?
            [ "$status" -eq 42 ]
        done
    done
    echo '(module tiny.main) (import "tiny.core" :as c) (defn* main [] (-> i64) (answer))' > main.coil
    for compiler in coil ../rewrite; do
        if "$compiler" check >diagnostic 2>&1; then exit 1; fi
        grep -F 'main.coil:' diagnostic >/dev/null
    done
)

run_both 42 '(module app) (module numbers) (defn answer [] (-> i64) 42)
(module mid) (import "numbers" :reexport)
(module api) (import "mid" :use [answer] :reexport) (export answer)
(module app) (import "api" :as a) (defn main [] (-> i64) (a/answer))'
compare 1 '(module app) (module numbers) (defn hidden [] (-> i64) 42)
(module mid) (import "numbers" :use * :exclude [hidden] :reexport)
(module app) (import "mid" :use *) (defn main [] (-> i64) (hidden))'

run_both 42 '(import "coil.primitive" :as p)
(defn pick [(xs Code) (i Code)] (-> Code)
  (if (p/code-list? xs) (p/code-nth xs (p/code-int i)) xs))
(defn main [] (-> i64) (let [x 40] (+ (pick [8 x] 1) (pick 2 9))))'
run_both 42 '(import "coil.primitive" :as p)
(defn select [(xs Code) (prefix Code)] (-> Code)
  (if (p/code-vector? xs) (p/code-nth xs (p/code-count prefix)) (p/code-nth xs 0)))
(defn main [] (-> i64) (+ (select [0 40] [a]) (select (2 3) [])))'
compare 1 '(import "coil.primitive" :as p)
(defn pick [(xs Code)] (-> Code) (p/code-nth xs 1))
(defn main [] (-> i64) (pick [0]))'
run_both 42 '(import "coil.primitive" :as p)
(defn trimmed [(xs Code)] (-> Code) (p/code-slice (p/code-rest xs) 1 (p/code-count (p/code-rest xs))))
(defn main [] (-> i64) (let [v 40] (trimmed [junk junk + v 2])))'
run_both 42 '(import "coil.primitive" :as p)
(defn sum [(xs Code) (empty Code)] (-> Code) `(+ ~@(p/code-rest xs) ~@(p/code-rest empty)))
(defn main [] (-> i64) (sum (skip 40 2) []))'
compare 1 '(import "coil.primitive" :as p)
(defn bad [(xs Code)] (-> Code) (p/code-slice xs 2 1)) (defn main [] (-> i64) (bad [1 2]))'
run_both 42 '(import "coil.primitive" :as p)
(defn* tagged? [(v Code)] (-> bool)
  (and (p/code-list? v) (p/code-eq (p/code-nth v 0) `tag)))
(defn choose [(v Code)] (-> Code) (if (tagged? v) (p/code-nth v 1) v))
(defn main [] (-> i64) (+ (choose [tag 40]) (choose 2)))'
run_both 42 '(import "coil.primitive" :as p)
(defn same [(a Code) (b Code)] (-> Code) (if (p/code-eq (p/code-rest a) b) `42 `0))
(defn main [] (-> i64) (same [skip [1 2] "x" :key] ([1 2] "x" :key)))'
compare 1 '(import "coil.primitive" :as p)
(defn pred [(v Code)] (-> bool) (p/code-list? v)) (defn main [] (-> bool) (pred 42))'

run_both 42 '(import "coil.primitive" :as p)
(defn nested [(x Code)] (-> Code) ``~x)
(defn answer [(x Code)] (-> Code)
  (if (p/code-int? (p/code-nth (nested x) 1)) `42 `7))
(defn main [] (-> i64) (answer 9))'

run_both 42 '(import "coil.primitive" :as p)
(defn early-rest [& (first Code) (remaining Code)] (-> Code)
  (if (p/code-list? remaining) first `0))
(defn main [] (-> i64) (early-rest 42 7 9))'

run_both 42 '(module app)
(module library)
(export produce)
(defn helper [] (-> i64) 42)
(defn produce [] (-> Code) `(helper))
(module app)
(import "library" :use [produce])
(defn helper [] (-> i64) 7)
(defn main [] (-> i64) (produce))'

run_both 42 '(import "coil.primitive" :as p)
(defn choose [(x Code)] (-> Code)
  (if (and (not (p/code-list? x))
           (or true (p/code-sym? (p/code-nth x 100))))
      `42 `7))
(defn main [] (-> i64) (choose 9))'

run_both 42 '(import "coil.primitive" :as p)
(defn make [(x Code)] (-> Code)
  (if (p/code-eq (p/code-symbol (p/code-str "a" `:ns 42)) `ans42)
      `(+ ~x 2) `0))
(defn main [] (-> i64) (make 40))'

run_both 42 '(import "coil.primitive" :as p)
(defn make [(items Code)] (-> Code)
  (let [builder (p/code-list-new)]
    (do
      (p/code-list-push! builder `+)
      (for [i (range 0 (p/code-count items))]
        (p/code-list-push! builder (p/code-nth items i)))
      (for [i (range 1 0)] (p/code-list-push! builder `99))
      (p/code-list-done builder))))
(defn main [] (-> i64) (make (7 14 21)))'

run_both 42 '(import "coil.primitive" :as p)
(defn make [] (-> Code)
  (let [(mut idx) 0]
    (for [i (range 0 2)] (set! idx (+ (load idx) 1)))
    (let [(mut idx) 9] (store! idx 11))
    (p/code-nth `(7 8 42) (load idx))))
(defn main [] (-> i64) (make))'

run_both 42 '(import "coil.primitive" :as p)
(defn make [] (-> Code)
  (let [original `["quote\"\x01;\n" :key 0.1 c"end" -42]
        rendered (p/code-source original)
        parsed (p/code-nth (p/code-read rendered `(reader-config)) 1)]
    (if (p/code-eq parsed original) `42 `7)))
(defn main [] (-> i64) (make))'

run_both 42 '(import "coil.primitive" :as p)
(defn render [(x Code)] (-> (slice u8)) (p/code-source x))
(defn parse [(text (slice u8))] (-> Code)
  (p/code-nth (p/code-read text `(reader-config)) 1))
(defn make [] (-> Code) (parse (render `42)))
(defn main [] (-> i64) (make))'
compare 1 '(import "coil.primitive" :as p)
(defn make [] (-> Code) (p/code-copy (p/code-source `42)))
(defn main [] (-> i64) (make))'

run_both 42 '(import "coil.primitive" :as p)
(defn make [(items Code)] (-> Code)
  (let [(mut i) (when true 0) out (p/code-list-new)]
    (p/code-list-push! out `+)
    (while (< (load i) (p/code-count items))
      (let [item (p/code-nth items (load i))]
        (when (> (p/code-int item) 0) (p/code-list-push! out item)))
      (unless false (set! i (+ (load i) 1))))
    (p/code-list-done out)))
(defn main [] (-> i64) (make (7 0 14 21)))'

run_both 42 '(import "coil.primitive" :as p)
(defn make [(items Code)] (-> Code)
  (let [out (p/code-list-new) (mut visits) 0]
    (p/code-list-push! out `+)
    (for [i (range 0 (p/code-count items))]
      (do (when (= i 0) (continue))
          (when (= i 3) (break)))
      (while true (set! visits (+ (load visits) 1)) (break))
      (p/code-list-push! out (p/code-nth items i)))
    (if (= (load visits) 2) (p/code-list-done out) `0)))
(defn main [] (-> i64) (make (99 14 28 100)))'

run_both 42 '(import "coil.primitive" :as p)
(defn make [(items Code)] (-> Code)
  (let [out (p/code-list-new)]
    (p/code-list-push! out `+)
    (for [item (p/code-rest items)]
      (when (= (p/code-int item) 0) (continue))
      (when (= (p/code-int item) 100) (break))
      (p/code-list-push! out item))
    (for [item `[7]] (p/code-list-push! out item))
    (p/code-list-done out)))
(defn main [] (-> i64) (make (999 14 0 21 100 1000)))'

run_both 42 '(import "coil.primitive" :as p)
(defn make [] (-> Code)
  (let [items (p/code-concat (p/code-rest `[0 40]) `[2])
        vector (p/code-copy (p/code-list-like `[] items))]
    (if (p/code-vector? vector) (p/code-concat `(+) vector) `0)))
(defn main [] (-> i64) (make))'

run_both 42 '(import "coil.primitive" :as p)
(defn use-local [(prototype Code)] (-> Code) (p/datum->syntax prototype "captured"))
(defn use-datum [] (-> Code) (p/syntax->datum `captured))
(defn make [(x Code)] (-> Code)
  (let [fresh (p/fresh-identifier "captured")]
    `(let [~fresh ~x] (+ ~fresh (+ (use-local ~x) (use-datum))))))
(defn main [] (-> i64) (let [captured 14] (make captured)))'

run_both 42 '(module app)
(import "coil.primitive" :as p)
(defn template-name [] (-> Code) `target)
(defn choose [] (-> Code)
  (let [a (p/fresh-identifier "target") b (p/fresh-identifier "target")
        x (template-name) y (template-name)]
    (if (and (p/bound-identifier=? a a)
             (not (p/free-identifier=? a b))
             (not (p/bound-identifier=? x y))
             (p/free-identifier=? x y))
        `42 `7)))
(defn main [] (-> i64) (choose))'

run_both 42 '(import "coil.primitive" :as p)
(defn make [(x Code)] (-> Code)
  (let [items (p/code-list-new)]
    (p/code-list-push! items `+)
    (p/code-list-push! items x)
    (p/code-list-push! items `2)
    (p/code-list-done items)))
(defn main [] (-> i64) (make 40))'

run_both 42 '(import "coil.primitive" :as p)
(defn append [(out CodeBuilder) (arg Code)] (-> CodeBuilder) (p/code-list-push! out arg))
(defn finish [(out CodeBuilder)] (-> Code) (p/code-list-done out))
(defn make [(x Code)] (-> Code)
  (finish (append (append (append (p/code-list-new) `+) x) `2)))
(defn main [] (-> i64) (make 40))'

run_both 42 '(import "coil.primitive" :as p)
(defn append [(out CodeBuilder) (arg Code)] (-> i64)
  (p/code-list-push! out arg)
  (p/code-count `[a b c d e f g]))
(defn make [(x Code)] (-> Code)
  (let [items (p/code-list-new)
        a (append items `+) b (append items x) c (append items `2)]
    (if (p/code-eq (p/code-symbol "status" c) `status7)
        (p/code-list-done items) `0)))
(defn main [] (-> i64) (make 40))'

run_both 42 '(import "coil.primitive" :as p)
(defn select [(items Code) (index i64)] (-> Code) (p/code-nth items index))
(defn make [] (-> Code) (select `(7 42) (p/code-count `[x])))
(defn main [] (-> i64) (make))'

run_both 42 '(import "coil.primitive" :as p)
(defn compute-index [(items Code) (offset i64)] (-> i64)
  (- (+ (p/iadd (p/code-count items) offset) 2) (* 2 2)))
(defn make [] (-> Code)
  (p/code-nth `(7 42 9) (compute-index `[a b] 1)))
(defn main [] (-> i64) (make))'

run_both 42 '(import "coil.primitive" :as p)
(defn choose [(items Code) (i i64)] (-> Code)
  (let [below (< i (p/code-count items))]
    (if (and below (p/icmp-ge i 0)) (p/code-nth items i) `7)))
(defn make [] (-> Code)
  `(+ ~(choose `(28) 0) ~(choose `(88) 2) ~(choose `(88) (- 0 1))))
(defn main [] (-> i64) (make))'

run_both 42 '(import "coil.primitive" :as p)
(defn make [] (-> Code)
  (let [minimum (- 0 9223372036854775807 1) divisor (- 0 1)]
    (if (and (= (/ minimum divisor) minimum)
             (= (% minimum divisor) 0)
             (= (p/irem (- 0 17) 5) (- 0 2)))
      (p/code-nth `(7 42) (/ 84 42 2))
      `0)))
(defn main [] (-> i64) (make))'
compare 1 '(import "coil.primitive" :as p)
(defn make [] (-> Code) (p/code-symbol "n" (/ 42 0)))
(defn main [] (-> i64) (make))' reference-unlocated
grep -F 'division by zero at compile time' diagnostic >/dev/null
compare 1 '(import "coil.primitive" :as p)
(defn make [] (-> Code) (p/code-symbol "n" (% 42 0)))
(defn main [] (-> i64) (make))' reference-unlocated
grep -F 'remainder by zero at compile time' diagnostic >/dev/null

cat > input.coil <<'COIL'
(import "coil.primitive" :as p)
(defn make [] (-> Code)
  (let [items (p/code-list-new)
        first (p/code-list-push! items `do)
        second (p/code-list-push! items `42)
        published (p/code-list-done items)]
    (p/code-list-push! items `7)
    published))
(defn main [] (-> i64) (make))
COIL
if ./rewrite check input.coil >diagnostic 2>&1; then exit 1; fi
grep -F 'Code list builder has already been finished' diagnostic >/dev/null

run_both 42 '(module app)
(module left)
(export answer)
(defn answer [] (-> i64) 42)
(module right)
(export answer)
(defn answer [] (-> i64) 7)
(module hub)
(import "left" :reexport)
(import "right" :reexport)
(module app)
(import "hub" :as h)
(defn main [] (-> i64) (h/answer))'

run_both 42 '(module app)
(export main)
(defn local [] (-> i64) 42)
(defn main [] (-> i64) (app/local))'
compare 1 '(module app) (export main) (defn main [] (-> i64) (app/main))'

mkdir reader-project
(
    cd reader-project
    cat > Coil.toml <<'TOML'
[package]
name = "reader-fixture"
entry = "main.coil"

[readers]
".guest.coil" = "fixture.reader/reader"

[modules]
"fixture.reader" = "reader.coil"
TOML
    cat > reader.coil <<'COIL'
(module fixture.reader)
(import "coil.readers" :as readers :use [Reader Input Read]) (defstruct Decode []) (impl Reader Decode (read [(self Decode) (input Input)] (-> Read) (readers/read-all input (decode (.context input))))) (const reader (Decode))
(defn decode [(context Code)] (-> Code)
  `(do (do (module fixture.data)) (do (depends-on "input.txt"))))
COIL
    mkdir guest
    printf '; coil-module:\t fixture.data \r\n(module fixture.decoy)\n' > guest/data.guest.coil
    printf 'dependency content\n' > guest/input.txt
    printf '%s\n' '(module app) (import "fixture.data" :as guest) (defn main [] (-> i64) 42)' > main.coil
    for compiler in coil ../rewrite; do
        status=0
        "$compiler" run || status=$?
        [ "$status" -eq 42 ]
    done
    cp reader.coil reader.saved
    cat > reader.coil <<'COIL'
(module fixture.reader)
(import "coil.meta" :as meta)
(import "coil.fs" :as fs)
(import "coil.arraylist" :as al)
(import "coil.primitive" :as p)
(import "coil.slice" :as slice)
(import "coil.string" :as str)
(import "coil.alloc" :use [Allocator malloc-allocator])
(import "coil.cc" :as cc)
(defstruct Entry [(value i64) (ready bool)])
(defstruct Table [(entries (al/ArrayList Entry)) (name (slice u8))])
(defn initial [(table Table)] (-> u8)
  (get (slice/subslice (.name table) 1 3) 0))
(defn is-mark? [(byte u8)] (-> bool)
  (and (= (cast i64 byte) 35) (= (cast u8 291) #\#)))
(import "coil.readers" :as readers :use [Reader Input Read]) (defstruct Decode []) (impl Reader Decode (read [(self Decode) (input Input)] (-> Read) (readers/read-all input (decode (.context input))))) (const reader (Decode))
(defn noop [] (-> void))
(defn append-entry! [(table (mut Table)) (value i64)] (-> void)
  (push! (mut (.entries table)) (Entry :value value :ready true)))
(defn flags-ok? [(flags (mut (al/ArrayList bool)))] (-> bool)
  (let [(mut count) 0]
    (for [flag flags]
      (when flag (set! count (+ count 1))))
    (let [(mut before) (and (not (get flags 0)) (= (.len flags) 2) (= count 1))]
      (set! (.len flags) 1)
      (let [shortened (= (len flags) 1)]
        (push! (mut flags) false)
        (set! before (and before shortened (not (get flags 1)))))
      (free! (mut flags))
      (push! (mut flags) true)
      (and before (= (len flags) 1) (get flags 0)))))
(defstruct Tagged [T] [(value T)])
(defn tag [T] [(value T)] (-> (Tagged T)) (Tagged :value value))
(defn untag [T] [(item (Tagged T))] (-> T) (.value item))
(defn generics-ok? [] (-> bool)
  (let [enabled (untag [bool] (tag [bool] true))
        value (untag (tag 42))]
    (and enabled (= value 42))))
(defn buffer-ok? [(a (dyn Allocator))] (-> bool)
  (let [(mut buffer) (str/StringBuilder::new a)
        (mut flags) (al/ArrayList::new [bool] a)]
    (push! (mut flags) false)
    (push! (mut flags) true)
    (push! (mut (.bytes buffer)) #\a)
    (push! (mut buffer) #\b)
    (let [length (push-str! (mut buffer) "cd")
          text (finish! (mut buffer))]
      (and (flags-ok? (mut flags)) (= length 4) (= text "abcd")
           (= (len (.bytes buffer)) 0)))))
(defn builders-ok? [] (-> bool)
  (let [(mut items) (p/code-list-new)]
    (push! (mut items) `42)
    (p/code-eq `(~@items) `(42))))
(defn vector-sum [(items (slice i64))] (-> i64)
  (let [(mut sum) 0]
    (for [item items] (set! sum (+ sum item)))
    (if (= (len items) 0) 0 (+ sum (get items 0)))))
(defn clear-ok? [(table (mut Table))] (-> bool)
  (let [capacity (.cap (.entries table))
        was-ready (if (.ready (get (.entries table) 0)) true false)]
    (clear! (mut (.entries table)))
    (let [empty (= (len (.entries table)) 0)]
      (append-entry! (mut table) 42)
      (and was-ready empty (= (.cap (.entries table)) capacity)
           (= (.value (get (.entries table) 0)) 42)))))
(defstruct Mask [(value u64)])
(defn takes-mask [(value u64)] (-> bool) (= value 42))
(defn heap-ok? [] (-> bool)
  (let [(mut items) (al/ArrayList::new [i64] (malloc-allocator))
        mask (Mask :value 42)]
    (push! (mut items) 42)
    (let [answer (get items 0)]
      (free! (mut items))
      (if (= (len items) 0)
          (and (= answer 42) (takes-mask (.value mask)) (takes-mask 42))
          (unreachable "freed array must be empty")))))
(defn double-syntax [(syntax Code)] (-> Code) `(+ ~syntax ~syntax))
(defn expand-double [(n i64)] (-> i64) (double-syntax n))
(defn echo-number [(syntax Code)] (-> Code) `~(p/code-int syntax))
(defn inspect-code [] (-> i64)
  (let [quoted `22 alias quoted]
    (p/code-int (echo-number alias))))
(defn staged-phases-ok? [] (-> bool)
  (= (+ (expand-double 10) (inspect-code)) 42))
(defsum ZeroPayload [T] (Initial [(value T)]) (Other))
(defstruct ZeroState
  [(nested (Tagged i64)) (ready bool) (payload (ZeroPayload u32))
   (raw (ptr i8)) (callback (fnptr (cc/NativeCc::C) [] i64))])
(defn accepts-address-types [(raw (ptr i8)) (callback (fnptr (cc/NativeCc::C) [] i64))] (-> bool) true)
(impl ZeroState
  (zero-state-empty? [(value ZeroState)] (-> bool)
    (and (= (.value (.nested value)) 0) (not (.ready value))
         (accepts-address-types (.raw value) (.callback value))
         (match (.payload value)
           (Initial [field] (= field 0))
           (Other [] false)))))
(defn staged-zero-ok? [] (-> bool)
  (let [state (p/zeroed ZeroState)]
    (and (ZeroState::zero-state-empty? state) (zero-state-empty? state))))
(defstruct Accumulator [(total i64)])
(defstruct Callback [(invoke (fnptr (cc/NativeCc::C) [(ptr Accumulator) i64] i64))])
(defn accumulate [(state (ptr Accumulator)) (delta i64)] (-> i64)
  (let [address (field state total)]
    (store! address (+ (load address) delta))
    (set! (.total state) (+ (.total state) 1))
    (.total state)))
(defn install-callback! [(callback (ptr Callback))] (-> void)
  (store! (field callback invoke) (p/fnptr-of accumulate)))
(defn staged-addresses-ok? [] (-> bool)
  (let [(mut state) (p/zeroed Accumulator)
        (mut callback) (p/zeroed Callback)
        erased (p/cast (ptr i8) (mut state))]
    (install-callback! (mut callback))
    (let [function (load (field (mut callback) invoke))
          address (p/cast (ptr Accumulator) erased)]
      (and (= (p/call-ptr function address 41) 42)
           (= (.total state) 42)))))
(deftrait StagedRead [Self] (staged-read [(value Self)] (-> i64)))
(impl StagedRead Accumulator (staged-read [(value Accumulator)] (-> i64) (.total value)))
(defn read-bounded [(T StagedRead)] [(value T)] (-> i64) (staged-read value))
(defn stack-ok? [] (-> bool)
  (let [address (p/alloc-stack Accumulator)]
    (p/store! (field address total) 42)
    (= (read-bounded (p/load address)) 42)))
(defn slice-addresses-ok? [] (-> bool)
  (let [a (meta/expansion-allocator)
        source [0 20 22]
        start (p/index (data source) 1)
        bytes (p/cast (ptr i8) (data "é"))
        (mut result) (al/ArrayList::new [i64] a)]
    (and (= (load (p/index start -1)) 0)
         (= (cast i64 (load bytes)) -61)
         (= (extend! (mut result) start 2) 2)
         (= (+ (get result 0) (get result 1)) 42))))
(defn stack-byte-ok? [] (-> bool)
  (let [a (meta/expansion-allocator)
        source (p/alloc-stack u8)
        (mut bytes) (al/ArrayList::new [u8] a)]
    (p/store! source (: 195 u8))
    (let [signed (p/cast (ptr i8) source)
          end (p/index source 1)]
      (and (= (cast i64 (p/load signed)) -61)
           (= (extend! (mut bytes) (p/index end -1) 1) 1)
           (= (get bytes 0) 195)))))
(defn staged-files-ok? [] (-> bool)
  (let [a (meta/expansion-allocator)]
    (and (match (fs/read-file a "guest/input.txt")
           (Ok [bytes] (= bytes "dependency content\n"))
           (Err [_] false))
         (match (fs/read-file a "guest/absent.txt")
           (Ok [_] false)
           (Err [_] true)))))
(defn block [(value i64)] (-> i64) (+ value 1))
(defn array-pop-ok? [] (-> bool)
  (let [(mut values) (al/ArrayList::new [i64] (meta/expansion-allocator))]
    (push! (mut values) 41)
    (match (pop! (mut values))
      (Some [value]
        (and (= (block value) 42)
             (= (len values) 0)
             (match (pop! (mut values)) (None [] true) (_ false))))
      (_ false))))
(deftrait StagedMeasure [Self] (staged-measure [(value Self)] (-> i64)))
(impl StagedMeasure (slice u8)
  (staged-measure [(value (slice u8))] (-> i64) (len value)))
(impl StagedMeasure (slice i64)
  (staged-measure [(value (slice i64))] (-> i64) (get value 0)))
(defn structural-methods-ok? [] (-> bool)
  (and (= (staged-measure "abc") 3) (= (staged-measure [42]) 42)))
(defn decode [(context Code)] (-> Code)
  (let [a (meta/expansion-allocator)
        (mut table) (Table :entries (al/ArrayList::new [Entry] a) :name "a#z")]
    (noop)
    (append-entry! (mut table) 20)
    (append-entry! (mut table) 21)
    (let [xs (.entries table)]
      (set! (mut (.entries table)) 1 (Entry :value 22 :ready true))
      (if (and (array-pop-ok?) (structural-methods-ok?) (stack-byte-ok?) (staged-files-ok?) (stack-ok?) (slice-addresses-ok?) (staged-addresses-ok?) (staged-zero-ok?) (staged-phases-ok?) (heap-ok?) (= (vector-sum [10 22]) 42) (= (vector-sum []) 0) (generics-ok?) (builders-ok?) (buffer-ok? a) (is-mark? (initial table)) (= (len xs) 2) (= (+ (.value (get xs 0)) (.value (get xs 1))) 42) (clear-ok? (mut table)))
          `(module fixture.data)
          `(do (module fixture.data) (depends-on "incorrect-array-result"))))))
COIL
    for compiler in coil ../rewrite; do
        status=0
        "$compiler" run || status=$?
        [ "$status" -eq 42 ]
    done
    mv reader.saved reader.coil
    mv main.coil main.saved
    printf '%s\n' '(module app) (import "fixture.decoy" :as guest) (defn main [] (-> i64) 42)' > main.coil
    for compiler in coil ../rewrite; do
        if "$compiler" check >diagnostic 2>&1; then exit 1; fi
        grep -F 'main.coil:1:14' diagnostic >/dev/null
    done
    mv main.saved main.coil
    mv guest/input.txt guest/input.saved
    for compiler in coil ../rewrite; do
        if "$compiler" check >diagnostic 2>&1; then exit 1; fi
        grep -F 'depends-on: cannot read' diagnostic >/dev/null
        grep -F '/guest/input.txt' diagnostic >/dev/null
    done
    cat > reader.coil <<'COIL'
(module fixture.reader)
(import "coil.readers" :as readers :use [Reader Input Read]) (defstruct Decode []) (impl Reader Decode (read [(self Decode) (input Input)] (-> Read) (readers/read-all input (decode (.context input))))) (const reader (Decode))
(defn decode [(context Code)] (-> Code)
  (missing context))
COIL
    if ../rewrite check >diagnostic 2>&1; then exit 1; fi
    grep -F 'undefined compile-time function' diagnostic >/dev/null
    grep -F 'reader.coil:4:4' diagnostic >/dev/null

    printf '%s\n' '(module fixture.reader)' '(import "coil.readers" :as readers :use [Reader Input Read]) (defstruct Decode []) (impl Reader Decode (read [(self Decode) (input Input)] (-> Read) (readers/read-all input (decode (.context input))))) (const reader (Decode))' > reader.coil
    if ../rewrite check >diagnostic 2>&1; then exit 1; fi
    grep -F "undefined function 'decode'" diagnostic >/dev/null
    grep -F 'reader.coil:2:' diagnostic >/dev/null

    cat > Coil.toml <<'TOML'
[package]
name = "reader-fixture"
entry = "main.coil"
[readers]
".guest.coil" = "fixture.reader/reader"
".nested" = "fixture.nested-reader/reader"
[modules]
"fixture.reader" = "reader.coil"
"fixture.data" = "guest/data.guest.coil"
"fixture.nested-reader" = "nested.coil"
"fixture.nested" = "data.nested"
TOML
    cat > reader.coil <<'COIL'
(module fixture.reader)
(import "fixture.nested" :as nested)
(import "coil.readers" :as readers :use [Reader Input Read]) (defstruct Decode []) (impl Reader Decode (read [(self Decode) (input Input)] (-> Read) (readers/read-all input (decode (.context input))))) (const reader (Decode))
(defn decode [(context Code)] (-> Code) `(module fixture.data))
COIL
    cat > nested.coil <<'COIL'
(module fixture.nested-reader)
(import "coil.readers" :as readers :use [Reader Input Read]) (defstruct Decode []) (impl Reader Decode (read [(self Decode) (input Input)] (-> Read) (readers/read-all input (decode (.context input))))) (const reader (Decode))
(defn decode [(context Code)] (-> Code) `(module fixture.nested))
COIL
    printf ')\n' > data.nested
    status=0
    ../rewrite run || status=$?
    [ "$status" -eq 42 ]
    printf '%s\n' '(import "fixture.data" :as cycle)' >> nested.coil
    if ../rewrite check >diagnostic 2>&1; then exit 1; fi
    grep -F 'cyclic dependency while compiling reader provider' diagnostic >/dev/null
    grep -F 'nested.coil:4:1' diagnostic >/dev/null
)

mkdir include-project
(
    cd include-project
    mkdir src
    cat > src/source.coil <<'COIL'
(import "coil.primitive" :as p)
(defn included [] (-> Code)
  (if (p/code-eq `(include-str "text.txt") `"actual text") `42 `7))
(defn main [] (-> i64) (included))
COIL
    printf 'actual text' > src/text.txt
    for compiler in coil ../rewrite; do
        status=0
        "$compiler" run src/source.coil || status=$?
        [ "$status" -eq 42 ]
    done
    mv src/text.txt src/text.saved
    for compiler in coil ../rewrite; do
        if "$compiler" check src/source.coil >diagnostic 2>&1; then exit 1; fi
        grep -F "include-str: cannot read file 'text.txt'" diagnostic >/dev/null
        grep -F 'src/source.coil:3:' diagnostic >/dev/null
    done
)

mkdir code-read-project
(
    cd code-read-project
    cat > Coil.toml <<'TOML'
[package]
name = "code-read-fixture"
entry = "main.coil"
[readers]
".guest" = "fixture.reader/reader"
[modules]
"fixture.data" = "data.guest"
TOML
    cat > reader.coil <<'COIL'
(module fixture.reader)
(import "coil.primitive" :as p)
(import "coil.readers" :as readers :use [Reader Input Read]) (defstruct Decode []) (impl Reader Decode (read [(self Decode) (input Input)] (-> Read) (readers/read-all input (decode (.context input))))) (const reader (Decode))
(defn decode [(context Code)] (-> Code)
  (let [source (p/code-nth context 2)]
    (if (= (p/code-str source) "other")
      (p/error (p/code-str "unexpected guest token: " source))
      (p/code-read source `(reader-config :unquote #\^ :splice #\@)))))
COIL
    cat > data.guest <<'COIL'
(module fixture.data)
(export answer)
(defn value [(x Code)] (-> Code) `(do ^x))
(defn answer [] (-> i64) (value 42))
COIL
    printf '%s\n' '(module app) (import "fixture.data" :as data) (defn main [] (-> i64) (data/answer))' > main.coil
    for compiler in coil ../rewrite; do
        status=0
        "$compiler" run || status=$?
        [ "$status" -eq 42 ]
    done
    printf '\n)\n' > data.guest
    if ../rewrite check >diagnostic 2>&1; then exit 1; fi
    grep -F 'data.guest:2:1' diagnostic >/dev/null
    printf 'other' > data.guest
    for compiler in coil ../rewrite; do
        if "$compiler" check >diagnostic 2>&1; then exit 1; fi
        grep -F 'unexpected guest token: other' diagnostic >/dev/null
        if [ "$compiler" = coil ]; then
            grep -F 'data.guest' diagnostic >/dev/null
        else
            grep -F 'reader.coil:7:' diagnostic >/dev/null
        fi
    done
)

mkdir debug-check-profile
(
    cd debug-check-profile
    cat > Coil.toml <<'TOML'
[package]
name = "debug-check-profile"
entry = "main.coil"
[profile.debug]
debug-checks = true
TOML
    cat > main.coil <<'COIL'
(module probe)
(import "coil.primitive" :as p)
(defn answer [(ignored Code)] (-> Code)
  (if (and (p/debug-checks?) (!= 0 1)) `42 `2))
(defn main [] (-> i64) (answer 0))
COIL
    coil build -o reference
    ../rewrite build -o built
    for exe in reference built; do
        status=0
        "./$exe" || status=$?
        [ "$status" -eq 42 ]
    done
)

mkdir toolchain-query
(
    cd toolchain-query
    cp ../rewrite ./stamped-rewrite
    printf 'fixture-digest\nignored\n' > stamped-rewrite.toolchain
    cat > main.coil <<'COIL'
(module app)
(import "coil.primitive" :as p)
(defn answer [(x Code)] (-> Code)
  (let [spec (p/program-toolchain)
        expected (p/code-str (p/target-arch) "-" (p/target-os))]
    (if (and (p/code-eq (p/code-nth spec 0) `toolchain)
             (p/code-eq (p/code-nth spec 2) `"fixture-digest")
             (p/code-eq (p/code-symbol (p/code-str (p/code-nth spec 4)))
                        (p/code-symbol expected)))
        `42 `1)))
(defn main [] (-> i64) (answer 0))
COIL
    ./stamped-rewrite build main.coil -o built
    status=0
    ./built || status=$?
    [ "$status" -eq 42 ]
)
