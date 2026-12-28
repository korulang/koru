// TEST: the scoped produce wall reads the value, not the spelling.
// 620_011's refused `-> l.text` becomes `-> (l.text)` here: same borrow,
// same frame, different glyphs. Parentheses must not make it legal.
import std/fmt
import std/io

tor render { n: i64 } -> string

render = std/fmt:ln("item {{ n:d }}"): l -> (l.text)

render(n: 1): a |> render(n: 2): b |> std/io:print.ln(a) |> std/io:print.ln(b)
