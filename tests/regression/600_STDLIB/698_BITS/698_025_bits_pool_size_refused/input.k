// PINS the refusal: `size:` on `bits:pool`. A pool takes a name only —
// the extent in bits arrives at `bits:alloc`, so a comptime size here
// would be a second, lying, source of truth.
import std/io
import std/bits

std/bits:pool(wheel, size: 300)
