// PINS the refusal: `bits:alloc` on a static `new` bitvector. A second
// sizing would lie about where the extent came from — the same ruling
// `grid:pool-alloc` keeps against a fixed grid.
import std/io
import std/bits

std/bits:new(flags, size: 64)

std/bits:alloc(flags, bits: 128)
