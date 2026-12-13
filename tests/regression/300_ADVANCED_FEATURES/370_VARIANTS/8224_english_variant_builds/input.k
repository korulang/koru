// Test 8224: a declared `|english` variant is documentary — its prose body
// must not reach Zig emission. The program builds and runs on the runnable
// variants; the english body exists only for `koruc <file> english`.

import std/io

pub tor compute { value: i32 } -> i32

proc compute|zig {
    return value * 2;
}

proc compute|english {
    Takes a 32-bit integer and returns it doubled.
    The contract is `value * 2` — no overflow checking, wrapping i32.
}

compute|zig(value: 21): d |> std/io:print.ln("result: {{ d:d }}")
