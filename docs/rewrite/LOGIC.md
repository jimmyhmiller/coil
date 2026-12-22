# Writing Logic

Logic (`.logic`) says what is so. A function in it is a value in terms of its
parameters; nothing in it changes anything, goes back, or leaves early to do something
else. Loom (`.loom`) keeps what has an effect. The grammar is
`src/compiler/dsls/logic/logic.syntax` with `relations.syntax`, `expr/premises.syntax`
and `expr/pure.syntax`; `compiler-tests/logic-forms/forms.logic` has an example of every
form and is run by `compiler-tests/logic-forms.sh`.

## Which form

| What the Loom does | Logic |
| --- | --- |
| an early `return X` | `yield X when PREMISES;` |
| `reject M at N` in an `if` | `reject M at N when PREMISES;` |
| `try check(x);`, its value not used | `require check(x) when PREMISES;` |
| a list made by pushing | `[E for PREMISES]`, `[a, xs..., b]`, `[E for ... distinct by K]` |
| a search that leaves with what it finds | `first { E for PREMISES } else D`, `exists { ... }`, `every P in XS satisfies { ... }` |
| counting, adding up, the largest | `count { }`, `sum { }`, `max { } else D` |
| a text builder | a text with `{...}` in it, `join { E by SEP for PREMISES }` |
| a map filled in a loop | `Map[K, V] { K => V for PREMISES }` |
| locals carried from step to step | `fold (a = A, b = B) for PREMISES until C next (a2, b2) gives E`; `scan` for the list of each step's |
| moving an index along | `iterate (i = 0) while C next (i + 1) gives i` |
| a worklist and a seen set | `closure NAME(...) ->* T by KEY of it { yield ...; from x yield ... when ...; }`, `dependencies first` for an order |
| a table of cases | a `relation` |

Premises are a relation's: `x in xs`, `i in 0..n`, `Some(d) = f(x)`, `y = E`, a condition,
`not (...)`. What they bind is seen after them and in what is given.

## What to watch

- A name already in scope, in a pattern, is **tested** and not bound: `Some(x) = f()` with
  an `x` in scope asks whether it is that `x`. Give it another name.
- The steps of a `fold` are all worked out from the values before the step.
- A premise is worked out again by each clause that has it. What costs something and is
  used by several gets a `let` before them.
- An arm that does nothing still keeps later arms from what it matches.
- What a list is of has to be known from its place (the result, a parameter or field this
  file declares, a `let` with a type), or be said: `List[T][...]`.
- A function that writes to what it is given, prints, or calls one that gives no value, is
  no value: it stays in Loom until its effect has a design of its own. Do not hide an
  effect in a function that looks like a value.
- `x in [a, b]` tests each in turn and makes no list. A list made only to be gone through
  once is better a premise.

## What it is for

Rules: what is so of a program, a type, a command line. Code that says how to go about
something is not made declarative by being written here function by function. If a module
is a walk, a search with a memory, or the building of something, it wants a language whose
engine owns the order and the keeping (`.dataflow`, `.judge`, `.lower`), and only what
those rules ask about belongs in Logic.
