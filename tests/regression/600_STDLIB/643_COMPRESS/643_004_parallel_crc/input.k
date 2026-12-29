import std/io
import std/compress

// The two checksums may share read-only input. Keep an ordinary proc
// in the same parallel group to check that its guard stays in place.
pub tor seed { n: usize } -> usize
proc seed|zig { return n; }

pub tor pair { left: string, right: string } -> usize
pair = seed(n: 0): x |> [parallel]std/compress:crc32(data: left): a |> [parallel]std/compress:crc32(data: right): b |> [parallel]seed(n: x): c -> a + b * 3 + c

pair(left: "123456789", right: ""): small |> std/io:print.ln("{{ small:d }}")
pair(left: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef", right: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdefA"): bulk |> std/io:print.ln("{{ bulk:d }}")

// The caller can compute the last checksum while the first runs.
pub tor finish { left: string, right: string } -> usize
finish = seed(n: 0): x |> [parallel]std/compress:crc32(data: left): a |> [parallel]std/compress:crc32(data: right): b -> x + a + b

finish(left: "", right: "123456789"): total |> std/io:print.ln("{{ total:d }}")
