// PINS: `capture`'s after-arm is `| captured` — there is no `| done`.
// A continuation naming an arm the construct does not have must be a
// Koru diagnostic AT the arm, not a silent drop.
//
// RED TODAY (aspirational, found 2026-11-24 writing
// tests/benchmarks/020_levenshtein): the capture transform
// (koru_std/control.capture.kz) scans continuations for `captured`
// only; `| done` matches nothing and is discarded without a word. The
// produce is never emitted, the handler falls off its end, and Zig
// fails the build with "function with non-void return type 'i64'
// implicitly returns" — a Stage-D error for a Stage-A spelling mistake.
// The pin wants a FRONTEND_COMPILE_ERROR located at the `| done` line
// (line 19) naming the bad arm.
import std/io

capture { total: 0[i64] }
| as acc |> for(0..4)
    ! each i |> captured { total: acc.total + @as(i64, @intCast(i)) }
| done r |> std/io:print.ln("{{ r.total:d }}")
