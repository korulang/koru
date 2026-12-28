// TEST: a declared-scoped param is a forwarding contract, not a laundry.
// `pass` returning its scoped param is legal (620_014), but here the borrow
// came from `render`'s own frame via fmt:ln. Returning it again through
// render's declared `-> string<*@scoped>` must refuse.
import std/fmt
import std/io

tor pass { data: string<*@scoped> } -> string<*@scoped>
pass = std/io:print.ln(data): _ -> data

tor render { n: i64 } -> string<*@scoped>
render = std/fmt:ln("item {{ n:d }}"): l |> pass(data: l.text): d -> d

render(n: 1): a |> std/io:print.ln(a)
