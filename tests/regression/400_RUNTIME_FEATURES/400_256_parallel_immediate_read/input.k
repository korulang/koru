import std/io

pub tor seed { n: i64 } -> i64
proc seed|zig { return n; }

pub tor inc { n: i64 } -> i64
proc inc|zig { return n +% 1; }

pub tor twice { n: i64 } -> i64
proc twice|zig { return n *% 2; }

// The next input always needs the preceding result.
pub tor chain { n: i64 } -> i64
chain = seed(n): x |> [parallel]inc(n: x): a |> [parallel]twice(n: (a + 1)): b |> [parallel]inc(n: b): c -> c

// B and C are independent after A. Both should still be dispatched.
pub tor split { n: i64 } -> i64
split = seed(n): x |> [parallel]inc(n: x): a |> [parallel]twice(n: a): b |> [parallel]inc(n: a): c -> b + c

// The field name n on the second call does not read the first result.
pub tor independent { value: i64 } -> i64
independent = seed(n: value): x |> [parallel]inc(n: x): n |> [parallel]twice(n: x): other -> n + other

chain(n: 7): i |> std/io:print.ln("{{ i:d }}")
split(n: 7): j |> std/io:print.ln("{{ j:d }}")
independent(value: 7): k |> std/io:print.ln("{{ k:d }}")
