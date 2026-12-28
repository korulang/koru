import std/io

pub tor slow { n: i64 } -> i64
proc slow|zig {
    @import("std").Thread.sleep(25 * @import("std").time.ns_per_ms);
    return n + 1;
}

pub tor add { n: i64 } -> i64
proc add|zig {
    return n +% 3;
}

pub tor side { n: i64 } -> i64
proc side|zig {
    return n + 2;
}

// C reads A inside an expression. B is independent until the final sum.
pub tor chain { n: i64 } -> i64
chain = if(n > 0)
| then |> [parallel]slow(n): a |> [parallel]side(n): b |> [parallel]add(n: (a + 1)): c -> c + b
| else -> 0

chain(n: 10): r |> std/io:print.ln("{{ r:d }}")
