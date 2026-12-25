// Pins the loud refusal for an unknown `allocator:` name — the argument is a
// symbolic choice (koru / c / page), not a Zig expression, so a typo must
// name the vocabulary rather than emit code that does not compile.
import std/parser
import std/io

std/parser:grammar(nums)
! value v |> std/parser:match(v)
    | `-?[0-9]+` n -> n

std/parser:parse("7", grammar: nums, allocator: bogus)
| value v |> std/io:print.ln("{{ v.tag:s }}")
| parse-error { line, col } |> std/io:print.ln("err {{ line:d }}:{{ col:d }}")
