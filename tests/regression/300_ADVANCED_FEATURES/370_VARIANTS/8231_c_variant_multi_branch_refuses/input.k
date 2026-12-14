// A scalar C ABI cannot choose between the two exits.
import std/io
pub tor classify { value: i32 } | small i32 | big i32
proc classify|zig { return .{ .big = value }; }
proc classify|c { return value; }

classify|c(value: 30)
| small x |> std/io:print.ln("{{x:d}}")
| big x |> std/io:print.ln("{{x:d}}")
