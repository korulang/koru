// PINS the static bitvector verb surface: `new` seals a comptime bit
// extent, `set`/`flip` mutate through the packed u64 lanes, `test`
// returns bool and binds with `: name`. Bit i lives at lanes[i>>6]
// under mask 1<<(i&63) — the decomposition is the transform's, never
// the program's.
import std/io
import std/bits

std/bits:new(flags, size: 130)

std/bits:set(flags, i: 0)
|> std/bits:set(flags, i: 65)
|> std/bits:set(flags, i: 129)
|> std/bits:flip(flags, i: 0)
|> std/bits:test(flags, i: 0): t0
|> std/bits:test(flags, i: 1): t1
|> std/bits:test(flags, i: 64): t64
|> std/bits:test(flags, i: 65): t65
|> std/bits:test(flags, i: 129): t129
|> std/io:print.ln("t0={{ t0:any }} t1={{ t1:any }} t64={{ t64:any }} t65={{ t65:any }} t129={{ t129:any }}")
