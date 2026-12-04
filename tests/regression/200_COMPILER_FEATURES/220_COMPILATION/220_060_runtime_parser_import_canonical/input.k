// Pins one compiler-parser module spelling across the metacircular boundary.
// std/parser contributes the Koru namespace `koru_std.koru_parser`; std/runtime
// parses wire expressions through the host compiler parser. Those are different
// planes. The runtime host import must use the canonical `parser` module already
// mapped into backend_output, never a second `koru_parser` spelling that the
// backend build table does not own.
import std/parser
import std/runtime
import std/io

[with]std/parser:grammar(nums)
! value v |> match(v)
    | `-?[0-9]+` n -> n

std/io:print.ln("PASS")
