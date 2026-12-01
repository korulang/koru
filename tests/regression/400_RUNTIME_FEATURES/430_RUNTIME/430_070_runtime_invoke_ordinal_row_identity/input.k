// PINS: typed input rows are keyed by capability-local ordinal, not by row
// arrival order. Passing right's row before left's row still invokes
// subtract(left: 10, right: 3), so the receipt is 7 rather than -7.

import std/runtime
import std/io

pub tor subtract { left: i64, right: i64 } -> i64
subtract -> left - right

std/runtime:register(scope: "ordinal-row-identity") {
    subtract
}

std/runtime:get-scope(name: "ordinal-row-identity")
| scope s |> std/runtime:invoke-ordinal(dispatcher: s.ordinal_dispatcher, capability: 0, argcount: 2, fieldrows: [8]i64{ 1, 0, 0, 0, 0, 0, 0, 0 }, kinds: [8]i64{ 1, 1, 1, 1, 1, 1, 1, 1 }, plainints: [8]i64{ 3, 10, 0, 0, 0, 0, 0, 0 }): r
    |> if(r.kind == 1 and r.plainint == 7)
        | then |> std/io:print.ln("PASS ordinal identity survives row order")
        | else |> std/io:print.ln("FAIL ordinal rows were positional")
| not-found |> std/io:print.ln("FAIL scope not found")
