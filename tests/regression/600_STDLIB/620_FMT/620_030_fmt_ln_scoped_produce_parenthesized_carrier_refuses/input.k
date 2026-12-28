// TEST: the scoped produce wall reads the value, not the spelling.
// `(l).text` projects the same `l` carrier as `l.text`; the class rides
// the carrier, so parenthesizing it must not drop the class.
import std/fmt
import std/io

tor render { n: i64 } -> string

render = std/fmt:ln("item {{ n:d }}"): l -> (l).text

render(n: 1): a |> render(n: 2): b |> std/io:print.ln(a) |> std/io:print.ln(b)
