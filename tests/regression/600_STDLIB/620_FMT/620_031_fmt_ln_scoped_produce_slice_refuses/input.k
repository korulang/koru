// TEST: the scoped produce wall reads the value, not the spelling.
// `l.text[0..3]` is still the frame-bound scratch slice, not a new string.
// A slice of a scoped borrow may not be produced out.
import std/fmt
import std/io

tor render { n: i64 } -> string

render = std/fmt:ln("item {{ n:d }}"): l -> l.text[0..3]

render(n: 1): a |> render(n: 2): b |> std/io:print.ln(a) |> std/io:print.ln(b)
