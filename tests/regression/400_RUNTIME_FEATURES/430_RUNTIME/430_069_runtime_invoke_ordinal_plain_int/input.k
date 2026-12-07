// PINS: registration-derived ordinal dispatch invokes typed integer rows
// without source text, invocation ASTs, or string argument reparsing.
// Capability ordinals follow the resolved register-block order: produce is
// 0, consume is 1; consume's value+1 receipt proves the integer crossed as
// the typed input, not as a respelled literal.

import std/runtime
import std/io

pub tor produce { } -> i64
produce -> 777

pub tor consume { value: i64 } -> i64
consume -> value + 1

std/runtime:register(scope: "ordinal-positive") {
    produce
    consume
}

std/runtime:get-scope(name: "ordinal-positive")
| scope s |> std/runtime:invoke-ordinal(dispatcher: s.ordinal_dispatcher, capability: 0, argcount: 0, fieldrows: [8]i64{ 0, 0, 0, 0, 0, 0, 0, 0 }, kinds: [8]i64{ 1, 1, 1, 1, 1, 1, 1, 1 }, plainints: [8]i64{ 0, 0, 0, 0, 0, 0, 0, 0 }): r0
    |> if(r0.kind == 1 and r0.plainint == 777)
        | then |> std/runtime:invoke-ordinal(dispatcher: s.ordinal_dispatcher, capability: 1, argcount: 1, fieldrows: [8]i64{ 0, 0, 0, 0, 0, 0, 0, 0 }, kinds: [8]i64{ 1, 1, 1, 1, 1, 1, 1, 1 }, plainints: [8]i64{ 777, 0, 0, 0, 0, 0, 0, 0 }): r1
            |> if(r1.kind == 1 and r1.plainint == 778)
                | then |> std/io:print.ln("PASS ordinal typed rows exact plain integer")
                | else |> std/io:print.ln("FAIL consume receipt")
        | else |> std/io:print.ln("FAIL produce receipt")
| not-found |> std/io:print.ln("FAIL scope not found")
