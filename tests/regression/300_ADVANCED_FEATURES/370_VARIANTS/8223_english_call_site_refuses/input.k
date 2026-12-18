// Test 8223: `|english` is a documentary variant — it renders the contract
// as prose under `koruc <file> english` and declares no callable body.
// A call site naming it has nothing to dispatch to and must refuse with
// KORU217 at the invocation, not leak the prose into Zig emission.

import std/io

pub tor compute { value: i32 } -> i32

proc compute|zig {
    return value * 2;
}

proc compute|english {
    Takes a 32-bit integer and returns it doubled.
    The contract is `value * 2` — no overflow checking, wrapping i32.
}

compute|english(value: 21): d |> std/io:print.ln("result: {{ d:d }}")
