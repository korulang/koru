// Test 320_199: captured { } array-element write targets join snapshot semantics.
//
// The scalar cursor update and the array-element write are simultaneous: every
// expression in the update — including the element-write index — reads the
// incoming cell state. The write therefore lands in row 0 even though the same
// captured block advances cursor to 1.
import std/io

capture { xs: [4]i64{ 0, 0, 0, 0 }, cursor: 0[i64], value: 77[i64] }
! as a |> captured {
    cursor: a.cursor + 1,
    xs[@as(usize, @intCast(a.cursor))]: a.value
}
| captured r |> std/io:print.ln("xs0={{ r.xs[0]:d }} xs1={{ r.xs[1]:d }} cursor={{ r.cursor:d }}")
