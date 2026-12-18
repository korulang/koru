// PINS the bits bounds floor: an index outside `0..size` traps, naming
// the bitvector — the same fail-loud contract the grid's `__koru_at`
// floor and the store's stale-handle floor already keep. A pool before
// `alloc` traps identically, because `__koru_bits` is 0 until the
// extent arrives.
import std/io
import std/bits

std/bits:new(flags, size: 130)

std/io:print.ln("before")
std/bits:test(flags, i: 130): t
|> std/io:print.ln("unreachable {{ t:any }}")
