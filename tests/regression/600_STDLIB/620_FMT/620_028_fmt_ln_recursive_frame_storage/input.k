// TEST: recursive fmt:ln calls own distinct storage per active invocation.
// Both formatter paths are live across the recursive call: the generic
// bufPrint path ("d{{ n:d }}") and the byte-only path ("c{{ ...:c }}").
// A threadlocal scratch is one buffer per thread, so the recursive entry
// overwrites all three outer renders; the frames should each keep theirs.
import std/fmt
import std/io

tor visit { depth: i64 }

visit = if(depth > 0)
| then |> [size(8)]std/fmt:ln("d{{ depth:d }}"): decimal
    |> [size(8)]std/fmt:ln("c{{ @as(u8, @intCast(depth + 48)):c }}"): byte
    |> std/io:print.ln("enter {{ decimal.text:s }} {{ byte.text:s }}")
    |> visit(depth: depth - 1)
    |> std/io:print.ln("leave {{ decimal.text:s }} {{ byte.text:s }}")

visit(depth: 3)
