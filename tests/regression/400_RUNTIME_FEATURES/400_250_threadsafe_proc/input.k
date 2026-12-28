import std/io

// Both procs are reached by parallel calls. Only one owns its synchronization.
pub tor shared { n: i64 } -> i64
[threadsafe] proc shared|zig {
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
| then |> [parallel]shared(n): a |> [parallel]shared(n): b |> [parallel]guarded(n): c |> [parallel]guarded(n): d -> a + b + c + d
| else -> 0

probe(n: 10): r |> std/io:print.ln("{{ r:d }}")
