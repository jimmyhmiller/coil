# Text in Coil

Status: implemented in `coil.string`. The earlier design, with borrowed
`StringView`s, opaque `StringIndex` positions and the `Text` traits, is kept in
[docs/archive/STRING-2026-views.md](../archive/STRING-2026-views.md); this
document replaces it.

## Two types

Coil has two text types, as Rust has `&str` and `String`:

| Type | What it is | Who owns the bytes |
| --- | --- | --- |
| `String` | text nothing writes; a string literal's type | whoever made the bytes |
| `StringBuilder` | text being built: a growable buffer | the builder, from its allocator |

`String` is laid out and passed as a `(slice u8)` is, `{data, len}`, but it is
its own type. No operation writes a String's bytes. `(cast (slice u8) s)` reads
them as bytes, and `(cast String bytes)` treats bytes as text without checking
them; `(String::from-utf8 bytes)` checks them first.

A String owns nothing. A literal's bytes live in the program. A String made by
`format`, `String::copy` or `StringBuilder::finish!` lives in the allocator it
was made from, and `(String::free! a s)` gives it back. A String that a region
or arena allocated goes with it.

`StringBuilder` holds an `(ArrayList u8)`. `push-str!`, `push!` (a byte; a
character literal such as `#\a` is a byte), `push-rune!` and `format!` append to
it. `as-str` lends its text as a String until the next change. `finish!` hands
the buffer to a String and leaves the builder empty. `into-bytes!` does the same
for contents that are not text. A builder is not a map key: it has no `Hash`.

```coil
(import "coil.string" :use [StringBuilder format format!])

(let [(mut sb) (StringBuilder::new a)]
  (push-str! (mut sb) "x=")
  (format! (mut sb) "{} y={}" x y)
  (finish! (mut sb)))            ; a String; (String::free! a s) when done

(format a "{}-{}" name n)        ; the same, in one call
```

## Positions are byte offsets

Positions in text are `i64` byte offsets, as in Rust. `find` returns one.
`sub`, `rune-at`, `StringBuilder::truncate!` and `StringBuilder::remove!` take
them. An offset inside a UTF-8 character is a mistake, and those operations
panic at one, as Rust's slicing does. `char-boundary?` says whether an offset is
a boundary, and `next-boundary` steps to the next one. A byte that is not part
of valid UTF-8 never stops `runes`, which yields U+FFFD for it.

## Units

A String has no default unit of iteration. Each unit is asked for by name:

```coil
(len s)                          ; bytes, O(1)
(byte-at s i)                    ; byte I
(for [b (bytes s)] ...)            ; u8s
(for [r (runes s)] ...)            ; Runes, Unicode scalar values
(for [ch (grapheme/chars s)] ...)  ; extended grapheme clusters (coil.unicode.grapheme)
```

## Operations

`String` methods need no import, because every program loads `coil.string`:

- Reading: `len`, `byte-at`, `data` (for C), `bytes`, `runes`, `rune-at`.
- Boundaries: `char-boundary?`, `next-boundary`.
- Searching: `find`, `find-from`, `contains?`, `starts-with?`, `ends-with?`, and
  `starts-with-at?`, which compares bytes at any offset, for a lexer.
- Cutting: `sub`, `trim`, `trim-end`, `split`. `split` is an iterator whose pieces share the
  text's bytes; an empty separator gives the text whole.
- Comparing: `=`, `<` and the rest by bytes; `cmp` gives -1, 0 or 1; `hash`.
- Converting: `from-utf8` checks bytes, and `parse-int` reads a decimal integer.
- Owning: `copy` puts the bytes in an allocator, and `free!` gives them back.

The free functions (`format`, `format!`, `blank?`, `scalar-width`,
`continuation-byte?`, and the C string helpers `to-cstr`, `from-cstr`,
`length-of-cstr` and `free-cstr`) are imported by name.

## Maps keep keys as they are given

A `HashMap`, `PMap` or `AMap` keyed by `String` stores each key as it is given,
as Zig's maps do. It does not copy the key, and it does not free it. A program
whose keys come from a buffer it reuses copies a key in when the map finds it
new, with `get-or-put!`, and frees its copies when it removes a key or drops the
map:

```coil
(let [slot (get-or-put! (mut counts) word)]
  (unless (.found slot)
    (store! (.key slot) (String::copy a (cast (slice u8) word)))
    0)
  (store! (.value slot) (+ (load (.value slot)) 1)))

; before dropping the map
(for-entries [k v (mut counts)] (String::free! a (load k)))
(free! (mut counts))
```

`get-key` finds the map's own copy of a key, so a removal can free it.
