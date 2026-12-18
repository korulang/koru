// A borrowed phantom state riding inside one field of a multi-field record
// return remains tracked when the field is projected. The scalar return form
// already preserves the borrow; the record field must be the same value with
// the same state, not an unqualified pointer. Here the projected list is
// mutated twice through the same borrowed handle and the length proves both
// pushes reached the one outer list.
import std/io
import std/list

tor id-child { xs: *std/list:List_i64<list> } -> { xs: *std/list:List_i64<list>, n: i64 }
id-child -> { xs, n: 0 }

std/list:new-i64()
| list xs |> std/list:push-i64(xs, v: 10) |> id-child(xs): r |> std/list:push-i64(r.xs, v: 20) |> std/list:len-i64(r.xs): n |> std/io:print.ln("len {{ n:d }}") |> std/list:free-i64(xs)
| err e |> std/io:print.ln("ERR {{ e:s }}")
