// Pins: a `-> T` value-returning tor with EMPTY params invoked as `name()`
// must emit working Zig. Today the backend fails on the call — the same
// body and call shape with one declared param (`name(n: 0)`) compiles and
// runs (row-sum in xu-crosslang/nested_loop is the living witness).
// Effect tors (`tor patrol {}` -> no return) tolerate `name()` — this pin
// is specifically the value-return + empty-param + `()` join.
// Found porting xu-crosslang crc32_iso; workaround there is a dummy param.
import std/io
pub tor p {} -> i64
p = capture { inner: 0[i64] }
    ! as b |> for(0..3)
        ! each j |> captured { inner: b.inner + @as(i64, @intCast(j)) }
    | captured r -> r.inner
capture { t: 0[i64] }
! as c2 |> for(0..2)
    ! each r |> p(): v |> captured { t: c2.t + v }
| captured r2 |> std/io:print.ln("{{ r2.t:d }}")
