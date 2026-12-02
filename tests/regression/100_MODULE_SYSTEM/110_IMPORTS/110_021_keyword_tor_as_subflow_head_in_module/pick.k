// A PURE .k module — no zig, no ``. Nothing here should need a companion.
pub tor pick { n: i64 } -> i64
pick = switch()
| [n == 1] -> 10
| [n == 2] -> 20
| default -> 99
