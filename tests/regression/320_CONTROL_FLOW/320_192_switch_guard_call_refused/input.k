// Pins: a call inside a switch guard is refused at the transform. Guard arm
// names are opaque text spliced into emitted code, and `name(args)` can never
// denote a call there — calls are tor-chaining acts, not expressions (KORU104's
// rule). Before this check the text passed `-c` clean and died as
// `undeclared identifier` inside output_emitted.zig.
import std/io

pub tor bump { x: i64 } -> i64
bump -> x + 1

pub tor probe { y: i64 } -> i64
probe = switch()
| [bump(y) > 2] -> 1
| default -> 0
