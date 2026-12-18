import std/io
import std/build
import std/testing
import mylib

pub tor twice { value: i32 } -> i32
[pure] proc twice|zig { return value * 2; }
[pure] proc twice|zig[alternate] { return value + value; }
[pure] proc twice|native[fast] { value.wrapping_mul(2) }
[pure] proc twice|unknown { These bytes do not belong to a compiler yet. }

std/build:variants {
    "input:twice": "native[fast]"
}
| configured _ |> _
| skipped _ |> _
| invalid-event _ |> _

twice(value: 21): n |> std/io:print.ln("{{n:d}}")
test.property.equivalent { twice }
