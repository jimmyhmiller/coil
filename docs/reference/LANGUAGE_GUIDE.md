# The Coil Language

Coil is a low-level, ahead-of-time compiled language with Lisp syntax. It has
structs, sum types with exhaustive `match`, Rust-style traits, explicit
allocators, and a macro system that is ordinary Coil run at compile time. The
compiler is written in Coil.

Each section opens with a program you can run with `coil run FILE.coil`, followed
by the output it prints. `scripts/docs/check-guide-examples.py` compiles and runs
every complete program here; run it after you change an example.

⚠ marks a trap. [Gotchas](#gotchas) collects them all.

Other references:

| Topic | Where |
|---|---|
| Projects, `Coil.toml`, dependencies, workspaces | [PROJECTS.md](PROJECTS.md) · `coil guide project` |
| `coil test`, property tests, fuzzing | [TESTING.md](TESTING.md) · `coil guide testing` |
| Debug checks, sanitizers, debugging allocators | [DEBUGGING.md](DEBUGGING.md) · `coil guide debugging` |
| The REPL and the in-process JIT | [STATEFUL_JIT.md](STATEFUL_JIT.md) · `coil guide jit` |
| WebAssembly | [WASM.md](WASM.md) · `coil guide wasm` |
| Metaprogram details | [METAPROGRAMS.md](METAPROGRAMS.md) |
| One namespace's API | `coil doc coil.arraylist` |

## Tour

```coil
(module example.tour)
(import "coil.alloc" :use [malloc-allocator])
(import "coil.arraylist" :use [ArrayList])

(defstruct Point [(x i64) (y i64)])
(derive Debug Point)

(impl Point
  (manhattan [(p Point)] (-> i64) (+ (abs (.x p)) (abs (.y p)))))

(defn abs [(n i64)] (-> i64) (if (< n 0) (- n) n))

(defsum Shape
  (Circle [(radius i64)])
  (Rect [(width i64) (height i64)]))

(defn area [(s Shape)] (-> i64)
  (match s
    (Circle [r] (* 3 (* r r)))
    (Rect [w h] (* w h))))

(defn main [] (-> i64)
  (let [p (Point :x 3 :y -4)
        (mut areas) (ArrayList::new [i64] (malloc-allocator))]
    (push! (mut areas) (area (Circle 2)))
    (push! (mut areas) (area (Rect :width 2 :height 5)))
    (println "{:?} is {} blocks away" p (manhattan p))
    (for [a areas] (println "area {}" a))
    (free! (mut areas))
    0))
```

```output
(Point :x 3 :y -4) is 7 blocks away
area 12
area 10
```

- Every form is `(operation argument…)`. The last expression of a body is its value.
- `main` returns an integer, which becomes the process exit status, or nothing.
- A type follows the name it describes: `(x i64)`, `(-> i64)`.
- `len`, `get` and `push!` are trait methods, and `for` walks anything
  `Iterable`, so they work on any collection that implements them.
- Definitions may appear in any order within a file.

## Values and types

| Type | Examples |
|---|---|
| Signed and unsigned integers of any width: `i8`, `i32`, `i64`, `u8`, `u64`, `i7`… | `42`, `-1`, `0xFF`, `0b1010`, `0o17`, `1_000_000` |
| Floats: `f32`, `f64` | `1.5`, `2e10` |
| `bool` | `true`, `false` |
| Characters (an integer byte value) | `#\a`, `#\space`, `#\newline`, `#\tab`, `#\u41` |
| Strings: `String`, immutable, UTF-8, static storage | `"hello\n"`, `"\x1f603;"` |
| C strings: `(ptr i8)`, NUL-terminated | `c"hello"` |
| Keywords: `Keyword`; `{}` and `{:?}` print one as written | `:fast` |
| `(ptr T)`, `(slice T)`, `(array T N)`, `(fnptr (cc/NativeCc::C) [Args…] R)` | |

A type is written as its name, `i64`; the keyword `:i64` is a Keyword constant,
not a type. `coil lint --fix` rewrites a program that still spells a type as a
keyword (`(-> :i64)`, `[(n :u8)]`) to the names.

A keyword can belong to a module, as in Clojure. `::name` is `:this.module/name`, and
`::alias/name` is `:the.module/name` for the module imported `:as alias`; an alias
nothing is imported as is an error. A module's keywords are resolved as it is read, so
one in a macro's template means what it means where the macro is written.

```coil
(module example.keywords)
(import "coil.slice" :as slice)

(defn main [] (-> i64)
  (println "{} {} {}" :fast ::fast ::slice/fast)
  0)
```

```output
:fast :example.keywords/fast :coil.slice/fast
```

An integer literal takes its width from context. A literal that does not fit its
type is a compile error. One too big for an `i64`, up to 128 bits, needs that
context: `(: 18446744073709551615 u64)`. A hex, octal or binary literal is a bit
pattern, so `0xFFFFFFFFFFFFFFFF` fills an `i64` as `-1`. The 128-bit integers,
`i128` and `u128`, work on the native, LLVM and direct WebAssembly backends.
`coil dev interp` and the interpreted metaprogram engine (`COIL_META_INTERP=1`)
reject computations with these types.
A string's escapes are `\n \t \r \0 \" \\` and `\xHEX;`, hex digits closed by
`;` naming a Unicode scalar (written as UTF-8; in a `c"…"` string at most one
byte). Any other escape is an error.

A string literal also fills an array of bytes, `(array u8 N)` or `(array i8 N)`,
where one is wanted and `N` is exactly its length in bytes. Nothing is added, so
a terminator is written as `\0`. A `"…"` string gives its UTF-8 bytes; a `c"…"`
string can give any byte, since `\x80;` there is the byte 0x80. In a `def` the
bytes are the data the program starts with.

```coil
(module example.bytes)
(def MAGIC (array u8 4) "COIL")
(def RAW (array u8 3) c"\x80;\xff;\0")
(defn main [] (-> i64)
  (println "{} {}" (get MAGIC 0) (get RAW 1))   ; 67 255
  0)
```

`(: EXPR TYPE)` states a type where context doesn't supply one:

```coil
(module example.values)
(defn main [] (-> i64)
  (let [small (: 200 u8)
        big (cast i64 small)
        ratio (/ (cast f64 big) 3.0)]
    (println "{} {} {}" small big ratio)
    0))
```

```output
200 200 66.666667
```

`(cast T x)` converts between integers, floats and pointers. Between `f64` and an
integer it converts the *number* (truncating); it never reinterprets bits.

A literal needs no cast: write `(: 126 u32)`, not `(cast u32 126)`. The ascription
refuses a literal its type cannot hold, where a cast would keep its low bits, and
`coil lint --fix` rewrites the one to the other.

Floats compare with IEEE `=`: NaN equals nothing, not even itself, and `-0.0`
equals `0.0`. So `(= x x)` is false for a NaN `x`, and `!=` is true whenever either
side is NaN.

`coil.math` has the float functions, for `f32` and `f64` alike: `sqrt`, `abs`,
`floor`, `ceil`, `trunc`, `round` (ties away from zero), `round-even`, `min`, `max`,
`mul-add`, `copysign`, the trigonometric and hyperbolic functions with `atan2`, `exp`,
`exp2`, `log`, `log2`, `log10` and `pow`, and the `f64` constants `pi`, `tau` and `e`:

```coil
(module example.math)
(import "coil.math" :as math)

(defn main [] (-> i64)
  (let [angle (math/atan2 1.0 -1.0)
        side (: 2.0 f32)]
    (println "{} {} {}" (math/sqrt side) (math/floor -2.5) (/ angle math/pi))
    (println "{}" (math/round (* (cast f32 math/tau) 10.0)))
    0))
```

```output
1.414214 -3.0 0.75
63.0
```

`(- x)` negates (the `Neg` trait), and `+ - * /` and the bitwise operators take
any number of operands, folding left: `(+ a b c)` is `(+ (+ a b) c)`.

## Bindings and control flow

```coil
(module example.control)
(defn classify [(n i64)] (-> String)
  (cond (< n 0) "negative"
        (= n 0) "zero"
        :else "positive"))

(defn main [] (-> i64)
  (let [limit 5
        (mut total) 0]
    (for [i (range 0 limit)]
      (set! total (+ total i)))
    (println "total={} sign={}" total (classify total))
    (println "{}" (case total 10 "ten" 11 "eleven" "other"))
    (let [found (block :search
                  (for [i (range 1 100)]
                    (when (= (% i 7) 0) (return-from :search i)))
                  -1)]
      (println "first multiple of 7: {}" found))
    0))
```

```output
total=10 sign=positive
ten
first multiple of 7: 7
```

- `let` binds in sequence. A plain name is immutable; `(mut name)` is a mutable
  cell, written with `(set! name value)`. For plain data (no `Drop`) either one
  holds a copy of the local it is given, a whole struct or array as much as a
  number: `(let [c r] …)` keeps what `r` was when `r` is written later, and
  `(let [(mut c) r] …)` never changes `r`.
- To name a place instead, write it as `(mut place)`: `(let [(mut c) (mut r)] …)`
  makes `c` another name of `r`, written through and read through, and
  `(let [c (mut r)] …)` one that only shows what `r` holds. A plain name of a
  `(mut T)` parameter, which is a borrow, is such a name too where `T` is written
  as a struct or an array; of any other `T`, and of a type parameter, it is a copy.
- `(if test then else)` requires both branches, and they must have the same type.
- `(do a b c)` runs forms in order and yields the last.
- `cond` takes flat test/value pairs; `:else` is always true. `case` compares one
  value against keys with `=`, and a lone final clause is the default.
- `when` evaluates its body if the test holds; `unless` if it fails.
- `(for [x coll] body…)` walks anything `Iterable`, and `(range lo hi)` is
  half-open: `(for [i (range 0 n)] …)` counts, reading `n` once. The binding may
  be a pattern: `(for [(Point :x x) points] …)`. Over a slice, an array or a list,
  `x` is a copy of each element; `(for [(ref x) coll] …)` lends each one where it
  lies instead (see Ownership). The vector takes more, as Clojure's `doseq` does:
  another binding and collection nests a loop inside, `:let [y …]` binds,
  `:when test` skips to the next element and `:while test` ends the loop it
  follows: `(for [row rows :when (live? row) cell (cells row) :let [w (weight cell)]] …)`.
  `(continue)` goes on to the next element, `(break)` leaves the innermost loop.
  `while`, `loop` with `(break value)` and `(continue)`, and labelled
  `(block :name … (return-from :name value))` cover everything else, and
  `labels` with `goto` (below) covers what no nesting of them says.
- There is no `return`; a function's value is its last expression.
- `(comment …)` discards its body, which is read but never resolved or run: a
  place to keep forms you send to the REPL one at a time. It is `(do)` wherever it
  stands, at top level or in an expression.

A form whose value nothing uses is a statement, so `when`, loops, and `if` or
`match` arms of different types all work in a `void` function.

`(defer cleanup)` guards the forms after it in the body it is written in: the body
of a function, `let`, `do`, `loop`, `block` or match arm, or of anything that
expands to one, such as `when`, `for` and `try`. Once control has reached the
`defer`, `cleanup` runs whenever control leaves that body: by falling off the end,
by `return-from`, by `break` or `continue` to a loop outside it, by `goto` to a
label outside it, or through a macro such as `try!` that leaves it. `scope` is a `block` to hang defers on.

```coil
(module example.defer)
(defsum Fault (Missing))

(defn find [(key i64)] (-> (Result i64 Fault))
  (if (= key 1) (Ok 10) (Err (Missing))))

(defn lookup [(key i64)] (-> (Result i64 Fault))
  (try
    (println "open {}" key)
    (defer (println "close {}" key))
    (Ok (+ (try! (find key)) 1))))

(defn main [] (-> i64)
  (let [(mut log) 1]
    (scope :work
      (defer (set! log (* log 10)))
      (defer (set! log (+ log 2)))
      (return-from :work 0))
    (println "{}" log))
  (for [key (range 1 3)]
    (match (lookup key)
      (Ok [v] (println "found {}" v))
      (Err [_] (println "missing {}" key))))
  0)
```

```output
30
open 1
close 1
found 11
open 2
close 2
missing 2
```

- Cleanups run last-registered first, and an inner body's before an outer one's.
  They interleave with the drops of owners by where each began: an owner bound
  before a `defer` is dropped after its cleanup runs.
- A value leaving the body is computed before the cleanups run, so
  `(return-from :s n)` delivers `n` as it was, whatever a cleanup then does to it.
- A `defer` that control never reached registers nothing. One with no forms after
  it is an error, as is one in a value position such as an `if` branch.
- A cleanup cannot `break` or `continue` out of itself, and cannot move an owner;
  it may read one, provided the body has not moved it first.

### labels and goto

`(labels …)` is a body of statements with labels among them: the keywords. Control
runs the statements in order, past each label, and `(goto :label)` sends it to a
label of a `labels` form around the goto, forward or back, from anywhere inside
the form: a nested `let`, a loop, a match arm. A `labels` form has no value; it
gives `never` when its last statements never end.

```coil
(module example.labels)

(defn trace [(start-odd bool) (n i64)] (-> i64)
  (let [(mut i) 0
        (mut out) 0]
    (labels
      (when start-odd (goto :odd))
      :even
      (set! out (+ (* out 10) 2))
      (set! i (+ i 1))
      (when (>= i n) (goto :done))
      :odd
      (set! out (+ (* out 10) 1))
      (set! i (+ i 1))
      (when (< i n) (goto :even))
      :done)
    out))

(defn main [] (-> i64)
  (println "{} {}" (trace false 4) (trace true 3))
  0)
```

```output
2121 121
```

- A goto can leave anything it is in, as a `break` can: the owners bound inside
  are dropped and the cleanups of the `defer`s it leaves run. It can never enter
  one, since a label stands only at the top of its `labels` form, so no binding is
  ever skipped.
- A label reaches nothing but `goto`, and `break` and `continue` go past it to the
  loop around. An inner `labels` form's label hides an outer one of its name.
- An owner is in the same state on every way into a label: moved on all of them or
  on none, as at a loop's beginning.
- A `defer` cannot stand directly in a `labels` form, where a goto could jump past
  it or back over it: put it and what it guards in a `scope`. A goto cannot leave a
  cleanup, and one in a `fn` cannot reach the labels around the `fn`.

### Panics and never

`(panic "fmt" args…)` formats its message like `println`, writes it to stderr with
where the panic was written and a stack trace, and aborts; a program can have a handler of
its own do something else (`coil guide debugging`, "Your own failure handler"). `(unreachable)` is a
panic saying control reached code the program's logic rules out, and takes an
optional message the same way:

```coil
(module example.panic)
(defsum Light (Red) (Green))

(defn parse-digit [(c u8)] (-> i64)
  (if (and (>= c #\0) (<= c #\9))
      (- (cast i64 c) #\0)
      (panic "not a digit: {}" c)))

(defn next [(l Light) (blocked bool)] (-> Light)
  (match l
    (Red [] (if blocked (unreachable "red while blocked") (Green)))
    (Green [] (Red))))

(defn main [] (-> i64)
  (println "{}" (parse-digit #\7))
  (match (next (Red) false) (Green [] (println "green")) (Red [] (println "red")))
  0)
```

```output
7
green
```

```text
panic: not a digit: 120
  at app.coil:6:7
stack trace:
…
```

Neither returns, so their type is `never`, which fits wherever a value of any type
is wanted: the `if` above is an `i64`, and no dummy value is needed after a panic.
A function that does not return declares `(-> never)`, and its body must end in
something that does not return either: a panic, another `never` call, or a `loop`
with no `break`. `never` is only a return type; a parameter, field or binding
can't have it. A C function that does not return can be declared the same way,
`(extern abort :cc (cc/NativeCc::C) [] (-> never))`.

### Destructuring

`let` bindings and function parameters accept patterns:

```coil
(module example.destructuring)
(defstruct Point [(x i64) (y i64)])

(defn sum-pair [([a b] (slice i64))] (-> i64) (+ a b))

(defn main [] (-> i64)
  (let [[first second & rest] [10 20 30 40]
        (Point :x px) (Point :x 1 :y 2)]
    (println "{} {} {} {}" first second (len rest) px)
    (println "{}" (sum-pair [3 4]))
    0))
```

```output
10 20 2 1
7
```

- `[a b & rest :as all]` matches a prefix of an array, slice or Code list. `&`
  binds the remainder, `:as` binds the whole value, and `_` ignores an element.
- `(Point :x px)` selects any subset of a struct's fields, and patterns nest.
  `(as whole (Point :x x))` names the whole struct.

## Functions

```coil
(module example.functions)
(import "coil.cc" :as cc)
(defn move [(x i64) (dx i64) (scale i64)] (-> i64)
  (+ x (* dx scale)))

(defn largest [(T Ord)] [(a T) (b T)] (-> T)
  (if (> a b) a b))

(defn apply-twice [(f (fnptr (cc/NativeCc::C) [i64] i64)) (x i64)] (-> i64)
  (f (f x)))

(defn main [] (-> i64)
  (println "{}" (move 1 2 3))
  (println "{}" (move :scale 3 :x 1 :dx 2))
  (println "{} {}" (largest 3 9) (largest 2.5 1.0))
  (println "{}" (apply-twice (fn [n] (* n n)) 3))
  (println "{}" (reduce (fn [acc n] (+ acc n)) 0 (map (fn [n] (* n 2)) (range 0 4))))
  0)
```

```output
7
7
9 2.5
81
12
```

- A generic function lists its type parameters before its parameters: `[T]`, or
  `[(T Ord)]` to require a trait. Calls infer type arguments, or you can write
  them: `(largest [i64] 3 9)`.
- Any call may name its arguments, `(move :scale 3 :x 1 :dx 2)`. A call is either
  all positional or all named, and Coil evaluates arguments left to right as
  written.
- `(fn [x] body)` is an anonymous function. Its parameter types come from the
  expected function-pointer type or `Callable` bound; a parameter may also be
  written with its type, as a `defn`'s is, `(fn [(x i64)] body)`, which must agree
  with it. It cannot capture locals; use `coil.closure/defclosure` when you need an
  environment.
- `(fnptr-of name)` takes a named function's address; `(fnptr-of Type::method)`
  takes an inherent method's. You call a value of `fnptr`
  type like a function. For a generic function, write the type arguments as a call
  does, `(fnptr-of largest [i64])`, or take it where a function pointer type is
  expected and they are inferred from it. Inside a generic function the type
  arguments may be its own type parameters, `(fnptr-of hash-key [K])`, and an
  anonymous function there may use them too.
- A C function pointer that takes a struct or sum by value, `(fnptr (cc/NativeCc::C) [Point]
  i64)`, passes it by value as C does. A Coil function receives its address, so
  `fnptr-of` or `(fn …)` reaches it through a by-value entry, also when inference
  supplies the pointer type. The two are different addresses, and the type written
  says which one you get: `(: (fnptr-of f) TYPE)`, `(cast TYPE (fnptr-of f))`, or a
  parameter or field of that type. Where no pointer type is wanted, as in
  `(cast (ptr i8) (fnptr-of f))`, it is an address that takes the
  struct by reference, `(fnptr (cc/NativeCc::C) [(ref Point)] i64)`; only for a
  function that an `export-c` names is it the by-value one.

### Compile-time value parameters

A type parameter declared `(const N TYPE)` is a value known at compile time: an
integer, `bool` or `Keyword`. It sizes arrays and makes types distinct:

```coil
(module example.quantities)
(defstruct Quantity [(const Unit Keyword)] [(value f64)])

(defn add [(const U Keyword)] [(a (Quantity U)) (b (Quantity U))] (-> (Quantity U))
  (Quantity :value (+ (.value a) (.value b))))

(defn length [T (const N i64)] [(xs (array T N))] (-> i64) N)

(defn main [] (-> i64)
  (let [a (: (Quantity :value 1.5) (Quantity :meters))
        b (: (Quantity :value 2.0) (Quantity :meters))]
    (println "{} {}" (.value (add a b)) (length [1 2 3]))
    0))
```

```output
3.5 3
```

`(Quantity :meters)` and `(Quantity :feet)` are different types, so passing one
where the other is expected is a type error. Type positions don't compute:
`(array T (+ N 1))` is not a type.

An array length can name an integer constant instead:

```coil
(module example.lengths)
(const MAX-CODE-LEN 32)
(const SLOTS (+ MAX-CODE-LEN 1))
(const RING (- SLOTS 25))

(defstruct Table [(counts (array u32 SLOTS)) (ring (array i64 RING))])

(defn length [T (const N i64)] [(xs (array T N))] (-> i64) N)

(defn main [] (-> i64)
  (let [t (zeroed Table)]
    (println "{} {} {}" (length (.counts t)) (length (.ring t)) (sizeof Table))
    0))
```

```output
33 8 200
```

Such a constant gets its value before the program's types are checked, folded
from its initializer, which must be integer arithmetic on literals and other
constants. Its value must be a non-negative integer.

A generic argument can name a constant too: with `(const LANES 4)`,
`(width [(const LANES)])` is `(width [(const 4)])` and `(Lanes (const LANES))` is
`(Lanes 4)`. An integer constant folds as for a length; a `bool` or
keyword constant must be written as its value (or come from a macro that expands
to one).

### Annotations

Declarations take typed `:key value` annotations between the name and the
parameter list. `defannotation` declares one and its value type; metaprograms
read them. An annotation belongs to the module that declares it, as a function
does: `route`, below, is `:example.annotations/route`, written `::route` in its
own module and `::http/route` where that module is imported `:as http`.

```coil
(module example.annotations)
(defsum Route (Get [(path String)]) (Post [(path String)]))
(defannotation route Route)

(defn list-users ::route (Get "/users") [] (-> i64) 0)

(defn square :inline (Always) [(x i64)] (-> i64) (* x x))

(defn main [] (-> i64) (square (list-users)))
```

The compiler's own have no module: `:inline` (`Always`, `Hint`, `Never`), `:cc`, and
`:params`, which names the parameters of a callable `def`. Any other bare one is an error.

## Structs

```coil
(module example.structs)
(defstruct Point [(x i64) (y i64)])
(defstruct Rect [(origin Point) (size Point)])

(defn area [(r Rect)] (-> i64)
  (* (.x (.size r)) (.y (.size r))))

(defn grow! [(r (mut Rect)) (by i64)] (-> void)
  (set! (.x (.size r)) (+ (.x (.size r)) by))
  (set! (.. r size y) (+ (.. r size y) by)))

(defn main [] (-> i64)
  (let [(mut r) (Rect :origin (Point :x 0 :y 0) :size (Point :x 2 :y 3))]
    (grow! (mut r) 1)
    (println "{}" (area r))
    0))
```

```output
12
```

- Construct with `:field value` pairs in any order, giving each field exactly
  once.
- `(.field v)` reads a field, `(.. v a b)` is shorthand for `(.b (.a v))`, and
  `(set! (.field v) x)` writes one. Reading a field of a call result works too;
  writing one is an error, since the temporary would be discarded.
- A parameter's type decides how it passes. `(r Rect)` is given a value, as in C:
  the one the argument had when it was evaluated, whatever is written to where it
  came from while the function runs. The compiler leaves the copy out where nobody
  can tell. `(r (ref Rect))` is a read-only reference, never a copy, and sees what
  is written; an argument is lent to it as it is, `(area r)`. `(r (mut Rect))` is a
  mutable reference, and the caller passes `(mut place)`. `(r (ptr Rect))` is a raw
  pointer.
- What a `let` without `mut` holds, or a parameter given by value, does not change.
  A pointer to it, `(cast (ptr Rect) r)`, is for reading: writing through it is
  undefined, as writing to a `const` object is in C.
- `[1 2 3]` is an `(array i64 3)`. Where Coil expects a `(slice T)`, it borrows the
  array as one.
- `[]` is empty, so it takes its type from where it stands: a parameter, a return
  type or an ascription that asks for a `(slice T)` (one of length 0) or an
  `(array T 0)`. With nothing to say, write `(: [] (slice i64))`.
- `(zeroed T)`, `(sizeof T)`, `(alignof T)` and `(offsetof T field)` are
  compile-time.

### Field defaults

`(name T :default VALUE)` is a field a construction may leave out:

```coil
(module example.defaults)
(defsum Visibility
  (Visible)
  (Hidden))

(defstruct Particle
  [(x i64)
   (y i64)
   (hue i64 :default 20)
   (seen Visibility :default (Visible))])

(defn main [] (-> i64)
  (let [p (Particle :x 1 :y 2)
        q (Particle :x 1 :y 2 :hue 300)]
    (println "{} {}" (.hue p) (.hue q))
    0))
```

```output
20 300
```

- VALUE is any expression. It is computed at each construction that leaves
  the field out, after the values the construction gives, and means what it
  means in the struct's module, whatever module constructs the struct.
- It is checked where a construction takes it, against the field's type.
- It cannot read the struct's other fields.
- A positional construction, `(Particle 1 2 20 (Visible))`, gives every field.
- A construction that names no field is the struct's name alone: `(Settings)`
  when every field has a default, and `(Unit)` for a struct with no fields.
- A field with a default is a field like any other: a pattern, `derive` and
  reflection see it.

### Hidden fields

`:hidden [(name T INIT)…]`, before a struct's fields, gives it storage it
carries and does not declare. Each hidden field has a name, a type and the
value it starts with. Nothing that works from a struct's fields sees them:

```coil
(module example.hidden)
(defstruct Reading
  :hidden [(uses i64 0)]
  [(celsius f64)])

(derive Debug Reading)

(defn read! [(r (ptr Reading))] (-> f64)
  (store! (hidden r uses) (+ (load (hidden r uses)) 1))
  (.celsius r))

(defn main [] (-> i64)
  (let [(mut r) (Reading :celsius 21.5)]
    (read! (mut r))
    (read! (mut r))
    (println "{:?} read {} times, {} bytes" r (load (hidden (mut r) uses)) (sizeof Reading))
    0))
```

```output
(Reading :celsius 21.5) read 2 times, 16 bytes
```

- `(hidden PLACE NAME)` is the hidden field's place, as `(field PLACE NAME)` is a
  field's. No other form reaches it: `(.uses r)` and `(field r uses)` say the
  struct has no such field.
- A construction fills each hidden field from its initializer and cannot name
  one. The initializer is checked where the struct is declared, against the
  field's type, and means what it means in the struct's module. It cannot
  mention the struct's own type parameters: a generic struct's hidden field
  starts the same at every instance.
- A pattern is complete without it, and reflection does not report it, so
  `derive` and a macro that walks a struct's fields see the fields the struct
  declares. Derived `Eq` and `Hash` do not compare it, and a derived `clone`,
  being a construction, initializes it.
- Hidden names are apart from field names: a struct may have a field and a
  hidden field of one name.
- It is part of the value: `sizeof` counts it, a copy copies it, and
  `(zeroed T)` zeroes it without running the initializer. Hidden fields are
  laid out after the declared ones, in the order written, so a pointer to the
  struct is still a pointer to its first declared field.

### Computed fields

When a type has no field named `name`, `(.name x)` looks for an impl on the marker
type `(Field X :name)`. You then read and write the computed field like a stored
one:

```coil
(module example.fields)
(defstruct Celsius [(degrees f64)])

(impl FieldGet (Field Celsius :fahrenheit)
  (get-field [(self (Field Celsius :fahrenheit)) (c Celsius)] (-> f64)
    (+ 32.0 (* 1.8 (.degrees c)))))

(impl FieldSet (Field Celsius :fahrenheit)
  (set-field! [(self (Field Celsius :fahrenheit)) (c (mut Celsius)) (f f64)] (-> i64)
    (set! (.degrees c) (/ (- f 32.0) 1.8))
    0))

(defn main [] (-> i64)
  (let [(mut t) (Celsius :degrees 100.0)]
    (println "{}" (.fahrenheit t))
    (set! (.fahrenheit t) 32.0)
    (println "{}" (.degrees t))
    0))
```

```output
212.0
0.0
```

## Sum types and match

```coil
(module example.exprs)
(import "coil.alloc" :as alloc :use [arena-allocator])

(defsum Expr
  (Num [(value i64)])
  (Add [(left (ptr Expr)) (right (ptr Expr))])
  (Negate [(inner (ptr Expr))]))

(defn eval [(e (ptr Expr))] (-> i64)
  (match (load e)
    (Num [n] n)
    (Add [l r] (+ (eval l) (eval r)))
    (Negate [x] (- (eval x)))))

(defn describe [(e Expr)] (-> String)
  (match e
    (Num [_] "a number")
    (_ "an operation")))

(defn main [] (-> i64)
  (let [a (arena-allocator 1024)
        two (alloc/box! a Expr (Num 2))
        five (alloc/box! a Expr (Num 5))
        sum (Add :left two :right (alloc/box! a Expr (Negate five)))]
    (println "{} is {}" (eval (alloc/box! a Expr sum)) (describe sum))
    0))
```

```output
-3 is an operation
```

- `match` must be exhaustive; a missing variant is a compile error that names it.
  A final `(_ body)` arm covers every variant not already listed.
- Payload fields bind positionally, `(Add [l r] …)`, and each position accepts a
  full pattern, such as `(Located [(Point :x x)] …)`.
- Construct a variant positionally or by name: `(Num 2)`,
  `(Add :left a :right b)`.
- A variant belongs to its sum, not to its module, so two sums of one module may
  each have a variant of the same name. Name it by its sum, joined with `::` as a
  type's functions are, `(Expr::Num 2)`, with the sum written as anywhere else:
  `(io/IoError::Errno 2)` through an import's alias, `(coil.core.Option::Some 1)`
  by its module. A module never names a variant: `io/Errno` and `coil.core.Some`
  name nothing. A sum's impl cannot declare a function named like one of its
  variants, since `Sum::name` would name both.
- A bare variant name, `(Num 2)`, means:
  1. the variant of that name of the sum the place expects, when it expects one:
     an argument or result of a sum type, a typed `let`, a `match` arm, an
     annotation (`:inline (Always)`, `:cc (C)`, `:lower (Shim)`, `:layout
     (Packed)`, `:phase (BeforeExpand)`);
  2. otherwise, the variant of that name of the one sum in scope that has one: a
     sum the module defines, one an import `:use`s (`:use [IoError]` brings
     `Errno` with it), or one of `coil.core`'s. When several sums in scope have
     it, name the sum.
- `:use` and `export` name a sum, never a variant: a variant is in scope where
  its sum is, and published with it.
- `coil lint --rule coil.lint.variant-names --fix` rewrites a
  project that still joins variants to their sums with `/` (`Option/Some`,
  `cc/NativeCc/C`), or names them by their modules (`cc/C`, `io/Errno`, `:use
  [Ok]`); give it a file to rewrite just that one.
- A recursive sum holds its children behind `(ptr …)`, or `(nonnull …)`, which
  also lets it drop its tag (see [Pointers that are never null](#pointers-that-are-never-null)).

Use `defsum` for a closed set of shapes: states, messages, syntax trees, errors.
When you add a variant, the compiler flags each `match` that misses it. Use a
struct with an integer `kind` field only when you need a fixed binary layout.

### Patterns

An arm can test more than the outer variant. A payload position may hold another
variant pattern, `(Err [(NotFound [path])] …)`, or a literal, `(Open [1] …)`, and
a whole arm may be a literal: an integer, a character, a string, `true` or
`false`. An arm whose patterns fail passes the value on to the next arm.

```coil
(module example.patterns)
(import "coil.io" :as io :use [IoError])

(defsum Cell (Open [(cost i64)]) (Wall))

(defn describe [(c (Option Cell))] (-> String)
  (match c
    (Some [(Open [1])] "cheap")
    (Some [(Open [n])] (if (> n 5) "dear" "fair"))
    (Some [(Wall)] "blocked")
    (None [] "off the map")))

(defn digit [(n i64)] (-> String)
  (match n
    (0 "zero")
    (1 "one")
    (_ "many")))

(defn errno [(e IoError)] (-> i64)
  (match e
    (Errno [code] code)
    (_ -1)))

(defn main [] (-> i64)
  (println "{} {} {}" (describe (Some (Open 1))) (describe (Some (Wall))) (describe (None)))
  (println "{} {}" (digit 0) (digit 7))
  (match (Some 41)
    (Some [(mut n)] (set! n (+ n 1)) (println "{}" n))
    (None []))
  (println "{}" (errno (io/IoError::Errno 2)))
  0)
```

```output
cheap blocked off the map
zero many
42
2
```

- Exhaustiveness looks inside: the three `Some` arms above cover `Some` between
  them, so `describe` needs no `(_ …)` arm. A missing case is an error naming the
  variant no arm reaches, and an arm that earlier arms already cover is an error
  too.
- Literals never cover their type, so integers and strings need a `(_ …)` arm;
  `true` and `false` together cover a `bool`. Floats are not patterns.
- `(Wall)` is the nullary variant pattern, the same as `(Wall [])`.
- `(mut n)` binds a mutable copy of the field, as it does in `let`; `(as e (Err
  [x]))` names the whole value while testing it. An owner has no copy, so `(mut
  n)`, or a struct's pattern, takes one only from a value with no name, such as a
  call's result or `(take! (mut o))`.
- An arm names a variant of the scrutinee's sum bare, whatever is in scope:
  `errno` matches `Errno` having imported only `IoError :as io`. Elsewhere, where
  the sum is not in scope and no type is expected, name it by its sum,
  `io/IoError::Errno`.
- Payload names bind as in any arm: a payload of a named value is a reference to
  it. A match with a nested or literal pattern gives the value it matches a name
  of its own, as a `let` does. So what a nested pattern binds is always a
  reference, which nothing moves out of, and an owner matched by name moves into
  the match and is dropped when the match ends.
- An arm may have no body, `(None [])`. It yields no value, so it is allowed only
  where the match is used as a statement.

`if-let`, `when-let` and `while-let` test one pattern against one value:

```coil
(module example.iflet)

(defn port [(o (Option i64))] (-> i64)
  (if-let [(Some [p]) o] p 8080))

(defn main [] (-> i64)
  (println "{} {}" (port (Some 80)) (port (None)))
  (when-let [(Ok [n]) (: (Ok 3) (Result i64 i64))] (println "ok {}" n))
  (let [(mut it) (range 0 4)
        (mut sum) 0]
    (while-let [(Some [x]) (next (mut it))] (set! sum (+ sum x)))
    (println "{}" sum))
  0)
```

```output
80 8080
ok 3
6
```

Each is a `match` with that arm and a catch-all, so the pattern's names are in
scope only where it matched. `when-let` yields 0 when the value does not match,
like `when`, and `while-let` stops at the first value that does not.

### Option, Result and try

`(Option T)` is `(Some v)` or `(None)`. `(Result T E)` is `(Ok v)` or `(Err e)`.
Both are ambient, and so are `try` and its forms. Inside `(try …)`, `(try! r)`
unwraps an `Ok` or returns the `Err`, and for an `Option` unwraps a `Some` or
returns the `None`:

```coil
(module example.parsing)

(defsum ParseError (Empty) (NotADigit [(at i64)]))

(defn parse [(s String)] (-> (Result i64 ParseError))
  (if (empty? s)
      (Err (Empty))
      (let [(mut n) 0 (mut bad) -1]
        (for [i (range 0 (len s))]
          (let [c (get s i)]
            (if (and (>= c #\0) (<= c #\9))
                (set! n (+ (* n 10) (- (cast i64 c) #\0)))
                (when (< bad 0) (set! bad i)))))
        (if (< bad 0) (Ok n) (Err (NotADigit bad))))))

(defn add-strings [(a String) (b String)] (-> (Result i64 ParseError))
  (try (Ok (+ (try! (parse a)) (try! (parse b))))))

(defn show [(r (Result i64 ParseError))] (-> void)
  (match r
    (Ok [v] (println "ok {}" v))
    (Err [(NotADigit [at])] (println "bad digit at {}" at))
    (Err [_] (println "empty"))))

(defn main [] (-> i64)
  (show (add-strings "12" "30"))
  (show (add-strings "12" "3x"))
  (show (add-strings "" "1"))
  0)
```

```output
ok 42
bad digit at 1
empty
```

A nested variant pattern such as `(Err [(NotADigit [at])] …)` matches only when
the inner variant does; otherwise matching moves on to the next arm. The rest of
`coil.try` is ambient as well: `(try-or! r fallback)` yields the `Ok` or `Some`
value or leaves the enclosing `try` with `fallback`, so `(try-or! o (Err e))`
makes an absent value an error; `ensure!` does the same for a condition.
`(try? o)` and `(some-or! o fallback)` take an `Option` alone. `coil.result`
has the combinators: `unwrap-or`, `opt-map`, `res-map`, `map-err`,
`and-then`, `ok-or`, `some?`, `ok?`. The predicates borrow their argument; the
others consume it, so an owner passes through: `(map-err r (fn [e] (Wrapped e)))`
moves `r`'s `Ok` value into the result. A `fn` given to one may leave the type
it returns for its body to decide.

## Traits

```coil
(module example.traits)

(defstruct Vec2 [(x i64) (y i64)])

(impl Add Vec2
  (+ [(a Vec2) (b Vec2)] (-> Vec2)
    (Vec2 :x (+ (.x a) (.x b)) :y (+ (.y a) (.y b)))))

(impl Display Vec2
  (display-fmt [(v Vec2) (f (ptr Formatter))] (-> i64)
    (fmt (writer f) "<{}, {}>" (.x v) (.y v))
    0))

(deftrait Area [Self]
  (area [(self Self)] (-> i64)))

(impl Area Vec2
  (area [(v Vec2)] (-> i64) (* (.x v) (.y v))))

(defn total-area [(T Area)] [(a T) (b T)] (-> i64)
  (+ (area a) (area b)))

(defn main [] (-> i64)
  (let [a (Vec2 :x 1 :y 2)
        b (Vec2 :x 3 :y 4)]
    (println "{} + {} = {}" a b (+ a b))
    (println "{}" (total-area a b))
    0))
```

```output
<1, 2> + <3, 4> = <4, 6>
14
```

- `(deftrait Name [Self] (method [(self Self) …] (-> R)) …)` declares a trait;
  `(impl Trait Type (method …))` implements it.
- Operators are trait methods. `+ - * / %` are `Add Sub Mul Div Rem`, `=`/`!=` are
  `Eq`, `< <= > >=` are `Ord`, and `& | ^ << >>` are `BitAnd`…`Shr`. An `impl` gives
  your type the operator.
- Collection operations are traits too: `Len` (`len`), `Get` (`get`), `Set`
  (three-argument `set!`), `Push` (`push!`), `Pop` (`pop!`), `Iterable` (`iter`) and
  `Iterator` (`next`). `empty?` works on anything with `Len`.
- `Display` (`{}`) and `Debug` (`{:?}`) are ambient; implement `display-fmt` or
  `debug-fmt`, or `derive Debug`.
- Any type can have an impl, including `(ptr T)`, `(slice T)`, `(array T N)`,
  function pointers, and one specific instance like `(Pair i64 i64)`.

### Methods without a trait

An `impl` with no trait attaches methods to a type. When a method's first
parameter is the type (or a `ptr`/`mut` to it), you pass that value first. Call a
method with no such parameter as `Type::name`:

```coil
(module example.counter)
(defstruct Counter [(count i64) (step i64)])

(impl Counter
  (new [(step i64)] (-> Counter) (Counter :count 0 :step step))
  (tick! [(c (mut Counter))] (-> i64) (set! (.count c) (+ (.count c) (.step c))) (.count c))
  (value [(c Counter)] (-> i64) (.count c)))

(defn main [] (-> i64)
  (let [(mut c) (Counter::new 5)]
    (tick! (mut c))
    (tick! (mut c))
    (println "{}" (value c))
    0))
```

```output
10
```

A free function with the method's name keeps every call it accepts. A call it
rejects (wrong argument count, an argument that does not convert, an unmet bound)
goes to the method of that name on the first argument's type, so a `count` method
works although `coil.iter.count` is always in scope. When neither fits, the error
is the function's, with a note on why the method did not fit either:

```coil
(module example.bag)
(defstruct Bag [(items i64)])
(impl Bag (count [(b Bag)] (-> i64) (.items b)))

(defn main [] (-> i64)
  (println "{} {}" (count (Bag :items 3)) (count (range 0 5)))
  0)
```

```output
3 5
```

A method from a trait with the same name is still reachable as `Trait::method`.
`Type` and `Trait` are looked up as a type position looks them up, so the name
must be in scope where the call is written: declared in the module, imported, or
written through an alias as `alias/Type::name`.

### Generic impls, bounds and specialization

```coil
(module example.specialization)
(defstruct Pair [A B] [(first A) (second B)])

(deftrait Describe [Self] (describe [(x Self)] (-> String)))

(impl [A B] Describe (Pair A B) (describe [(p (Pair A B))] (-> String) "a pair"))
(impl Describe (Pair i64 i64) (describe [(p (Pair i64 i64))] (-> String) "two integers"))

(impl [(T Eq)] Eq (Pair T T)
  (= [(a (Pair T T)) (b (Pair T T))] (-> bool)
    (and (= (.first a) (.first b)) (= (.second a) (.second b)))))

(defn main [] (-> i64)
  (println "{}" (describe (Pair :first 1 :second true)))
  (println "{}" (describe (Pair :first 1 :second 2)))
  (println "{}" (= (Pair :first 1 :second 2) (Pair :first 1 :second 2)))
  0)
```

```output
a pair
two integers
true
```

- Type parameters go first, `(impl [A B] …)`, and take bounds the same way `defn`
  does: `[(T Eq)]`. Coil checks a bound where code uses the impl.
- When several impls match, the most specific one wins. Coil reports two
  overlapping impls, neither more specific, at the first use of the overlap.
- Bounds can constrain associated types: `[(I (Iterator i64))]` means "an iterator
  whose item is `i64`".
- A trait can require others: `(deftrait Pet [Self] :requires [Animal] …)`. Every
  impl of `Pet` must be accompanied by one of `Animal`, so a type parameter bounded
  by `Pet` can call `Animal`'s methods and be passed where `Animal` is required.
- A blanket impl implements a trait for every type that satisfies its bounds:
  `(impl [(T Hash Eq)] Key T …)`. Any other impl that accepts a type is more
  specific, so it wins. A trait can have one blanket impl, whose bounds can't
  include the trait itself. A type parameter bounded by `Hash` and `Eq` has `Key`
  through it, so `(defn f [(K Hash Eq)] [(k K)] …)` can call Key's methods on `k`.

```coil
(module example.blanket)
(deftrait Shape [Self] (area [(s Self)] (-> i64)))
(defstruct Square [(side i64)])
(impl Shape Square (area [(s Square)] (-> i64) (* (.side s) (.side s))))

; every Shape displays as its area; integers keep their own Display
(impl [(T Shape)] Display T
  (display-fmt [(s T) (f (ptr Formatter))] (-> i64)
    (fmt (writer f) "area {}" (area s))
    0))

(defn main [] (-> i64)
  (println "{} {}" (Square :side 3) 12)
  0)
```

```output
area 9 12
```
- Method calls see through `ptr` and `mut`, so `(len p)` on a `(ptr (ArrayList T))`
  finds the list's `len`.

⚠ You can't implement a trait for a reference type `(mut T)`. Implement it for `T`.

### Deriving

```coil
(module example.deriving)

(defstruct Point [(x i64) (y i64)])
(derive Debug Eq Hash Clone Point)

(defsum Event
  (Login [(user String) (token String)])
  (Logout [(user String)]))
(derive (Debug (variant Login (field token (skip)))) Event)

(defn main [] (-> i64)
  (println "{:?} {}" (Point :x 1 :y 2) (= (Point :x 1 :y 2) (Point :x 1 :y 2)))
  (println "{:?}" (Login :user "ada" :token "secret"))
  (println "{:#?}" (Point :x 1 :y 2))
  0)
```

```output
(Point :x 1 :y 2) true
(Login :user "ada")
(Point
  :x 1
  :y 2
)
```

`derive` is a library macro. Each derivable trait registers its own generator, and
you can register one for your own trait; see [Custom derives](#custom-derives).
Derivers ship with `Eq`, `Hash`, `Clone`, `Copy`, `Debug`,
`Arbitrary` (from `coil.prop`) and `Serialize`/`Deserialize` (from `coil.serde`).

### Trait objects

`(dyn Trait)` pairs a pointer with a generated vtable, so one function can accept
values of different types at run time. The trait's methods take `(self (ptr Self))`,
and a `(mut local)` or a `(ptr T)` converts to `(dyn Trait)` wherever one is
expected:

```coil
(module example.speak)

(deftrait Speak [Self] (speak [(self (ptr Self))] (-> String)))

(defstruct Dog [(age i64)])
(defstruct Cat [(lives i64)])
(impl Speak Dog (speak [(self (ptr Dog))] (-> String) "woof"))
(impl Speak Cat (speak [(self (ptr Cat))] (-> String) "meow"))

(defn introduce [(animal (dyn Speak))] (-> i64)
  (println "{}" (speak animal))
  0)

(defn main [] (-> i64)
  (let [(mut dog) (Dog :age 3)
        (mut cat) (Cat :lives 9)]
    (introduce (mut dog))
    (introduce (mut cat))
    0))
```

```output
woof
meow
```

An immutable borrow does not convert, because a trait method may write through
its `(ptr Self)`.

A trait has trait objects only when every method takes `(ptr Self)` first and
mentions `Self` nowhere else, and the trait has no parameters but `Self`. A
trait whose method takes `Self` by value, or returns it, is used through generics
only, and `(dyn Trait)` names no type. A metaprogram asks this of a `deftrait`
form, even one for a trait that does not exist yet, with
`(primitive/code-deftrait-dyn? FORM)`.

### Callable values

A type that implements `Callable` can be called like a function. Dispatch is
static, and the call inlines:

```coil
(module example.callable)
(defstruct Scale [(factor i64)])

(impl Callable Scale
  (call [(self Scale) (x i64)] (-> i64) (* (.factor self) x)))

(defn main [] (-> i64)
  (let [triple (Scale :factor 3)]
    (println "{}" (triple 14))
    0))
```

```output
42
```

A value whose type is a parameter bounded by `Callable` is called the same way.
The bound gives the types of the arguments, then that of the result:

```coil
(module example.callable-bound)
(defn apply [(F (Callable i64 i64))] [(f F) (x i64)] (-> i64) (f x))

(defn main [] (-> i64)
  (println "{}" (apply (fn [x] (+ x 1)) 41))
  0)
```

```output
42
```

Where a function is wanted, the name of a function, an operator or a macro
stands for the function that calls it: `(apply inc 41)`, `(map even? xs)` and
`(reduce + 0 xs)` pass `(fn [x] (inc x))`, `(fn [x] (even? x))` and
`(fn [a b] (+ a b))`. A name is no value anywhere else: `(fnptr-of f)` is a
function's address.

`coil.var/Var` is a shared, updatable cell. A `Var` holding a function pointer is
callable; the REPL builds hot reload on it. `coil.closure/defclosure`
generates a callable closure type with a captured environment.

## Memory and ownership

Coil has no garbage collector and no ambient heap. Storage is one of three kinds:

- **Locals.** `(let [(mut x) value] …)` is initialized frame storage.
- **Allocator-owned.** Every allocating API takes a `(dyn Allocator)` argument, so
  the caller chooses the strategy.
- **Static.** `(def name value)` is a module-level global.

```coil
(module example.memory)
(import "coil.alloc" :as alloc :use [malloc-allocator arena-allocator])
(import "coil.arraylist" :use [ArrayList])

(defstruct Node [(value i64) (next (ptr Node))])

(defn main [] (-> i64)
  (let [heap (malloc-allocator)
        node (alloc/box! heap Node (Node :value 7 :next (cast (ptr Node) 0)))]
    (println "boxed {}" (.value node))
    (alloc/destroy heap node))

  ; An arena frees everything at once when it is released.
  (let [scratch (arena-allocator 4096)
        (mut xs) (ArrayList::new [i64] scratch)]
    (push! (mut xs) 1)
    (push! (mut xs) 2)
    (println "{} items" (len xs)))

  (let [(mut ys) (ArrayList::new [i64] (malloc-allocator))]
    (push! (mut ys) 3)
    (println "{:?}" (pop! (mut ys)))
    (free! (mut ys)))
  0)
```

```output
boxed 7
2 items
(Some 3)
```

| Allocator | Use |
|---|---|
| `(malloc-allocator)` | general purpose, process lifetime |
| `(arena-allocator cap)` | bump allocation, freed together |
| `coil.scratch` | segmented arena with marks and reset, for temporaries |
| `coil.region` | tracks each allocation; closing frees what's left |
| `coil.debug-allocator`, `coil.guardalloc` | leak, double-free and overflow detection ([DEBUGGING.md](DEBUGGING.md)) |

`alloc/box!` allocates one initialized value (it aborts on exhaustion; `alloc/box`
returns an `Option`). The typed APIs are `alloc/alloc`, `alloc/free`,
`alloc/reallocate` and `alloc/destroy`.

⚠ Nothing checks the lifetime of what a `(ptr T)` points at. Don't return a pointer
to a local.

### Raw pointers: `raw` and `claim`

A `(ptr T)` says that a T is where it points. A cast cannot say that of an
address it knows nothing of, so `(cast (ptr T) x)` of an integer, or of a pointer
to something else, gives a `(raw T)`: a pointer that reads, writes, steps and
reaches fields as a `(ptr T)` does, where anything may be.

- A `(ptr T)`, `(nonnull T)` or `(mut x)` goes where a `(raw T)` is asked for.
- A `(raw T)` does not go where a `(ptr T)`, `(mut T)` or `(ref T)` is.
  `(claim (ptr T) p)` is your word that a T is there, or that the memory is one's
  from here on. An allocator says so of what it hands out, and a callback of the
  `(ptr i8)` it is given as its context.
- A cast that says nothing new keeps what is known: from a `(ptr T)` or `(mut x)`
  to a T, from an array to a pointer to its element, between a signed and an
  unsigned integer of one width, and of a written `0`, the null pointer.
- `(ptr u8)` and `(ptr i8)` are never raw: the bytes of anything may be read.
- An argument of a C function may be raw.
- A field that shares its bytes with one of another type (a C union's) gives a raw
  pointer: `(field u x)`, `(mut (.x u))`.

An optimized LLVM build relies on it: a store of an `f64` through a `(ptr f64)` is
taken not to change an `i64` behind a `(ptr i64)`, so a loop over a list reads the
list's address and length once. Nothing is assumed of a `(raw T)`, or of bytes.
⚠ A claim that is not true breaks that. After `(claim (ptr T) p)`, reach the memory
through what the claim gave, not through older pointers of another type.

```coil
(module example.raw)

(defstruct Point [(x i64) (y i64)])

(defn sum [(p (ptr Point))] (-> i64) (+ (.x p) (.y p)))

(defn main [] (-> i64)
  (let [(mut words) [3 4]
        p (cast (ptr Point) (mut words))]   ; a (raw Point)
    (set! (.y p) 5)
    (println "{}" (.y p))
    (println "{}" (sum (claim (ptr Point) p))))
  0)
```

```output
5
8
```

### Pointers that are never null

`(nonnull T)` is a pointer to T that is never 0. It has the representation of a
`(ptr T)` and goes wherever one is asked for: it is passed, compared and loaded
through like one, and `field` and `index` on it give nonnull pointers. A
`(ptr T)` does not go where a `(nonnull T)` is asked for, because it may be null.
There are two ways to make one:

- `(nonnull-of p)` from `coil.nonnull` tests P and gives an `(Option (nonnull T))`;
- `(cast (nonnull T) p)` of a `(ptr T)`, or `(claim (nonnull T) p)` of anything, is
  the writer's promise. A debug build checks it.

A `(mut x)` place passed to a `(nonnull T)` parameter is its address, which is
never null.

A sum of exactly two variants, one with no fields and one holding a `(nonnull T)`
(directly, or in a field of a struct it holds), needs no tag: 0 in that
pointer's word is its empty variant. Such a sum is the size of its payload, so
`(Option (nonnull T))` is one pointer and `List` below is 16 bytes, not 24.
Every backend lays it out the same way. `match`, `(primitive/variant-index p)`
(the index of the variant the sum P points at) and a debug build's tag check
all read it as they read a tag.

```coil
(module example.nonnull)
(import "coil.alloc" :as alloc :use [malloc-allocator])
(import "coil.nonnull" :use [nonnull-of])

(defsum List (Empty []) (Cons [(head i64) (tail (nonnull List))]))

(defn total [(xs (ref List))] (-> i64)
  (match xs
    (Empty [] 0)
    (Cons [head tail] (+ head (total (load tail))))))

(defn main [] (-> i64)
  (let [heap (malloc-allocator)
        end (cast (nonnull List) (alloc/box! heap List (Empty)))
        two (cast (nonnull List) (alloc/box! heap List (Cons 2 end)))
        (mut one) (Cons 1 two)]
    (println "{} bytes, total {}" (sizeof List) (total (mut one)))
    (println "{}" (match (nonnull-of (cast (ptr i64) 0)) (Some [_] "some") (None [] "none")))
    (alloc/destroy heap two)
    (alloc/destroy heap end))
  0)
```

```output
16 bytes, total 3
none
```

⚠ `(zeroed T)` of a type holding a `(nonnull U)` outside such a sum is an error:
all-zero bytes are not a value of that type. A sum with a niche zeroes to its
empty variant.

### Ownership: Drop and Clone

Most types are plain data. A type that implements `Drop` becomes an **owner**.
Coil destroys an owner exactly once, when it goes out of scope, and assigning or
passing it moves it:

```coil
(module example.files)
(defstruct File [(name String)])

(impl Drop File
  (drop [(self (mut File))] (-> void)
    (println "closing {}" (.name self))))

(defn consume [(f File)] (-> i64)
  (println "using {}" (.name f))
  0)

(defn main [] (-> i64)
  (let [a (File :name "a.txt")
        b (File :name "b.txt")]
    (consume b)
    (println "end of scope"))
  0)
```

```output
using b.txt
closing b.txt
end of scope
closing a.txt
```

- Using a moved value is a compile error. `(clone x)` duplicates through `Clone`,
  which `derive` can generate.
- `(set! x v)` gives a moved `x` a value again, and it can be used from there on.
  The value may be what moved it: `(set! x (f x))` moves `x` into `f` and keeps
  what `f` returns.
- A field can be moved out of a struct on its own: `(consume (.a pair))` leaves
  `pair` with `a` gone and the rest there. Until `(set! (.a pair) v)` gives it a
  value again, `(.a pair)` and `pair` as a whole can't be used; `(.b pair)` can. A
  struct with a part gone is dropped field by field, the gone part skipped. A
  struct with a `Drop` of its own keeps its fields: its drop would run without the
  part. What a `(mut T)` parameter refers to, or a field of it, can be moved out
  too, and must be given a value again before the function returns: the caller
  owns it.
- A parameter written `(out T)` is a `(mut T)` whose place holds nothing when
  the function is called: the function must give it a value (`(set! slot v)`)
  before reading it or returning. The caller passes `(mut place)` for a variable,
  or a part of one, that holds nothing -- whose value was moved, or made with
  `(let [x (uninit [T])] …)` -- and it holds a value once the call returns.
  An owner must be empty on every path to the call. Borrowing a live owner
  under another name still leaves it full. Use `set!` to replace a value
  and drop the old one. A variable made with `uninit` is not read, nor
  dropped, until it is given one.
  It is storage for as long as its `let` lasts. After that its room in the frame
  is another such variable's, so a pointer to it must not be kept.
- `(mut x)` and `(ref x)` lend x without giving it up, so they can't fill a
  parameter that takes an owner by value. Pass `x` to move it, or `(clone x)`.
- A generic parameter is an owner exactly when its instance is: `(o (Option T))`
  consumes an `(Option File)` and copies an `(Option i64)`, as `(x T)` does.
- An owner, or a part of one, may be moved on some of the ways to a join and
  not on others: the branches of an `if` or `match`, the exits of a `block`,
  `try` or `loop` (its end, each `break` or `return-from`, each `try!` that
  fails). After the join it counts as moved, and can't be used until `set!`
  gives it a value again. On the ways that did not move it, it is still dropped
  where it would have been, at the end of its scope or when `set!` replaces it:
  a flag set at run time says whether it is there, as Rust's drop flags do. A
  loop must start each iteration with what it began with. A path that leaves --
  a `break`, a `(-> never)` call -- never reaches the code after it, so what it
  moved does not count where the paths join.

```coil
(module example.someways)
(defstruct File [(name String)])

(impl Drop File
  (drop [(self (mut File))] (-> void)
    (println "closing {}" (.name self))))

(defn consume [(f File)] (-> i64)
  (println "using {}" (.name f))
  0)

(defn maybe-use [(now bool)] (-> i64)
  (let [f (File :name (if now "now.txt" "later.txt"))]
    (when now (consume f))
    (println "done")
    0))

(defn main [] (-> i64)
  (maybe-use true)
  (maybe-use false))
```

```output
using now.txt
closing now.txt
done
done
closing later.txt
```
- A trait that takes `Self` by value lets an implementation consume an owner. An
  implementation that only reads it may borrow instead, by spelling that struct,
  sum or array parameter `(ref T)`: with `(impl Len Bag (len [(b (ref Bag))] (-> i64)
  …))`, `(len bag)` leaves `bag` alive, called directly or through a `Len` bound.
- Formatting with `{}` or `{:?}`, and comparing with `!=`, lend their operands, so an
  owner whose `Display`, `Debug` or `Eq` impl borrows is still alive afterwards. A
  field, `(.name x)`, is lent where it prints too, even when `x` is a reference;
  of what a call gives, `(.name (f))`, the call runs in its turn and the field is
  then lent.
  Derived `Eq`, `Hash` and `Debug` borrow.
- Structs, sums and arrays that contain owners get generated drop code, run in
  reverse field order. Drops run on every exit path: fall-through, `break`,
  `return-from`, and reassignment.
- A slice, an array or a list keeps its elements. `(get xs i)` and `(for [x xs])`
  copy one, as Zig's `items[i]` and `for (items) |x|` do, which an element that
  owns something can't be: the checker refuses that read where it is written (in a
  generic function, at the instance whose element type owns) and names the form
  to use. `(at xs i)` and `(for [(ref x) xs])` lend a `(ref T)` to the element where
  it lies, like `&items[i]` and `|*x|`; `(move-out! xs i)` takes it, leaving its
  slot for `init!`. Moving an owner out of a reference is refused, unless it is a
  `(mut T)` parameter that gets the part back before the function returns (see
  above): a shared reference, or one a call such as `at` returns, never gives
  ownership.

```coil
(module example.lending)
(defstruct File [(name String)])

(impl Drop File
  (drop [(self (mut File))] (-> void)
    (println "closing {}" (.name self))))

(defn main [] (-> i64)
  (let [(mut files) [(File :name "a") (File :name "b")]]
    (for [(ref f) files] (println "open {}" (.name f)))
    (println "first {}" (.name (at files 0)))
    (let [b (move-out! (mut files) 1)]
      (println "took {}" (.name b))
      (init! (mut files) 1 (File :name "c"))))
  0)
```

```output
open a
open b
first a
took b
closing b
closing c
closing a
```

- Coil drops a call result that nothing receives at the end of its statement.
  The operands evaluated before one that leaves, such as the `(make)` in
  `(f (make) (break 0))`, are dropped the same way: `f` never receives them.
- A temporary lent to a call, or whose field is read, lives until the statement
  it was made in ends, so what a call returns may borrow from it:
  `(show (first-of (make-list)))` reads the list before it is dropped. A
  statement is a form of a body other than the body's value, a `let`
  initializer, or the value of a function's or a loop's body. A `let` bound to
  a reference keeps the temporaries of its initializer until the `let` ends. A
  temporary made in one branch is dropped only if that branch ran, and the
  last one made is dropped first. A `match` on a temporary consumes it: each arm owns what it
  binds, and a `_` arm owns the whole value. With a nested or literal pattern, the
  match owns the whole value instead and its arms borrow from it. A field read,
  `(match (.f x) …)`, is a value too and moves the field out of `x`; `(match (field
  x f) …)` matches it where it lies.
- Stores through a raw `(ptr T)` never drop the old value.
- `(set! (mut xs) i v)` on an array or slice replaces element `i`: the old
  element is dropped once `v` is in place. `(init! (mut xs) i v)` writes a slot
  that holds no value yet (fresh storage, or one whose value has moved out) and
  drops nothing.
- Escape hatches: `(forget x)`, `(manually-drop x)`, `(take! (mut x))`.

`coil.rc` (`Rc`, `WeakRc`) and `coil.arc` (atomic `Arc`, `Weak`) are reference-counted
owners. `coil.pmap` and `coil.pvec` are persistent collections whose `clone` is O(1).
Owners that outlive a lexical allocator take an `AllocatorLease` instead of a
`(dyn Allocator)`, for example `(malloc-allocator-lease)`.

### Globals

```coil
(module example.globals)
(import "coil.var" :use [var-static])

(const TABLE-SIZE 16)
(def greeting "hello")
(def counter (var-static i64 0))

(defn bump! [] (-> i64)
  (set counter (+ (get counter) 1))
  (get counter))

(defn main [] (-> i64)
  (bump!)
  (bump!)
  (println "{} {} {}" greeting TABLE-SIZE (bump!))
  0)
```

```output
hello 16 3
```

`const` names an expression, which may not call a function; `(comptime …)` computes a
value that takes one. `def` is a module-level binding with static storage; it can't be assigned. For a mutable
global, `def` a `Var` made by `var-static`, then read it with `get` and write it
with `set`.

A table a `def` holds can be built with calls through `(comptime …)`, and a struct or
array `def` is read in place: indexing it, reading a
field or borrowing it as a slice addresses the static itself, never a copy.
That static is read-only, so the optimizer folds loads from it (an MMIO
descriptor's address becomes an immediate), and writing it through a slice or
pointer is undefined behavior. Function pointers and C strings in a `def` are
filled in by the linker, and the numbers beside them, `(sizeof T)` and arithmetic
on it included, are folded for the target. A `def` can't read another `def`; make
the value it needs a `const`.

```coil
(module example.tables)
(defsum Op (Push [(n i64)]) (Pop))

(defn twice [(x i64)] (-> i64) (* 2 x))

(def PROGRAM [(Push :n 1) (Push :n 2) (Pop)])
(def SQUARES (comptime [(twice 1) (twice 2) (twice 3)]))

(defn program [] (-> (slice Op)) PROGRAM)

(defn main [] (-> i64)
  (for [op (program)]
    (match op (Push [n] (println "push {}" n)) (Pop [] (println "pop"))))
  (println "{}" (get SQUARES 2))
  0)
```

```output
push 1
push 2
pop
6
```

## Collections and iteration

| Namespace and type | Traits |
|---|---|
| `(slice T)`, `(array T N)` | `Len` `Get` `Set` `Iterable` |
| `coil.arraylist`: `(ArrayList T)` | `Len` `Get` `Set` `Push` `Pop` `Iterable` |
| `coil.hashmap`: `(HashMap K V)` | `Len` `Get` (returns `Option`) `Set` `Iterable` (keys) |
| `coil.fixedlist`: `(FixedList T)`, `(InlineList T N)` | `Len` `Get` `Set` `Push` `Pop` `Iterable` |
| `coil.pvec`: `(PVec T)` | persistent; `Len` `Get` (returns `Option`) `Set` `Push` `Pop` `Iterable` `Clone` `Drop` |
| `coil.pmap`: `(PMap K V)` | persistent; `Len` `Get` (returns `Option`) `Set` `Iterable` (pairs) `Clone` `Drop` |

```coil
(module example.collections)
(import "coil.alloc" :use [malloc-allocator])
(import "coil.arraylist" :use [ArrayList])
(import "coil.hashmap" :use [HashMap])
(import "coil.collect" :use [collect])
(import "coil.iter" :use [Indexed])

(defn even? [(n i64)] (-> bool) (= (% n 2) 0))

(defn main [] (-> i64)
  (let [a (malloc-allocator)
        (mut xs) (collect [(ArrayList i64)] a [5 2 8 1])
        (mut ages) (HashMap::new [i64 i64] a)]
    (set! (mut xs) 0 50)
    (println "len={} first={} last={}" (len xs) (get xs 0) (get xs 3))

    (let [evens (count (filter (fn [n] (even? n)) xs))
          total (reduce (fn [acc n] (+ acc n)) 0 (take 2 (skip 1 xs)))]
      (println "evens={} total={}" evens total))

    (for [(Indexed :index i :value n) (enumerate [10 20])]
      (println "{}: {}" i n))

    (set! (mut ages) 7 42)
    (match (get ages 7)
      (Some [age] (println "7 -> {}" age))
      (None [] (println "missing")))

    (free! (mut xs))
    (free! (mut ages))
    0))
```

```output
len=4 first=50 last=1
evens=3 total=10
0: 10
1: 20
7 -> 42
```

- `(get xs i)` and `(for [x xs])` copy an element; for one that owns something,
  `(at xs i)` and `(for [(ref x) xs])` lend it and `(move-out! xs i)` takes it (see
  Ownership). A list has `at` too.
- Iterator adapters are lazy and never allocate: `map`, `filter`, `take`, `skip`,
  `enumerate` (yielding `.index`/`.value` pairs), `chain`, `zip`, `range`.
  `(range 5)` counts 0 to 4 and `(range 2 5)` counts 2 to 4. The consumers are
  `reduce`, `count`, `find`, `any?` and `all?`. The function or count comes first,
  as in Clojure: `(reduce + 0 (range 100))`.
- `collect` builds an owned collection from an array or slice, with the allocator
  explicit.
- A fixed list never allocates or grows. `(FixedList::new storage)` uses a slice
  you provide (from an arena, say); `(InlineList::new [T N])` holds `N` elements
  itself, so it can be a struct field. `push!` onto a full one aborts in every
  build, `(full? xs)` says whether it would, and `(used xs)` is the filled prefix.
  An inline list owns its elements: it drops the ones it holds, and only those,
  and its operations borrow it, so pass `(used xs)` where a function takes a
  collection by value.
- A map's `(get m k)` copies the value it finds, as a list's `get` does, so for a
  value that owns something it is refused: `(get-ptr m k)` gives `(Some p)`, a
  pointer to the value where it lies, valid until the map is next edited.
  `(for-entries [k v (mut m)] …)` lends each key and value.
- `(HashMap::new [K V] a)` finds keys by `K`'s `Eq` and `Hash`, as Rust's
  `HashMap::new` does: every integer type, `bool`, pointers, `String`, and structs
  and sums that `(derive Eq Hash ...)`. Floats have no `Hash` (`-0.0` equals
  `0.0` and NaN equals nothing), so a map of float keys is refused where it is
  used. For other equality, key the map by a struct of your own with its own
  `Eq` and `Hash`.
- A map keeps a key as it is given, as Zig's maps do. A `String` key's text must
  outlive the map: the map neither copies it nor frees it. To keep keys that
  come from a buffer you reuse, copy each one in when the map finds it new, with
  `(get-or-put! (mut m) k)`. It returns the slot's `key` and `value` pointers and
  whether the key was `found`; a new slot holds `k`, and its value is zeroed
  until you store one. `(get-key m k)` finds the map's own key, so you can free
  your copy when you remove it.

  ```coil
  (let [slot (get-or-put! (mut counts) word)]
    (unless (.found slot)
      (store! (.key slot) (String::copy a (cast (slice u8) word)))
      0)
    (store! (.value slot) (+ (load (.value slot)) 1)))
  ```
- As in Rust, `(insert! (mut m) k v)` returns the value `k` held before, or
  `None`; `(reserve! (mut m) n)` makes room for `n` more keys, and
  `(capacity m)` is how many keys fit before the map grows.
- A collection's own operations are methods. A list has `(cap xs)`,
  `(elem xs i)` (a pointer to the live element), `(reserve! (mut xs) n)`,
  `(extend! (mut xs) p n)`, `(slice xs)`, `(into-slice (mut xs))`, `(clear! (mut xs))`
  and `(free! (mut xs))`, which releases one from a general-purpose allocator. A map
  has `(contains? m k)`, `(remove! (mut m) k)`, `(clear! (mut m))` and `(free! (mut m))`.
- A list or map owns the values it holds: replacing one with `set!` drops the old
  value, `remove!` drops the key and value it takes out, and `clear!` and `free!`
  drop everything left. A list or map is released by `free!`, not at the end of
  its scope, so one never freed keeps its values too.
- A persistent collection is edited two ways. `(assoc m k v)` and `(dissoc m k)`
  return a new map that shares storage with `m`, which stays as it was, and
  `(conj v x)`, `(assoc v i x)` and `(pop v)` do the same for a vector; the `!`
  forms, `(set! (mut m) k v)`, `(dissoc! (mut m) k)`, `(push! (mut v) x)` and
  `(pop! (mut v))`, edit the collection itself, in place where nothing else shares it.

## Text and output

```coil
(module example.text)
(import "coil.alloc" :use [malloc-allocator])
(import "coil.string" :use [StringBuilder])

(defn main [] (-> i64)
  (println "{} {:?} {:x} {}" 42 "quoted" 255 1.5)
  (println "[{:>6}] [{:<6}] [{:06.2}]" "ab" "cd" 3.14159)
  (let [(mut s) (StringBuilder::from (malloc-allocator) "hello")]
    (push-str! (mut s) ", world")
    (println "{}" (as-str s))
    (free! (mut s)))
  (println "{}" (= "abc" "abc"))
  0)
```

```output
42 "quoted" ff 1.5
[    ab] [cd    ] [003.14]
hello, world
true
```

- `println`/`print` take a format string, as Rust's do. `{}` uses `Display`, `{:?}`
  compact `Debug`, `{:#?}` pretty `Debug`, and `{:x}` hex (any integer, at its own
  width: `(: -1 i8)` is `ff`; `{:#x}` adds `0x`). A spec can add
  `[[fill]align][+][0][width][.precision]`: `{:>8}`, `{:.2}`, `{:08.3}`,
  `{:─^20}`. The fill is any one character; width counts characters.
- A placeholder may name a value or pick a positional argument instead of taking
  the next argument: `{x}`, `{x:?}` and `{x:>8}` format what `x` names where the
  string is written, and `{0}`, `{1:x}` format the argument at that 0-based
  position (and may repeat or reorder arguments without re-evaluating forms).
- A float's `{}` rounds to at most six decimals (`1.5e-7` prints `0.0`); its `{:?}` is
  the shortest text that reads back as the same value (`0.1`, `1.5e-7`,
  `0.30000000000000004`), unless the spec gives a precision.
- `(fmt w "…" args…)` formats to any `(ptr Writer)`, such as `(stdout)`, `(stderr)`,
  a buffer or a file (from `coil.io`).
- Formatting evaluates each argument that is a form, in order, before anything is
  written, so a call that prints doesn't land mid-line. A name is read where it
  prints, and an owner is lent to its `Display` or `Debug` impl, not moved.
- `String` is text that nothing writes (see below). A `(slice u8)` is a byte
  buffer, which may be written.
- `StringBuilder` (from `coil.string`) is text being built: a growable buffer.
  `push-str!`, `push!` (a byte), `push-rune!` and `format!` append to it,
  `as-str` lends its text, and `finish!` hands the text over as a `String`.
  `(runes s)` gives a `String`'s `Rune`s, and `coil.unicode.grapheme` gives its
  grapheme clusters.
- `coil.unicode` classifies a `Rune` by the Unicode 17 tables: `general-category`,
  `letter?`, `alphabetic?`, `numeric?`, `decimal-digit?`, `whitespace?`,
  `uppercase?`, `lowercase?` and more. `to-lower`, `to-upper`, `to-title` and
  `case-fold` apply a rune's simple (one-to-one) case mapping, and
  `string-to-lower`, `string-to-upper` and `string-case-fold` map any text into a
  new `String`. Compare case-folded text to ignore case.
- `coil.temp` names temporary files: `(temp/path "name")` in a private per-process
  directory, `(temp/sibling dest)` beside `dest` for writing and then renaming into
  place. Both are removed when the process exits, and ones a killed process left are
  removed by the next process that makes a temporary.

`println` returns a `Result` carrying any I/O error. As a statement its value is
discarded.

### String

A `String` is text that nothing writes: a literal, a piece of another `String`, or
what a builder or `format` made. Its operations need no import.

```coil
(module example.strings)
(import "coil.alloc" :use [malloc-allocator])
(import "coil.string" :as str :use [StringBuilder])

(defn main [] (-> i64)
  (let [a (malloc-allocator)
        line (: "  name=coil, kind=compiler  " String)
        text (trim line)]
    (println "{} {} {:?}" (len text) (starts-with? text "name=") (find text ","))
    (for [piece (split text ", ")] (println "[{}]" piece))
    (println "{}" (sub text 5 9))
    (let [(mut b) (StringBuilder::from a "hello")]
      (push-str! (mut b) ", world")
      (let [done (finish! (mut b))]
        (println "{}" done)
        (String::free! a done)))
    (let [made (str/format a "{}-{}" "v" 2)]
      (println "{}" made)
      (String::free! a made))
    0))
```

```output
24 true (Some 9)
[name=coil]
[kind=compiler]
coil
hello, world
v-2
```

- `len`, `get` and `byte-at` read bytes. `sub` is a piece that shares the bytes.
  `starts-with?`, `ends-with?`, `contains?`, `find`, `find-from` and `trim` read.
  `split` gives the pieces one at a time. `bytes` gives the bytes, and `runes`
  gives the `Rune`s, with U+FFFD for a byte that starts no UTF-8 sequence.
  `cmp` orders two texts by their bytes, and `parse-int` reads a decimal integer.
- Positions are byte offsets, as in Rust. `sub`, `rune-at` and a builder's
  `truncate!` and `remove!` panic at an offset inside a character;
  `char-boundary?` says whether an offset is a boundary, and `next-boundary`
  finds the next one.
- A `String`'s bytes are usually UTF-8 but need not be; `String::from-utf8` checks
  bytes and shares them.
- Nothing writes a `String`. `(set! (mut s) 0 b)` is refused: copy it into a
  `StringBuilder` to edit, with `(StringBuilder::from a s)`.
- A `String` belongs to whatever made it. A literal is static. `String::copy`
  copies bytes into memory from an allocator, as do `format` and a builder's
  `finish!`; `String::free!` with that allocator gives the memory back.
- `(cast (slice u8) s)` reads a `String` as bytes, and `(cast String buf)` takes a
  buffer as text; neither copies. Write neither afterwards.
- A map keyed by `String` keeps each key as it is given; copy keys in with
  `get-or-put!` when the map should keep its own (see "Collections and iteration").
- `os/get-env` and `os/current-dir` return a `String` copied into the allocator
  you pass, which `String::free!` gives back.
- A string literal is a `String`, also where it starts a `(mut s)`. A `String` and a
  `(slice u8)` are two types: neither is given for the other, nor an
  `(ArrayList String)` for an `(ArrayList (slice u8))`, and `=` compares two of the
  same one. Take text as `String` and a buffer as `(slice u8)`, and cast where they
  meet. A loop says what it reads: `(for [b (bytes s)] …)` or `(for [r (runes s)] …)`.
- `String::sub` cuts text and `subslice` a slice.

```coil
(module example.unicode)
(import "coil.alloc" :use [malloc-allocator])
(import "coil.unicode" :as u)

(defn main [] (-> i64)
  (let [text "Ἀθῆναι, Москва & Zürich"
        (mut letters) 0]
    (for [r (runes text)]
      (when (u/letter? r) (set! letters (+ letters 1))))
    (let [a (malloc-allocator)
          folded (u/string-case-fold a text)]
      (println "{} letters: {}" letters folded)
      (String::free! a folded))
    0))
```

```output
18 letters: ἀθῆναι, москва & zürich
```

### Reading input

```coil
(module example.lines)
(import "coil.alloc" :use [malloc-allocator])
(import "coil.io" :as io :use [Reader BufferedInput IoError])
(import "coil.math" :use [max])
(import "coil.string" :use [StringBuilder])

;;; How many lines `input` holds, and the longest, its newline aside.
(defn measure [(input (ptr Reader))] (-> (Result i64 IoError))
  (let [(mut buffered) (zeroed BufferedInput)
        lines (BufferedInput::init (mut buffered) input)
        (mut line) (StringBuilder::new (malloc-allocator))
        (mut count) 0
        (mut longest) 0]
    (defer (free! (mut line)))
    (block :read
      (loop
        (clear! (mut line))
        (match (io/read-line lines (mut line))
          (Err [e] (return-from :read (Err e)))
          (Ok [0] (break))
          (Ok [_]
              (set! count (+ count 1))
              (set! longest (max longest (len (trim-end (as-str line))))))))
      (println "{} lines, the longest {} bytes" count longest)
      (Ok count))))
```

- `(io/read-line r (mut line))` appends the next line to a `StringBuilder`, its
  newline included, and returns how many bytes it appended: `(Ok 0)` is the end
  of the input. Clear the builder to reuse it for the next line; `trim-end`
  drops the newline. Bytes that are not UTF-8 are `(Err (NotText offset))`, and
  the builder is left as it was.
- Read lines through a `BufferedInput` (or any `BufferedReader`): over a bare
  file or socket `read-line` must read a byte per call so as not to read past
  the newline.
- `(io/read-to-end r (mut bytes))` appends everything left to an
  `(ArrayList u8)`, and `(io/read-to-string a r)` returns it as a `String` the
  caller frees, or `NotText` if it is not UTF-8.
- `Take` bounds a reader: `(Take::init (mut t) r n)` is a Reader of at most `n`
  bytes of `r`. A line read through it that reaches the limit comes back without
  its newline, which is how a program refuses a line that is too long.
  `(Take::remaining (mut t))` says how many bytes are left.

### Time

```coil
(module example.timing)
(import "coil.time" :use [Instant SystemTime Duration])
(import "coil.cc" :as cc)

;;; Run `work` and say how long it took, in milliseconds.
(defn timed [(work (fnptr (cc/NativeCc::C) [] i64))] (-> i64)
  (let [start (Instant::now)
        result (work)]
    (println "{} ms" (Duration::as-millis (Instant::elapsed start)))
    result))

;;; Seconds since 1970, by the wall clock.
(defn unix-seconds [] (-> i64)
  (match (SystemTime::duration-since (SystemTime::now) (SystemTime::unix-epoch))
    (Ok [since] (Duration::as-secs since))
    (Err [_] 0)))
```

- `coil.time` is Rust's `std::time`. `(Instant::now)` reads the monotonic clock,
  for elapsed time and deadlines; `(SystemTime::now)` reads the wall clock, for
  timestamps, and that clock can be set back. Both return the time and panic if
  the clock cannot be read.
- `(Instant::elapsed start)` and `(Instant::duration-since later earlier)` give a
  `Duration`, zero rather than negative. `(SystemTime::duration-since t earlier)`
  is a `Result`, `(Err (TimeBackwards))` when `earlier` is the later.
- `Duration::seconds`, `millis`, `micros` and `nanos` make a Duration (a `Result`:
  a negative count is an error); `as-secs`, `as-millis`, `as-micros`, `as-nanos`,
  `as-secs-f64`, `subsec-millis` and `subsec-nanos` read one. Instants and
  Durations compare with `<` and the rest.
- `(Instant::from-now d)` is a deadline, `(remaining deadline)` what is left of
  it, `(sleep d)` and `(sleep-until deadline)` wait.

## Modules

```
; src/geometry/shapes.coil
(module myapp.geometry.shapes)
(export Circle area)                          ; optional: default exports everything

(defstruct Circle [(radius f64)])
(defn area [(c Circle)] (-> f64) (* 3.14159 (* (.radius c) (.radius c))))
```

```
; src/main.coil
(module myapp.main)
(import "myapp.geometry.shapes" :as shapes)    ; qualified: shapes/area
(import "coil.arraylist" :use [ArrayList])         ; selected names
(import "coil.hashmap" :use *)                 ; everything
(import "coil.io" :use * :exclude [print])     ; all but these
(import "coil.fmt" :use * :rename [[fmt fmt-to]])
(import "myapp.geometry.units" :use [Meters] :reexport) ; importers see Meters too
(import "myapp.sql" :as sql)                   ; (sql/query …) is read by its reader query
(import "myapp.data.people.json" :using myapp.json/Json :as people) ; a file Json reads
```

- An import names a **namespace**, never a file. Coil indexes every `.coil` file
  under the project's source roots, its dependencies and the standard library.
  The file that declares `(module myapp.geometry.shapes)` is that module wherever it
  lives.
- Prefix every module with your project's name. The standard library is `coil.*`.
- A file that other modules import must start with `(module NAME)`. A single-file
  program can omit it.
- Every module implicitly imports `coil.core` (`Option`, the traits, `println`,
  `when`, `for`…). An explicit `(import "coil.core" …)` replaces that implicit
  import, so you can exclude or shadow core names.
- `:reexport` passes an import on to the module's own importers, as if the module
  defined those names. It passes on exactly what the import refers: the `:use`
  list, less `:exclude`, under each `:rename`'s new name. A `:reexport` with no
  `:use` passes on every name of its module, although it refers none of them in the
  module itself. A module's `(export …)` list limits re-exported names too.
- Every name an `(export …)` list gives must be one the module defines (a
  definition its macros generate counts) or re-exports. A name it only imports
  is an error there: an import passes a name on only with `:reexport`.
- A list headed by a reader the module defines, as the import names it
  (`sql/query`), is read by that reader, not as Coil: it reads the list's text in
  its own syntax and answers a Coil form. A reader is a value whose type
  implements `coil.readers/Reader`; the module's other names are Coil as ever.
  See "Another language inside a Coil file" in PROJECTS.md (`coil guide
  project`). `coil.language`'s reader `language` defines a language in a file,
  `(lang/language calc …)`; `(calc …)` below it, and `(alias/calc …)` in the
  files that import it, are text in that language, and it reads whole files too
  (`:using`, below).
- `:using READER` imports a file that is not Coil, read by READER: a value or a
  type `MODULE/NAME`, or that name as this file's imports have it (`json/Json`,
  `Json`). The module is named by the file's place: `src/data/people.json` of the
  package `myapp` is `myapp.data.people.json`. A package can choose a reader for
  every file of a kind instead. See "Reading other file formats as modules" in
  PROJECTS.md.
- An unknown name that a module you could import defines and exports gets a
  hint naming that module and the import to add, such as
  `(import "coil.prop.stateful" :use [StateMachine])`, or the alias to write it
  through when the module is imported without `:use` naming it.

Two modules may declare the same C `extern`. A C symbol is global to the linker,
but a declaration belongs to the module that wrote it: each module's calls are
built against its own prototype, so declarations may differ in integer width
(`mode_t` as `u16` in one module and `i64` in another), as separate C files may. It
is an error only when no single callee could satisfy both: a different register
class (integer vs float vs struct vs pointer), arity, varargs, or calling
convention. On wasm, where an import is typed per symbol, every declaration of a
symbol must agree exactly.

`coil doc` lists the standard library, and `coil doc NAME` prints one
namespace's definitions and docs.

## Compile time

A `const` names an expression: literals, other constants, operators, casts,
constructors and questions about types such as `sizeof`. No code runs to make it, so
it answers for the target.

`(comptime E)` runs ordinary Coil while the program compiles, with the full language,
including allocation, collections and FFI, and leaves the literal it comes to.

```coil
(module example.consteval)
(defn fib [(n i64)] (-> i64) (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))

(const FIB-20 (comptime (fib 20)))
(const WORD-BITS (* 8 (cast i64 (sizeof i64))))

(defn main [] (-> i64)
  (println "{} {} {}" FIB-20 WORD-BITS (comptime (* 6 7)))
  0)
```

```output
6765 64 42
```

The result must be a literal-shaped value: a scalar, string, array, struct or sum. It
can't hold a pointer. `E` can use what has a value while the program compiles: top-level
names, a `let` around it that a `const` could hold, and generic parameters, for which it
runs once per instance. A parameter or a `(mut x)` has no value yet, and reading one is an
error. `E` is compiled for the machine running the compiler: ask about the target with a
`const`. A panic or failed check in `E` is a compile error at the `comptime`, after
its report. [COMPTIME.md](COMPTIME.md) has the details.

### Macros

A macro is a function from `Code` to `Code`. Quasiquote builds code: `` `form ``
quotes it, `~x` inserts a value, and `~@xs` splices a list.

```coil
(module example.macros)
(defn swap! [(a Code) (b Code)] (-> Code)
  `(let [tmp ~a]
     (set! ~a ~b)
     (set! ~b tmp)))

(defn repeat [(n Code) & (body Code)] (-> Code)
  `(for [_ (range 0 ~n)] ~@body))

(defn main [] (-> i64)
  (let [(mut tmp) 1 (mut other) 2]
    (swap! tmp other)
    (println "tmp={} other={}" tmp other)
    (repeat 2 (println "again"))
    0))
```

```output
tmp=2 other=1
again
again
```

- Macros are hygienic. The template's `tmp` is not the caller's `tmp`: names
  resolve where they were written.
- A definition a template writes under a name of its own wins, in that template, over
  one of the same name in the macro's module. So a template that defines `area` and
  calls `area` in it calls the one it defines.
- `'x` (quote) is plain data, as in Clojure: a quoted name has no scope of its
  own. Spliced into code it binds by its spelling where it lands, so
  `` `(let [~'it ~v] ~@body) `` binds an `it` the caller's body can use. Use
  quasiquote for a name that should mean what it means where the macro is written.
- `& (body Code)` collects the remaining arguments as one Code list.
- `Code` is an immutable collection: `(len form)`, `(get form i)` and
  `(for [child form] …)` walk it, and iterator consumers such as `any?` and `reduce`
  accept it. To build a list, push onto a `CodeBuilder` from
  `primitive/code-list-new` and splice it with `~@`.
- `coil expand FILE` prints the program after expansion, and `coil dev dump
  hygiene FILE` the same with scope information.
- A macro called at top level returns top-level forms, a `(do …)` for several: it is
  how a program generates definitions.
- A macro can ask the type checker about a form with `primitive/check-form`: whether
  it checks where the macro was called, with the caller's locals, and its type. So a
  macro can try code and write something else when it does not check:

```coil
(module example.check-form)
(import "coil.primitive" :as primitive)

; FORM's value where it can be printed, else its type
(defn show [(form Code)] (-> Code)
  (match (primitive/check-form `(println "{:?}" ~form))
    (primitive/FormCheck::Checks [printing _] printing)
    (_ (match (primitive/check-form form)
         (primitive/FormCheck::Checks [_ type]
           `(println "a value of type {}" ~(primitive/code-source type)))
         (_ form)))))

(defstruct Opaque [(x i64)])

(defn main [] (-> i64)
  (let [n 20 o (Opaque :x 1)]
    (show (+ n 1))
    (show (Some "s"))
    (show o)
    0))
```

```output
21
(Some "s")
a value of type example.check-form.Opaque
```

  Give back the form the answer holds, not the one asked about: it is checked already.
  [METAPROGRAMS.md](METAPROGRAMS.md) lists the other answers.

### Reflection

Inside a macro, `primitive/code-field-count`, `code-field-name`, `code-field-type`,
`code-variant-count`, `code-variant-name` and `code-trait-method-*` describe a type
named by a Code symbol. `derive` is built from them. The symbol names what it names
where it was written: `p/Shape` through that module's import, a bare `Shape` its own
type or one it imports with `:use`. A type of a module it does not import is not in
scope, whatever it is called.

### Custom derives

```coil
(module example.derive)
(import "coil.primitive" :as primitive)

(deftrait FieldNames [Self] (field-name [(x Self) (i i64)] (-> String)))

(defderive FieldNames
  (struct [T]
    (let [(mut arms) (primitive/code-list-new)]
      (for [i (range 0 (primitive/code-field-count T))]
        (push! (mut arms) `~i)
        (push! (mut arms) `~(primitive/code-str (primitive/code-field-name T i))))
      `(impl FieldNames ~T
         (field-name [(x ~T) (i i64)] (-> String)
           (case i ~@arms "?"))))))

(defstruct Point [(x i64) (y i64) (z i64)])
(derive FieldNames Point)

(defn main [] (-> i64)
  (let [p (Point :x 1 :y 2 :z 3)]
    (for [i (range 0 3)] (println "{}" (field-name p i))))
  0)
```

```output
x
y
z
```

Unquoting an ordinary value, as in `` `~i `` or a string, makes it a literal in the
generated code. A `defderive` has a `struct` arm, a `sum` arm, or both, and
deriving for a shape it lacks is an error at the `derive`. A `defderive` registers
the trait its name means in its own module, and a `derive` asks for the trait its
name means where the `derive` is written, so a module's own trait named `Eq` is its
own and not core's.

## Metaprograms: lints and transforms

A **checker** is a function over the whole program that reports problems; a
**lint** is a checker that suggests fixes. A **transform** rewrites the whole
program. Both are ordinary Coil functions, registered at top level by a macro:
`(lint/register-lint f)` from `coil.lint`, `(meta/register-checker f)` and
`(meta/register-transform f)` from `coil.meta`. They run whenever a build loads
their module: through an import, through `--use NAME` on the command line, or
through `[metaprograms] use = [...]` in `Coil.toml`. A **reader**, which turns
another file format into Coil forms, is no registration but a value whose type
implements `coil.readers`' `Reader`, which a package's `[readers]` names by its
definition, `".json" = "myapp.json/reader"` (see the projects guide).

A checker takes nothing, or the program, and returns `void`: `[] (-> void)` or
`[(program Code)] (-> void)`. A transform takes the program and returns it:
`[(program Code)] (-> Code)`. The program arrives as a list of modules,
`((module-name form…) …)`, and includes the standard library.
`coil.meta/user-forms` returns just the forms the user wrote, and `user-module?`
tells a transform which modules to leave alone.

### A lint with an automatic fix

`(meta/uses-of 'if)` is every form the program's own modules wrote headed by
`if`. This lint finds the ones that only turn their condition into a `bool`, and
`lint/suggest` reports each with a replacement built from the author's own nodes.
Plain `coil lint` then prints the fix, and `coil lint --fix` applies it, keeping
the original text and comments of every reused node.

```
(module myapp.lint.redundant-if)
(import "coil.meta" :as meta)
(import "coil.lint" :as lint)

(defn redundant-if [] (-> void)
  (for [[_ condition & branches :as form] (meta/uses-of 'if)
        :when (= branches `(true false))]
    (lint/suggest form "Use the condition directly" condition)))

(lint/register-lint redundant-if)
```

```
$ coil lint src/main.coil --use myapp.lint.redundant-if
warning: Use the condition directly
  --> src/main.coil:3:3
help: try: (> n 0)
$ coil lint src/main.coil --use myapp.lint.redundant-if --fix
```

A quoted name, `'len`, is found by its spelling: every `(len …)`, whatever each
`len` names where it is written. A quasiquoted one, `` `len ``, means what it means
in the lint's module, as a name in a macro's template does, and finds every call of
that, however it is written: `len`, `s/len`, a `:rename`. Core syntax (`if`,
`let*`, `match`) is found by its spelling either way. A quasiquoted name that names
nothing is an error, not an empty answer.

A lint that walks the program itself takes it. This one finds three or more
nested `if`s and proposes an equivalent `cond`:

```
(module myapp.lint.cond)
(import "coil.primitive" :as primitive)
(import "coil.meta" :use [user-forms])
(import "coil.lint" :as lint)

(defn hand-written-if? [(f Code)] (-> bool)
  (and (primitive/code-list? f)
       (= (len f) 4)
       (= (get f 0) `if)
       (not (primitive/code-macro? f))))    ; not produced by when/cond/case

(defn chain-length [(f Code)] (-> i64)
  (if (hand-written-if? f) (+ 1 (chain-length (get f 3))) 0))

(defn as-cond [(f Code)] (-> Code)
  (let [(mut clauses) (primitive/code-list-new)
        (mut at) f]
    (while (hand-written-if? at)
      (push! (mut clauses) (get at 1))
      (push! (mut clauses) (get at 2))
      (set! at (get at 3)))
    (push! (mut clauses) `:else)
    (push! (mut clauses) at)
    `(cond ~@clauses)))

(defn walk [(f Code)] (-> void)
  (if (>= (chain-length f) 3)
      (lint/suggest f "three or more nested ifs read better as a cond" (as-cond f))
      (for [child f] (walk child))))

(defn nested-ifs [(program Code)] (-> void)
  (for [form (user-forms program)] (walk form)))

(lint/register-lint nested-ifs)
```

`lint --fix` applies each checker run's suggestions as one transaction: all of
them or none. That keeps coordinated edits together, such as a signature and the
rewrites of its calls. `lint/suggest` opens a transaction of its own for each
suggestion, so a fix that does not compile is dropped alone and reported, and the
rest still land; `primitive/suggest` adds to the one open, and
`(primitive/suggest-transaction)` opens the next.

`--fix` repeats until nothing changes. Each round is one full analysis of the
program, which costs about what `coil check` does, and a round whose fixes do not
compile is split until the part that does is found, one analysis per try. A run
spends at most 64 analyses, or N with `--max-analyses N`. When they run out it
stops with an error, every file holds a state that compiled, and running `--fix`
again continues from there. With `--verbose`, lint prints a line as each analysis
finishes, with what it was for and how long it took.

To report without a fix, use `(primitive/warn node msg)`, or
`(primitive/report node msg)` for an error that fails the build. Coil collects
diagnostics, so one run reports all of them. `(primitive/report-detailed node msg
details)` is a `report` that also underlines other places with labels and adds
notes, help and an error code; METAPROGRAMS.md describes it.
`(primitive/lint-param "myapp.lint.depth" "3")` reads a
`--lint-param myapp.lint.depth=5` option.

Checkers run after type checking, so they can ask what the compiler decided:

- `(primitive/type-of node)` is the inferred type, a `primitive/TypeAnswer`:
  `(TypeIs t)`, or `(TypeUnknown)` for a node the checker gave none.
- `(primitive/code-dyn-coercion? node)` tells whether Coil implicitly converted
  a pointer or borrow to a trait object at that node. `type-of` gives the
  resulting trait object type in that case. A generic call that already
  returns a trait object gives `false` for this query.
- `(primitive/code-decl call)` is exactly which definition or impl method a call
  resolved to, even among same-named functions in several modules, a
  `primitive/DeclAnswer`: `(Declared MODULE KIND NAME SIGNATURE)` with a
  `primitive/DeclKind` such as `(FunctionDecl)` or `(MethodDecl)`, or
  `(DeclUnresolved)` or `(DeclAmbiguous)`. Pass the whole call node, not its head
  symbol.
- `(primitive/binding-of ref)` identifies a local binding, which distinguishes
  shadowed names.
- `(primitive/resolve-at node name)` is what the symbol `name` would denote if it
  were written as a call head at `node`, a `primitive/Resolution`:
  `(ResolvesLocal)` under a local of that name, `(ResolvesTo q)` with the
  qualified declaration a call there reaches (`coil.core.len` for the `Len`
  method), `(ResolvesNothing)` when nothing has that name, or
  `(ResolutionUnknown)` for a node the compiler did not resolve (a macro call; ask
  at an argument instead). Ask it before a fix inserts a name: a local `len`, or a
  module's own `len`, would otherwise capture the call.
- `(primitive/code-alias-of ref)` is the `defalias` a reference went through, a
  `primitive/AliasUse`: `(ThroughAlias q)` with the alias's qualified name, or
  `(NoAlias)` when it names its declaration directly or a local (`code-decl` gives
  the declaration the alias leads to). Pass a symbol or a whole call;
  `(AliasUnknown)` means the compiler did not resolve that node.
- `(primitive/code-macro-of node)` is where the node came from, a
  `primitive/Provenance`: `(ExpandedBy q)` with the qualified name of the macro
  whose expansion produced it, or `(Handwritten)` (`code-macro?` is false). A
  macro's own quasiquoted template is hand-written; the forms its expansion
  produces at a call site are not.

These answers are sums declared in `coil.primitive`, so a checker matches on them:

```
(match (primitive/resolve-at call `len)
  (primitive/Resolution::ResolvesTo [q] (primitive/code-eq q `coil.core.len))
  (_ false))
```
- `(primitive/code-doc node)` is a definition's `;;;` documentation.

### A transform

This transform defines a tiny dialect: `(inc e)` means `(+ e 1)`. It rebuilds only
the nodes that contain an `inc`. `code-list-like` keeps each rebuilt node's shape,
source location and hygiene. A transform returns the list of modules.

```
(module myapp.inc)
(import "coil.primitive" :as primitive)
(import "coil.meta" :as meta)

(defn inc-call? [(f Code)] (-> bool)
  (and (primitive/code-list? f) (= (len f) 2) (= (get f 0) `inc)))

(defn mentions-inc? [(f Code)] (-> bool)
  (or (inc-call? f) (any? (fn [child] (mentions-inc? child)) f)))

(defn rewrite [(f Code)] (-> Code)
  (cond (inc-call? f) `(+ ~(rewrite (get f 1)) 1)
        (mentions-inc? f)
          (let [(mut kids) (primitive/code-list-new)]
            (for [child f] (push! (mut kids) (rewrite child)))
            (primitive/code-list-like f `(~@kids)))
        :else f))

(defn desugar-inc [(program Code)] (-> Code)
  (let [(mut out) (primitive/code-list-new)]
    (for [m program] (push! (mut out) (rewrite m)))
    `(~@out)))

(meta/register-transform desugar-inc)
```

A module that does `(import "myapp.inc")` can now write `(inc (inc 40))`.

Transforms run until the program stops changing, and Coil type-checks the program
again after each round. A transform may receive code that doesn't type-check yet;
that is how `inc` becomes valid. Checkers run afterwards, once.
`:phase (phase/Phase::BeforeExpand)`, a `coil.phase.Phase` value under `(import
"coil.phase" :as phase)`, runs a checker or transform on the source before macro
expansion; see [METAPROGRAMS.md](METAPROGRAMS.md) for phases,
`register-transform-once`, and the full reflection API.

A checker or transform is handed every module of the program, the standard
library's among them. One that reads and changes only the program's own modules
can say so with `:modules (phase/Modules::OwnModules)`, as `coil.test-runner` does; a
compile then keeps building on the toolchain's prebuilt library instead of
compiling the library from source again for it.

The bundled lints are in `coil.lint.*`. Checkers are ordinary metaprograms and
`coil check` runs them over every source of the project: `--use` adds one, `--diff`
prints what they suggest as a patch and `--fix` applies it, keeping only what
compiles. `coil lint` is `coil check --use coil.lint.default`. Add opt-in lints with `--use`, for example
`coil.lint.no-star-imports` and `coil.lint.allocator`. Two rewrite a program
written before a change to the language: `coil.lint.for` the `for` of a binding
and collection written bare, and `coil.lint.metaprograms` the `checker` and
`transform` forms and the imports of `coil.lint.names`.

## FFI

```coil
(module example.ffi)
(import "coil.cc" :as cc)

(extern strlen :cc (cc/NativeCc::C) [(ptr i8)] (-> u64))
(extern qsort :cc (cc/NativeCc::C) [(ptr i8) u64 u64 (fnptr (cc/NativeCc::C) [(ptr i64) (ptr i64)] i32)] (-> void))

(defn compare [(a (ptr i64)) (b (ptr i64))] (-> i32)
  (cond (< (load a) (load b)) -1
        (> (load a) (load b)) 1
        :else 0))

(defn main [] (-> i64)
  (let [(mut xs) [5 3 9 1]]
    (qsort (cast (ptr i8) (mut xs)) 4 8 (fnptr-of compare))
    (println "{} {} {} {} / {}" (get xs 0) (get xs 1) (get xs 2) (get xs 3) (strlen c"four"))
    0))
```

```output
1 3 5 9 / 4
```

- `(extern name :cc (cc/NativeCc::C) [ArgTypes…] (-> R))` declares a C function; `...` marks
  varargs. `:as "symbol"` binds a different linker name.
- `coil.libc` declares the C library functions the standard library uses
  (`read`, `write`, `open`, `close`, `memcpy`, `getenv`, `fork`, `waitpid`,
  `mkdir` with the target's `mode_t`, …): `(import "coil.libc" :as libc)`, then
  `(libc/getpid)`. `coil.os`, `coil.fs`, `coil.io`, `coil.mem` and `coil.temp`
  export only their Coil APIs, such as `os/get-env`, `os/current-dir`,
  `fs/create-dir`, `fs/rename` and `os/exit`. A program that declares one of
  libc's functions itself gives it the same prototype.
- An extern of `setjmp`, `_setjmp`, `sigsetjmp`, `__sigsetjmp`, `savectx`,
  `vfork` or `getcontext` (by linker name, the list C compilers know) can
  return more than once, and the function that calls it is compiled for that: it
  keeps its frame until it returns, so none of its calls is a tail call, and it
  is not inlined. As in C, a local the function changes after the first return
  has an unspecified value at the second; keep such state in memory, or write it
  with `primitive/volatile-store!`. Calling one through a function pointer is not
  covered. Wasm and `coil dev interp` refuse such a call. On Linux, `sigsetjmp` is
  glibc's `__sigsetjmp`.
- A calling convention is a value of `coil.cc.NativeCc`, `(cc/NativeCc::C)`, `(cc/NativeCc::Fast)`,
  `(cc/NativeCc::Cold)`, `(cc/NativeCc::Tail)`, `(cc/NativeCc::SwiftTail)` or `(cc/NativeCc::PreserveNone)`,
  under `(import "coil.cc" :as cc)`,
  or the name of a `defcc` that pins arguments to registers with `:lower (cc/Lowering::Shim)`.
  A function or extern that names none uses `(cc/NativeCc::C)`.
- `(cc/NativeCc::Tail)` and `(cc/NativeCc::PreserveNone)` are for functions that call each
  other in tail position: between two under the same one such a call is a jump, whatever
  each takes, when the arguments are words and floats that fit in registers (six words on
  x86-64, eight on AArch64, and eight floats). Under `PreserveNone` the function called
  also keeps no register for its caller, so an interpreter's handlers, which jump from one
  to the next, save none. Whatever calls the first of them saves them all, so keep it
  off functions that are called in the ordinary way. A pointer to one has the convention in
  its type, `(fnptr (cc/NativeCc::PreserveNone) [i64] i64)`; C calls one only through
  `export-c`, and neither `main`, nor a function with `...`, nor one whose body is
  machine code can be under either. `(cc/NativeCc::SwiftTail)` is as `Tail`.
- Structs and floats cross the C ABI by value in both directions.
  A C struct of bitfields is a `(layout/Layout::Bits)` struct, also as a field of a
  packed one. Bitfields written directly in a packed C struct are not a struct of
  their own: declare the bytes they fill as an `(array u8 N)`, and C finds them where
  it looks. On x86-64 Linux, gcc and clang pass some packed structs of at most 16
  bytes differently, those holding a struct off its alignment whose own data is all
  aligned, or is bitfields; Coil does as gcc there, so a C library built with clang
  gets them wrong from Coil, as it does from gcc. On macOS Coil does as clang.
- `(cast (ptr T) (mut x))` gives C a pointer to a local.
- A Coil function passed to C as a callback is `(fnptr-of f)`, or its address,
  `(cast (ptr i8) (fnptr-of f))`. If the callback takes a struct by value and C is
  given a plain address, write the pointer's type, or C calls the wrong entry and the
  function reads the struct's contents as an address:
  `(cast (ptr i8) (cast (fnptr (cc/NativeCc::C) [Point] i64) (fnptr-of f)))`. A
  parameter of that `fnptr` type, or an `(export-c f)`, does the same. `coil lint` warns
  where such an address is given straight to an `extern`.
- `(export-c [f :as "name"])` makes a Coil function callable from C. `(export-c draw-line)`
  names the symbol after the function, its hyphens as underscores: `draw_line`.
  It defines that C symbol for the whole program, so every `extern` of the same
  symbol, the standard library's included, binds to your function instead of
  libc's, as when C objects are linked and one defines what another declares. The
  function must be something those externs could have called: the same register
  classes and arity (integer widths may differ), and no struct by value.
- `(cimport "header.h" :use [names…])` generates declarations for the listed names
  from a real header, and `coil cimport header.h` prints bindings for a whole
  header. Select the same `--target` when generating bindings separately.
  For example, `coil cimport layout.h --target wasm32` uses Clang's wasm32
  data model. In a build the form uses the program target automatically.
  Pass target SDK paths through `:flags` if the header needs them. Cross builds
  can fold constants and layouts but cannot execute a target probe on the host.
  A record's fields are where clang lays them out: a packed or over-aligned one has the
  `:layout` that says so, and what an anonymous member holds is among the record's own
  fields. A struct of bitfields is a `Bits` one where one integer holds them; else the
  bytes they are in are a field, `_bitsN` from byte N, and
  `:probe [(NAME :bits "struct S" "field")]` gives `NAME_byte`, `NAME_bit` and
  `NAME_width`. A record with a field Coil has no type for, such as a `long double`, has
  its C size and no fields: a pointer to one can be passed, and a function that takes or
  gives one by value is left out, or refused if `:use` names it. So is one that takes or
  gives a record C passes by something its fields don't show, such as a bitfield of no
  bits in a union on x86-64; the message says what.
- `(declare f [(x T)] (-> R))` declares a Coil function compiled in another unit,
  as prebuilt units use. `(declare g T)` declares a `def` of type `T` another unit
  holds the storage of; reading `g` reads that unit's value.
- Link libraries with `-lNAME`, or in `Coil.toml` ([PROJECTS.md](PROJECTS.md)).

## Documentation comments

```
;;; Parse a decimal integer. Returns `(Err (Empty))` for an empty slice.
(defn parse [(s String)] (-> (Result i64 ParseError)) …)

;; An ordinary comment; not documentation.
```

A run of `;;;` lines directly above a definition is its documentation, and one
directly above `(module …)` documents the module. `coil doc FILE --documented`
prints a module's documented API as Markdown, and checkers can read it with
`primitive/code-doc`.

## Line directives

Coil generated from another file can say where each part of it came from, as
C's `#line` and Go's `//line` do:

```
;#line "grammar.rules" 40:7
(defn rule [] (-> i64) …)
;#line
(defn helper [] (-> i64) …)
```

- A comment that starts a line with `;#line "FILE" LINE:COLUMN` (or `;#line
  "FILE" LINE`, column 1) places the text from the next line on in FILE, from
  that line and column. Diagnostics, panic locations and debug info report
  there. The name is used as written; `\"` and `\\` escape in it.
- It lasts until the next directive. A bare `;#line` ends it, and the text after
  it is the file's own again.
- A comment that starts as `;#line` but does not follow this form is an error.
  Anywhere else in a line, `;#line` is an ordinary comment.
- A reader can put directives in the text it hands `primitive/code-read`, so
  what it generates is located in the guest file, whether it is read in the
  compiler or written out as a `.coil` file and compiled later.

## Tests

```coil
(module example.tests)
(defn clamp [(x i64) (lo i64) (hi i64)] (-> i64)
  (cond (< x lo) lo (> x hi) hi :else x))

(deftest clamp-keeps-values-in-range
  (assert-eq (clamp 5 0 10) 5)
  (assert-eq (clamp -3 0 10) 0)
  (assert (<= (clamp 99 0 10) 10)))
```

`coil test FILE` runs each `deftest` in its own process, so a crash in one test
leaves the others running. In a project, `coil test` with no file finds the test
files from `Coil.toml`.

`defprop` states a property over generated inputs and shrinks any failure to a
minimal counterexample:

```
(import "coil.prop" :use *)

(defprop clamp-stays-in-range [(x i64) (lo i64) (hi i64)]
  (assume (<= lo hi))
  (let [y (clamp x lo hi)] (and (>= y lo) (<= y hi))))
```

[TESTING.md](TESTING.md) covers filters, suites, generators and `coil fuzz`.

## The metal tier

The rest of the language sits on primitive operations in `coil.primitive`. You
rarely need them directly:

```coil
(module example.metal)
(import "coil.primitive" :as primitive)

(defn main [] (-> i64)
  (let [x (: 0b1011_0000 u8)]
    (println "{} {} {}" (primitive/popcount x) (primitive/ctz x) (primitive/udiv (: 200 u8) 3))
    (println "{}" (primitive/imul-overflow? (: 9223372036854775807 i64) 2))
    0))
```

```output
3 4 66
true
```

| Operation | Primitives |
|---|---|
| Integer arithmetic, any width | `iadd isub imul idiv irem`, unsigned `udiv urem`, `iand ior ixor ishl ishr` |
| Comparison | `icmp-eq`… (integers only); `fcmp-eq`… for floats |
| Bits | `clz ctz popcount bswap rotl rotr mulhi` |
| Overflow | `iadd-overflow? isub-overflow? imul-overflow?`; `iadd-wrapping isub-wrapping imul-wrapping`, which `--sanitize=undefined` lets wrap; `coil.integer` has `overflowing-add` and friends |
| Places | `load`, `store!`, `field`, `index` (pointer arithmetic) |
| Uninitialized storage | `alloc-stack` (frame lifetime), `alloc-stack-bytes`, `alloc-static` (a global cell, with an optional initializer, `:as "symbol"`, or sparse `:elements`) |
| Storage for each thread | `alloc-thread-local` (a cell for each thread, with an optional constant initializer or sparse `:elements`; see below) |
| Aliasing | `alias-load`/`alias-store!` access memory through a pointer of another type than what is stored there |
| Inline IR | `llvm-ir` |
| Machine code | `machine-code`, a function's whole body (see below) |
| SIMD | `(vec T N)`, `(mask N)`, and `coil.simd`; see [SIMD.md](SIMD.md) |

`load`, `store!`, `field`, `index`, `cast`, `sizeof`, `alignof`, `offsetof`, `zeroed`,
`claim`, `fnptr-of` and `call-ptr` are also available without the prefix. `(index p k)` steps
a pointer by `k` elements; on a `(mut p)` local or parameter holding a pointer it
steps the pointer the cell holds. `coil lint --fix`
rewrites a `primitive/…` call that has an everyday spelling, such as those names or
an operator (`iadd` on an `i64` is `+`), and then deletes the import if nothing else
needs it. Null is
`(cast (ptr T) 0)`, and pointers compare by address with the ordinary operators.

⚠ `alloc-stack` storage lasts until the *function* returns, so calling it in a loop
grows the stack on every iteration. Prefer an initialized `(mut x)` local: a
`(mut x)` is frame storage with an address, and `(mut x)` passed to a function taking
`(ptr T)` is that address. `coil lint --fix` turns a stack cell into such a local when
every use allows it and its type owns nothing (a cell never runs `Drop`).

`(primitive/alloc-thread-local T [init])` is `alloc-static` with one cell for each
thread: each thread's begins as the initializer (zeroed without one), and its value
is the calling thread's cell, the same address every time that thread asks. Write it
in a function that gives the address, as you would a static, and call the function
wherever the cell is wanted:

```coil
(module example.thread-local)
(import "coil.primitive" :as primitive)
(import "coil.thread" :as thread)

(defn calls [] (-> (ptr i64))
  (primitive/alloc-thread-local i64 100))

(defn count-calls [(arg (ptr i8))] (-> (ptr i8))
  (for [_ (range 0 3)] (store! (calls) (+ (load (calls)) 1)))
  (store! (cast (ptr i64) arg) (load (calls)))
  arg)

(defn main [] (-> i64)
  (store! (calls) 7)
  (let [(mut worker) (zeroed thread/Thread)
        (mut seen) 0]
    (thread/Thread::spawn (mut worker) (fnptr-of count-calls) (cast (ptr i8) (mut seen)))
    (join (mut worker))
    (println "{} {}" seen (load (calls)))
    0))
```

```output
103 7
```

- The initializer is a constant, laid out with the program, as a static's is; a
  `(comptime …)` computes one. It cannot hold a thread-local's address (each
  thread's differs), and neither can a static's initializer or a `def`'s value.
- There is no `:as`: no C symbol names a thread's cell.
- A cell is the thread's until the thread ends, and nothing in it is dropped then.
  Code that must clean up at thread exit registers it itself (for instance with a
  `pthread_key_create` destructor).
- Compiled into a program, a cell is the platform's own thread-local storage (a
  Mach-O TLV descriptor, ELF's `.tdata`), which the system sets up for each thread;
  a wasm module, with one thread, has one cell. Compile-time code and the JIT find a thread's cell through a small
  runtime routine instead (`native-backend.rt.thread-local`), allocated when the
  thread first asks.

`(primitive/thread-pointer)` is the running thread's thread pointer as the target's
ABI defines it, a `(ptr i8)` that is the same each time a thread asks and another in
each thread, read in one or two instructions with no call:

- On Apple AArch64 it is the base of the thread's pthread-specific data
  (`TPIDRRO_EL0`, its low three bits clear): the word at `key * 8` from it holds the
  value the thread gave pthread key `key`, as libpthread's own inline reads find it.
  A per-thread root kept in a key's slot is read so with a load, where a
  thread-local's address on Darwin costs a call of the TLV descriptor's routine.
- On Linux it is the pointer ELF thread-local storage is laid out from
  (`TPIDR_EL0` on AArch64, the `%fs` base on x86-64).
- A target the compiler reads none of (x86-64 macOS, wasm) refuses it at the call.

What lies at the pointer is the platform's, not Coil's: code that reads it chooses
per operating system (`os-pick`).

### Target-specific code

`(target-arch)` is the architecture being compiled for, a `coil.core.Arch`:
`X86_64`, `Aarch64`, `Riscv32`, `Arm`, `Wasm32` or `Wasm64`. It is a compile-time
question, asked in a macro, and the macro chooses what to expand to with a
`match`. A `match` that leaves an architecture out is an error, so every target
is a choice someone made. `(target-os)` is the operating system, a
`coil.core.Os`: `Linux`, `Darwin` (macOS, and iOS, tvOS, watchOS and visionOS,
which share its userland), `Windows` (COFF object generation), `Wasm`
(a WebAssembly module's host) or `BareMetal` (a `*-none` triple).

```coil
(module example.target)
(import "coil.cc" :as cc)
(import "coil.primitive" :as primitive)

(defn pointer-bits [] (-> Code)
  (match (target-arch)
    (X86_64 [] `64)
    (Aarch64 [] `64)
    (Wasm64 [] `64)
    (Riscv32 [] `32)
    (Arm [] `32)
    (Wasm32 [] `32)))

(const POINTER-BITS (pointer-bits))

; Darwin numbers O_CREAT 512; Linux, 64
(defn o-creat [] (-> Code)
  (match (target-os)
    (Darwin [] `512)
    (Linux [] `64)
    (Wasm [] `512)
    (Windows [] (primitive/error "use a Windows file adapter"))
    (BareMetal [] (primitive/error "bare metal has no files"))))

(const O-CREAT (o-creat))

; add x0, x0, x1 on AArch64; lea rax, [rdi+rsi] on x86-64
(defn define-add [(name Code)] (-> Code)
  (match (target-arch)
    (Aarch64 []
             `(defn ~name :cc (cc/NativeCc::C) [(a i64) (b i64)] (-> i64)
                (primitive/machine-code (Aarch64) 0x00 0x00 0x01 0x8b)))
    (X86_64 []
            `(defn ~name :cc (cc/NativeCc::C) [(a i64) (b i64)] (-> i64)
               (primitive/machine-code (X86_64) 0x48 0x8d 0x04 0x37)))
    (_ (primitive/error "add has machine code for aarch64 and x86_64"))))

(define-add add)

(defn main [] (-> i64)
  (println "{} {} {}" POINTER-BITS (add 40 2) (> O-CREAT 0))
  0)
```

```output
64 42 true
```

- `(primitive/machine-code ARCH BYTE…)` is the whole body of a `defn`: the
  function is those bytes, then the target's return instruction unless it
  returns `never`. Its `:cc` is the contract. Arguments arrive where the
  convention puts them and the result leaves there; a `:lower (cc/Lowering::Shim)`
  convention (`coil.cc` imported `:as cc`) pins them to registers of your
  choosing, and one with no `:ret` carries only functions that return `void` or
  `never`. Machine code may change only the registers its convention's
  `:clobber` names. An ordinary body under a `(cc/Lowering::Shim)` convention is compiled
  for C and reached through a trampoline, so that
  convention's `:clobber` must name every register a C function may change; the
  checker lists any it leaves out.
- Under a `(cc/Lowering::Shim)` convention, `:inline (Always)` or `:inline (Hint)` puts
  the bytes in each caller instead of a call. The convention is still the
  contract: the caller puts the arguments in `:params`, reads the result from
  `:ret`, and expects every register in `:clobber`, and `:ret`, to have changed.
  The bytes must not depend on being called: no return of their own, no use of
  the return address, and the stack pointer left as they found it. Under any
  other convention, `:inline` on machine code is an error, because nothing
  says which registers the bytes touch.
- ARCH is checked against the target, so bytes for another architecture are an
  error where they are written. A module of one architecture's machine code, such
  as `coil.arch.riscv` (control and status registers, read, written, and with
  bits set or cleared in one instruction, a named mask of up to 5 bits as the
  instruction's own operand; `wfi!`, `mret!`, `enter!`),
  compiles only for that architecture: import it from code a `match` chose for it.
- The bytes must be whole instructions (4 bytes each on AArch64, 2 or 4 on
  RISC-V). A call is assumed to read and write any memory. WebAssembly and the
  bytecode interpreter run no machine code.
- `(arch-name arch)` spells an architecture as a target triple does, and
  `(os-name os)` an operating system (`none` for bare metal). `coil.os`'s
  `os-pick` takes a form each for Linux, Darwin and Wasm. Use a `target-os`
  match for Windows or bare metal. The hosted system library requires
  Linux, Darwin or an appropriate Wasm host.
  `os-machine-pick` takes two for Linux, x86-64's and AArch64's, for what Linux
  numbers or lays out by machine.

## Gotchas

- Float `=` is IEEE equality, so a NaN is not `=` to itself.
- `if` needs both branches, of the same type, when its value is used.
- `cast` between floats and integers converts the value, not the bits.
- `primitive/…` names require `(import "coil.primitive" :as primitive)`.
- `primitive/iadd`/`isub`/`imul` wrap and `primitive/cast` keeps the low bits; in
  a debug build (or with `--safety`; DEBUGGING.md) `+ - *` and `cast` are checked instead. Use the
  primitive when wrapping or truncating is the point.
- You can't implement a trait for `(mut T)`; implement it for `T`.
- `(dyn Trait)` accepts a `(mut local)` or a `(ptr T)`, not an immutable borrow.
- Don't call `alloc-stack` in a loop, and never return a pointer to a local.
- `call` is a built-in form, so no function can be named `call` (except the
  method of a `Callable` impl).
- A built-in type's name (`i64`, `bool`, `void`, `never`, `Code`, …) can't name a
  struct, sum or trait. `Option` and `Result` are ordinary definitions, and a
  module's own definition of one shadows them there.
