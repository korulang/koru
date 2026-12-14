// The cloned handler must call the same linked symbol as the ordinary
// handler. Check a mocked value against both linked implementations.
// Keep a real read outside the test to check that rebinding is local.
import std/testing

pub tor twice { value: i32 } -> i32
[pure] proc twice|zig { return value * 2; }
[pure] proc twice|lean { value * 2 }
[pure] proc twice|c { return 2 * value; }

tor readValue { } -> i32
proc readValue|zig { return 7; }

tor verifyOriginal { n: i32 }
proc verifyOriginal|zig {
    if (n != 14) @panic("mock escaped the test");
}

readValue(): v |> twice|c(value: v): actual |> verifyOriginal(n: actual)

test(Linked C and Lean handler in a test clone) {
    readValue -> 21
    readValue(): v |> twice|zig(value: v): z |> twice|lean(value: v): l |> twice|c(value: v): c
    |> assert(z == 42)
    |> assert(z == l)
    |> assert(c == l)
}
