// PINS: typed ordinal dispatch returns machine receipt evidence for an
// ordinary branched Koru outcome. Outcome identity is capability-local and
// declaration-ordinal: value is 0, done is 1. A plain-int payload is kind 1;
// a payloadless terminal is kind 0. No source reparse, invocation AST, or
// wire spelling crosses this path.

import std/runtime
import std/io

pub tor classify { input: i64 }
| value i64
| done

classify = if(input >= 0)
| then => value input + 1
| else => done

std/runtime:register(scope: "ordinal-outcome") {
    classify
}

std/runtime:get-scope(name: "ordinal-outcome")
| scope s |> std/runtime:invoke-ordinal(dispatcher: s.ordinal_dispatcher, capability: 0, argcount: 1, fieldrows: [8]i64{ 0, 0, 0, 0, 0, 0, 0, 0 }, kinds: [8]i64{ 1, 1, 1, 1, 1, 1, 1, 1 }, plainints: [8]i64{ 41, 0, 0, 0, 0, 0, 0, 0 }): r0
    |> if(r0.outcome == 0 and r0.kind == 1 and r0.plainint == 42)
        | then |> std/runtime:invoke-ordinal(dispatcher: s.ordinal_dispatcher, capability: 0, argcount: 1, fieldrows: [8]i64{ 0, 0, 0, 0, 0, 0, 0, 0 }, kinds: [8]i64{ 1, 1, 1, 1, 1, 1, 1, 1 }, plainints: [8]i64{ -1, 0, 0, 0, 0, 0, 0, 0 }): r1
            |> if(r1.outcome == 1 and r1.kind == 0)
                | then |> std/io:print.ln("PASS ordinal outcome receipt exact identity and payload")
                | else |> std/io:print.ln("FAIL done receipt")
        | else |> std/io:print.ln("FAIL value receipt")
| not-found |> std/io:print.ln("FAIL scope not found")
