// Pins: a `for` nested inside an `! each` step cannot see the outer
// loop binding — the arm's bindings end with that arm (KORU108), with a
// secondary KORU100 unused-binding noise. Workaround shapes that DO
// compile: stash the outer value into a capture field, or pass it as a
// tor parameter (koru-benchmarks xu-crosslang loop_sum/nested_loop).
import std/io
pub tor add2 { a: i64, b: i64 } -> i64
add2 -> a + b
for(0..2)
    ! each i
    |> for(0..2)
        ! each j |> add2(a: @as(i64, @intCast(i)), b: @as(i64, @intCast(j))): s |> std/io:print.ln("{{ s:d }}")
