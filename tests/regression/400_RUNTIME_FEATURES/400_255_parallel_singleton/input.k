import std/io

pub tor seed { n: i64 } -> i64
proc seed|zig { return n; }

pub tor inc { n: i64 } -> i64
proc inc|zig { return n +% 1; }

pub tor twice { n: i64 } -> i64
proc twice|zig { return n *% 2; }

pub tor lone { n: i64 } -> i64
lone = seed(n): x |> [parallel]inc(n: x): a -> a

pub tor barrier { n: i64 } -> i64
barrier = seed(n): x |> [parallel]inc(n: x): a |> twice(n: a): b -> b

// A singleton before a barrier must not suppress a later independent pair.
pub tor mixed { n: i64 } -> i64
mixed = seed(n): x |> [parallel]inc(n: x): a |> twice(n: a): b |> [parallel]inc(n: b): c |> [parallel]twice(n: b): d -> c + d

lone(n: 7): i |> std/io:print.ln("{{ i:d }}")
barrier(n: 7): j |> std/io:print.ln("{{ j:d }}")
mixed(n: 7): k |> std/io:print.ln("{{ k:d }}")
