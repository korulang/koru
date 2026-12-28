// TEST: a scoped output that can forward the caller's borrow is not a
// licence for every arm. `pick` returns the caller's scoped `data` on one
// branch and a fresh fmt:ln result on the other; the local branch dies with
// the frame, so the program must refuse.
import std/fmt
import std/io

tor pick { n: i64, data: string<*@scoped> } -> string<*@scoped>

pick = if(n > 0)
| then -> data
| else |> std/fmt:ln("local {{ n:d }}"): l -> l.text

std/fmt:ln("outer {{ 1:d }}"): a |> pick(n: 0, data: a.text): r |> std/io:print.ln(r)
