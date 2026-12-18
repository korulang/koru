// The cloned handler must call the same linked symbol as the ordinary
// handler. Pasting the Lean term into Zig makes the test module ill-formed.
// Keep a real read outside the test to check that rebinding is local.
import std/testing

pub tor twice { value: i32 } -> i32
[pure] proc twice|zig { return value * 2; }
[pure] proc twice|lean { value * 2 }

tor readValue { } -> i32
proc readValue|zig { return 7; }

tor verifyOriginal { n: i32 }
proc verifyOriginal|zig {
    if (n != 14) @panic("mock escaped the test");
}

readValue(): v |> twice|lean(value: v): actual |> verifyOriginal(n: actual)

test(Linked Lean handler in a test clone) {
    readValue -> 21
    readValue(): v |> twice|zig(value: v): z |> twice|lean(value: v): l
    |> assert(z == 42)
    |> assert(z == l)
}
