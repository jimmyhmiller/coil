# Changelog

What changes for programs written in Coil. The newest is first.

## Unreleased

### A `String` is no longer taken for a `(slice u8)`

A string literal has been a `String` for a while, but a `String` still served wherever
bytes were wanted, and bytes wherever text was. That has ended: they are two types, and
giving one for the other is an error that names the cast. Nothing about how either is
stored has changed, and a cast copies nothing.

| Where you have | and need | write |
|---|---|---|
| a `String` `s` | its bytes, to read | `(cast (slice u8) s)` |
| bytes `b`, a `(slice u8)` | text | `(cast String b)`, or `(String::from-utf8 b)`, which checks them |
| an array of bytes `a` | text | `(cast String (: a (slice u8)))` |
| a `String` `s` | a loop over it | `(for [b (bytes s)] …)` for bytes, `(for [r (runes s)] …)` for characters |
| a `String` `s` | a part of it | `(String::sub s from to)`, not `subslice` |

Most code needs no cast but the right type in a declaration: a parameter, result or field
that holds text and says `(slice u8)` should say `String`.

- `(let [(mut s) "ab"] …)` makes `s` a `String`. It was a `(slice u8)`. Where it is to hold
  other bytes, start it with `(cast (slice u8) "ab")`.
- `(hash s)` of such an `s` gives another number than before, since the two types hash
  differently. Hash `(cast (slice u8) s)` where a stored number must stay the same.
- A text pattern matches a `String` only. For bytes inside a variant, name them and test
  them: `(Some [b] :when (= b (cast (slice u8) "ab")) …)`.
- `~x` in a macro's template gives back the type `x` had: of a `(slice u8)` it is bytes,
  where it was a `String`. Write `~(cast String x)` for a string literal.
- `coil.lint.string`, the lint that moved code, is gone with `primitive/migrate-text!`. The
  Coil before this one still has both: `coil lint --rule coil.lint.string --fix FILE`.
