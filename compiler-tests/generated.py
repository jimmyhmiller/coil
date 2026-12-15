#!/usr/bin/env python3
"""Programs made of every combination of a few choices, each built and run by the
reference (`coil`) and by this compiler, which must do the same.

  bodies   A generic function that binds a T (by let, match or as a parameter) and uses
           what it bound, called at each kind of type: each way to bind, each way to use.
           A body's check settles what a name is for every instance, so an instance that
           decides for itself goes wrong at some kinds of type and not at others.
  owners   A sum that holds an owner, reached each way and matched with each pattern. Each
           owner is numbered, and the program says which were dropped twice or never.
  reads    A struct that holds owners and what owns nothing, in a def, a binding, a parameter
           or behind a reference, and each way to read a part of it.
  calls    A call of a method of a bound's trait in a generic's body, of a T reached each way
           and written each way, at kinds of type that have a method of that name of their
           own, or that point at or stand for one that has. The same with the types written
           out, and of a generic type with a method for every T and one for this T.
  steps    A pointer or reference to a T, or to an array, stepped over in a generic's body, at
           a T that is an array and at ones that are not.

Projects use few of these, and what they do not use went wrong without a word: an
owner dropped twice, a name that saw a later write, a compiler that died.

A program both build must print the same. One the reference refuses must be refused,
in whatever words (golden.sh compares those). DIFFERENT lists what is known to be
otherwise, and why; what is on the list and no longer differs is said, to be taken off.

Without --all, a slice runs: each way to bind and each way to use at least once.
Usage: compiler-tests/generated.py [bodies|owners|reads|calls|steps] [--all] [-j N] [--keep DIR] [FILTER]
FILTER: a regular expression that the case's name, such as let-mut/set, must match.
REWRITE: the compiler tested."""
import argparse, concurrent.futures, os, re, shutil, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REWRITE = os.environ.get('REWRITE', str(ROOT / 'src/compiler/build/debug/rewrite'))
CAP = str(ROOT / 'compiler-tests/capped.sh')

# ---- what is known to differ: (set, the cases, what ours does, why) ------------------

DIFFERENT = [
    ('bodies', r'(let-field|let-dot|letmut-dot)/write-(num|give)/owner', 'builds',
     "a field's owner moves out of a (mut T) parameter and the field is given another: each is dropped once"),
    ('bodies', r'(let-mut|letmut-mut|let-load|letmut-load|let-twice)/write-(num|give)/owner', 'builds',
     "what a (mut T) parameter refers to moves out whole and is given another before the function returns: each is dropped once"),
    ('owners', r'struct/\w+/struct/match', 'builds',
     "a struct's pattern inside another reads a field that owns nothing, of an owner: it takes nothing, and each is dropped once"),
    ('calls', r'\w+(-\w+)?/(bare|macro|call|sum|and|minus|equal|qualified)/(ptr|ptr-own|array)-written', 'builds',
     "a reference to a pointer or an array, with the types written out: what it refers to implements the trait, and that impl's method is called; "
     'the reference finds a method of what the pointer points at, or of the slice, and refuses to give it the reference'),
    ('steps', r'(ref|mut)/twice/array-array', 'other',
     'a step over a (ref T) and another over the result: both go as far here; the second of the reference goes over an element of the first'),
]

# ---- generic bodies ------------------------------------------------------------------

BODIES = '''(module g)
(import "coil.primitive" :as p)
(import "coil.io" :use *)
(import "coil.slice" :use *)
(defstruct P [(x i64) (y i64)])
(defstruct Own [(id i64)])
(impl Drop Own (drop [(o (mut Own))] (-> void) (do (print "drop{} " (.id o)) (do))))
(defstruct Box [T] [(tag i64) (v T)])
(deftrait Num [Self] (num [(s (ref Self))] (-> i64)))
(impl Num i64 (num [(s (ref i64))] (-> i64) (p/load s)))
(impl Num u8 (num [(s (ref u8))] (-> i64) (p/cast i64 (p/load s))))
(impl Num f64 (num [(s (ref f64))] (-> i64) (p/cast i64 (p/load s))))
(impl Num bool (num [(s (ref bool))] (-> i64) (if (p/load s) 1 0)))
(impl Num (ptr i64) (num [(s (ref (ptr i64)))] (-> i64) (p/load (p/load s))))
(impl Num P (num [(s (ref P))] (-> i64) (+ (* 100 (.x s)) (.y s))))
(impl Num Own (num [(s (ref Own))] (-> i64) (.id s)))
(impl Num (Option i64) (num [(s (ref (Option i64)))] (-> i64) (match s (Some [v] (+ 0 v)) (None [] -1))))
(impl Num (array i64 3) (num [(s (ref (array i64 3)))] (-> i64) (get s 1)))
(impl Num (slice u8) (num [(s (ref (slice u8)))] (-> i64) (len (p/load s))))
(defn onum [(T Num)] [(o (ref (Option T)))] (-> i64) (match o (Some [v] (num v)) (None [] -1)))
(defn bnum [(T Num)] [(b (ref (Box T)))] (-> i64) (num (p/field b v)))
(defn poke [T] [(t (mut T)) (u T)] (-> i64) (do (set! t u) 0))
(defn same [T] [(t T)] (-> T) t)
(defn lend [T] [(t (mut T))] (-> (mut T)) (mut t))
(defn one [] (-> (ptr i64)) (let [q (p/alloc-static i64)] (p/store! q 1) q))
(defn two [] (-> (ptr i64)) (let [q (p/alloc-static i64)] (p/store! q 2) q))
'''

# Each kind of type T is made: two values of it.
TYPES = {
    'int': ('1', '2'), 'byte': ('(: 1 u8)', '(: 2 u8)'), 'float': ('1.0', '2.0'), 'bool': ('false', 'true'),
    'ptr': ('(one)', '(two)'), 'struct': ('(P :x 1 :y 2)', '(P :x 3 :y 4)'), 'owner': ('(Own :id 1)', '(Own :id 2)'),
    'sum': ('(Some 1)', '(Some 2)'), 'array': ('(: [1 1 1] (array i64 3))', '(: [2 2 2] (array i64 3))'),
    'slice': ('"a"', '"bc"'),
}

# What the function is given, A a value of T: the argument, the storage made for it,
# and what is printed of that afterwards.
VALUE = ('A', None, None)
REF = ('a', '(mut a) A', '(num a)')
MUT = ('(mut a)', '(mut a) A', '(num a)')
OPTION = ('(Some A)', None, None)
OPTION_REF = ('o', '(mut o) (Some A)', '(onum o)')
OPTION_MUT = ('(mut o)', '(mut o) (Some A)', '(onum o)')
BOX_MUT = ('(mut b)', '(mut b) (Box :tag 0 :v A)', '(bnum b)')
BOX_OPTION = ('(mut b)', '(mut b) (Box :tag 0 :v (Some A))', '(onum (p/field b v))')
NESTED_MUT = ('(mut o)', '(mut o) (Some (Some A))', '(match o (Some [i] (onum i)) (None [] -1))')


def let(binding):
    return '(let [' + binding + '] BODY)'


def match(subject, pattern='y'):
    return '(match ' + subject + ' (Some [' + pattern + '] BODY) (None [] OTHER))'


# A way to bind y: the parameter, the body around its use, what is given, and how the
# place y came from is written afterwards (None: it can't be).
BIND = {
    'let': ('(t T)', let('y t'), VALUE, None),
    'letmut': ('(t T)', let('(mut y) t'), VALUE, None),
    'let-ref': ('(t (ref T))', let('y t'), REF, None),
    'letmut-ref': ('(t (ref T))', let('(mut y) t'), REF, None),
    'let-mut': ('(t (mut T))', let('y t'), MUT, '(set! t u)'),
    'letmut-mut': ('(t (mut T))', let('(mut y) t'), MUT, '(set! t u)'),
    'let-alias': ('(t (mut T))', let('y (mut t)'), MUT, '(set! t u)'),
    'letmut-alias': ('(t (mut T))', let('(mut y) (mut t)'), MUT, '(set! t u)'),
    'let-lent': ('(t (mut T))', let('y (lend (mut t))'), MUT, '(set! t u)'),
    'letmut-lent': ('(t (mut T))', let('(mut y) (lend (mut t))'), MUT, '(set! t u)'),
    'let-load': ('(t (mut T))', let('y (load t)'), MUT, '(set! t u)'),
    'letmut-load': ('(t (mut T))', let('(mut y) (load t)'), MUT, '(set! t u)'),
    'let-field': ('(b (mut (Box T)))', let('y (p/field b v)'), BOX_MUT, '(set! (.v b) u)'),
    'let-dot': ('(b (mut (Box T)))', let('y (.v b)'), BOX_MUT, '(set! (.v b) u)'),
    'letmut-dot': ('(b (mut (Box T)))', let('(mut y) (.v b)'), BOX_MUT, '(set! (.v b) u)'),
    'let-field-alias': ('(b (mut (Box T)))', let('y (mut (.v b))'), BOX_MUT, '(set! (.v b) u)'),
    'letmut-field-alias': ('(b (mut (Box T)))', let('(mut y) (mut (.v b))'), BOX_MUT, '(set! (.v b) u)'),
    'let-call': ('(t T)', let('y (same t)'), VALUE, None),
    'letmut-call': ('(t T)', let('(mut y) (same t)'), VALUE, None),
    'let-twice': ('(t (mut T))', let('z t y z'), MUT, '(set! t u)'),
    'letmut-let': ('(t T)', let('z t (mut y) z'), VALUE, None),
    'let-letmut': ('(t T)', let('(mut z) t y z'), VALUE, '(set! z u)'),
    'let-if': ('(t T)', let('y (if (> k 0) t (same t))'), VALUE, None),
    'match': ('(o (Option T))', match('o'), OPTION, None),
    'matchmut': ('(o (Option T))', match('o', '(mut y)'), OPTION, None),
    'match-ref': ('(o (ref (Option T)))', match('o'), OPTION_REF, None),
    'matchmut-ref': ('(o (ref (Option T)))', match('o', '(mut y)'), OPTION_REF, None),
    'match-mut': ('(o (mut (Option T)))', match('o'), OPTION_MUT, '(set! o (Some u))'),
    'matchmut-mut': ('(o (mut (Option T)))', match('o', '(mut y)'), OPTION_MUT, '(set! o (Some u))'),
    'match-load': ('(o (mut (Option T)))', match('(load o)'), OPTION_MUT, '(set! o (Some u))'),
    'match-made': ('(t T)', match('(Some t)'), VALUE, None),
    'match-local': ('(t T)', '(let [o (Some t)] ' + match('o') + ')', VALUE, None),
    'match-letmut': ('(t T)', '(let [(mut o) (Some t)] ' + match('o') + ')', VALUE, '(set! o (Some u))'),
    'match-field': ('(b (mut (Box (Option T))))', match('(p/field b v)'), BOX_OPTION, '(set! (.v b) (Some u))'),
    'match-dot': ('(b (mut (Box (Option T))))', match('(.v b)'), BOX_OPTION, '(set! (.v b) (Some u))'),
    'match-call': ('(o (Option T))', match('(same o)'), OPTION, None),
    'match-nested': ('(o (mut (Option (Option T))))', '(match o (Some [(Some [y])] BODY) (_ OTHER))', NESTED_MUT, '(set! o (Some (Some u)))'),
    'param': ('(y T)', 'BODY', VALUE, None),
    'param-ref': ('(y (ref T))', 'BODY', REF, None),
    'param-mut': ('(y (mut T))', 'BODY', MUT, None),
}

# A way to use y: the function's result, and the body. WRITE writes the place y came from.
USE = {
    'never': ('i64', '7'), 'num': ('i64', '(num y)'), 'give': ('T', 'y'), 'load': ('T', '(load y)'),
    'set': ('i64', '(do (set! y u) 7)'), 'set-num': ('i64', '(do (set! y u) (num y))'), 'set-give': ('T', '(do (set! y u) y)'),
    'store': ('i64', '(do (store! y u) 7)'), 'store-num': ('i64', '(do (store! y u) (num y))'),
    'poke': ('i64', '(do (poke (mut y) u) 7)'), 'poke-num': ('i64', '(do (poke (mut y) u) (num y))'),
    'address': ('i64', '(- (p/cast i64 y) (p/cast i64 y))'), 'deref': ('i64', '(num (p/cast (ptr T) y))'),
    'maybe-set': ('i64', '(do (when (> k 0) (set! y u)) (num y))'),
    'loop-set': ('i64', '(do (for [i (range 0 2)] (when (= i k) (set! y u))) (num y))'),
    'some': ('(Option T)', '(Some y)'), 'box': ('(Box T)', '(Box :tag 0 :v y)'),
    'write-num': ('i64', '(do WRITE (num y))'), 'write-give': ('T', '(do WRITE y)'),
    'num-set-num': ('i64', '(let [n (num y)] (set! y u) (+ (* 1000 n) (num y)))'),
    'fn': ('i64', '((fn [(n i64)] (-> i64) (+ n (num y))) 5)'),
    'again': ('T', '(let [w y] w)'), 'again-mut': ('i64', '(let [(mut w) y] (set! w u) (num w))'),
}

OTHER = {'i64': '-9', 'T': 'u', '(Option T)': '(None)', '(Box T)': '(Box :tag 9 :v u)'}
SAID = {'i64': 'r', 'T': '(num r)', '(Option T)': '(onum r)', '(Box T)': '(bnum r)'}


def body_program(bind, use, types):
    """The function that binds so and uses so, called at each of TYPES; None when the use
    writes a place the binding has none of."""
    param, around, (argument, storage, after), write = BIND[bind]
    result, body = USE[use]
    if 'WRITE' in body:
        if write is None:
            return None
        body = body.replace('WRITE', write)
    text = BODIES + '(defn f [(T Num)] [%s (u T) (k i64)] (-> %s) %s)\n' % (
        param, result, around.replace('BODY', body).replace('OTHER', OTHER[result]))
    for t in types:
        a, b = TYPES[t]
        then = ' (print "then {} " %s)' % after if after else ''
        text += '(defn at-%s [] (-> i64) (do (let [%s] (let [r (f %s %s 1)] (print "%s {} " %s))%s (print "| ")) (println "") 0))\n' % (
            t, (storage or 'none 0').replace('A', a), argument.replace('A', a), b, t, SAID[result], then)
    return text + '(defn main [] (-> i64) (do ' + ' '.join('(at-%s)' % t for t in types) + ' 0))\n'


# ---- owners in patterns ----------------------------------------------------------------

OWNERS = '''(module g)
(import "coil.primitive" :as p)
(import "coil.io" :use *)
(import "coil.slice" :use *)
(import "coil.var" :use [Var])
(defstruct Own [(id i64)])
(defn seen [] (-> (ptr (array i64 64))) (p/alloc-static (array i64 64)))
(defn made [] (-> (ptr i64)) (p/alloc-static i64 0))
(defn at [(i i64)] (-> (ptr i64)) (p/index (p/cast (ptr i64) (seen)) i))
(impl Drop Own (drop [(o (mut Own))] (-> void) (do (p/store! (at (.id o)) (+ 1 (p/load (at (.id o))))) (do))))
(defn mk [(v i64)] (-> Own) (do (p/store! (made) (+ 1 (p/load (made)))) (Own :id (p/load (made)))))
(defn eat [(o Own)] (-> i64) (.id o))
(defn peek [(o (ref Own))] (-> i64) (.id o))
(defsum Sum (One [(a Own)]) (Two [(a Own) (b i64)]) (Neither []))
(defstruct In [(tag i64) (o Own)])
(defstruct Box [T] [(tag i64) (v T)])
(defn made-of [T] [(t T)] (-> T) t)
(defn end [] (-> i64) (do (print "; made {}" (p/load (made)))
  (for [i (range 1 (+ 1 (p/load (made))))] (let [n (p/load (at i))] (when (= n 0) (print " LEAKED{}" i)) (when (> n 1) (print " TWICE{}" i)))) (println "") 0))
'''

# What holds the owner: its type, one made, its pattern around the owner's, the other arm.
HOLDER = {
    'option': ('(Option Own)', '(Some (mk 0))', '(Some [%s])', '(None [] -1)'),
    'sum': ('Sum', '(Two (mk 0) 5)', '(Two [%s _])', '(_ -1)'),
    'nested': ('(Option (Option Own))', '(Some (Some (mk 0)))', '(Some [(Some [%s])])', '(_ -1)'),
    'struct': ('(Option In)', '(Some (In :tag 1 :o (mk 0)))', '(Some [(In :o %s)])', '(None [] -1)'),
}

# Not here: an (if ...) of a name, whose owner the reference itself drops twice; and
# (take! (mut o)) of a (mut T) parameter, which leaves the caller's place holding nothing
# without a word, as it is meant to.
# A way to reach it: a function that does (or ''), and what main does. MATCH<x> is the
# match on x, HELD the holder's type and MADE one made.
REACH = {
    'local': ('', '(let [o MADE] MATCH<o>)'),
    'mutlocal': ('', '(let [(mut o) MADE] MATCH<o>)'),
    'param': ('(defn f [(o HELD)] (-> i64) MATCH<o>)', '(f MADE)'),
    'ref': ('(defn f [(o (ref HELD))] (-> i64) MATCH<o>)', '(let [o MADE] (f o))'),
    'mutref': ('(defn f [(o (mut HELD))] (-> i64) MATCH<o>)', '(let [(mut o) MADE] (f (mut o)))'),
    'field': ('', '(let [(mut b) (Box :tag 0 :v MADE)] MATCH<(p/field b v)>)'),
    'dot': ('', '(let [(mut b) (Box :tag 0 :v MADE)] MATCH<(.v b)>)'),
    'mutfield': ('(defn f [(b (mut (Box HELD)))] (-> i64) MATCH<(p/field b v)>)', '(let [(mut b) (Box :tag 0 :v MADE)] (f (mut b)))'),
    'mutdot': ('(defn f [(b (mut (Box HELD)))] (-> i64) MATCH<(.v b)>)', '(let [(mut b) (Box :tag 0 :v MADE)] (f (mut b)))'),
    'refdot': ('(defn f [(b (ref (Box HELD)))] (-> i64) MATCH<(.v b)>)', '(let [b (Box :tag 0 :v MADE)] (f b))'),
    'load': ('(defn f [(o (mut HELD))] (-> i64) MATCH<(load o)>)', '(let [(mut o) MADE] (f (mut o)))'),
    'loadlocal': ('', '(let [(mut o) MADE] MATCH<(load o)>)'),
    'ptrload': ('(defn f [(o (ptr HELD))] (-> i64) MATCH<(load o)>)', '(let [o (p/alloc-stack HELD)] (p/store! o MADE) (f o))'),
    'static': ('(defn cell [] (-> (ptr HELD)) (p/alloc-static HELD))', '(do (p/store! (cell) MADE) MATCH<(load (cell))>)'),
    'elem': ('', '(let [(mut xs) (: [MADE] (array HELD 1))] MATCH<(get xs 0)>)'),
    # A pointer is no sum, however it is come by.
    'ptr': ('(defn f [(o (ptr HELD))] (-> i64) MATCH<o>)', '(let [o (p/alloc-stack HELD)] (p/store! o MADE) (f o))'),
    'ptrlocal': ('', '(let [o (p/alloc-stack HELD)] (p/store! o MADE) MATCH<o>)'),
    'ptrfield': ('(defn f [(b (ptr (Box HELD)))] (-> i64) MATCH<(p/field b v)>)', '(let [b (p/alloc-stack (Box HELD))] (p/store! b (Box :tag 0 :v MADE)) (f b))'),
    'ptrindex': ('(defn f [(o (ptr HELD))] (-> i64) MATCH<(p/index o 0)>)', '(let [o (p/alloc-stack HELD)] (p/store! o MADE) (f o))'),
    'varcell': ('(def held (Var :cell (p/alloc-static HELD)))', '(do (p/store! (.cell held) MADE) MATCH<(.cell held)>)'),
    'varload': ('(def held (Var :cell (p/alloc-static HELD)))', '(do (p/store! (.cell held) MADE) MATCH<(load (.cell held))>)'),
    'ptrref': ('(defn f [(o (ref HELD))] (-> i64) MATCH<o>)', '(let [o (p/alloc-stack HELD)] (p/store! o MADE) (f o))'),
    'call': ('', 'MATCH<(made-of MADE)>'),
    'made': ('', 'MATCH<MADE>'),
    'take': ('', '(let [(mut o) MADE] MATCH<(take! (mut o))>)'),
    'alias': ('', '(let [o MADE q o] MATCH<q>)'),
    'mutalias': ('', '(let [(mut o) MADE q (mut o)] MATCH<q>)'),
    'mutname': ('', '(let [(mut o) MADE (mut q) (mut o)] MATCH<q>)'),
    'do': ('', '(let [o MADE] MATCH<(do o)>)'),
}

# A pattern for the owner, and what the arm does.
TAKE = {
    'name-none': ('v', '7'), 'name-read': ('v', '(.id v)'), 'name-peek': ('v', '(peek v)'), 'name-eat': ('v', '(eat v)'),
    'name-let': ('v', '(let [w v] (.id w))'), 'name-letmut': ('v', '(let [(mut w) v] (set! w (mk 0)) (.id w))'),
    'name-setfield': ('v', '(do (set! (.id v) (.id v)) 7)'), 'name-set': ('v', '(do (set! v (mk 0)) 7)'),
    'mut-none': ('(mut v)', '7'), 'mut-read': ('(mut v)', '(.id v)'), 'mut-peek': ('(mut v)', '(peek v)'), 'mut-eat': ('(mut v)', '(eat v)'),
    'mut-set': ('(mut v)', '(do (set! v (mk 0)) 7)'), 'mut-store': ('(mut v)', '(do (p/store! v (mk 0)) 7)'),
    'mut-setfield': ('(mut v)', '(do (set! (.id v) (.id v)) 7)'), 'mut-take': ('(mut v)', '(eat (take! (mut v)))'),
    'as-read': ('(as v _)', '(.id v)'), 'as-eat': ('(as v _)', '(eat v)'), 'wild': ('_', '7'), 'struct': ('(Own :id v)', '(+ v 0)'),
}


def owner_program(holder, reach, take, form):
    """The holder reached so and matched so, by FORM: match, if-let or when-let."""
    held, made, around, other = HOLDER[holder]
    function, main = REACH[reach]
    pattern, body = TAKE[take]
    whole = around % pattern

    def matched(subject):
        if form == 'match':
            return '(match %s (%s %s) %s)' % (subject, whole[1:-1], body, other)
        if form == 'if-let':
            return '(if-let [%s %s] %s -1)' % (whole, subject, body)
        return '(do (when-let [%s %s] %s) 5)' % (whole, subject, body)

    def filled(text):
        return re.sub(r'MATCH<(.*)>', lambda m: matched(m[1]), text).replace('HELD', held).replace('MADE', made)

    return OWNERS + filled(function) + '\n(defn run [] (-> i64) ' + filled(main) + ')\n' \
        '(defn main [] (-> i64) (do (print "{}" (run)) (end) 0))\n'


# ---- owners in what is read ------------------------------------------------------------

# What holds owners beside what does not: a struct, one inside another, and arrays.
READS = OWNERS + '''(defstruct H [(n i64) (d Own) (some (Option i64)) (xs (array i64 2))])
(defstruct G [(m i64) (h H) (os (array Own 2))])
'''
H_VALUE = '(H :n 5 :d (Own :id 1) :some (Some 6) :xs (: [7 8] (array i64 2)))'
G_VALUE = '(G :m 4 :h ' + H_VALUE + ' :os (: [(Own :id 2) (Own :id 3)] (array Own 2)))'

# Where the G is, as g: a function around the read and what main does.
PLACE = {
    'def': ('(def g ' + G_VALUE + ') (defn f [] (-> i64) READ)', '(f)'),
    'local': ('(defn f [] (-> i64) (let [g ' + G_VALUE + '] READ))', '(f)'),
    'mutlocal': ('(defn f [] (-> i64) (let [(mut g) ' + G_VALUE + '] READ))', '(f)'),
    'param': ('(defn f [(g G)] (-> i64) READ)', '(f ' + G_VALUE + ')'),
    'ref': ('(defn f [(g (ref G))] (-> i64) READ)', '(let [x ' + G_VALUE + '] (+ (f x) (f x)))'),
    'mutref': ('(defn f [(g (mut G))] (-> i64) READ)', '(let [(mut x) ' + G_VALUE + '] (+ (f (mut x)) (f (mut x))))'),
    'ptr': ('(defn f [(g (ptr G))] (-> i64) READ)', '(let [x (p/alloc-stack G)] (p/store! x ' + G_VALUE + ') (+ (f x) (f x)))'),
}

# What is read of it: nothing that owns, but for the last, which would move an owner out.
READ = {
    'field': '(.m g)', 'deeper': '(.n (.h g))', 'dotdot': '(.. g h n)', 'owners-field': '(.id (.d (.h g)))',
    'owners-dotdot': '(.. g h d id)', 'address': '(load (p/field g m))', 'let': '(let [x (.m g)] x)', 'let-deeper': '(let [x (.n (.h g))] x)',
    'twice': '(+ (.m g) (.n (.h g)))', 'given': '(+ 0 (made-of (.m g)))', 'element': '(get (.xs (.h g)) 1)',
    'owners-element': '(.id (get (.os g) 1))', 'match': '(match (.some (.h g)) (Some [v] v) (None [] 0))',
    'match-nested': '(match (.some (.h g)) (Some [6] 1) (_ 0))', 'if': '(if (= (.m g) 4) (.n (.h g)) 0)', 'peek': '(peek (.d (.h g)))',
    'move': '(eat (.d (.h g)))', 'let-move': '(let [x (.d (.h g))] (.id x))',
}


def read_program(place, read):
    """READ of a struct that owns something, which is at PLACE. Owners 1 to 3 are made once
    and never by mk, so the program counts them itself."""
    function, main = PLACE[place]
    return READS + function.replace('READ', READ[read]) + '\n(defn main [] (-> i64) (do (p/store! (made) 3) (print "{}" %s) (end) 0))\n' % main


# ---- which method is called --------------------------------------------------------------

# A trait's method answers a number below 100 for each kind of type, and the type's own
# method of that name the same and 100 more; a function of the name, 500.
CALLS = '''(module g)
(import "coil.primitive" :as p)
(import "coil.io" :use *)
(import "coil.cc" :as cc)
(defstruct P [(x i64)])
(defstruct Q [(x i64)])
(defstruct Box [T] [(tag i64) (v T)])
(deftrait Kind [Self] (kind [(s (ref Self))] (-> i64)))
(deftrait Size [Self] (size [(s (ref Self))] (-> i64)))
(deftrait Put [Self] (put! [(s (mut Self)) (n i64)] (-> i64)))
(deftrait Say [Self] (say [(s (ref Self))] (-> i64)))
(impl [(T Kind)] Say T (say [(s (ref T))] (-> i64) (+ 1000 (kind s))))
(impl Kind i64 (kind [(s (ref i64))] (-> i64) 1)) (impl i64 (kind [(s (ref i64))] (-> i64) 101))
(impl Kind P (kind [(s (ref P))] (-> i64) 2)) (impl P (kind [(s (ref P))] (-> i64) 102))
(impl Kind Q (kind [(s (ref Q))] (-> i64) 3))
(impl [T] Kind (ptr T) (kind [(s (ref (ptr T)))] (-> i64) 4))
(impl [(const N i64)] Kind (array i64 N) (kind [(s (ref (array i64 N)))] (-> i64) 5))
(impl [T] Kind (slice T) (kind [(s (ref (slice T)))] (-> i64) 6)) (impl (slice i64) (kind [(s (slice i64))] (-> i64) 106))
(impl [T] Kind (Box T) (kind [(s (ref (Box T)))] (-> i64) 7)) (impl (Box i64) (kind [(s (ref (Box i64)))] (-> i64) 107))
(impl [T] Kind (Option T) (kind [(s (ref (Option T)))] (-> i64) 8)) (impl (Option i64) (kind [(s (ref (Option i64)))] (-> i64) 108))
(impl Size i64 (size [(s (ref i64))] (-> i64) 1)) (defn size [(n (ref i64))] (-> i64) 500)
(impl Size P (size [(s (ref P))] (-> i64) 2)) (impl P (size [(s (ref P))] (-> i64) 102))
(impl Put P (put! [(s (mut P)) (n i64)] (-> i64) (do (set! (.x s) n) 2))) (impl P (put! [(s (mut P)) (n i64)] (-> i64) (do (set! (.x s) (* 2 n)) 102)))
(impl Add P (+ [(a P) (b P)] (-> P) (P :x (+ (.x a) (.x b))))) (impl P (+ [(a P) (b P)] (-> P) (P :x 100)))
(impl Neg P (neg [(a P)] (-> P) (P :x (- 0 (.x a))))) (impl P (neg [(a P)] (-> P) (P :x 100)))
(impl Eq P (= [(a (ref P)) (b (ref P))] (-> bool) true)) (impl P (= [(a (ref P)) (b (ref P))] (-> bool) false))
(impl [T] (Box T) (pick [(b (ref (Box T)))] (-> i64) 1) (go [(b (ref (Box T)))] (-> i64) (pick b)))
(impl (Box i64) (pick [(b (ref (Box i64)))] (-> i64) 101))
(impl [T] (slice T) (pick [(s (slice T))] (-> i64) 2)) (impl (array i64 2) (pick [(s (ref (array i64 2)))] (-> i64) 102))
(defn call-kind [(x Code)] (-> Code) `(kind ~x))
(defn bound-in [(name Code) (what Code) (body Code)] (-> Code) `(let [~name ~what] ~body))
(defn same [T] [(t T)] (-> T) t)
(defn applied [T] [(t (ref T)) (f (fnptr (cc/NativeCc::C) [(ref T)] i64))] (-> i64) (p/call-ptr f t))
(defn held [] (-> (ptr i64)) (p/alloc-static i64))
(defn held-p [] (-> (ptr P)) (p/alloc-static P))
'''

# A kind of type: how it is written, and a value of it.
CALLED = {
    'int': ('i64', '7'), 'own': ('P', '(P :x 7)'), 'plain': ('Q', '(Q :x 7)'), 'ptr': ('(ptr i64)', '(held)'), 'ptr-own': ('(ptr P)', '(held-p)'),
    'array': ('(array i64 2)', '(: [7 8] (array i64 2))'), 'slice': ('(slice i64)', '(: [7 8 9] (slice i64))'),
    'box': ('(Box i64)', '(Box :tag 0 :v 7)'), 'option': ('(Option i64)', '(Some 7)'),
}

# Where the T is: the parameter, the body around the call, which is of Y, what is given, A a
# value of T, and the storage that takes.
AT = {
    'value': ('(t T)', 'CALL', 't', 'A', None), 'ref': ('(t (ref T))', 'CALL', 't', 'a', 'a A'),
    'mut': ('(t (mut T))', 'CALL', 't', '(mut a)', '(mut a) A'), 'ptr': ('(t (ptr T))', 'CALL', 't', '(p/cast (ptr X) (mut a))', '(mut a) A'),
    'let': ('(t T)', '(let [y t] CALL)', 'y', 'A', None), 'letmut': ('(t T)', '(let [(mut y) t] CALL)', 'y', 'A', None),
    'let-ref': ('(t (ref T))', '(let [y t] CALL)', 'y', 'a', 'a A'), 'macro-let': ('(t T)', '(bound-in y t CALL)', 'y', 'A', None),
    'field': ('(b (ref (Box T)))', 'CALL', '(p/field b v)', 'a', 'a (Box :tag 0 :v A)'), 'dot': ('(b (ref (Box T)))', 'CALL', '(.v b)', 'a', 'a (Box :tag 0 :v A)'),
    'match': ('(o (ref (Option T)))', '(match o (Some [y] CALL) (None [] -1))', 'y', 'a', 'a (Some A)'), 'call': ('(t T)', 'CALL', '(same t)', 'A', None),
    'fn': ('(t (ref T))', '(applied t (fn [y] CALL))', 'y', 'a', 'a A'), 'literals': ('(t T)', '(match 2 (1 -1) (_ CALL))', 't', 'A', None),
    'box': ('(t (ref (Box T)))', 'CALL', 't', 'a', 'a (Box :tag 0 :v A)'), 'option': ('(t (ref (Option T)))', 'CALL', 't', 'a', 'a (Some A)'),
    'array': ('(t (ref (array T 2)))', 'CALL', 't', 'a', 'a (: [A A] (array X 2))'), 'slice': ('(t (slice T))', 'CALL', 't', 'A2', None),
}

# A way to call: the T's bounds, and the call.
CALL = {
    'bare': ('Kind', '(kind Y)'), 'qualified': ('Kind', '(Kind::kind Y)'), 'macro': ('Kind', '(call-kind Y)'), 'call': ('Kind', '(call kind Y)'),
    'sum': ('Kind', '(+ (kind Y) (kind Y) (* 10 (kind Y)))'), 'and': ('Kind', '(if (and (> (kind Y) 0) (or (> (kind Y) 99) (= (kind Y) 1))) (kind Y) 0)'),
    'minus': ('Kind', '(- (kind Y))'), 'blanket': ('Kind', '(say Y)'), 'function': ('Size', '(size Y)'), 'put': ('Put', '(put! (mut Y) 5)'),
    'plus': ('Add Kind', '(kind (+ Y Y Y))'), 'plus-x': ('Add Into', '(into (+ Y Y Y))'), 'equal': ('Eq', '(if (= Y Y) 1 0)'), 'unequal': ('Eq', '(if (!= Y Y) 1 0)'),
    'negated': ('Neg Into', '(into (- Y))'), 'pick': ('Kind', '(pick Y)'), 'go': ('Kind', '(go Y)'), 'typed': ('Kind', '(Box::pick Y)'),
}
INTO = '(deftrait Into [Self] (into [(s Self)] (-> i64)))\n(impl Into P (into [(s P)] (-> i64) (.x s)))\n(impl Into i64 (into [(s i64)] (-> i64) s))\n'


def call_program(at, call, types, generic=True, written_out=True):
    """The GENERIC function that has its T there and calls so, at each of TYPES; and what
    the same call gives with the type WRITTEN_OUT."""
    param, around, receiver, argument, storage = AT[at]
    bounds, body = CALL[call]
    body = around.replace('CALL', body).replace('Y', receiver)
    text = CALLS + INTO + ('(defn f [(T %s)] [%s] (-> i64) %s)\n' % (bounds, param, body) if generic else '')
    for t in types:
        written, value = CALLED[t]
        fill = lambda x: x.replace('A2', '(: [%s %s] (slice %s))' % (value, value, written)).replace('A', value).replace('X', written)
        if written_out:
            text += '(defn own-%s [%s] (-> i64) %s)\n' % (t, re.sub(r'\bT\b', written, param), body)
        calls = ['(f %s)' % fill(argument)] * generic + ['(own-%s %s)' % (t, fill(argument))] * written_out
        text += '(defn at-%s [] (-> i64) (do (let [%s] (println "%s%s" %s)) 0))\n' % (
            t, fill(storage) if storage else 'none 0', t, ' {}' * len(calls), ' '.join(calls))
    return text + '(defn main [] (-> i64) (do ' + ' '.join('(at-%s)' % t for t in types) + ' 0))\n'


def call_case(case, work):
    """The differences at each kind of type, all in one program. When that is refused each
    kind is tried by itself, and the generic function apart from the one written out, as
    what one of them is refused for hides the other."""
    at, call = case
    difference, reference = compared('%s/%s/all' % case, call_program(at, call, list(CALLED)), work)
    if difference is None and reference == 'runs':
        return []
    found = []
    for t in CALLED:
        for how, parts in (('generic', (True, False)), ('written', (False, True))):
            name = '%s/%s/%s-%s' % (at, call, t, how)
            difference, _ = compared(name, call_program(at, call, [t], *parts), work)
            if difference:
                found.append((name, difference))
    return found


def call_cases(everything):
    return [(a, c) for a in AT for c in CALL] if everything else rotated(AT, CALL, lambda a, c: True, 2)


# ---- how far a pointer steps -------------------------------------------------------------

# What is stepped over: the parameter, the base, and what is given, a pointer to a T called A.
STEPPED = {
    'ptr': ('(t (ptr T))', 't', 'A'), 'ref': ('(t (ref T))', 't', '(load-ref A)'), 'mut': ('(t (mut T))', 't', '(load-ref A)'),
    'let': ('(t (ptr T))', 'y', 'A'), 'letmut': ('(t (ptr T))', '(mut m)', 'A'), 'cast': ('(t (ptr u8))', '(p/cast (ptr T) t)', '(p/cast (ptr u8) A)'),
    'array-of': ('(t (ptr (array T 2)))', 't', '(p/cast (ptr (array X 2)) A)'), 'written': ('(t (ptr (array i64 4)))', 't', '(p/cast (ptr (array i64 4)) A)'),
    'written-let': ('(t (ptr (array i64 4)))', 'y', '(p/cast (ptr (array i64 4)) A)'), 'ptr-ptr': ('(t (ptr (ptr T)))', 't', '(p/cast (ptr (ptr X)) A)'),
    'box': ('(t (ptr (Box T)))', 't', '(p/cast (ptr (Box X)) A)'),
}
# How it is stepped.
STEP = {
    'index': '(p/index BASE 1)', 'back': '(p/index BASE -1)', 'twice': '(p/index (p/index BASE 1) 1)',
    'computed': '(p/index BASE (+ n 2))', 'macro': '(step-of BASE)',
}
STEP_TYPES = {
    'int': 'i64', 'byte': 'u8', 'array': '(array i64 4)', 'bytes': '(array u8 3)', 'array-array': '(array (array i64 2) 4)', 'struct': '(Box i64)',
    'ptr': '(ptr i64)', 'slice': '(slice i64)',
}


def step_program(base, step, types):
    """How many bytes the step goes, of a pointer to each of TYPES."""
    param, what, given = STEPPED[base]
    text = '''(module g)
(import "coil.primitive" :as p)
(import "coil.io" :use *)
(defstruct Box [T] [(tag i64) (v T)])
(defn step-of [(x Code)] (-> Code) `(p/index ~x 1))
(defn f [T] [(of (ptr T)) %s (n i64)] (-> i64)
  (let [y t (mut m) t] (- (p/cast i64 (p/cast (ptr u8) %s)) (p/cast i64 (p/cast (ptr u8) t)))))
''' % (param, STEP[step].replace('BASE', what))
    for t in types:
        written = STEP_TYPES[t]
        # A (ref T) or (mut T) is a place's, which the pointer is cast to.
        argument = given.replace('(load-ref A)', 'A').replace('A', 'a').replace('X', written)
        text += '(defn at-%s [] (-> i64) (let [a (p/cast (ptr %s) (p/alloc-stack (array i64 64)))] (println "%s {}" (f a %s 0)) 0))\n' % (t, written, t, argument)
    return text + '(defn main [] (-> i64) (do ' + ' '.join('(at-%s)' % t for t in types) + ' 0))\n'


def step_case(case, work):
    base, step = case
    difference, reference = compared('%s/%s/all' % case, step_program(base, step, list(STEP_TYPES)), work)
    if difference is None and reference == 'runs':
        return []
    found = []
    for t in STEP_TYPES:
        difference, _ = compared('%s/%s/%s' % (base, step, t), step_program(base, step, [t]), work)
        if difference:
            found.append(('%s/%s/%s' % (base, step, t), difference))
    return found


def step_cases(everything):
    return [(b, s) for b in STEPPED for s in STEP] if everything else rotated(STEPPED, STEP, lambda b, s: True, 1)


# ---- running them ----------------------------------------------------------------------

def outcome(compiler, env, source, program):
    """What COMPILER makes of SOURCE: ('runs', what it prints), ('refused', its error) or
    ('dies', how)."""
    built = subprocess.run([CAP, compiler, 'build', str(source), '-o', str(program), '--quiet'],
                           env=env, capture_output=True, text=True, errors='replace')
    said = built.stdout + built.stderr
    if not program.exists():
        error = next((l for l in said.split('\n') if l.startswith('error')), '')
        panic = next((l for l in said.split('\n') if 'panic:' in l), '')
        if panic or built.returncode not in (0, 1) or not error:
            return 'dies', panic or 'exit %d: %s' % (built.returncode, said.strip()[-200:])
        return 'refused', error
    ran = subprocess.run([CAP, str(program)], env=dict(env, CAP_SECONDS='20'), capture_output=True, text=True, errors='replace')
    program.unlink()
    shutil.rmtree(str(program) + '.dSYM', ignore_errors=True)
    return 'runs', ran.stdout + ('' if ran.returncode == 0 else 'exit %d\n' % ran.returncode)


def compared(name, text, work):
    """How the two differ on the program TEXT: None when they do not, else what ours does
    (other, dies, builds, refuses) and what each said."""
    source = work / (name.replace('/', '--') + '.coil')
    source.write_text(text)
    ours_env = dict(os.environ)
    reference = outcome('coil', dict(os.environ), source, source.with_suffix('.reference'))
    ours = outcome(REWRITE, ours_env, source, source.with_suffix('.ours'))
    if ours[0] == 'dies':
        how = 'dies'
    elif reference[0] == 'refused' and ours[0] == 'refused' or reference == ours:
        source.unlink()
        return None, reference[0]
    elif reference[0] == ours[0] == 'runs':
        how = 'other'
    else:
        how = 'builds' if ours[0] == 'runs' else 'refuses'
    return (how, reference, ours), reference[0]


def body_case(case, work):
    """The differences at each kind of type. All kinds are in one program; one that is
    refused is tried without the owner, the kind a body is refused at alone, and then
    each kind by itself."""
    bind, use = case
    found = []

    def at(types, label):
        difference, reference = compared('%s/%s/%s' % (bind, use, label), body_program(bind, use, types), work)
        return difference, reference

    difference, reference = at(list(TYPES), 'all')
    if difference is None and reference == 'runs':
        return found
    plain = [t for t in TYPES if t != 'owner']
    difference, reference = at(plain, 'plain')
    kinds = ['owner'] if difference is None else list(TYPES)
    for t in kinds:
        difference, _ = at([t], t)
        if difference:
            found.append(('%s/%s/%s' % (bind, use, t), difference))
    return found


def owner_case(case, work):
    name = '/'.join(case)
    difference, _ = compared(name, owner_program(*case), work)
    return [(name, difference)] if difference else []


def rotated(first, second, usable, each):
    """Pairs with each of FIRST EACH times, each time with another of SECOND, and with each
    of SECOND at least once."""
    first, second, pairs = list(first), list(second), []
    for i, a in enumerate(first):
        fitting = [b for b in second if usable(a, b)]
        step = len(fitting) // each
        pairs += [(a, fitting[(i + k * step) % len(fitting)]) for k in range(each)]
    for b in second:
        if not any(p[1] == b for p in pairs):
            pairs.append(next((a, b) for a in first if usable(a, b)))
    return pairs


def body_cases(everything):
    usable = lambda b, u: body_program(b, u, ['int']) is not None
    return [(b, u) for b in BIND for u in USE if usable(b, u)] if everything else rotated(BIND, USE, usable, 3)


def read_case(case, work):
    name = '/'.join(case)
    difference, _ = compared(name, read_program(*case), work)
    return [(name, difference)] if difference else []


def read_cases(everything):
    return [(p, r) for p in PLACE for r in READ if everything or p in ('def', 'ref', 'local')]


def owner_cases(everything):
    if everything:
        cases = [(h, r, t, 'match') for h in HOLDER for r in REACH for t in TAKE]
        return cases + [(h, r, t, f) for f in ('if-let', 'when-let') for h in HOLDER
                        for r in ('local', 'mutlocal', 'param', 'mutref', 'made', 'take') for t in ('name-read', 'name-eat', 'mut-read', 'mut-set', 'mut-eat')]
    cases = []
    for k, (r, t) in enumerate(rotated(REACH, TAKE, lambda a, b: True, 1)):
        for h in HOLDER:
            cases.append((h, r, t, ('match', 'if-let', 'when-let')[k % 3 if h == 'nested' else 0]))
    return cases


SETS = {'bodies': (body_cases, body_case), 'owners': (owner_cases, owner_case), 'reads': (read_cases, read_case),
        'calls': (call_cases, call_case), 'steps': (step_cases, step_case)}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('words', nargs='*')
    parser.add_argument('--all', action='store_true')
    parser.add_argument('-j', type=int, default=3)
    parser.add_argument('--keep', help='the programs that differ are left in this directory')
    options = parser.parse_args()
    chosen = [w for w in options.words if w in SETS] or list(SETS)
    filters = [w for w in options.words if w not in SETS]
    failed = checked = 0
    kept = Path(options.keep) if options.keep else None
    work = kept or Path(tempfile.mkdtemp())
    work.mkdir(parents=True, exist_ok=True)
    try:
        for name in chosen:
            cases_of, run = SETS[name]
            cases = [c for c in cases_of(options.all) if all(re.search(f, '/'.join(c)) for f in filters)]
            known = [(re.compile(p), how, why) for s, p, how, why in DIFFERENT if s == name]
            met = set()
            with concurrent.futures.ThreadPoolExecutor(options.j) as pool:
                for case, found in zip(cases, pool.map(lambda c: run(c, work), cases)):
                    checked += 1
                    new = []
                    for label, (how, reference, ours) in found:
                        listed = next((k for k in known if k[0].fullmatch(label) and how == k[1]), None)
                        if listed:
                            met.add(listed)
                        else:
                            new.append((label, how, reference, ours))
                    if new:
                        failed += 1
                        for label, how, reference, ours in new:
                            print('FAIL %s %s: ours %s\n     reference %s: %s\n     ours %s: %s' % (
                                name, label, how, reference[0], reference[1].strip()[:300], ours[0], ours[1].strip()[:300]), flush=True)
                    else:
                        print('ok   %s %s' % (name, '/'.join(case)), flush=True)
            # A whole run meets everything that is listed.
            if options.all and not filters:
                for k in known:
                    if k not in met:
                        failed += 1
                        print('FAIL %s: nothing differs as listed any more: %s (%s)' % (name, k[0].pattern, k[2]))
    finally:
        if kept is None:
            shutil.rmtree(work, ignore_errors=True)
    print('generated: %d cases, %d failed' % (checked, failed))
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
