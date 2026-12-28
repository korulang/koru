import std/io

// Each handler appears once. Repeating the first downstream hides a missing root.
pub tor shared { n: i64 } -> i64
proc shared|zig {
    return n + 1;
}

pub tor guarded { n: i64 } -> i64
proc guarded|zig {
    const State = struct { var visits: i64 = 0; };
    State.visits += 1;
    return n + State.visits;
}

pub tor probe { n: i64 } -> i64
probe = if(n > 0)
| then |> [parallel]guarded(n): a |> [parallel]shared(n): b -> a + b
| else -> 0

probe(n: 10): r |> std/io:print.ln("{{ r:d }}")
