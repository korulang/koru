// TEST: formatting locally does not poison a borrow the caller supplied.
// `keep` formats a line in its own frame (consumed by print), then returns
// `data`, its declared-scoped param. The local scratch dies at return;
// `data` belongs to the caller's frame. This output declaration is a legal
// forward and must stay green.
import std/fmt
import std/io

tor keep { data: string<*@scoped>, n: i64 } -> string<*@scoped>
keep = std/fmt:ln("local {{ n:d }}"): l |> std/io:print.ln(l.text): _ -> data

std/fmt:ln("outer {{ 1:d }}"): a |> keep(data: a.text, n: 7): r |> std/io:print.ln(r)
