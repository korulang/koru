import std/args
import std/string
import std/io
import std/control
import std/tree

// dartc bench record_sum.dart, ported:
//   runSum(args, (a,b) { pair = (a,b); return pair.$1 + pair.$2 })
// The callback allocates a two-field record per call, 4M times.
// Koru analog: std/tree:mint a payload-only Pair per iteration,
// fold its fields, dispose — a real heap alloc/free per step.

std/tree:node(Pair) { a: i64, b: i64 }

pub tor addp { a: i64, b: i64 } -> i64
addp = std/tree:mint(Pair) { a, b }: p
    |> std/tree:fold(p, as: i64): c
        | node n -> n.a + n.b
        | null -> 0
        |> std/tree:dispose(p): _ -> c

pub tor run-sum { v0: i64 }
run-sum = capture { value: v0 }
! as acc |> for(0..4000000)
    ! each i |> addp(a: (acc.value * 31) & 2147483647, b: @as(i64, @intCast(i))): r
        |> captured { value: r & 2147483647 }
| captured result |> std/io:print.ln("{{ result.value:d }}")

std/args:get(index: 1)
| arg a |> std/string:parse-int(s: a)
    | ok v0 |> run-sum(v0)
    | err _ |> std/io:print.ln("err")
| out-of-bounds |> std/io:print.ln("oob")
