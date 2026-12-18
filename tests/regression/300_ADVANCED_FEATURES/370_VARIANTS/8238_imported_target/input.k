import std/testing
import mylib

pub tor ping { x: i32 } -> i32
[pure] proc ping|opaque { This is not Zig. }
[pure] proc ping|zig { return x + 1; }
[pure] proc ping|unclaimed { return x + 100; }

tor readValue { } -> i32
proc readValue|zig { return 7; }

test(Imported target in a clone) {
    readValue -> 41
    readValue(): v |> ping(x: v): a |> ping|unclaimed(x: v): b
    |> assert(a == 42)
    |> assert(b == 141)
}
