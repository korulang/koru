// TEST: fmt:ln's scratch borrow is frame-local — a tor that formats in its
// own frame may not hand the result out through a declared `string<*@scoped>`
// return. The declaration keeps the caller's binding scoped; it does not
// extend the storage past the frame that owns it. `-> l.text` must refuse.
import std/fmt
import std/io

tor render { n: i64 } -> string<*@scoped>

render = std/fmt:ln("item {{ n:d }}"): l -> l.text

render(n: 1): a |> render(n: 2): b |> std/io:print.ln(a) |> std/io:print.ln(b)
