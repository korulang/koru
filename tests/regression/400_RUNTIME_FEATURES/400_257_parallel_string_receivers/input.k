import std/io
import std/string
import std/fs

pub tor write-one { s: *std/string:String<instance>, text: string } -> i64
write-one = std/string:append(s, text)
    | ok -> 1
    | err _ -> 0

pub tor seed { n: i64 } -> i64
proc seed|zig { return n; }

pub tor pair { s: *std/string:String<instance> } -> i64
pair = seed(n: 0): x |> [parallel]write-one(s, text: "A"): a |> [parallel]write-one(s, text: "B"): b -> x + a + b

std/string:from-page(text: "")
    | ok h |> std/string:take(s: h): buf |> pair(s: buf): n |> std/io:print.ln("{{ n:d }} {{ buf.data:s }}") |> std/string:free(s: buf)
    | err _ |> _

pub tor local { text: string } -> i64
local = std/string:from-page(text: "")
    | ok h |> std/string:take(s: h): fresh |> std/string:len(s: fresh): _ |> std/string:append(s: fresh, text)
        | ok |> std/string:free(s: fresh) -> 1
        | err _ |> std/string:free(s: fresh) -> 0
    | err _ -> 0

// An opaque borrower may publish the pointer. A later length read cannot
// reestablish privacy even though the caller still owes cleanup.
pub tor observe { s: *std/string:String<instance> } -> usize
proc observe|zig { return s.data.len; }

pub tor opaque-read { text: string } -> i64
opaque-read = std/string:from-page(text: "")
    | ok h |> std/string:take(s: h): fresh |> observe(s: fresh): _ |> std/string:len(s: fresh): _ |> std/string:append(s: fresh, text)
        | ok |> std/string:free(s: fresh) -> 1
        | err _ |> std/string:free(s: fresh) -> 0
    | err _ -> 0

opaque-read(text: "E"): okCount |> std/io:print.ln("{{ okCount:d }}")

pub tor separate { n: i64 } -> i64
separate = seed(n): x |> [parallel]local(text: "C"): a |> [parallel]local(text: "D"): b -> x + a + b

separate(n: 0): count |> std/io:print.ln("{{ count:d }}")

// Each line returns to the same buffer. Keep both appends private when
// the whole repeating arm is closed, including the error paths.
pub tor rebuild { path: string } -> usize
rebuild = capture { size: 0[usize], failed: 0[usize] }
! as a |> std/string:from-page(text: "")
    | err _ |> captured { failed: 1 }
    | ok h |> std/string:take(s: h): buf |> std/fs:read-lines(path)
        ! line l |> std/string:append(s: buf, text: l)
            | ok |> std/string:append(s: buf, text: "\n")
                | ok |> _
                | err _ |> captured { failed: 1 }
            | err _ |> captured { failed: 1 }
        | done _ |> std/string:len(s: buf): n |> std/string:free(s: buf) |> captured { size: n }
        | failed _ |> std/string:free(s: buf) |> captured { failed: 1 }
| captured total -> total.size + total.failed * 1000000

rebuild(path: "input.k"): bytes |> std/io:print.ln("{{ bytes:d }}")
