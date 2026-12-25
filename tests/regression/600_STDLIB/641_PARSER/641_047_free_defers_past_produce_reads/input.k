// Pins free-at-scope-exit: the produce expression is evaluated before the
// discharge runs, so `-> { ... v.kids[i] ... }` after `std/parser:free(v)`
// still observes live tree memory. A step-position free that ran eagerly
// would leave the produce reading freed nodes; the emitted walker must be
// deferred (post.sh greps for it) and the Debug leak check still fires.
import std/parser
import std/io

std/parser:grammar(nums)
! value v |> std/parser:match(v)
    | `-?[0-9]+` n -> n
    | array a -> a
! array a |> std/parser:match(a)
    | `\[` _ |> std/parser:sub(value): v |> std/parser:lit("]") -> v

tor peek { text: string } -> { tag: string, ks: i64, ke: i64 }
peek = std/parser:parse(text, grammar: nums, allocator: koru)
| value v |> std/parser:free(v): _ -> { v.tag, ks: @as(i64, @intCast(v.kids[0].start)), ke: @as(i64, @intCast(v.kids[0].end)) }
| parse-error _ -> { tag: "", ks: -1, ke: -1 }

peek(text: "[7]"): p |> std/io:print.ln("{{ p.tag:s }} {{ p.ks:d }}..{{ p.ke:d }}")
