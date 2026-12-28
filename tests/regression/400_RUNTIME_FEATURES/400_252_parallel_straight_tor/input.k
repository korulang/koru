import std/io

pub tor begin { delay: i64 } -> i64
proc begin|zig { return delay; }

pub tor alpha { ms: i64 } -> i64
proc alpha|zig {
    @import("std").Thread.sleep(20 * @import("std").time.ns_per_ms);
    return 1000 + ms;
}

pub tor beta { ms: i64 } -> i64
proc beta|zig { return 2000 + ms; }

pub tor gamma { ms: i64 } -> i64
proc gamma|zig { return 3000 +% ms; }

pub tor combine { x: i64, y: i64, z: i64 } -> i64
proc combine|zig { return x * 100000000 + y * 10000 + z; }

pub tor straight { delay: i64 } -> i64
straight = begin(delay): d |> [parallel]alpha(ms: 20): first |> [parallel]beta(ms: d): second |> [parallel]gamma(ms: 30): third |> combine(x: first, y: second, z: third): v -> v

pub tor serial { delay: i64 } -> i64
serial = begin(delay): d |> alpha(ms: 20): first |> beta(ms: d): second |> gamma(ms: 30): third |> combine(x: first, y: second, z: third): v -> v

pub tor arm { delay: i64 } -> i64
arm = begin(delay): d |> if(d > 0)
| then |> [parallel]alpha(ms: 20): first |> [parallel]beta(ms: d): second |> [parallel]gamma(ms: 30): third |> combine(x: first, y: second, z: third): v -> v
| else -> 0

pub tor plain { delay: i64 } -> i64
plain = begin(delay): d |> if(d > 0)
| then |> alpha(ms: 20): first |> beta(ms: d): second |> gamma(ms: 30): third |> combine(x: first, y: second, z: third): v -> v
| else -> 0

pub tor dependent { delay: i64 } -> i64
dependent = begin(delay): d |> [parallel]alpha(ms: 20): first |> [parallel]beta(ms: d): second |> [parallel]gamma(ms: (first + 1)): third -> third + second

straight(delay: 10): a |> std/io:print.ln("{{ a:d }}")
serial(delay: 10): b |> std/io:print.ln("{{ b:d }}")
arm(delay: 10): c |> std/io:print.ln("{{ c:d }}")
plain(delay: 10): e |> std/io:print.ln("{{ e:d }}")
dependent(delay: 10): f |> std/io:print.ln("{{ f:d }}")
